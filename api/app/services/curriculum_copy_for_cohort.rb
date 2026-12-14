# "Make a copy for this cohort" (T-12, W5 PR 5.3 part 2b; decision 1 in
# docs/design/2026-11-platform-redesign/README.md §12).
#
# A cohort that shares its curriculum with other cohorts gets its own copy:
# the whole curriculum is copied, the cohort switches to the copy, and that
# cohort's learner data moves onto the copy's ids. The copy keeps the
# cohort's progress, submissions and release dates; later changes to the
# shared version don't reach it. Other cohorts keep the shared curriculum and
# none of their rows change.
#
# What is copied (new rows): the curriculum (package key cleared, see
# below), learning objectives, rubrics and criteria, modules, lessons
# (archived ones too, since learner work can sit on them), blocks, knowledge
# checks (options are stored on the check), objective alignments, ready
# course files, and the study helper gate record and block checks for the
# version set this server runs.
#
# Media is shared by reference, not copied:
# - Hosted lesson videos (content_blocks.s3_video_key): S3ObjectCleanup only
#   deletes an object once no block references it, so two blocks can name
#   one object (LessonDuplicate does the same). Each key is verified in
#   storage, taking its advisory lock, before any row lock (lock order 0).
# - Course files (curriculum_resources.s3_key): published ZIPs are never
#   deleted (abandon refuses ready files, and a curriculum with files can't
#   be destroyed), so the copy's row names the same object. Pending uploads
#   belong to the shared curriculum's draft and aren't copied.
# - Template files (curriculum_files.s3_key): ready templates are copied
#   naming the same object, with a fresh staging key. S3ObjectCleanup only
#   deletes an object once no template or cohort file names it, so deleting
#   either template leaves the other's bytes in place. The cohort's class
#   items imported from the shared templates are pointed at the copies, so
#   "Import from curriculum" never brings them in twice.
# Copying objects would double storage and leave orphans behind on a
# rollback; a shared reference is free and rolls back cleanly.
#
# The course package key is unique and identifies the shared curriculum for
# re-imports, so the copy has none (a re-import updates the shared version
# only). Revision, digest and snapshot are kept for reference.
#
# Learner data (TABLES below lists every table that references content ids,
# from the schema, with what happens to each). Rows are updated in place, so
# submission, help request, follow-up and progress ids never change and links
# to them keep working. "The cohort's learners" are its enrollments in any
# status. Rows without an enrollment (older data) move only when that learner
# has no other enrollment on the shared curriculum; otherwise the copy is
# blocked, because nothing says which cohort the row belongs to.
#
# Old ids keep resolving: each copied module, lesson, block and knowledge
# check gets a ContentRedirect for this cohort (MovedContent), so installed
# apps, delivered notifications and sent links still open the right lesson.
#
# One transaction, with SET LOCAL lock_timeout and statement_timeout (below):
# a copy that waits too long on someone else's lock, or runs a statement too
# long, rolls back whole and the request answers 409 "busy, try again".
#
# Lock order. Every transaction below takes its locks in this order (a prefix
# of it, skipping what it doesn't need), so none can hold a lock another is
# waiting for:
#
#   0. Hosted video keys' advisory locks (copy only, after the storage check).
#   1. The shared curriculum FOR UPDATE (copy; authors take FOR SHARE).
#   2. The copying instructor's grant rows FOR SHARE (LessonEditAccess).
#   3. The cohort FOR NO KEY UPDATE (copy). Not FOR UPDATE: every learner
#      write that records an activity event inserts a row whose cohort_id
#      foreign key takes FOR KEY SHARE on the cohort while it holds its
#      enrollment, and FOR UPDATE would conflict with that and
#      deadlock against step 4. FOR NO KEY UPDATE still serializes copies and
#      waits for (and blocks) help requests and lesson message sources, which
#      take the cohort FOR SHARE.
#   4. The cohort's enrollments FOR NO KEY UPDATE, ascending (copy). Learner
#      writes take their one enrollment FOR UPDATE first
#      (Enrollment#with_learning_write_guard), so a write already past the
#      guard finishes before the copy goes on, and one that arrives later
#      waits and is then refused with content_moved.
#   5. Modules, lessons and blocks of the shared curriculum FOR SHARE,
#      ascending (copy). Authors' saves (FOR NO KEY UPDATE / FOR UPDATE) wait;
#      learner writes in other cohorts take FOR KEY SHARE on their block and
#      don't. The one learner write that updates a block row (the first
#      player ping of a hosted video with no stored duration) waits.
#
# Learner write paths, each in one transaction:
#   - progress (PATCH /progress), video credit (PATCH .../video_progress),
#     checkpoint answers (POST .../attempts), submissions: enrollment FOR
#     UPDATE (step 4), then the block FOR KEY SHARE (step 5,
#     ContentBlock.lock_for_learner_write!), then inserts and updates whose
#     foreign keys take FOR KEY SHARE on the block, knowledge check, user,
#     enrollment and cohort (step 3, compatible with the copy's lock).
#   - help requests: the cohort FOR SHARE (step 3), then the insert. No
#     enrollment lock, so a copy and a help request meet only on the cohort.
#   - GitHub sync and the prework importer: enrollment (step 4) through the
#     same guard, then their blocks FOR KEY SHARE. Staff GitHub sync passes
#     the time its request resolved the module, so a copy that commits after
#     that refuses it (content_moved).
#   - staff writes that name a cohort and a module (submission windows,
#     module access): the cohort FOR NO KEY UPDATE (step 3), reloaded, and
#     refused with content_moved when the module is no longer on the cohort's
#     curriculum (ApplicationController#lock_cohort_for_module_write!).
#     Staff writes on one learner (module and lesson overrides, learning
#     plans, grading) take that learner's enrollment guard (step 4).
#   - cohort settings (PATCH /cohorts/:id): when the save can change the
#     curriculum, status or checkout, the cohort's curricula FOR UPDATE
#     (step 1), then the cohort FOR NO KEY UPDATE (step 3); a cohort the copy
#     moved meanwhile is refused with content_moved.
#   - enrollment (single, bulk, course purchase): the learner's user row FOR
#     UPDATE (the copy never locks a learner's user row), then the cohort
#     FOR UPDATE (step 3), reloaded, so a new learner's module assignments
#     come from the cohort's current curriculum; then inserts whose foreign
#     keys take FOR KEY SHARE on modules (step 5, compatible). A copy waiting
#     on the cohort then moves the new enrollment with the rest.
# The legacy import rake task takes only blocks FOR KEY SHARE and doesn't
# wait for a copy; it writes rows without an enrollment, which a copy blocks
# on (unassigned_learner_work) rather than guesses.
#
# Before commit, LearnerProgress is computed for every learner of the cohort
# before and after, with what it doesn't cover (each exercise's effective
# submission type and GitHub repository, watch credit totals, checkpoint answer
# counts) on the cohort's current curriculum, and the cohort's submission
# windows (count and close times per module); any difference rolls the whole
# copy back. Last, the enrollments' content_moved_at is set, so a learning
# write that began before the commit is refused with "reload".
#
# Safe to retry: a failure rolls everything back; a request repeated after
# success finds the cohort already on its copy and returns it. A cohort makes
# at most one copy of a given curriculum.
class CurriculumCopyForCohort
  MAX_ATTEMPTS = 3
  # Sized for Neon: a copy waits at most this long on any one lock (an
  # author's save, a learner write in flight) before it gives up and asks the
  # user to try again, and no single statement runs longer than the second.
  class_attribute :lock_timeout, instance_accessor: false, default: "5s"
  class_attribute :statement_timeout, instance_accessor: false, default: "30s"
  # cohorts.settings keys whose values are keyed by module id.
  MODULE_KEYED_SETTINGS = %w[module_github_config].freeze
  BUSY_MESSAGE = "Someone is saving changes to this curriculum or this cohort right now. Nothing was copied. Try again in a moment.".freeze
  STAGES = %i[locked content resources cohort learner_data references redirects audit verified].freeze
  # Also includes the four PR 5 (hafa-w2-files) ownership constraints.
  DEFERRED_REPOINT_CONSTRAINTS = %w[
    fk_enrollments_cohort_school
    fk_cohort_module_schedules_cohort_school
    fk_cohort_module_submission_windows_cohort_school
    fk_module_assignments_enrollment_school
    fk_lesson_assignments_enrollment_school
    fk_progresses_block_school
    fk_progresses_enrollment_school
    fk_submissions_block_school
    fk_submissions_enrollment_school
    fk_submissions_rubric_school
    fk_criterion_results_submission_school
    fk_criterion_results_criterion_school
    fk_submission_grade_suggestions_enrollment_school
    fk_submission_grade_suggestions_content_block_school
    fk_submission_grade_suggestions_exercise_check_policy_school
    fk_kc_attempts_check_school
    fk_kc_attempts_enrollment_school
    fk_learner_extensions_enrollment_school
    fk_learner_extensions_lesson_school
    fk_learner_extensions_module_school
    fk_cohort_files_cohort_curriculum_school
    fk_cohort_files_source_curriculum_file_school
    fk_lesson_recordings_cohort_school
    fk_lesson_recordings_lesson_school
    fk_study_helper_threads_block_school
    fk_study_helper_exercise_counters_block_school
  ].freeze

  # Every table with a foreign key or polymorphic/JSON reference to curriculum
  # content, and what the copy does with it. CurriculumCopyTablesTest checks
  # this list against the database catalog.
  TABLES = {
    # Copied (new rows on the copy)
    "curricula" => :copy, "learning_objectives" => :copy, "rubrics" => :copy, "rubric_criteria" => :copy,
    "modules" => :copy, "lessons" => :copy, "content_blocks" => :copy, "knowledge_checks" => :copy,
    "exercise_check_policies" => :copy, "objective_alignments" => :copy, "curriculum_resources" => :copy,
    "curriculum_files" => :copy,
    # The running version set's study helper gate record and block checks
    # (with the gate's fixture rows): the copy is unmodified, so they stay
    # valid on it, and an edit to the copy then follows the fingerprint rule.
    "study_helper_gate_records" => :copy, "study_helper_block_checks" => :copy,
    # The cohort's rows move to the copy's ids
    "cohorts" => :remap, "cohort_module_schedules" => :remap, "cohort_module_submission_windows" => :remap,
    "github_repository_bindings" => :remap, "github_issue_deliveries" => :remap, "submission_grade_suggestions" => :remap, "lesson_recordings" => :remap,
    "module_assignments" => :remap, "lesson_assignments" => :remap, "progresses" => :remap,
    "submissions" => :remap, "submission_criterion_results" => :remap, "knowledge_check_attempts" => :remap,
    "learner_extensions" => :remap, "learning_plans" => :remap, "learning_plan_revisions" => :remap, "help_requests" => :remap,
    "messages" => :remap, "notifications" => :remap, "activity_events" => :remap,
    "cohort_email_configurations" => :remap, "cohort_learning_date_adjustments" => :remap,
    # The cohort's study helper conversations move with its learners'
    # progress; their messages and flags hang off the thread, whose id doesn't
    # change. Each learner's per-exercise counters (example budget, errors
    # read, code shown) move with the threads and are never reset.
    "study_helper_threads" => :remap, "study_helper_exercise_counters" => :remap,
    # Kept as they are
    "submission_audit_reviews" => :keep, # staff decision stays on the original; copies need their own review
    "github_check_runs" => :keep,      # keyed by submission, whose id doesn't change
    "watch_progresses" => :keep,       # class recordings belong to the cohort, not the curriculum
    "interventions" => :keep,          # evidence_snapshot is a dated record; its links still resolve
    "enrollment_restarts" => :keep,    # snapshot of removed rows, never restored
    "curriculum_copies" => :keep,      # bookkeeping
    "content_redirects" => :keep,      # bookkeeping
    "class_templates" => :keep         # the school template stays on the source curriculum
  }.freeze

  class Blocked < StandardError
    attr_reader :code

    def initialize(code, message)
      super(message)
      @code = code
    end
  end

  class VerificationFailed < StandardError; end

  # Raised inside the transaction to restart from the storage checks.
  class MediaChanged < StandardError; end

  Result = Data.define(:copy, :already_copied, :counts, :lesson_ids)

  # Test hook: called with each stage name as it completes, inside the
  # transaction (rollback tests raise from it). Nil in production.
  class_attribute :stage_hook, instance_accessor: false, default: nil

  def initialize(cohort:, user:, source_curriculum_id:, context: SchoolContext.current)
    @cohort = cohort
    @user = user
    @source_id = Integer(source_curriculum_id.to_s, 10, exception: false)
    @scoped = SchoolContext.enabled?
    @context = context if @scoped && context&.for_user?(user)
  end

  # Dry run: what the copy would move, and anything that blocks it. No locks,
  # no writes.
  def preview
    ApplicationRecord.uncached do
      cohort = cohort_scope.find(@cohort.id)
      existing = existing_copy(cohort)
      source = curriculum_scope.find_by(id: @source_id)
      blockers = existing ? [] : blockers_for(cohort, source)
      {
        cohort: { id: cohort.id, name: cohort.name },
        source_curriculum: source && { id: source.id, name: display_name(source) },
        copy_name: source && copy_name(source, cohort),
        **shared_with(source, cohort),
        already_copied: existing.present?,
        copy_curriculum_id: existing&.copy_curriculum_id,
        can_copy: existing.nil? && blockers.empty?,
        blockers: blockers.map { |code, message| { code: code, message: message } },
        counts: source && !existing ? planned_counts(cohort, source) : (existing&.counts || {})
      }
    end
  end

  def copy!
    extra_recipient_ids = []
    attempts = 0
    begin
      attempts += 1
      copy_once!(extra_recipient_ids:)
    rescue MediaChanged
      retry if attempts < MAX_ATTEMPTS
      raise Blocked.new("media_changed", "Videos in this curriculum kept changing while it was being copied. Try again.")
    rescue CohortEmails::ScheduleApprover::MissingRecipientLocks => error
      extra_recipient_ids |= error.user_ids
      retry if attempts < MAX_ATTEMPTS
      raise Blocked.new("busy", BUSY_MESSAGE)
    rescue ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled, ActiveRecord::Deadlocked => error
      Rails.logger.warn("[CurriculumCopy] busy cohort_id=#{@cohort.id} #{error.class}: #{error.message.lines.first&.strip}")
      raise Blocked.new("busy", BUSY_MESSAGE)
    end
  end

  private

  # The other cohorts that keep the shared version: named when the person may
  # see them (admins, or instructors who teach them), the rest as a number (L-3.2).
  def shared_with(source, cohort)
    return { shared_with: [], shared_with_others_count: 0 } unless source

    others = cohort_scope.where(curriculum_id: source.id).where.not(id: cohort.id).order(:start_date, :id).to_a
    scope = StaffCohortScope.new(@user, context: @context)
    named = others.select { |other| scope.visible?(other.id) }
    { shared_with: named.map { |other| { id: other.id, name: other.name } }, shared_with_others_count: others.size - named.size }
  end

  # --- The copy ---------------------------------------------------------------

  def copy_once!(extra_recipient_ids: [])
    ApplicationRecord.transaction do
      @now = Time.current
      set_timeouts!
      verified = verify_video_keys!
      lock!(extra_recipient_ids:)
      cohort = @locked_cohort
      if (existing = existing_copy(cohort))
        return Result.new(copy: existing, already_copied: true, counts: existing.counts, lesson_ids: existing_lesson_ids(existing))
      end

      blockers = blockers_for(cohort, @source)
      raise Blocked.new(*blockers.first) if blockers.any?
      if @scoped
        blocks = content_block_scope.where(id: @block_ids).to_a
        raise MediaChanged if blocks.any? { |block| S3ObjectCleanup.video_keys(block).any? { |key| !verified[key] } }

        S3ObjectCleanup.authorize_video_copy!(blocks, context: @context, verified_keys: verified)
      end
      raise MediaChanged if content_block_scope.where(id: @block_ids).where.not(s3_video_key: [ nil, "" ]).distinct.pluck(:s3_video_key).any? { |key| !verified[key] }

      stage!(:locked)
      @counts = {}
      learners_before = progress_signatures(@enrollment_ids)
      windows_before = submission_window_signature(@source_id)
      email_before = capture_cohort_email_state!(cohort)

      copy_content!(cohort)
      stage!(:content)
      copy_resources!
      stage!(:resources)
      defer_repoint_constraints!
      move_cohort!(cohort)
      stage!(:cohort)
      remap_learner_data!
      check_repoint_constraints!
      stage!(:learner_data)
      remap_references!
      reconcile_cohort_email_state!(cohort, email_before)
      stage!(:references)
      record = record_copy!
      stage!(:redirects)
      audit!(record)
      stage!(:audit)
      verify!(learners_before, windows_before)
      stage!(:verified)
      # Last statement: writes that started before this point read the old ids.
      # Compare against the request's Ruby clock, as with learning_state_reset_at;
      # the database clock can be ahead or behind the application server.
      Enrollment.where(id: @enrollment_ids).update_all(content_moved_at: Time.current) if @enrollment_ids.any?

      Result.new(copy: record, already_copied: false, counts: @counts, lesson_ids: @lesson_map.transform_keys(&:to_s))
    end
  end

  def stage!(name)
    self.class.stage_hook&.call(name)
  end

  def defer_repoint_constraints!
    return unless @locked_cohort.school_id

    ApplicationRecord.connection.execute("SET CONSTRAINTS #{DEFERRED_REPOINT_CONSTRAINTS.join(', ')} DEFERRED")
  end

  def check_repoint_constraints!
    return unless @locked_cohort.school_id

    ApplicationRecord.connection.execute("SET CONSTRAINTS #{DEFERRED_REPOINT_CONSTRAINTS.join(', ')} IMMEDIATE")
  end

  # Transaction-scoped: they end with the copy's transaction.
  def set_timeouts!
    connection = ApplicationRecord.connection
    connection.execute("SET LOCAL lock_timeout = #{connection.quote(self.class.lock_timeout)}")
    connection.execute("SET LOCAL statement_timeout = #{connection.quote(self.class.statement_timeout)}")
  end

  # Lock order 0: every hosted video key the copy will reference, in storage,
  # before any row lock (sorted, so two copies take the advisory locks in the
  # same order).
  def verify_video_keys!
    return {} if @scoped && !cohort_scope.exists?(id: @cohort.id, curriculum_id: @source_id)

    keys = ApplicationRecord.uncached do
      blocks = content_block_scope.joins(lesson: :curriculum_module)
        .where(modules: { curriculum_id: @source_id }).merge(module_scope)
      if @scoped
        source = curriculum_scope.find_by(id: @source_id)
        return {} unless source

        access = LessonEditAccess.for(@user, source, context: @context)
        unless admin_actor? || (access.reason == "shared" && access.copy_cohorts.any? { |cohort| cohort.id == @cohort.id })
          return {}
        end

        records = blocks.to_a
        S3ObjectCleanup.authorize_video_copy!(records, context: @context)
        records.flat_map { |block| S3ObjectCleanup.video_keys(block) }.uniq.sort
      else
        blocks.where.not(s3_video_key: [ nil, "" ]).distinct.pluck(:s3_video_key).sort
      end
    end
    keys.to_h do |key|
      problem = S3ObjectCleanup.verify_attachment(key)
      raise Blocked.new("media_missing", "A hosted video in this curriculum #{problem}, so it can't be copied. Replace that video, then try again.") if problem

      [ key, true ]
    end
  end

  def lock!(extra_recipient_ids: [])
    raise Blocked.new("source_missing", "Choose the curriculum this cohort uses.") unless @source_id
    raise SchoolContext::Denied if @scoped && !@context

    locked_source_id = curriculum_scope.where(id: @source_id).lock("FOR UPDATE").pick(:id)
    unless locked_source_id
      raise ActiveRecord::RecordNotFound.new("Couldn't find Curriculum with 'id'=#{@source_id}", "Curriculum", "id", @source_id)
    end
    @source = curriculum_scope.find(locked_source_id)
    @locked_signer_review_recipients = if @scoped && @cohort.school_id && CohortEmailRecipientDelivery.table_exists?
      recipient_ids = CohortEmails::CohortLifecycleHandler.signer_review_recipient_ids(
        school_id: @cohort.school_id,
        cohort_ids: [ @cohort.id ]
      )
      target_ids = (recipient_ids + Array(extra_recipient_ids)).compact.map(&:to_i).uniq
      if target_ids.any?
        # Lock L4 (users) -> L5 (memberships) in ascending ID order including @user
        # before LessonEditAccess locks @user's membership and before Cohort (L6).
        all_ids = (target_ids + [ @user.id ]).compact.map(&:to_i).uniq
        users = User.where(id: all_ids).order(:id).lock("FOR SHARE").index_by(&:id)
        memberships = SchoolMembership.where(school_id: @cohort.school_id, user_id: all_ids).order(:id).lock("FOR SHARE").index_by(&:user_id)
        {
          locked_users: users.slice(*target_ids),
          locked_memberships: memberships.slice(*target_ids),
          locked_user_ids: target_ids.to_set
        }
      else
        { locked_users: {}, locked_memberships: {}, locked_user_ids: Set.new }
      end
    end
    @access = LessonEditAccess.for(@user, @source, lock: true, context: @context)
    # Lock order steps 3-5 (see the top of this file). Lock every enrollment
    # on the cohort regardless of ownership tag so partially tagged cohorts are
    # caught under the lock instead of stranding untagged learner work.
    @locked_cohort = cohort_scope.lock("FOR NO KEY UPDATE").find(@cohort.id)
    @enrollment_ids = Enrollment.where(cohort_id: @locked_cohort.id).order(:id).lock("FOR NO KEY UPDATE").pluck(:id)
    @legacy_user_ids = nil
    @module_ids = module_scope.where(curriculum_id: @source_id).order(:id).lock("FOR SHARE").pluck(:id)
    @lesson_ids = lesson_scope.where(module_id: @module_ids).order(:id).lock("FOR SHARE").pluck(:id)
    @block_ids = content_block_scope.where(lesson_id: @lesson_ids).order(:id).lock("FOR SHARE").pluck(:id)
  end

  def copy_content!(cohort)
    attributes = @source.attributes.except("id", "course_package_key", "created_at", "updated_at").merge("name" => CurriculumName.stored_for_copy(@source.name))
    # Flag off, the copy is owned like the cohort that moves onto it: a NULL
    # cohort on a stamped curriculum gets a NULL copy, as any flag-off write
    # would. (Flag on, the cohort and source schools already match.)
    attributes["school_id"] = cohort[:school_id] unless @scoped || !attributes.key?("school_id")
    @copy = Curriculum.create!(attributes)
    school_id = @copy.school_id
    copy_curriculum_key = school_id ? @copy.id : nil

    @objective_map = copy_rows(LearningObjective, objective_scope.where(curriculum_id: @source_id)) do |row|
      row["curriculum_id"] = @copy.id
      row["school_id"] = school_id
    end
    @rubric_map = copy_rows(Rubric, rubric_scope.where(curriculum_id: @source_id)) do |row|
      row["curriculum_id"] = @copy.id
      row["school_id"] = school_id
    end
    @criterion_map = copy_rows(RubricCriterion, criterion_scope.where(rubric_id: @rubric_map.keys)) do |row|
      row["rubric_id"] = @rubric_map.fetch(row["rubric_id"])
      row["learning_objective_id"] = @objective_map.fetch(row["learning_objective_id"], row["learning_objective_id"])
      row["school_id"] = school_id
      row["curriculum_id"] = copy_curriculum_key
    end
    @module_map = copy_rows(CurriculumModule, module_scope.where(id: @module_ids)) do |row|
      row["curriculum_id"] = @copy.id
      row["school_id"] = school_id
    end
    @lesson_map = copy_rows(Lesson, lesson_scope.where(id: @lesson_ids)) do |row|
      row["module_id"] = @module_map.fetch(row["module_id"])
      row["school_id"] = school_id
      row["curriculum_id"] = copy_curriculum_key
    end
    @copied_block_fingerprints = {}
    @block_map = allocate_map(ContentBlock, @block_ids)
    @block_map = copy_rows(ContentBlock, content_block_scope.where(id: @block_ids), map: @block_map) do |row|
      source_body = row["body"]
      source_solution = row["solution"]
      row["lesson_id"] = @lesson_map.fetch(row["lesson_id"])
      row["rubric_id"] = @rubric_map.fetch(row["rubric_id"], row["rubric_id"])
      row["school_id"] = school_id
      row["curriculum_id"] = copy_curriculum_key
      row["body"] = rewrite_links(LessonVideoMarkers.remap(source_body, @block_map))
      row["solution"] = rewrite_links(source_solution)
      if row["body"] != source_body || row["solution"] != source_solution
        source_fp = StudyHelper::BlockFingerprint.for_text(body: source_body, solution: source_solution)
        copied_fp = StudyHelper::BlockFingerprint.for_text(body: row["body"], solution: row["solution"])
        @copied_block_fingerprints[row["id"]] = [ source_fp, copied_fp ] if copied_fp != source_fp
      end
    end
    Lesson.ensure_required_teaching_content!(lesson_scope.where(id: @lesson_map.values))
    @check_map = copy_rows(KnowledgeCheck, check_scope.where(content_block_id: @block_ids)) do |row|
      row["content_block_id"] = @block_map.fetch(row["content_block_id"])
      row["learning_objective_id"] = @objective_map.fetch(row["learning_objective_id"], row["learning_objective_id"])
      row["school_id"] = school_id
      row["curriculum_id"] = copy_curriculum_key
    end
    @policy_map = copy_rows(ExerciseCheckPolicy, policy_scope.where(content_block_id: @block_ids)) do |row|
      row["content_block_id"] = @block_map.fetch(row["content_block_id"])
      row["school_id"] = school_id
      row["curriculum_id"] = copy_curriculum_key
    end
    copy_study_helper_records!(school_id)
    alignments = copy_rows(ObjectiveAlignment, alignment_scope.where(lesson_id: @lesson_ids)) do |row|
      row["lesson_id"] = @lesson_map.fetch(row["lesson_id"])
      row["content_block_id"] = @block_map.fetch(row["content_block_id"]) if row["content_block_id"]
      row["learning_objective_id"] = @objective_map.fetch(row["learning_objective_id"], row["learning_objective_id"])
      row["school_id"] = school_id
      row["curriculum_id"] = copy_curriculum_key
    end

    @counts.merge!(
      "modules" => @module_map.size, "lessons" => @lesson_map.size, "content_blocks" => @block_map.size,
      "learning_objectives" => @objective_map.size, "rubrics" => @rubric_map.size, "rubric_criteria" => @criterion_map.size,
      "knowledge_checks" => @check_map.size, "exercise_check_policies" => @policy_map.size, "objective_alignments" => alignments.size
    )
  end

  # Study helper gate records and block checks for the version set this
  # server runs; records for other version sets stay with the source. They
  # need a school, so an unowned copy has none.
  def copy_study_helper_records!(school_id)
    @counts["study_helper_gate_records"] = 0
    @counts["study_helper_block_checks"] = 0
    return unless school_id

    gate_map = copy_rows(StudyHelperGateRecord, study_helper_gate_scope(@source_id)) do |row|
      row["school_id"] = school_id
      row["curriculum_id"] = @copy.id
    end
    checks = copy_rows(StudyHelperBlockCheck, study_helper_check_scope(@source_id, @block_ids)) do |row|
      row["school_id"] = school_id
      row["curriculum_id"] = @copy.id
      copied_block_id = @block_map.fetch(row["content_block_id"])
      row["content_block_id"] = copied_block_id
      row["gate_record_id"] = gate_map.fetch(row["gate_record_id"]) if row["gate_record_id"]
      if row["fingerprint_version"] == StudyHelper::BlockFingerprint::VERSION &&
          (remap = @copied_block_fingerprints[copied_block_id]) &&
          row["fingerprint"] == remap.first
        row["fingerprint"] = remap.last
      end
    end
    @counts["study_helper_gate_records"] = gate_map.size
    @counts["study_helper_block_checks"] = checks.size
  end

  def study_helper_gate_scope(curriculum_id)
    StudyHelperGateRecord.where(curriculum_id: curriculum_id, version_set_digest: StudyHelper::VersionSet.current_digest)
  end

  # A gate fixture row is copied only with its gate record.
  def study_helper_check_scope(curriculum_id, block_ids)
    StudyHelperBlockCheck.where(curriculum_id: curriculum_id, content_block_id: block_ids, version_set_digest: StudyHelper::VersionSet.current_digest)
      .where(gate_record_id: nil).or(StudyHelperBlockCheck.where(curriculum_id: curriculum_id, content_block_id: block_ids,
        gate_record_id: study_helper_gate_scope(curriculum_id).select(:id)))
  end

  # Ready course files only; the copy names the same stored ZIP.
  def copy_resources!
    resources = copy_rows(CurriculumResource, CurriculumResource.where(curriculum_id: @source_id, ready: true)) do |row|
      row["curriculum_id"] = @copy.id
      row["school_id"] = @copy.school_id if row.key?("school_id")
      row["upload_key"] = "course_resource_uploads/curriculum_#{@copy.id}/#{SecureRandom.uuid}/#{row['filename']}"
    end
    @counts["curriculum_resources"] = resources.size
    @template_map = copy_rows(CurriculumFile, CurriculumFile.where(curriculum_id: @source_id, ready: true)) do |row|
      row["curriculum_id"] = @copy.id
      row["school_id"] = @copy.school_id if row.key?("school_id")
      row["upload_key"] = "curriculum_file_uploads/curriculum_#{@copy.id}/#{SecureRandom.uuid}/#{row['filename']}" if row["upload_key"]
    end
    @counts["curriculum_files"] = @template_map.size
  end

  # The cohort's curriculum, and its module-keyed JSON: content_defaults and
  # the settings in MODULE_KEYED_SETTINGS (per-module GitHub requirement and
  # repository). Every other setting is kept as it is; settings are written
  # directly so Cohort's class-resource callback doesn't restamp them.
  # moving_to_copy_of lets an enrolled cohort change curriculum (refused
  # everywhere else) and keeps the remapped content_defaults instead of
  # Cohort's reset to all-assigned defaults for a new curriculum.
  def move_cohort!(cohort)
    begin
      cohort.moving_to_copy_of = @source_id
      cohort.update!(curriculum_id: @copy.id, content_defaults: remap_module_keys(cohort.content_defaults))
    ensure
      cohort.moving_to_copy_of = nil
    end
    settings = remap_module_settings(cohort.settings)
    cohort.update_columns(settings: settings) if settings != cohort.settings
    if cohort.has_attribute?(:class_setup_snapshot)
      snapshot = ClassSetupSnapshotRemap.call(cohort[:class_setup_snapshot], @module_map)
      cohort.update_columns(class_setup_snapshot: snapshot) if snapshot != cohort[:class_setup_snapshot]
    end
    if cohort.school_id && CohortEmailConfiguration.table_exists?
      CohortEmailConfiguration.find_by(school_id: cohort.school_id, cohort_id: cohort.id)&.remap_phase_modules!(@module_map)
    end
    @counts["cohorts"] = 1
    # PR 5 (hafa-w2-files): move both ownership columns with the recording links and imported files.
    @counts["lesson_recordings"] = remap_column(LessonRecording.where(recording_id: cohort.recordings.select(:id)), :lesson_id, @lesson_map, curriculum_id: @copy.id)
    @counts["cohort_module_schedules"] = remap_column(CohortModuleSchedule.where(cohort_id: cohort.id), :module_id, @module_map, curriculum_id: @copy.id)
    @counts["cohort_module_submission_windows"] = remap_column(CohortModuleSubmissionWindow.where(cohort_id: cohort.id), :module_id, @module_map, curriculum_id: @copy.id)
    remap_learning_date_adjustments!(cohort)
    remap_column(CohortFile.where(cohort_id: cohort.id), :source_curriculum_file_id, @template_map)
    CohortFile.where(cohort_id: cohort.id).where.not(school_id: nil).where.not(curriculum_id: nil).update_all(curriculum_id: @copy.id)
  end

  def remap_learning_date_adjustments!(cohort)
    return unless CohortLearningDateAdjustment.table_exists?

    cohort.cohort_learning_date_adjustments.find_each do |adjustment|
      key = adjustment.parsed_key || {}
      new_key = case key[:kind]
      when :module_slot
        if (id = @module_map[key[:module_id]])
          CohortLearningDateAdjustment.module_slot_key(id, key[:release_day])
        end
      when :lesson
        if (id = @lesson_map[key[:lesson_id]])
          CohortLearningDateAdjustment.lesson_key(id)
        end
      when :week_close
        if (id = @module_map[key[:module_id]])
          CohortLearningDateAdjustment.week_close_key(id, key[:week_number])
        end
      end

      unless new_key && adjustment.update_columns(schedule_item_key: new_key)
        raise Blocked.new("unmapped_learning_date", "A published learning date could not be matched to the curriculum copy.")
      end
    end
  end

  def remap_learner_data!
    if @enrollment_ids.any? && @copy.school_id
      Enrollment.where(id: @enrollment_ids).where.not(school_id: nil).update_all(curriculum_id: @copy.id)
    end
    # A frozen paused library refers to lesson ids too. Move every snapshot
    # in one statement under the enrollment locks already held by the copy.
    if @lesson_map.any?
      Enrollment.where(id: @enrollment_ids).where.not(paused_lesson_ids: nil).update_all([
        "paused_lesson_ids = ARRAY(SELECT COALESCE((?::jsonb ->> value::text)::bigint, value) FROM unnest(paused_lesson_ids) WITH ORDINALITY AS frozen(value, position) ORDER BY position)",
        @lesson_map.to_json
      ])
    end
    # Binding saves take the same enrollment write guard before resolving a
    # module, so none can insert a source-module binding after this remap.
    @counts["github_repository_bindings"] = remap_column(GithubRepositoryBinding.where(enrollment_id: @enrollment_ids), :curriculum_module_id, @module_map)
    @counts["module_assignments"] = remap_column(ModuleAssignment.where(enrollment_id: @enrollment_ids), :module_id, @module_map, curriculum_id: @copy.id)
    @counts["lesson_assignments"] = remap_column(LessonAssignment.where(enrollment_id: @enrollment_ids), :lesson_id, @lesson_map, curriculum_id: @copy.id)
    progresses = learner_rows(Progress)
    @counts["progresses"] = remap_column(progresses, :content_block_id, @block_map, curriculum_id: @copy.id)
    submission_ids = learner_rows(Submission).where(content_block_id: @block_map.keys).pluck(:id)
    @counts["submissions"] = remap_column(Submission.where(id: submission_ids), :content_block_id, @block_map, curriculum_id: @copy.id, rubric_map: @rubric_map)
    @counts["github_issue_deliveries"] = remap_column(GithubIssueDelivery.where(enrollment_id: @enrollment_ids), :content_block_id, @block_map)
    suggestions_scope = SubmissionGradeSuggestion.where(enrollment_id: @enrollment_ids)
    @counts["submission_grade_suggestions"] = remap_column(suggestions_scope, :content_block_id, @block_map, curriculum_id: @copy.id)
    remap_column(suggestions_scope, :exercise_check_policy_id, @policy_map)
    criterion_results_scope = SubmissionCriterionResult.where(submission_id: submission_ids)
    @counts["submission_criterion_results"] = remap_column(criterion_results_scope, :rubric_criterion_id, @criterion_map, rubric_map: @rubric_map)
    @counts["knowledge_check_attempts"] = remap_column(learner_rows(KnowledgeCheckAttempt), :knowledge_check_id, @check_map, curriculum_id: @copy.id)
    @counts["study_helper_threads"] = remap_column(StudyHelperThread.where(cohort_id: @locked_cohort.id), :content_block_id, @block_map, curriculum_id: @copy.id)
    @counts["study_helper_exercise_counters"] = remap_column(StudyHelperExerciseCounter.where(cohort_id: @locked_cohort.id), :content_block_id, @block_map, curriculum_id: @copy.id)
    @counts["learner_extensions"] = 0
    LearnerExtension.where(enrollment_id: @enrollment_ids).find_each do |extension|
      target_moved = @lesson_map.key?(extension.lesson_id) || @module_map.key?(extension.module_id)
      next unless target_moved || (extension.school_id.present? && extension.curriculum_id != @copy.id)

      @counts["learner_extensions"] += 1 if target_moved
      remap = lambda do |snapshot|
        snapshot.merge("lesson_id" => @lesson_map.fetch(snapshot["lesson_id"], snapshot["lesson_id"]), "module_id" => @module_map.fetch(snapshot["module_id"], snapshot["module_id"]))
      end
      updates = {
        lesson_id: @lesson_map.fetch(extension.lesson_id, extension.lesson_id),
        module_id: @module_map.fetch(extension.module_id, extension.module_id),
        revisions: target_moved ? extension.revisions.map { |snapshot| remap.call(snapshot) } : extension.revisions
      }
      updates[:curriculum_id] = @copy.id if extension.school_id.present?
      extension.update_columns(updates)
    end
    remap_learning_plans!
  end

  def remap_learning_plans!
    plans = LearningPlan.where(enrollment_id: @enrollment_ids).to_a
    changed_plans = plans.count do |plan|
      milestones = remap_milestones(plan.milestones)
      overrides = remap_overrides(plan.lesson_overrides)
      next false if milestones == plan.milestones && overrides == plan.lesson_overrides

      # Bypass validation: the plan was valid for the same lessons under their
      # old ids, and lock_version stays so an open editor isn't told it's stale.
      plan.update_columns(milestones: milestones, lesson_overrides: overrides)
      true
    end
    changed_revisions = LearningPlanRevision.where(learning_plan_id: plans.map(&:id)).to_a.count do |revision|
      snapshot = revision.snapshot.merge(
        "milestones" => remap_milestones(revision.snapshot["milestones"]),
        "lesson_overrides" => remap_overrides(revision.snapshot["lesson_overrides"])
      )
      next false if snapshot == revision.snapshot

      revision.update_columns(snapshot: snapshot)
      true
    end
    @counts["learning_plans"] = changed_plans
    @counts["learning_plan_revisions"] = changed_revisions
  end

  def remap_references!
    @counts["help_requests"] = remap_help_requests!
    @counts["messages"] = remap_messages!
    @counts["notifications"] = remap_notifications!
    @counts["activity_events"] = remap_column(
      ActivityEvent.where(cohort_id: @locked_cohort.id, record_type: "ContentBlock"), :record_id, @block_map
    )
  end

  # Captures pre-copy email milestone resolution and snapshot baselines under
  # canonical lock order (L8 Configuration -> L9 Revision -> L10 Occurrence),
  # while L3 Curriculum and L6 Cohort are already held. Office-hour writes do
  # not take these locks; instead we capture non-lesson field and bound-session
  # inputs here and route affected entries/occurrences to review at reconcile
  # if any session or other non-lesson input changed during the copy window.
  def capture_cohort_email_state!(cohort)
    return nil unless cohort.school_id &&
      CohortEmailConfiguration.table_exists? &&
      CohortEmailScheduleRevision.table_exists? &&
      CohortEmailOccurrence.table_exists?

    setting = SchoolSetting.for_school_id(cohort.school_id)
    return nil unless setting

    configuration = CohortEmailConfiguration.where(school_id: cohort.school_id, cohort_id: cohort.id)
      .lock("FOR NO KEY UPDATE").first
    revision = CohortEmailScheduleRevision.active.where(school_id: cohort.school_id, cohort_id: cohort.id)
      .order(:id).lock("FOR NO KEY UPDATE").first
    occurrences = open_email_occurrences_scope(cohort).preload(:template_version).order(:id).lock("FOR NO KEY UPDATE").to_a
    return nil unless revision || occurrences.any?

    school = School.find(cohort.school_id)
    email_context = @context || SchoolContext.new(
      user_id: @user&.id,
      school_id: school.id,
      school_slug: school.slug,
      membership_id: nil,
      state: "active",
      role: "admin"
    )
    before_inputs = CohortEmails::ApprovedInputs.new(
      cohort,
      school: school,
      setting: setting,
      configuration: configuration,
      context: email_context,
      now: @now
    )
    before_phase_result = before_inputs.resolve_phases
    before_dates = CohortEmails::TimelineDates.new(cohort, before_phase_result.fetch(:resolved_phases))

    entries = revision&.schedule_snapshot&.fetch("entries", []) || []
    template_ids = entries.filter_map { |entry| entry["template_version_id"] }.uniq
    templates_by_id = if template_ids.any?
      CohortEmailTemplateVersion.where(school_id: cohort.school_id, id: template_ids).index_by(&:id)
    else
      {}
    end

    entry_baselines = entries.each_with_object({}) do |entry, map|
      key = entry["sequence_entry_key"]
      next unless key

      map[key] = capture_snapshot_baseline(entry, templates_by_id[entry["template_version_id"]], before_inputs, before_dates)
    end
    occurrence_baselines = occurrences.each_with_object({}) do |occurrence, map|
      map[occurrence.id] = capture_snapshot_baseline(occurrence.message_snapshot, occurrence.template_version, before_inputs, before_dates)
    end

    {
      school: school,
      setting: setting,
      email_context: email_context,
      configuration: configuration,
      revision: revision,
      occurrences: occurrences,
      templates_by_id: templates_by_id,
      before_bindings: before_inputs.bindings.deep_dup,
      before_phase_result: before_phase_result,
      entry_baselines: entry_baselines,
      occurrence_baselines: occurrence_baselines
    }
  end

  def reconcile_cohort_email_state!(cohort, before)
    return if before.nil?

    cohort.association(:curriculum).reset
    cohort.association(:cohort_module_schedules).reset
    cohort.association(:office_hours).reset
    configuration = before[:configuration]&.reload
    after_inputs = CohortEmails::ApprovedInputs.new(
      cohort,
      school: before[:school],
      setting: before[:setting],
      configuration: configuration,
      context: before[:email_context],
      now: @now
    )
    after_phase_result = after_inputs.resolve_phases
    after_dates = CohortEmails::TimelineDates.new(cohort, after_phase_result.fetch(:resolved_phases))
    affected_boundaries, affected_progress_phases = email_copy_discrepancies(before, after_inputs, after_phase_result)

    unmaterialized_attention = []
    if (revision = before[:revision])
      entries = revision.schedule_snapshot.fetch("entries", [])
      revision_changed = false
      non_equivalent_entries = []
      updated_entries = entries.map do |entry|
        baseline = before[:entry_baselines][entry["sequence_entry_key"]]
        next entry unless baseline

        template = before[:templates_by_id][entry["template_version_id"]]
        equivalent, updated_entry, changed = evaluate_snapshot_remap(
          entry, template, baseline, after_inputs, after_dates, affected_boundaries, affected_progress_phases
        )
        if equivalent
          if changed
            revision_changed = true
            updated_entry
          else
            entry
          end
        else
          non_equivalent_entries << entry
          entry
        end
      end
      if revision_changed
        revision.update_columns(
          schedule_snapshot: revision.schedule_snapshot.merge("entries" => updated_entries),
          updated_at: @now
        )
      end
      unmaterialized_attention = CohortEmails::EffectiveDateObserver.hold_unmaterialized_entries!(
        cohort: cohort,
        revision: revision,
        entries: non_equivalent_entries,
        after_dates: after_dates,
        now: @now
      )
    end

    occurrences = before[:occurrences]
    if occurrences.any?
      attempted_pending_occurrence_ids = CohortEmailRecipientDelivery
        .where(school_id: cohort.school_id, occurrence_id: occurrences.map(&:id), scrubbed: false)
        .where(state: CohortEmails::CohortLifecycleHandler::PENDING_STATES + %w[authorized])
        .where("first_attempted_at IS NOT NULL OR attempt_number > 0 OR ever_ambiguous = TRUE OR state = 'retryable_uncertain'")
        .distinct.pluck(:occurrence_id).to_set

      affected_occurrence_ids = Set.new
      occurrences.each do |occurrence|
        baseline = before[:occurrence_baselines].fetch(occurrence.id)
        equivalent, updated_snapshot, changed = evaluate_snapshot_remap(
          occurrence.message_snapshot, occurrence.template_version, baseline, after_inputs, after_dates,
          affected_boundaries, affected_progress_phases, source_kind: occurrence.source_kind
        )
        if equivalent
          next unless changed

          if attempted_pending_occurrence_ids.include?(occurrence.id) &&
              updated_snapshot["message_digest"] != occurrence.message_snapshot["message_digest"]
            affected_occurrence_ids.add(occurrence.id)
          else
            occurrence.update_columns(message_snapshot: updated_snapshot, updated_at: @now)
          end
        else
          affected_occurrence_ids.add(occurrence.id)
        end
      end

      if affected_occurrence_ids.any?
        CohortEmails::CohortLifecycleHandler.new(cohort, now: @now, **(@locked_signer_review_recipients || {})).review! do |occurrence|
          affected_occurrence_ids.include?(occurrence.id)
        end
      end
    end

    CohortEmails::EffectiveDateObserver.record_unmaterialized_attention!(cohort:, items: unmaterialized_attention)
  end

  def open_email_occurrences_scope(cohort)
    pending = CohortEmailRecipientDelivery.where(
      school_id: cohort.school_id,
      state: CohortEmails::CohortLifecycleHandler::PENDING_STATES + %w[authorized]
    )
    base = CohortEmailOccurrence.where(
      school_id: cohort.school_id,
      cohort_id: cohort.id,
      source_kind: %w[fixed_schedule event_trigger]
    )
    base.where(state: CohortEmails::CohortLifecycleHandler::OPEN_STATES)
      .or(base.where(id: pending.select(:occurrence_id)))
  end

  def capture_snapshot_baseline(snapshot, template, approved_inputs, timeline_dates)
    rules = snapshot.is_a?(Hash) ? snapshot["rules"] : nil
    fields = template && rules.is_a?(Hash) ? approved_inputs.field_names(template, rules) : []
    field_inputs = snapshot_field_inputs(snapshot, template, approved_inputs, fields)
    digests = snapshot_digests(snapshot, template, approved_inputs, fields, field_inputs:)
    message_digest_matched = digests.key?(:message_digest) && snapshot["message_digest"] == digests[:message_digest]
    material_digest_matched = digests.key?(:material_digest) && snapshot["material_digest"] == digests[:material_digest]
    if (!message_digest_matched || !material_digest_matched) && fields.any? { |field| CohortEmails::ApprovedInputs.phase_date_field?(field) }
      legacy_field_inputs = snapshot_field_inputs(snapshot, template, approved_inputs, fields, legacy_phase_dates: true)
      legacy_digests = snapshot_digests(snapshot, template, approved_inputs, fields, field_inputs: legacy_field_inputs)
      message_digest_matched ||= legacy_digests.key?(:message_digest) && snapshot["message_digest"] == legacy_digests[:message_digest]
      material_digest_matched ||= legacy_digests.key?(:material_digest) && snapshot["material_digest"] == legacy_digests[:material_digest]
    end
    {
      fields: fields,
      lesson_catalog: template && rules.is_a?(Hash) && fields.include?("first_lesson_link") ? approved_inputs.lesson_catalog(rules) : nil,
      non_lesson_field_inputs: field_inputs&.except("first_lesson_link")&.as_json,
      bound_session: rules.is_a?(Hash) ? approved_inputs.timing_session(rules).as_json : nil,
      target_date: rules.is_a?(Hash) && rules["trigger"] ? timeline_dates.resolve(rules["trigger"]) : nil,
      cutoff_date: rules.is_a?(Hash) && rules["validity"] ? timeline_dates.resolve(rules["validity"]) : nil,
      message_digest_matched: message_digest_matched,
      material_digest_matched: material_digest_matched
    }
  end

  def snapshot_field_inputs(snapshot, template, approved_inputs, fields, legacy_phase_dates: false)
    rules = snapshot.is_a?(Hash) ? snapshot["rules"] : nil
    return nil unless template && rules.is_a?(Hash) && rules.key?("fields") && rules.key?("variants") && rules.key?("signer_role_key")

    signers = Array(snapshot["signer_inputs"]).map { |item| item.is_a?(Hash) ? item.deep_symbolize_keys : item }
    approved_inputs.field_inputs(template, fields, rules, signers:, legacy_phase_dates:)
  end

  def snapshot_digests(snapshot, template, approved_inputs, fields, field_inputs: nil)
    rules = snapshot.is_a?(Hash) ? snapshot["rules"] : nil
    return {} unless template && rules.is_a?(Hash) && rules.key?("fields") && rules.key?("variants") && rules.key?("signer_role_key")

    signers = Array(snapshot["signer_inputs"]).map { |item| item.is_a?(Hash) ? item.deep_symbolize_keys : item }
    field_inputs ||= approved_inputs.field_inputs(template, fields, rules, signers:)
    base_digest = approved_inputs.base_message_digest(template, rules, signers, field_inputs)
    message_digest = CohortEmails::ApprovedInputs.progress_message_digest(
      base_digest,
      rules["progress_scope"],
      snapshot["progress_modules"]
    )
    material_inputs = {
      template_version_id: snapshot["template_version_id"],
      rules: rules,
      target_date: snapshot["target_date"],
      cutoff_date: snapshot["cutoff_date"],
      school_time_zone: snapshot["school_time_zone"],
      send_window: snapshot["send_window"],
      quiet_window: snapshot["quiet_window"],
      cohort_delivery: snapshot["cohort_delivery"],
      signer_inputs: snapshot["signer_inputs"],
      fields: field_inputs,
      progress_modules: snapshot["progress_modules"],
      bound_session: snapshot["bound_session"]
    }
    {
      message_digest: message_digest,
      material_digest: CohortEmails::ApprovedInputs.digest(material_inputs)
    }
  end

  def email_copy_discrepancies(before, after_inputs, after_phase_result)
    affected_boundaries = Set.new
    affected_progress_phases = Set.new
    before_resolved = before[:before_phase_result].fetch(:resolved_phases)
    after_resolved = after_phase_result.fetch(:resolved_phases)
    after_errors_by_path = after_phase_result.fetch(:validation_errors)
      .reject { |error| error[:code] == "contradictory_dates" }.group_by { |error| error[:path] }
    after_bindings = after_inputs.bindings

    (before[:before_bindings].keys | after_bindings.keys).each do |key|
      before_phase = before[:before_bindings][key] || {}
      after_phase = after_bindings[key] || {}
      before_dates = before_resolved[key] || {}
      after_dates = after_resolved[key] || {}

      [ [ "start_anchor", :start_date ], [ "end_anchor", :end_date ] ].each do |boundary, attr|
        before_anchor = before_phase[boundary]
        unmapped = before_anchor &&
          CohortEmails::PhaseBindingValidator::MODULE_ANCHORS.include?(before_anchor["kind"]) &&
          !@module_map.key?(before_anchor["module_id"])
        date_changed = before_dates[attr] != after_dates[attr]
        unresolved_after = before_anchor && after_errors_by_path.key?("phase_bindings.#{key}.#{boundary}")

        affected_boundaries.add([ key, boundary ]) if unmapped || date_changed || unresolved_after
      end

      if before_phase.key?("progress_module_ids")
        old_ids = Array(before_phase["progress_module_ids"])
        mapped_ids = old_ids.map { |id| @module_map[id] }
        if mapped_ids.any?(&:nil?) ||
            after_phase["progress_module_ids"] != mapped_ids ||
            after_errors_by_path.key?("phase_bindings.#{key}.progress_module_ids")
          affected_progress_phases.add(key)
        end
      end
    end

    [
      after_inputs.phase_validator.propagate_affected_boundaries(affected_boundaries),
      affected_progress_phases
    ]
  end

  def evaluate_snapshot_remap(snapshot, template, baseline, after_inputs, after_dates, affected_boundaries, affected_progress_phases, source_kind: nil)
    rules = snapshot.is_a?(Hash) ? snapshot["rules"] : nil
    unless rules.is_a?(Hash)
      return [ true, snapshot, false ] unless snapshot.is_a?(Hash) && snapshot["progress_modules"].is_a?(Array)

      mapped = snapshot["progress_modules"].map { |id| @module_map[id] }
      return [ false, snapshot, false ] if mapped.any?(&:nil?)

      updated = snapshot.merge("progress_modules" => mapped)
      return [ true, updated, updated != snapshot ]
    end

    affected_boundaries = after_inputs.expand_contradictory_boundaries(affected_boundaries, template:, rules:)
    timing_affected = rules.values_at("trigger", "validity").any? do |rule|
      affected_boundaries.include?(CohortEmails::TimelineDates.phase_dependency(rule))
    end
    return [ false, snapshot, false ] if timing_affected

    trigger = rules["trigger"]
    after_target = trigger ? after_dates.resolve(trigger) : nil
    after_cutoff = rules["validity"] ? after_dates.resolve(rules["validity"]) : nil
    return [ false, snapshot, false ] if after_target != baseline[:target_date] || after_cutoff != baseline[:cutoff_date]

    is_event_trigger = source_kind == "event_trigger" ||
      (source_kind.nil? && !CohortEmails::TimelineDates::FIXED.include?(trigger&.[]("kind")))
    return [ false, snapshot, false ] if source_kind == "event_trigger" && trigger&.[]("kind") != "first_enrollment"

    expected_target = is_event_trigger ? nil : after_target&.iso8601
    if !is_event_trigger && (!CohortEmails::TimelineDates::FIXED.include?(trigger&.[]("kind")) || expected_target.nil?)
      return [ false, snapshot, false ]
    end
    if snapshot["target_date"] != expected_target || snapshot["cutoff_date"] != after_cutoff&.iso8601
      return [ false, snapshot, false ]
    end

    fields = baseline[:fields]
    fields_affected = fields.any? do |field|
      CohortEmails::EffectiveDateObserver.field_affected?(after_inputs.field_phase(field), field, affected_boundaries)
    end
    return [ false, snapshot, false ] if fields_affected

    progress_phase_key = rules.dig("progress_scope", "phase_key")
    return [ false, snapshot, false ] if progress_phase_key && affected_progress_phases.include?(progress_phase_key)

    old_pm = snapshot["progress_modules"]
    remapped_pm = if old_pm.is_a?(Array)
      mapped = old_pm.map { |id| @module_map[id] }
      if mapped.any?(&:nil?) ||
          mapped != after_inputs.progress_modules(rules) ||
          (mapped - after_inputs.phase_validator.modules.keys).any?
        return [ false, snapshot, false ]
      end
      mapped
    elsif snapshot.key?("progress_modules")
      return [ false, snapshot, false ] if old_pm != after_inputs.progress_modules(rules)

      old_pm
    else
      nil
    end

    if fields.include?("first_lesson_link")
      mapped_catalog = Array(baseline[:lesson_catalog]).map { |id| @lesson_map[id] }
      return [ false, snapshot, false ] if mapped_catalog.any?(&:nil?) || after_inputs.lesson_catalog(rules) != mapped_catalog
    end

    after_bound_session = after_inputs.timing_session(rules).as_json
    if after_bound_session != baseline[:bound_session] ||
        (snapshot.key?("bound_session") && snapshot["bound_session"] != after_bound_session)
      return [ false, snapshot, false ]
    end

    after_field_inputs = snapshot_field_inputs(snapshot, template, after_inputs, fields)
    if baseline[:non_lesson_field_inputs] &&
        after_field_inputs&.except("first_lesson_link")&.as_json != baseline[:non_lesson_field_inputs]
      return [ false, snapshot, false ]
    end

    needs_remap = (snapshot.key?("progress_modules") && remapped_pm != old_pm) ||
      (fields.include?("first_lesson_link") && Array(baseline[:lesson_catalog]).any?)
    return [ true, snapshot, false ] unless needs_remap

    updated = snapshot.deep_dup
    updated["progress_modules"] = remapped_pm if snapshot.key?("progress_modules")
    if template
      after_digests = snapshot_digests(updated, template, after_inputs, fields, field_inputs: after_field_inputs)
      updated["message_digest"] = after_digests[:message_digest] if baseline[:message_digest_matched]
      updated["material_digest"] = after_digests[:material_digest] if baseline[:material_digest_matched]
    end
    [ true, updated, updated != snapshot ]
  end

  def remap_help_requests!
    HelpRequest.where(cohort_id: @locked_cohort.id, context_type: %w[lesson exercise]).to_a.count do |request|
      map = request.context_type_lesson? ? @lesson_map : @block_map
      new_id = map[request.context_id]
      next false unless new_id

      request.update_columns(context_id: new_id, context_path: rewrite_path(request.context_path))
      true
    end
  end

  # "Ask about this lesson" messages in this cohort's channels and direct
  # conversations (#244, #253). Messages elsewhere stay on the shared lesson;
  # MovedContent still resolves them for this cohort's learners.
  def remap_messages!
    channel_ids = Channel.where(cohort_id: @locked_cohort.id).select(:id)
    conversation_ids = DirectConversation.where(cohort_id: @locked_cohort.id).select(:id)
    scope = Message.where(source_type: "Lesson", source_id: @lesson_map.keys)
      .where(channel_id: channel_ids).or(Message.where(source_type: "Lesson", source_id: @lesson_map.keys, direct_conversation_id: conversation_ids))
    remap_column(scope, :source_id, @lesson_map)
  end

  # Stored links (/lessons/:id?cohort_id=…#block-…) for this cohort's
  # learners. A link naming another cohort, or none for a learner who also
  # has a cohort still on the shared curriculum, keeps the shared lesson.
  def remap_notifications!
    user_ids = enrollment_scope.where(id: @enrollment_ids).pluck(:user_id)
    return 0 if user_ids.empty?

    shared_user_ids = enrollment_scope.joins(:cohort).where(user_id: user_ids, cohorts: { curriculum_id: @source_id }).where.not(cohort_id: @locked_cohort.id).distinct.pluck(:user_id).to_set
    Notification.where(user_id: user_ids).where("path LIKE '/lessons/%'").to_a.count do |notification|
      cohort_param = notification.path[/[?&]cohort_id=(\d+)/, 1]&.to_i
      next false if cohort_param && cohort_param != @locked_cohort.id
      next false if cohort_param.nil? && shared_user_ids.include?(notification.user_id)

      path = rewrite_path(notification.path)
      next false if path == notification.path

      notification.update_columns(path: path)
      true
    end
  end

  def record_copy!
    record = CurriculumCopy.create!(
      cohort: @locked_cohort,
      school_id: @copy.school_id,
      source_curriculum_id: @source_id,
      copy_curriculum: @copy,
      created_by: @user,
      counts: @counts,
      created_at: @now
    )
    rows = { "CurriculumModule" => @module_map, "Lesson" => @lesson_map, "ContentBlock" => @block_map, "KnowledgeCheck" => @check_map }.flat_map do |type, map|
      map.map do |old_id, new_id|
        row = { curriculum_copy_id: record.id, cohort_id: @locked_cohort.id, record_type: type, old_id: old_id, new_id: new_id, created_at: @now }
        if @copy.school_id
          row.merge!(
            school_id: @copy.school_id,
            destination_curriculum_id: @copy.id,
            **ContentRedirect.typed_target_attributes(type, new_id)
          )
        end
        row
      end
    end
    rows.each_slice(1_000) { |slice| ContentRedirect.insert_all!(slice) }
    record
  end

  # Grants live on the cohort's assignment rows, so an instructor's editing
  # access now covers the cohort's own copy. The ActivityEvent is the staff
  # audit line; the CurriculumCopy row holds the details.
  def audit!(record)
    ActivityEvent.record!(event_type: "curriculum_copied", actor: @user, subject_user: @user, cohort: @locked_cohort)
    record
  end

  # Before vs after, per learner: every lesson's status, counts and window,
  # every module's, the overall counts and the next step (LearnerProgress);
  # each exercise's effective submission type and GitHub repository; watch
  # credit totals and checkpoint answer counts on the cohort's curriculum.
  # Old ids are translated. Any difference rolls the copy back. The query
  # count is bounded: LearnerProgress per learner, plus a fixed few for all.
  #
  # The cohort's submission windows (deadlines per module and week) are
  # compared too, on its current curriculum's modules, so a window left on a
  # shared module shows as missing even when no learner has work there.
  def verify!(before, windows_before)
    actual_enrollment_ids = Enrollment.where(cohort_id: @locked_cohort.id).order(:id).pluck(:id)
    unless actual_enrollment_ids == @enrollment_ids
      raise VerificationFailed, "#{@locked_cohort.name}'s enrollment set changed during the copy, so nothing was copied."
    end
    if @copy.school_id
      # Flag off, a CSG copy's NULL enrollments are legacy CSG: no keys to move.
      keyed = Enrollment.where(cohort_id: @locked_cohort.id)
      keyed = keyed.where.not(school_id: nil) if legacy_null_exempt?(@copy.school_id)
      stranded = keyed.where("school_id IS DISTINCT FROM ? OR curriculum_id IS DISTINCT FROM ?", @copy.school_id, @copy.id).exists?
      if stranded
        raise VerificationFailed, "#{@locked_cohort.name} has enrollments that were not repointed to the copy, so nothing was copied."
      end
    end

    windows_before = windows_before.map { |module_id, count, weeks| [ @module_map.fetch(module_id, module_id), count, weeks ] }.sort
    unless windows_before == submission_window_signature(@copy.id)
      raise VerificationFailed, "#{@locked_cohort.name}'s submission deadlines would change, so nothing was copied."
    end

    before = before.transform_values { |signature| translate_signature(signature) }
    after = progress_signatures(@enrollment_ids)
    return if before == after

    differing = before.keys.select { |id| before[id] != after[id] }
    raise VerificationFailed, "Learner progress would change for #{differing.size} #{'learner'.pluralize(differing.size)} (enrollments #{differing.first(5).join(', ')}), so nothing was copied."
  end

  # [[module_id, count, [[week_number, close time], ...]], ...] for the
  # cohort's windows on this curriculum's modules, by module id.
  def submission_window_signature(curriculum_id)
    ApplicationRecord.uncached do
      window_scope.where(cohort_id: @locked_cohort.id, module_id: module_scope.where(curriculum_id: curriculum_id).select(:id))
        .order(:module_id, :week_number).pluck(:module_id, :week_number, :submissions_close_at)
        .group_by(&:first)
        .map { |module_id, rows| [ module_id, rows.size, rows.map { |_id, week, close_at| [ week, close_at.utc.iso8601(6) ] } ] }
        .sort
    end
  end

  def progress_signatures(enrollment_ids)
    ApplicationRecord.uncached do
      enrollments = enrollment_scope.where(id: enrollment_ids).includes(:cohort).order(:id).to_a
      school = @scoped ? FeatureSwitches.for_setting(SchoolSetting.for_context(@context)) : FeatureSwitches.school
      curriculum_id = enrollments.first&.cohort&.curriculum_id
      evidence = evidence_totals(enrollment_ids, curriculum_id)
      # The cohort's curriculum tree, loaded once for all its learners.
      modules = if curriculum_id
        @scoped ? module_scope.where(curriculum_id: curriculum_id).order(:position).to_a : Curriculum.find(curriculum_id).modules.to_a
      else
        []
      end
      ActiveRecord::Associations::Preloader.new(records: modules, associations: { lessons: :content_blocks }).call
      enrollments.to_h do |enrollment|
        [ enrollment.id, progress_signature(enrollment, modules, school).merge(evidence.fetch(enrollment.id, { watch: [ 0, 0.0, 0 ], answers: [] })) ]
      end
    end
  end

  # Watch credit and checkpoint answers on blocks of the cohort's current
  # curriculum, so a row left on the other curriculum's ids shows as missing.
  def evidence_totals(enrollment_ids, curriculum_id)
    return {} if enrollment_ids.empty? || curriculum_id.nil?

    block_ids = content_block_scope.joins(lesson: :curriculum_module).where(modules: { curriculum_id: curriculum_id }).merge(module_scope).select(:id)
    result = Hash.new { |hash, id| hash[id] = { watch: [ 0, 0.0, 0 ], answers: [] } }
    Progress.where(enrollment_id: enrollment_ids, content_block_id: block_ids).group(:enrollment_id)
      .pluck(:enrollment_id, Arel.sql("COUNT(watch_credit_at)"), Arel.sql("ROUND(COALESCE(SUM(watch_credit_fraction), 0)::numeric, 6)"), Arel.sql("COALESCE(SUM(video_total_watched), 0)"))
      .each { |id, credited, fraction, watched| result[id][:watch] = [ credited.to_i, fraction.to_f, watched.to_i ] }
    KnowledgeCheckAttempt.where(enrollment_id: enrollment_ids, knowledge_check_id: check_scope.where(content_block_id: block_ids).select(:id))
      .group(:enrollment_id, :knowledge_check_id).order(:enrollment_id, :knowledge_check_id)
      .pluck(:enrollment_id, :knowledge_check_id, Arel.sql("COUNT(*)"), Arel.sql("COUNT(*) FILTER (WHERE correct)"))
      .each { |id, check_id, count, correct| result[id][:answers] << [ check_id, count.to_i, correct.to_i ] }
    result
  end

  def progress_signature(enrollment, modules, school)
    progress = LearnerProgress.new(enrollment, content: AssignedLearningContent.new(enrollment, modules: modules), now: @now)
    cohort = enrollment.cohort
    modules_by_id = progress.content.modules.index_by(&:id)
    github = (cohort.settings || {})["module_github_config"]
    github = {} unless github.is_a?(Hash)
    {
      exercises: progress.lessons.flat_map do |lesson|
        lesson.association(:curriculum_module).target = modules_by_id[lesson.module_id] unless lesson.association(:curriculum_module).loaded?
        config = github[lesson.module_id.to_s]
        config = {} unless config.is_a?(Hash)
        lesson.content_blocks.select(&:exercise_like?).map do |block|
          block.association(:lesson).target = lesson
          [ block.id, lesson.id, block.submission_type_for(enrollment, school: school), config["repository_name"].presence || cohort.repository_name ]
        end
      end,
      lessons: progress.lessons.map do |lesson|
        entry = progress.lesson_progress(lesson)
        [ lesson.id, lesson.module_id, entry.status, entry.review_status, entry.available, entry.required,
          entry.completed, entry.completed_blocks, entry.total_blocks, entry.submission_window ]
      end,
      modules: progress.content.modules.map do |mod|
        entry = progress.module_progress(mod)
        [ mod.id, entry.status, entry.completed_blocks, entry.total_blocks ]
      end,
      overall: progress.overall,
      next_lesson: progress.next_lesson&.id,
      redo_submissions: progress.redo_submissions.map(&:id)
    }
  end

  # A signature taken before the copy, in the copy's ids.
  def translate_signature(signature)
    lesson_id = ->(id) { @lesson_map.fetch(id, id) }
    module_id = ->(id) { @module_map.fetch(id, id) }
    signature.merge(
      exercises: signature[:exercises].map { |row| [ @block_map.fetch(row[0], row[0]), lesson_id.call(row[1]), *row.drop(2) ] },
      answers: signature[:answers].map { |row| [ @check_map.fetch(row[0], row[0]), *row.drop(1) ] }.sort,
      lessons: signature[:lessons].map { |row| [ lesson_id.call(row[0]), module_id.call(row[1]), *row.drop(2) ] },
      modules: signature[:modules].map { |row| [ module_id.call(row[0]), *row.drop(1) ] },
      next_lesson: signature[:next_lesson] && lesson_id.call(signature[:next_lesson])
    )
  end

  # --- Checks and counts ------------------------------------------------------

  def existing_copy(cohort)
    return nil unless @source_id

    copy = curriculum_copy_scope.find_by(cohort_id: cohort.id, source_curriculum_id: @source_id)
    copy if copy && cohort.curriculum_id == copy.copy_curriculum_id
  end

  def existing_lesson_ids(copy)
    copy.content_redirects.where(record_type: "Lesson").pluck(:old_id, :new_id).to_h { |old_id, new_id| [ old_id.to_s, new_id ] }
  end

  # [[code, message], ...]; empty when the copy can go ahead.
  def blockers_for(cohort, source)
    return [ [ "source_missing", "That curriculum no longer exists." ] ] unless source
    if @scoped && cohort.curriculum_id != source.id
      return [ [ "cohort_source_mismatch", "#{cohort.name} uses a different curriculum. Reload this cohort and copy its current curriculum." ] ]
    end
    return [ [ "source_changed", "#{cohort.name} no longer uses #{display_name(source)}. Reload to see its current curriculum." ] ] unless cohort.curriculum_id == source.id

    blockers = []
    access = @access || LessonEditAccess.for(@user, source, context: @context)
    unless admin_actor?
      unless access.reason == "shared" && access.copy_cohorts.any? { |granted| granted.id == cohort.id }
        return [ [ "copy_not_needed", "#{cohort.name} is the only cohort using #{display_name(source)}, so you can edit it directly." ] ] if access.reason == "granted"

        return [ [ "not_allowed", "Only admins and instructors with editing access for #{cohort.name} can make its copy." ] ]
      end
    end
    unless cohort_scope.where(curriculum_id: source.id).where.not(id: cohort.id).exists?
      return [ [ "copy_not_needed", "#{cohort.name} is the only cohort using #{display_name(source)}, so you can edit it directly." ] ]
    end
    blockers << [ "source_archived", "#{display_name(source)} is archived. Restore it before making a copy." ] if source.archived?
    if curriculum_copy_scope.where(cohort_id: cohort.id, source_curriculum_id: source.id).exists?
      blockers << [ "copied_before", "#{cohort.name} already has a copy of #{display_name(source)}. Move the cohort to that copy instead of making another." ]
    end
    if incomplete_ownership?(cohort, source)
      blockers << [ "ownership_incomplete",
        "#{cohort.name} or #{display_name(source)} has records with incomplete school ownership, so it cannot be copied safely until ownership backfill finishes." ]
    end
    unclaimed = unclaimed_legacy_rows(cohort, source)
    if unclaimed.positive?
      blockers << [ "unassigned_learner_work",
        "#{ActionController::Base.helpers.pluralize(unclaimed, 'older progress or work record')} in #{display_name(source)} belong to learners who are also in another cohort using it, " \
        "and they aren't linked to a cohort, so they can't be moved safely. Ask an admin to link them to a cohort first." ]
    end
    blockers
  end

  # Flag on, every row must carry the cohort's school and the source's keys.
  # Flag off, NULL and CSG are one legacy scope (SchoolOwnership): rows created
  # after the OK B stamp stay NULL by design and carry no keys, so only stamped
  # rows must agree, cohort rows with the cohort's school and content rows with
  # the source's (the copy takes the cohort's school; see copy_content!).
  def incomplete_ownership?(cohort, source)
    return false unless @scoped || cohort.school_id.present? || source.school_id.present?

    school_id = cohort.school_id
    if @scoped
      return true unless school_id && source.school_id == school_id
    else
      return true unless SchoolOwnership.same_school?(school_id, source.school_id)
    end
    content_school_id = @scoped ? school_id : source.school_id
    keyed = ->(scope) { legacy_null_exempt?(school_id) ? scope.where.not(school_id: nil) : scope }
    cohort_keys = [ "school_id IS DISTINCT FROM ? OR curriculum_id IS DISTINCT FROM ?", school_id, source.id ]
    content_keys = [ "school_id IS DISTINCT FROM ? OR curriculum_id IS DISTINCT FROM ?", content_school_id, source.id ]
    content_school = [ "school_id IS DISTINCT FROM ?", content_school_id ]

    all_enrollments = Enrollment.where(cohort_id: cohort.id)
    return true if keyed.(all_enrollments).where(*cohort_keys).exists?
    return true if keyed.(CohortModuleSchedule.where(cohort_id: cohort.id)).where(*cohort_keys).exists?
    return true if keyed.(CohortModuleSubmissionWindow.where(cohort_id: cohort.id)).where(*cohort_keys).exists?
    return true if keyed.(ModuleAssignment.where(enrollment_id: all_enrollments.select(:id))).where(*cohort_keys).exists?
    return true if keyed.(LessonAssignment.where(enrollment_id: all_enrollments.select(:id))).where(*cohort_keys).exists?

    all_modules = CurriculumModule.where(curriculum_id: source.id)
    return true if keyed.(all_modules).where(*content_school).exists?

    all_lessons = Lesson.where(module_id: all_modules.select(:id))
    return true if keyed.(all_lessons).where(*content_keys).exists?

    all_blocks = ContentBlock.where(lesson_id: all_lessons.select(:id))
    return true if keyed.(all_blocks).where(*content_keys).exists?
    return true if keyed.(KnowledgeCheck.where(content_block_id: all_blocks.select(:id))).where(*content_keys).exists?
    return true if keyed.(ExerciseCheckPolicy.where(content_block_id: all_blocks.select(:id))).where(*content_keys).exists?
    return true if keyed.(LearningObjective.where(curriculum_id: source.id)).where(*content_school).exists?

    all_rubrics = Rubric.where(curriculum_id: source.id)
    return true if keyed.(all_rubrics).where(*content_school).exists?
    return true if keyed.(RubricCriterion.where(rubric_id: all_rubrics.select(:id))).where(*content_keys).exists?
    return true if keyed.(ObjectiveAlignment.where(lesson_id: all_lessons.select(:id))).where(*content_keys).exists?

    false
  end

  # Flag off, NULL rows are exempt from key checks only under a legacy-CSG
  # owner (same_school? already put the cohort and source in one scope).
  # Another school's rows must always carry its keys.
  def legacy_null_exempt?(owner_school_id)
    !@scoped && LegacyCsgOwned::LEGACY_SCHOOL_IDS.include?(owner_school_id)
  end

  # Rows with no enrollment, on this curriculum, for learners of the cohort
  # who are also enrolled in another cohort on it.
  def unclaimed_legacy_rows(cohort, source)
    user_ids = enrollment_scope.where(cohort_id: cohort.id).pluck(:user_id)
    return 0 if user_ids.empty?

    shared = enrollment_scope.joins(:cohort).where(user_id: user_ids, cohorts: { curriculum_id: source.id }).where.not(cohort_id: cohort.id).distinct.pluck(:user_id)
    return 0 if shared.empty?

    block_ids = content_block_scope.joins(lesson: :curriculum_module).where(modules: { curriculum_id: source.id }).merge(module_scope).select(:id)
    check_ids = check_scope.where(content_block_id: block_ids).select(:id)
    Progress.where(enrollment_id: nil, user_id: shared, content_block_id: block_ids).count +
      Submission.where(enrollment_id: nil, user_id: shared, content_block_id: block_ids).count +
      KnowledgeCheckAttempt.where(enrollment_id: nil, user_id: shared, knowledge_check_id: check_ids).count
  end

  # The same numbers the copy records, from a read-only pass.
  def planned_counts(cohort, source)
    module_ids = module_scope.where(curriculum_id: source.id).pluck(:id)
    lesson_ids = lesson_scope.where(module_id: module_ids).pluck(:id)
    block_ids = content_block_scope.where(lesson_id: lesson_ids).pluck(:id)
    check_ids = check_scope.where(content_block_id: block_ids).pluck(:id)
    rubric_ids = rubric_scope.where(curriculum_id: source.id).pluck(:id)
    criterion_ids = criterion_scope.where(rubric_id: rubric_ids).pluck(:id)
    enrollment_ids = enrollment_scope.where(cohort_id: cohort.id).pluck(:id)
    legacy = legacy_user_ids(enrollment_ids, source.id, cohort.id)
    rows = ->(model, column, ids) { learner_scope(model, enrollment_ids, legacy).where(column => ids) }
    submission_ids = rows.call(Submission, :content_block_id, block_ids).pluck(:id)
    plans = LearningPlan.where(enrollment_id: enrollment_ids).to_a
    lesson_set = lesson_ids.to_set
    plan_touches = ->(snapshot) { plan_lesson_ids(snapshot).any? { |id| lesson_set.include?(id) } }
    {
      "modules" => module_ids.size, "lessons" => lesson_ids.size, "content_blocks" => block_ids.size,
      "learning_objectives" => objective_scope.where(curriculum_id: source.id).count, "rubrics" => rubric_ids.size,
      "rubric_criteria" => criterion_ids.size, "knowledge_checks" => check_ids.size,
      "exercise_check_policies" => policy_scope.where(content_block_id: block_ids).count,
      **planned_study_helper_counts(cohort, source, block_ids),
      "objective_alignments" => alignment_scope.where(lesson_id: lesson_ids).count,
      "curriculum_resources" => CurriculumResource.where(curriculum_id: source.id, ready: true).count,
      "curriculum_files" => CurriculumFile.where(curriculum_id: source.id, ready: true).count,
      "cohorts" => 1,
      "cohort_module_schedules" => CohortModuleSchedule.where(cohort_id: cohort.id, module_id: module_ids).count,
      "cohort_module_submission_windows" => window_scope.where(cohort_id: cohort.id, module_id: module_ids).count,
      "github_repository_bindings" => GithubRepositoryBinding.where(enrollment_id: enrollment_ids, curriculum_module_id: module_ids).count,
      "module_assignments" => ModuleAssignment.where(enrollment_id: enrollment_ids, module_id: module_ids).count,
      "lesson_assignments" => LessonAssignment.where(enrollment_id: enrollment_ids, lesson_id: lesson_ids).count,
      "lesson_recordings" => LessonRecording.where(recording_id: cohort.recordings.select(:id), lesson_id: lesson_ids).count,
      "progresses" => rows.call(Progress, :content_block_id, block_ids).count,
      "submissions" => submission_ids.size,
      "github_issue_deliveries" => GithubIssueDelivery.where(enrollment_id: enrollment_ids, content_block_id: block_ids).count,
      "submission_grade_suggestions" => SubmissionGradeSuggestion.where(enrollment_id: enrollment_ids, content_block_id: block_ids).count,
      "submission_criterion_results" => SubmissionCriterionResult.where(submission_id: submission_ids, rubric_criterion_id: criterion_ids).count,
      "knowledge_check_attempts" => rows.call(KnowledgeCheckAttempt, :knowledge_check_id, check_ids).count,
      "study_helper_threads" => StudyHelperThread.where(cohort_id: cohort.id, content_block_id: block_ids).count,
      "study_helper_exercise_counters" => StudyHelperExerciseCounter.where(cohort_id: cohort.id, content_block_id: block_ids).count,
      "learner_extensions" => LearnerExtension.where(enrollment_id: enrollment_ids).where(lesson_id: lesson_ids).or(LearnerExtension.where(enrollment_id: enrollment_ids, module_id: module_ids)).count,
      "learning_plans" => plans.count { |plan| plan_touches.call(plan.snapshot) },
      "learning_plan_revisions" => LearningPlanRevision.where(learning_plan_id: plans.map(&:id)).to_a.count { |revision| plan_touches.call(revision.snapshot) },
      "help_requests" => HelpRequest.where(cohort_id: cohort.id).where(context_type: "lesson", context_id: lesson_ids)
        .or(HelpRequest.where(cohort_id: cohort.id, context_type: "exercise", context_id: block_ids)).count,
      "messages" => Message.where(source_type: "Lesson", source_id: lesson_ids)
        .where(channel_id: Channel.where(cohort_id: cohort.id).select(:id))
        .or(Message.where(source_type: "Lesson", source_id: lesson_ids, direct_conversation_id: DirectConversation.where(cohort_id: cohort.id).select(:id))).count,
      "notifications" => planned_notifications(cohort, source, enrollment_ids, lesson_set),
      "activity_events" => ActivityEvent.where(cohort_id: cohort.id, record_type: "ContentBlock", record_id: block_ids).count
    }
  end

  def planned_study_helper_counts(cohort, source, block_ids)
    return { "study_helper_gate_records" => 0, "study_helper_block_checks" => 0 } unless @scoped ? source.school_id : cohort[:school_id]

    { "study_helper_gate_records" => study_helper_gate_scope(source.id).count,
      "study_helper_block_checks" => study_helper_check_scope(source.id, block_ids).count }
  end

  def planned_notifications(cohort, source, enrollment_ids, lesson_set)
    user_ids = enrollment_scope.where(id: enrollment_ids).pluck(:user_id)
    shared = enrollment_scope.joins(:cohort).where(user_id: user_ids, cohorts: { curriculum_id: source.id }).where.not(cohort_id: cohort.id).distinct.pluck(:user_id).to_set
    Notification.where(user_id: user_ids).where("path LIKE '/lessons/%'").pluck(:user_id, :path).count do |user_id, path|
      cohort_param = path[/[?&]cohort_id=(\d+)/, 1]&.to_i
      next false if cohort_param && cohort_param != cohort.id
      next false if cohort_param.nil? && shared.include?(user_id)

      lesson_set.include?(path[%r{\A/lessons/(\d+)}, 1].to_i)
    end
  end

  # --- Helpers ----------------------------------------------------------------

  # What the copy is called for the person making it, who can see the cohort.
  # Stored as "<source> (copy)": the cohort's name is added only for viewers
  # who can see that cohort (CurriculumName, L-3.2).
  def copy_name(source, cohort)
    "#{display_name(source)} (#{cohort.name})"
  end

  def display_name(curriculum)
    (@names ||= CurriculumName.new(@user, context: @context)).for(curriculum)
  end

  def admin_actor?
    return @context&.admin? == true if @scoped

    @user&.admin? && !@user.archived?
  end

  def cohort_scope = @scoped ? (@context ? @context.cohorts : Cohort.none) : Cohort.all
  def curriculum_scope = @scoped ? (@context ? @context.scope(Curriculum) : Curriculum.none) : Curriculum.all
  def curriculum_copy_scope = @scoped ? (@context ? @context.scope(CurriculumCopy) : CurriculumCopy.none) : CurriculumCopy.all
  def enrollment_scope = @scoped ? (@context ? Enrollment.for_school(context: @context) : Enrollment.none) : Enrollment.all
  def module_scope = @scoped ? (@context ? @context.scope(CurriculumModule) : CurriculumModule.none) : CurriculumModule.all
  def lesson_scope = @scoped ? (@context ? @context.scope(Lesson) : Lesson.none) : Lesson.all
  def content_block_scope = @scoped ? (@context ? @context.scope(ContentBlock) : ContentBlock.none) : ContentBlock.all
  def objective_scope = @scoped ? (@context ? @context.scope(LearningObjective) : LearningObjective.none) : LearningObjective.all
  def rubric_scope = @scoped ? (@context ? @context.scope(Rubric) : Rubric.none) : Rubric.all
  def criterion_scope = @scoped ? (@context ? @context.scope(RubricCriterion) : RubricCriterion.none) : RubricCriterion.all
  def check_scope = @scoped ? (@context ? @context.scope(KnowledgeCheck) : KnowledgeCheck.none) : KnowledgeCheck.all
  def policy_scope = @scoped ? (@context ? @context.scope(ExerciseCheckPolicy) : ExerciseCheckPolicy.none) : ExerciseCheckPolicy.all
  def alignment_scope = @scoped ? (@context ? @context.scope(ObjectiveAlignment) : ObjectiveAlignment.none) : ObjectiveAlignment.all
  def window_scope = @scoped ? (@context ? @context.scope(CohortModuleSubmissionWindow) : CohortModuleSubmissionWindow.none) : CohortModuleSubmissionWindow.all

  # Learner rows of the cohort: its enrollments' rows, and rows without an
  # enrollment for its learners who have no other cohort on this curriculum.
  def learner_rows(model)
    @legacy_user_ids ||= legacy_user_ids(@enrollment_ids, @source_id, @locked_cohort.id)
    learner_scope(model, @enrollment_ids, @legacy_user_ids)
  end

  def learner_scope(model, enrollment_ids, legacy_user_ids)
    model.where(enrollment_id: enrollment_ids).or(model.where(enrollment_id: nil, user_id: legacy_user_ids))
  end

  def legacy_user_ids(enrollment_ids, source_id, cohort_id)
    user_ids = enrollment_scope.where(id: enrollment_ids).pluck(:user_id)
    shared = enrollment_scope.joins(:cohort).where(user_id: user_ids, cohorts: { curriculum_id: source_id }).where.not(cohort_id: cohort_id).pluck(:user_id)
    user_ids - shared
  end

  # New ids from the table's own sequence, assigned in ascending old-id order
  # so ties in position sort the same way on the copy.
  def allocate_map(model, old_ids)
    old_ids = old_ids.sort
    return {} if old_ids.empty?

    connection = model.connection
    sequence = connection.select_value("SELECT pg_get_serial_sequence(#{connection.quote(model.table_name)}, 'id')")
    new_ids = connection.select_values("SELECT nextval(#{connection.quote(sequence)}) FROM generate_series(1, #{old_ids.size.to_i})").map(&:to_i).sort
    old_ids.zip(new_ids).to_h
  end

  # Inserts a copy of each row (every column, timestamps included, so a paused
  # learner's read cutoff treats the copy as the same lesson) with new ids.
  # Returns { old_id => new_id }.
  def copy_rows(model, scope, map: nil)
    records = scope.order(:id).to_a
    map ||= allocate_map(model, records.map(&:id))
    return map if records.empty?

    rows = records.map do |record|
      row = record.attributes_before_type_cast.keys.index_with { |name| record.read_attribute(name) }
      row["id"] = map.fetch(record.id)
      yield row if block_given?
      row
    end
    rows.each_slice(500) { |slice| model.insert_all!(slice, record_timestamps: false) }
    map
  end

  # One UPDATE for the whole scope, joined to the id map; returns the number
  # of rows moved.
  def remap_column(scope, column, map, curriculum_id: nil, rubric_map: nil)
    return 0 if map.empty?

    model = scope.klass
    table = model.quoted_table_name
    quoted = model.connection.quote_column_name(column)
    set_clause = "#{quoted} = remap.new_id"
    if curriculum_id && model.column_names.include?("curriculum_id") && model.column_names.include?("school_id")
      set_clause = "#{set_clause}, curriculum_id = CASE WHEN #{table}.school_id IS NOT NULL THEN #{model.connection.quote(curriculum_id)} ELSE #{table}.curriculum_id END"
    end
    if rubric_map.present? && model.column_names.include?("rubric_id")
      cases = rubric_map.map { |old_id, new_id| "WHEN #{Integer(old_id)} THEN #{Integer(new_id)}" }.join(" ")
      set_clause = "#{set_clause}, rubric_id = CASE #{table}.rubric_id #{cases} ELSE #{table}.rubric_id END"
    end
    sql = model.sanitize_sql_array([
      "UPDATE #{table} SET #{set_clause} FROM unnest(ARRAY[?]::bigint[], ARRAY[?]::bigint[]) AS remap(old_id, new_id) " \
      "WHERE #{table}.#{quoted} = remap.old_id AND #{table}.id IN (#{scope.select(model.arel_table[:id]).to_sql})",
      map.keys, map.values
    ])
    model.connection.update(sql, "#{model.name} remap #{column}")
  end

  def remap_module_keys(hash)
    hash&.to_h&.each_with_object({}) do |(module_id, value), result|
      new_id = @module_map[module_id.to_i]
      result[new_id ? new_id.to_s : module_id] = value
    end
  end

  def remap_module_settings(settings)
    return settings unless settings.is_a?(Hash)

    MODULE_KEYED_SETTINGS.each_with_object(settings.dup) do |key, result|
      result[key] = remap_module_keys(result[key]) if result[key].is_a?(Hash)
    end
  end

  def remap_milestones(milestones)
    Array(milestones).map do |item|
      next item unless item.is_a?(Hash) && item["lesson_ids"].is_a?(Array)

      item.merge("lesson_ids" => item["lesson_ids"].map { |id| @lesson_map.fetch(id, id) })
    end
  end

  def remap_overrides(overrides)
    Array(overrides).map do |item|
      next item unless item.is_a?(Hash) && item.key?("lesson_id")

      item.merge("lesson_id" => @lesson_map.fetch(item["lesson_id"], item["lesson_id"]))
    end
  end

  def plan_lesson_ids(snapshot)
    Array(snapshot["milestones"]).flat_map { |item| item.is_a?(Hash) ? Array(item["lesson_ids"]) : [] } +
      Array(snapshot["lesson_overrides"]).filter_map { |item| item["lesson_id"] if item.is_a?(Hash) }
  end

  # /lessons/:id paths with an optional #block-:id, rewritten to the copy.
  def rewrite_path(path)
    return path if path.blank?

    path.sub(%r{\A/lessons/(\d+)}) { "/lessons/#{@lesson_map.fetch(Regexp.last_match(1).to_i, Regexp.last_match(1))}" }
      .sub(/#block-(\d+)\z/) { "#block-#{@block_map.fetch(Regexp.last_match(1).to_i, Regexp.last_match(1))}" }
  end

  # Links inside a copied lesson to other lessons and modules of the same
  # curriculum point at the copy's, so learners stay on their cohort's copy.
  def rewrite_links(text)
    return text if text.blank?

    text.gsub(%r{/(lessons|modules)/(\d+)(#block-(\d+))?}) do
      kind = Regexp.last_match(1)
      old = Regexp.last_match(2).to_i
      map = kind == "lessons" ? @lesson_map : @module_map
      next Regexp.last_match(0) unless map.key?(old)

      block = Regexp.last_match(4) && "#block-#{@block_map.fetch(Regexp.last_match(4).to_i, Regexp.last_match(4))}"
      "/#{kind}/#{map.fetch(old)}#{block}"
    end
  end
end
