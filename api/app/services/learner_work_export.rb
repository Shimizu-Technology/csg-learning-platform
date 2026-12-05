require "zip"
require "csv"
require "timeout"

class LearnerWorkExport
  PROFILE_PATH = "/profile#download-my-work".freeze
  READY_TITLE = "Your work archive is ready".freeze
  FAILED_TITLE = "Your work archive could not be prepared".freeze
  FAILED_BODY = "Open Profile to try again. Contact support if the problem continues.".freeze
  PREFIX = "learner-work-exports/".freeze
  RETENTION = 24.hours
  PROCESSING_LEASE = 15.minutes
  RECOVERY_MAX_DURATION = 30.seconds
  PENDING_PREFIX = "/internal/learner-work-export/".freeze
  CANCELLED_PATH = "#{PENDING_PREFIX}cancelled".freeze
  LINK_TTL = 5.minutes
  MAX_FILES = CohortFileExport::MAX_ITEMS
  MAX_BYTES = CohortFileExport::MAX_BYTES
  MAX_SUBMISSIONS = 5_000
  REFERENCE = /\A\d{10}-[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/

  class Unavailable < StandardError; end
  class RecoveryTimeout < StandardError; end

  attr_reader :school_id, :enrollments

  def initialize(user:, context:, now: Time.current)
    @user = user
    @context = context
    @now = now
    raise Unavailable if SchoolContext.enabled? && !context&.for_user?(user)

    @school_id = context&.school_id || School::CSG_ID
    setting = context ? SchoolSetting.for_context(context) : SchoolSetting.find_by(id: 1)
    @window = (setting || SchoolSetting.new).learner_work_export_window_days.days
    @enrollments = eligible_enrollments
  end

  def available? = enrollments.any?

  # The source row is unique per recipient and school and stays entirely in-app.
  def notice
    @user.notifications.system.find_by(notifiable_type: "School", notifiable_id: school_id, school_id: school_id)
  end

  def request!
    @user.with_lock do
      row = notice
      return if pending?(row)

      reference = "#{@now.to_i}-#{SecureRandom.uuid}"
      row ||= new_notice
      row.assign_attributes(title: "Preparing your work archive", body: nil, path: pending_path(reference),
        read_at: @now, created_at: @now, updated_at: @now)
      row.save!
      reference
    end
  end

  def pending?(row = notice)
    row&.path&.start_with?(PENDING_PREFIX) && row.path != CANCELLED_PATH && row.created_at > @now - RETENTION
  end

  def claim!(reference)
    @user.with_lock do
      row = notice
      return unless row && row.created_at > @now - RETENTION
      return unless row.path == pending_path(reference) ||
        (row.path == pending_path(reference, processing: true) && row.updated_at <= @now - PROCESSING_LEASE)

      row.update!(path: pending_path(reference, processing: true), updated_at: @now)
      true
    end
  end

  def download_url
    ready = notice
    return unless available? && ready

    ref = ready.path[/\A\/profile\?work_export=([^#]+)#download-my-work\z/, 1]
    return unless ref&.match?(REFERENCE)

    expires_at = Time.at(ref.to_i) + RETENTION
    return unless expires_at > @now

    key = object_key(ref)
    metadata = S3Service.object_metadata(key)
    return unless metadata&.dig(:metadata, "enrollments") == fingerprint

    ttl = ([ expires_at, @now + LINK_TTL, *enrollments.filter_map { |e| deadline(e) } ].min - @now).floor
    return unless ttl.positive?

    S3Service.generate_presigned_url(key, expires_in: ttl,
      response_content_disposition: 'attachment; filename="my-work.zip"', response_content_type: "application/zip")
  end

  def snapshot
    raise Unavailable unless available?

    @submission_count = 0
    files = learner_uploads
    raise Unavailable if files.size > MAX_FILES || files.sum { |file| file.file_size.to_i } > MAX_BYTES

    uploads = files.group_by { |file| upload_parent(file).cohort_id }.transform_values do |group|
      group.map { |file| upload_snapshot(file) }
    end
    courses = enrollments.map do |enrollment|
      entries = uploads.fetch(enrollment.cohort_id, [])
      course_snapshot(enrollment).merge(uploads: entries.map { |entry| entry.slice(:filename, :path) })
    end
    { courses: courses, uploads: uploads.values.flatten, fingerprint: fingerprint }
  end

  def store!(reference, snapshot)
    Tempfile.create([ "learner-work", ".zip" ], binmode: true) do |file|
      build!(file.path, snapshot)
      S3Service.put_learner_work_archive(object_key(reference), file, fingerprint: snapshot.fetch(:fingerprint))
    end
  end

  def publish!(reference:, success:)
    path = success ? "/profile?work_export=#{reference}#download-my-work" : PROFILE_PATH
    brand = SchoolBranding.for_school(@context && School.find(school_id))
    title = SchoolBranding.notification_title(success ? READY_TITLE : FAILED_TITLE, brand, @user)
    body = success ? "Open Profile to download your ZIP within 24 hours or before your export access ends." :
      FAILED_BODY
    @user.with_lock do
      row = notice
      return unless row&.path == pending_path(reference, processing: true)

      unless self.class.delivery_allowed?(row)
        row.update!(path: CANCELLED_PATH, title: FAILED_TITLE)
        return
      end

      row.update!(title: title, body: body, path: path, read_at: nil, created_at: Time.current, updated_at: Time.current)
    end
  end

  def self.maintain!(now:, max_duration: RECOVERY_MAX_DURATION)
    recover!(now: now, max_duration: max_duration)
  rescue RecoveryTimeout
    nil
  ensure
    prune!(now: now)
  end

  def self.recover!(now:, max_duration: RECOVERY_MAX_DURATION)
    return unless S3Service.configured?

    scoped = SchoolContext.enabled?
    school_ids = scoped ? School.where(slug: SchoolContext.active_slugs).select(:id) : [ School::CSG_ID ]
    row = Notification.system.where(notifiable_type: "School", school_id: school_ids)
      .where("path LIKE ?", "#{PENDING_PREFIX}%").where.not(path: CANCELLED_PATH)
      .where(created_at: (now - RETENTION).., updated_at: ..(now - PROCESSING_LEASE))
      .order(:updated_at).first
    return unless row

    reference = row.path.delete_prefix(PENDING_PREFIX).delete_suffix("/processing")
    return unless reference.match?(REFERENCE)

    # The standalone hourly cron has an inline job adapter and cannot rely on
    # an in-process async queue surviving exit. Recover at most one ZIP per tick.
    Timeout.timeout(max_duration, RecoveryTimeout) do
      LearnerWorkExportJob.perform_now(row.user_id, row.school_id, scoped, reference)
    end
  rescue RecoveryTimeout
    brand = SchoolBranding.for_school(scoped ? row.school : nil)
    title = SchoolBranding.notification_title(FAILED_TITLE, brand, row.user)
    pending_path = "#{PENDING_PREFIX}#{reference}"
    row.with_lock do
      if row.path.in?([ pending_path, "#{pending_path}/processing" ])
        if delivery_allowed?(row)
          row.update!(title: title, body: FAILED_BODY, path: PROFILE_PATH, read_at: nil, created_at: Time.current)
        else
          row.update!(path: CANCELLED_PATH, title: FAILED_TITLE)
        end
      end
    end
    Rails.logger.warn("[LearnerWorkExport] recovery timeout export_id=#{reference}")
    raise
  end

  def self.delivery_allowed?(row)
    return false if row.user.archived?
    return row.user.student? unless SchoolContext.enabled?

    SchoolMembership.active.student.exists?(school_id: row.school_id, user_id: row.user_id)
  end

  def self.prune!(now:)
    return unless S3Service.configured?

    S3Service.prune_learner_work_archives(prefix: PREFIX, before: "#{PREFIX}#{(now - RETENTION).to_i}")
  end

  private

  def new_notice
    @user.notifications.system.build(notifiable: School.find(school_id), school_id: school_id)
  end

  def pending_path(reference, processing: false)
    "#{PENDING_PREFIX}#{reference}#{"/processing" if processing}"
  end

  def legacy_scope(relation)
    relation.where(school_id: [ nil, School::CSG_ID ])
  end

  def owned(relation)
    @context ? @context.scope(relation) : legacy_scope(relation)
  end

  def eligible_enrollments
    cohort_ids = owned(Cohort).where(curriculum_id: owned(Curriculum).where.not(status: :draft).select(:id)).select(:id)
    owned(@user.enrollments).where(cohort_id: cohort_ids, status: %i[active paused completed])
      .where("enrollments.access_expires_at IS NULL OR enrollments.access_expires_at > ?", @now - @window)
      .includes(cohort: :curriculum).order(:id).select do |enrollment|
        !@context || enrollment.curriculum_id == enrollment.cohort.curriculum_id
      end
  end

  def deadline(enrollment)
    enrollment.access_expires_at && enrollment.access_expires_at + @window
  end

  def fingerprint
    Digest::SHA256.hexdigest(enrollments.map { |e| [ e.id, e.cohort.curriculum_id, e.restart_version ] }.to_json)
  end

  def object_key(reference)
    "#{PREFIX}#{reference}/#{school_id}.zip"
  end

  def build!(path, snapshot)
    @bytes = 0
    Zip::OutputStream.open(path) do |zip|
      snapshot.fetch(:uploads).each do |upload|
        zip.put_next_entry(upload.fetch(:path))
        raise Unavailable unless S3Service.stream_object(upload.fetch(:s3_key)) { |chunk| emit(zip, chunk) }
      end
      courses = snapshot.fetch(:courses)
      zip.put_next_entry("manifest.json")
      emit(zip, JSON.pretty_generate({ version: 1, exported_at: @now.iso8601, courses: courses }))
      zip.put_next_entry("completion.csv")
      emit(zip, completion_csv(courses))
    end
  end

  def learner_uploads
    parents = owned(CohortFile.ready.student_visible).where(cohort_id: enrollments.map(&:cohort_id),
      student_id: @user.id, source_file_id: nil, kind: "file")
    originals = parents.where(uploaded_by_id: @user.id, version_number: 1).where.not(s3_key: nil)
      .order(:id).limit(MAX_FILES + 1).to_a
    versions = owned(CohortFileVersion.ready).where(cohort_file_id: parents.where("version_number > 1").select(:id), uploaded_by_id: @user.id)
      .includes(:cohort_file).order(:id).limit(MAX_FILES + 1).to_a
    originals + versions
  end

  def upload_parent(file)
    file.is_a?(CohortFileVersion) ? file.cohort_file : file
  end

  def course_snapshot(enrollment)
    cohort = enrollment.cohort
    modules = owned(cohort.curriculum.modules).to_a
    release_dates = CohortLearningDateLookup.releases_for_cohort(cohort)
    content = AssignedLearningContent.new(enrollment, modules: modules, release_dates: release_dates)
    cutoff = [ @now, enrollment.access_expires_at && enrollment.access_expires_at - 1.second ].compact.min
    on = LearningCalendar.today(at: cutoff, school_id: cohort.school_id)
    visible = content.modules.to_h do |mod|
      lessons = content.lessons_for(mod).select do |lesson|
        owned_record?(lesson) && LessonReadAccess.readable?(enrollment, lesson,
          content.module_assignments[mod.id], content.lesson_assignments[lesson.id], on: on, release_dates: release_dates)
      end
      [ mod, lessons ]
    end
    blocks = visible.values.flatten.flat_map(&:teaching_content_blocks).select { |block| owned_record?(block) }
    block_ids = blocks.map(&:id)
    work = owned(Submission).where(user_id: @user.id, enrollment_id: enrollment.id, content_block_id: block_ids)
    progress = owned(Progress).where(user_id: @user.id, enrollment_id: enrollment.id, content_block_id: block_ids)
    if @context
      work = work.where(curriculum_id: enrollment.curriculum_id)
      progress = progress.where(curriculum_id: enrollment.curriculum_id)
    end
    attempts = work.order(:id).limit(MAX_SUBMISSIONS - @submission_count + 1).to_a
    @submission_count += attempts.size
    raise Unavailable if @submission_count > MAX_SUBMISSIONS

    completion = LearnerProgress.new(enrollment, content: content, now: cutoff,
      progress: progress.to_a, submissions: work.latest_attempts.to_a)
    {
      name: cohort.name,
      submissions: submission_rows(attempts, blocks.index_by(&:id)),
      modules: visible.filter_map do |mod, lessons|
        next if lessons.empty?

        entries = lessons.map do |lesson|
          entry = completion.lesson_progress(lesson)
          { title: lesson.title, status: entry.status, completed: entry.completed }
        end
        { name: mod.name, status: completion.module_progress(mod).status, lessons: entries }
      end
    }
  end

  def owned_record?(record)
    @context ? @context.owns?(record) : record.school_id.in?([ nil, School::CSG_ID ])
  end

  def submission_rows(attempts, blocks)
    results = owned(SubmissionCriterionResult).where(submission_id: attempts.map(&:id))
    criteria = owned(RubricCriterion).where(id: results.select(:rubric_criterion_id)).index_by(&:id)
    rubrics = owned(Rubric).where(id: criteria.values.map(&:rubric_id)).index_by(&:id)
    by_submission = results.group_by(&:submission_id)
    attempts.map do |attempt|
      block = blocks.fetch(attempt.content_block_id)
      {
        lesson: block.lesson.title, exercise: block.display_title(fallback: "Exercise"),
        submitted_at: attempt.created_at.iso8601, text: attempt.text, notes: attempt.notes,
        links: { repository: public_link(attempt.repo_url), pull_request: public_link(attempt.pr_url),
          live_project: public_link(attempt.live_url) }.compact,
        grade: attempt.grade && Submission.grade_label(attempt.grade), feedback: attempt.grade && attempt.feedback,
        rubric_results: Array(by_submission[attempt.id]).filter_map do |result|
          criterion = criteria[result.rubric_criterion_id]
          rubric = criterion && rubrics[criterion.rubric_id]
          next unless attempt.grade && rubric && rubric.id == (attempt.rubric_id || block.rubric_id)
          next if @context && (rubric.curriculum_id != attempt.curriculum_id || criterion.curriculum_id != attempt.curriculum_id || result.rubric_id != rubric.id)

          { criterion: criterion.title, rating: result.rating, feedback: result.feedback }
        end
      }
    end
  end

  def public_link(value)
    return if value.blank?

    uri = URI.parse(value)
    return unless uri.is_a?(URI::HTTP) && uri.host.present? && !uri.userinfo

    uri.query = nil
    uri.fragment = nil
    uri.to_s
  rescue URI::InvalidURIError
    nil
  end

  def upload_snapshot(file)
    parent = upload_parent(file)
    prefix = "cohort_files/cohort_#{parent.cohort_id}/student_#{@user.id}/"
    raise Unavailable unless file.s3_key.start_with?(prefix)

    StorageGrant.authorize_read!(context: @context, actor: @user, record: file, s3_key: file.s3_key, purpose: "cohort_file_export")
    name = CohortFileExport.safe_segment(file.filename, "upload")
    directory = file.is_a?(CohortFileVersion) ? "#{parent.id}/version-#{file.version_number}" : parent.id.to_s
    { filename: name, path: "uploads/#{directory}/#{name}", s3_key: file.s3_key }
  end

  def emit(zip, data)
    @bytes += data.bytesize
    raise Unavailable if @bytes > MAX_BYTES

    zip.write(data)
  end

  def completion_csv(courses)
    CSV.generate do |csv|
      csv << %w[Course Module Lesson Status]
      courses.each do |course|
        course[:modules].each do |mod|
          csv << [ csv_text(course[:name]), csv_text(mod[:name]), nil, mod[:status] ]
          mod[:lessons].each do |lesson|
            csv << [ csv_text(course[:name]), csv_text(mod[:name]), csv_text(lesson[:title]), lesson[:status] ]
          end
        end
      end
    end
  end

  def csv_text(value)
    value.match?(/\A[[:space:]]*[=+@-]|\A[\t\r\n]/) ? "'#{value}" : value
  end
end
