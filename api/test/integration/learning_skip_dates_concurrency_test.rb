require "test_helper"
require_relative "../support/non_transactional_test_cleanup"
require_relative "../support/lock_wait_helpers"
require "timeout"

class LearningSkipDatesConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include LockWaitHelpers

  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @slug = "skiprace#{SecureRandom.hex(3)}"
    ENV["ACTIVE_SCHOOL_SLUGS"] = @slug

    @created_csg = School.csg.nil?
    School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "America/Chicago") if @created_csg

    @school = School.create!(slug: @slug, name: "Skip Race #{@slug}", time_zone: "America/Chicago")
    @admin = User.create!(clerk_id: "sr_admin_#{@slug}", email: "sr-admin-#{@slug}@example.invalid", role: :admin)
    @school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    SchoolSetting.create!(school_id: @school.id, features: { "learning_skip_dates" => true })

    # Pick a future Monday relative to today in school time so preview cutoff matches Time.current across threads.
    school_today = LearningCalendar.today(school_id: @school.id)
    days_until_monday = ((1 - school_today.wday) % 7) + 14
    @future_monday = school_today + days_until_monday

    @curriculum = Curriculum.create!(name: "Shared Core #{@slug}", school_id: @school.id)
    @mod = CurriculumModule.create!(
      curriculum: @curriculum, school_id: @school.id, name: "Foundations",
      position: 0, day_offset: 0, schedule_days: "weekdays"
    )
    @lesson1 = Lesson.create!(
      curriculum_module: @mod, school_id: @school.id, curriculum_id: @curriculum.id,
      title: "Intro", position: 0, release_day: 0, published: true
    )
    @lesson2 = Lesson.create!(
      curriculum_module: @mod, school_id: @school.id, curriculum_id: @curriculum.id,
      title: "Setup", position: 1, release_day: 1, published: true
    )

    @cohort_a = Cohort.create!(
      curriculum: @curriculum, school_id: @school.id, name: "Cohort A",
      start_date: @future_monday, end_date: @future_monday + 45,
      status: :upcoming, course_delivery: "program"
    )
    @cohort_b = Cohort.create!(
      curriculum: @curriculum, school_id: @school.id, name: "Cohort B",
      start_date: @future_monday, end_date: @future_monday + 45,
      status: :upcoming, course_delivery: "program"
    )
    CohortModuleSchedule.create!(cohort: @cohort_a, curriculum_module: @mod, start_date: @future_monday, school_id: @school.id, curriculum_id: @curriculum.id)
    CohortModuleSchedule.create!(cohort: @cohort_b, curriculum_module: @mod, start_date: @future_monday, school_id: @school.id, curriculum_id: @curriculum.id)

    @threads = []
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
    finish_test_threads(Array(@threads))
    if @school&.id
      school_id = @school.id
      ContentRedirect.where(school_id: school_id).delete_all
      CurriculumCopy.where(school_id: school_id).delete_all
      ActivityEvent.where(cohort_id: Cohort.where(school_id: school_id).select(:id)).delete_all
      CohortLearningDateAdjustment.where(school_id: school_id).delete_all
      LearningSkipDate.where(school_id: school_id).delete_all
      CohortModuleSubmissionWindow.where(school_id: school_id).delete_all
      CohortModuleSchedule.where(school_id: school_id).delete_all
      enrollment_ids = Enrollment.where(school_id: school_id).select(:id)
      Submission.where(enrollment_id: enrollment_ids).delete_all
      LessonAssignment.where(enrollment_id: enrollment_ids).delete_all
      Enrollment.where(school_id: school_id).delete_all
      Cohort.where(school_id: school_id).delete_all
      ContentBlock.where(lesson_id: Lesson.where(school_id: school_id).select(:id)).delete_all
      Lesson.where(school_id: school_id).delete_all
      CurriculumModule.where(school_id: school_id).delete_all
      Curriculum.where(school_id: school_id).delete_all
      SchoolSetting.where(school_id: school_id).delete_all
      SchoolAuditEvent.where(school_id: school_id).delete_all
      SchoolMembership.where(school_id: school_id).delete_all
      School.where(id: school_id).delete_all
    end
    delete_test_users(@admin, @paused_student, @submitting_student)
    if @created_csg
      SchoolAuditEvent.where(school_id: School::CSG_ID).delete_all
      School.where(id: School::CSG_ID).delete_all
    end
  end

  test "the index keeps a single published snapshot when an apply commits between its reads" do
    add = [ { skip_on: @future_monday.iso8601 } ]
    context = SchoolContext.resolve(user: @admin, selector: @slug)
    service = LearningSkipDateBatchService.new(context:)
    preview = service.preview(add:)
    read_skip_dates = Queue.new
    resume_reader = Queue.new

    reader = Thread.new do
      reader_service = LearningSkipDateBatchService.new(context:)
      reader_service.define_singleton_method(:load_school_skip_dates) do
        super().tap do
          read_skip_dates << true
          resume_reader.pop
        end
      end
      reader_service.index(cohort_id: @cohort_a.id)
    end
    @threads << reader
    Timeout.timeout(10) { read_skip_dates.pop }
    service.apply!(add:, fingerprint: preview[:fingerprint], cutoff_date: preview[:cutoff_date], actor: @admin)
    resume_reader << true

    before = Timeout.timeout(10) { reader.value }
    after = service.index(cohort_id: @cohort_a.id)
    assert_empty before[:skip_dates]
    assert_equal @future_monday.iso8601, before[:cohorts].sole[:modules].sole[:effective_first_slot_date]
    assert_equal @future_monday.iso8601, after[:skip_dates].sole[:skip_on]
    assert_equal (@future_monday + 1).iso8601, after[:cohorts].sole[:modules].sole[:effective_first_slot_date]
  end

  test "apply waits for an in-flight learner submission and reviews the resulting frozen lesson" do
    @submitting_student = User.create!(clerk_id: "sr_student_#{@slug}", email: "sr-student-#{@slug}@example.invalid", role: :student)
    @school.school_memberships.create!(user: @submitting_student, role: :student, state: :active)
    enrollment = @cohort_a.enrollments.create!(user: @submitting_student)
    enrollment.lesson_assignments.create!(lesson: @lesson1, unlocked: true)
    block = @lesson1.content_blocks.create!(block_type: :exercise, title: "Exercise", position: 0, submission_type: :text_submission)
    context = SchoolContext.resolve(user: @admin, selector: @slug)
    add = [ { skip_on: @future_monday.iso8601 } ]
    preview = LearningSkipDateBatchService.new(context:).preview(add:)
    locked = Queue.new
    submit = Queue.new

    learner = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do |connection|
        Enrollment.find(enrollment.id).with_learning_write_guard(request_started_at: Time.current) do
          locked << connection.select_value("SELECT pg_backend_pid()").to_i
          submit.pop
          Submission.create!(enrollment:, user: @submitting_student, content_block: block, text: "Example submission", submission_type: :text_submission)
        end
      end
    end
    @threads << learner
    learner_pid = Timeout.timeout(10) { locked.pop }
    apply = Thread.new do
      LearningSkipDateBatchService.new(context:).apply!(add:, fingerprint: preview[:fingerprint], cutoff_date: preview[:cutoff_date],
        confirm_conflicts: true, actor: @admin)
    rescue LearningSkipDateBatchService::StalePreviewError => e
      e
    end
    @threads << apply
    wait_for_lock_waiters(learner_pid, workers: [ apply ])
    submit << true

    assert_instance_of Submission, Timeout.timeout(10) { learner.value }
    result = Timeout.timeout(10) { apply.value }
    assert_instance_of LearningSkipDateBatchService::StalePreviewError, result
    cohort = result.preview[:cohorts].find { |row| row[:cohort_id] == @cohort_a.id }
    lesson = cohort[:modules].sole[:lessons].find { |row| row[:lesson_id] == @lesson1.id }
    assert lesson[:frozen]
    assert_equal @future_monday.iso8601, lesson[:effective_date]
    assert_empty LearningSkipDate.where(school_id: @school.id)
  end

  test "two-cohort apply waits on shared lesson lock, recomputes fingerprint under lock, and refuses as stale with zero writes" do
    add_payload = [ { "skip_on" => @future_monday.iso8601, "label" => "Holiday" } ]

    context = SchoolContext.resolve(user: @admin, selector: @slug)
    preview = LearningSkipDateBatchService.new(context: context).preview(add: add_payload)

    holding = Queue.new
    release = Queue.new

    lesson_writer = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do |connection|
        # Mirrors Api::V1::LessonsController#update (`@lesson.with_lock`)
        lesson = Lesson.find(@lesson1.id)
        lesson.with_lock do
          lesson.update!(release_day: 2)
          holding << connection.select_value("SELECT pg_backend_pid()").to_i
          release.pop
        end
      end
      :updated
    end
    @threads << lesson_writer
    holder_pid = Timeout.timeout(10) { holding.pop }

    applier = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        apply_context = SchoolContext.resolve(user: @admin, selector: @slug)
        begin
          School.find(@school.id).with_lock("FOR NO KEY UPDATE") do
            LearningSkipDateBatchService.new(context: apply_context).apply!(
              add: add_payload,
              fingerprint: preview[:fingerprint],
              cutoff_date: preview[:cutoff_date],
              actor: @admin
            )
          end
          :applied
        rescue LearningSkipDateBatchService::StalePreviewError => e
          e
        end
      end
    end
    @threads << applier

    # Apply must block on the lesson row lock held by lesson_writer.
    wait_for_lock_waiters(holder_pid, workers: [ applier ])
    release << true

    assert_equal :updated, Timeout.timeout(30) { lesson_writer.value }
    apply_result = Timeout.timeout(30) { applier.value }

    assert_instance_of LearningSkipDateBatchService::StalePreviewError, apply_result,
      "apply must refuse with StalePreviewError after concurrent lesson edit commits"
    assert_equal 0, LearningSkipDate.where(school_id: @school.id).count,
      "stale refusal must write zero skip dates"
    assert_equal 0, CohortLearningDateAdjustment.where(school_id: @school.id).count,
      "stale refusal must write zero adjustments for both cohorts"
  end

  test "two-cohort apply holds shared lesson lock across fingerprint verification so concurrent lesson edit cannot commit before publish" do
    add_payload = [ { "skip_on" => @future_monday.iso8601, "label" => "Holiday" } ]

    context = SchoolContext.resolve(user: @admin, selector: @slug)
    preview = LearningSkipDateBatchService.new(context: context).preview(add: add_payload)

    after_fingerprint = Queue.new
    release_apply = Queue.new

    applier = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do |connection|
        apply_context = SchoolContext.resolve(user: @admin, selector: @slug)
        service = LearningSkipDateBatchService.new(context: apply_context)
        service.define_singleton_method(:compute_fingerprint) do |**kwargs|
          fp = super(**kwargs)
          after_fingerprint << connection.select_value("SELECT pg_backend_pid()").to_i
          release_apply.pop
          fp
        end

        School.find(@school.id).with_lock("FOR NO KEY UPDATE") do
          service.apply!(
            add: add_payload,
            fingerprint: preview[:fingerprint],
            cutoff_date: preview[:cutoff_date],
            actor: @admin
          )
        end
      end
      :applied
    end
    @threads << applier
    applier_pid = Timeout.timeout(10) { after_fingerprint.pop }

    lesson_writer = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        lesson = Lesson.find(@lesson1.id)
        lesson.with_lock do
          lesson.update!(release_day: 2)
        end
      end
      :updated
    end
    @threads << lesson_writer

    # Lesson writer must block on apply's lesson lock instead of committing between fingerprint and publish.
    wait_for_lock_waiters(applier_pid, workers: [ lesson_writer ])
    release_apply << true

    assert_equal :applied, Timeout.timeout(30) { applier.value }
    assert_equal :updated, Timeout.timeout(30) { lesson_writer.value }
    assert_equal 1, LearningSkipDate.where(school_id: @school.id).count
    assert_equal 2, @lesson1.reload.release_day
  end

  test "apply holds module lock across fingerprint verification so concurrent lesson insert into a new slot cannot slip through" do
    add_payload = [ { "skip_on" => @future_monday.iso8601, "label" => "Holiday" } ]

    context = SchoolContext.resolve(user: @admin, selector: @slug)
    preview = LearningSkipDateBatchService.new(context: context).preview(add: add_payload)

    after_fingerprint = Queue.new
    release_apply = Queue.new

    applier = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do |connection|
        apply_context = SchoolContext.resolve(user: @admin, selector: @slug)
        service = LearningSkipDateBatchService.new(context: apply_context)
        service.define_singleton_method(:compute_fingerprint) do |**kwargs|
          fp = super(**kwargs)
          after_fingerprint << connection.select_value("SELECT pg_backend_pid()").to_i
          release_apply.pop
          fp
        end

        School.find(@school.id).with_lock("FOR NO KEY UPDATE") do
          service.apply!(
            add: add_payload,
            fingerprint: preview[:fingerprint],
            cutoff_date: preview[:cutoff_date],
            actor: @admin
          )
        end
      end
      :applied
    end
    @threads << applier
    applier_pid = Timeout.timeout(10) { after_fingerprint.pop }

    # Mirrors LessonsController#create inserting a published lesson into a brand-new slot (release_day 2).
    lesson_creator = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        mod = CurriculumModule.find(@mod.id)
        mod.all_lessons.create!(
          title: "Inserted Slot",
          position: 0,
          release_day: 2,
          published: true
        )
      end
      :created
    end
    @threads << lesson_creator

    wait_for_lock_waiters(applier_pid, workers: [ lesson_creator ])
    release_apply << true

    assert_equal :applied, Timeout.timeout(30) { applier.value }
    assert_equal :created, Timeout.timeout(30) { lesson_creator.value }
    assert_equal 1, LearningSkipDate.where(school_id: @school.id).count
    assert Lesson.where(module_id: @mod.id, release_day: 2).exists?
  end

  test "apply waits on concurrent lesson insert lock and refuses as stale with zero writes" do
    add_payload = [ { "skip_on" => @future_monday.iso8601, "label" => "Holiday" } ]

    context = SchoolContext.resolve(user: @admin, selector: @slug)
    preview = LearningSkipDateBatchService.new(context: context).preview(add: add_payload)

    holding = Queue.new
    release = Queue.new

    lesson_creator = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do |connection|
        ApplicationRecord.transaction do
          mod = CurriculumModule.find(@mod.id)
          mod.all_lessons.create!(
            title: "Inserted Slot Before Apply",
            position: 0,
            release_day: 2,
            published: true
          )
          holding << connection.select_value("SELECT pg_backend_pid()").to_i
          release.pop
        end
      end
      :created
    end
    @threads << lesson_creator
    holder_pid = Timeout.timeout(10) { holding.pop }

    applier = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        apply_context = SchoolContext.resolve(user: @admin, selector: @slug)
        begin
          School.find(@school.id).with_lock("FOR NO KEY UPDATE") do
            LearningSkipDateBatchService.new(context: apply_context).apply!(
              add: add_payload,
              fingerprint: preview[:fingerprint],
              cutoff_date: preview[:cutoff_date],
              actor: @admin
            )
          end
          :applied
        rescue LearningSkipDateBatchService::StalePreviewError => e
          e
        end
      end
    end
    @threads << applier

    wait_for_lock_waiters(holder_pid, workers: [ applier ])
    release << true

    assert_equal :created, Timeout.timeout(30) { lesson_creator.value }
    apply_result = Timeout.timeout(30) { applier.value }

    assert_instance_of LearningSkipDateBatchService::StalePreviewError, apply_result
    assert_equal 0, LearningSkipDate.where(school_id: @school.id).count
    assert_equal 0, CohortLearningDateAdjustment.where(school_id: @school.id).count
    slot_days = apply_result.preview[:cohorts].first[:modules].first[:slots].map { |s| s[:release_day] }
    assert_includes slot_days, 2, "fresh preview in stale response must include the newly inserted slot"
  end

  test "apply holds cohort lock across fingerprint verification so concurrent CohortModuleSchedule insert cannot slip through" do
    cohort_c = Cohort.create!(
      curriculum: @curriculum, school_id: @school.id, name: "Cohort C",
      start_date: @future_monday, end_date: @future_monday + 45,
      status: :upcoming, course_delivery: "program"
    )
    add_payload = [ { "skip_on" => @future_monday.iso8601, "label" => "Holiday" } ]

    context = SchoolContext.resolve(user: @admin, selector: @slug)
    preview = LearningSkipDateBatchService.new(context: context).preview(add: add_payload)

    after_fingerprint = Queue.new
    release_apply = Queue.new

    applier = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do |connection|
        apply_context = SchoolContext.resolve(user: @admin, selector: @slug)
        service = LearningSkipDateBatchService.new(context: apply_context)
        service.define_singleton_method(:compute_fingerprint) do |**kwargs|
          fp = super(**kwargs)
          after_fingerprint << connection.select_value("SELECT pg_backend_pid()").to_i
          release_apply.pop
          fp
        end

        School.find(@school.id).with_lock("FOR NO KEY UPDATE") do
          service.apply!(
            add: add_payload,
            fingerprint: preview[:fingerprint],
            cutoff_date: preview[:cutoff_date],
            actor: @admin
          )
        end
      end
      :applied
    end
    @threads << applier
    applier_pid = Timeout.timeout(10) { after_fingerprint.pop }

    schedule_creator = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        CohortModuleSchedule.create!(
          cohort_id: cohort_c.id,
          module_id: @mod.id,
          start_date: @future_monday + 7,
          school_id: @school.id,
          curriculum_id: @curriculum.id
        )
      end
      :created
    end
    @threads << schedule_creator

    wait_for_lock_waiters(applier_pid, workers: [ schedule_creator ])
    release_apply << true

    assert_equal :applied, Timeout.timeout(30) { applier.value }
    assert_equal :created, Timeout.timeout(30) { schedule_creator.value }
  end

  test "apply with Rails query caching enabled refuses as stale after a concurrent curriculum copy instead of writing old-curriculum adjustments" do
    add_payload = [ { "skip_on" => @future_monday.iso8601, "label" => "Holiday" } ]

    context = SchoolContext.resolve(user: @admin, selector: @slug)
    preview = LearningSkipDateBatchService.new(context: context).preview(cohort_id: @cohort_a.id, add: add_payload)

    cohort_read = Queue.new
    copy_done = Queue.new

    applier = Thread.new do
      my_thread = Thread.current
      paused_once = false
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        ActiveRecord::Base.cache do
          apply_context = SchoolContext.resolve(user: @admin, selector: @slug)
          # Mirror an HTTP request where the cohort row is read under Rails QueryCache before locks are taken.
          apply_context.cohorts.find(@cohort_a.id)

          callback = lambda do |*, payload|
            next unless Thread.current == my_thread
            next if paused_once
            sql = payload[:sql].to_s
            next unless sql.include?('FROM "cohorts"') && !sql.include?("FOR NO KEY UPDATE") && !sql.include?("DISTINCT")

            paused_once = true
            cohort_read << true
            copy_done.pop
          end

          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            begin
              LearningSkipDateBatchService.new(context: apply_context).apply!(
                cohort_id: @cohort_a.id,
                add: add_payload,
                fingerprint: preview[:fingerprint],
                cutoff_date: preview[:cutoff_date],
                actor: @admin
              ) { |&attempt| School.find(@school.id).with_lock("FOR NO KEY UPDATE", &attempt) }
              :applied
            rescue LearningSkipDateBatchService::StalePreviewError => e
              e
            end
          end
        end
      end
    end
    @threads << applier

    Timeout.timeout(10) { cohort_read.pop }

    copy_result = nil
    copier = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        copy_context = SchoolContext.resolve(user: @admin, selector: @slug)
        copy_result = CurriculumCopyForCohort.new(
          cohort: Cohort.find(@cohort_a.id),
          user: @admin,
          source_curriculum_id: @curriculum.id,
          context: copy_context
        ).copy!
      end
      :copied
    end
    @threads << copier

    assert_equal :copied, Timeout.timeout(30) { copier.value }
    copy_done << true

    apply_result = Timeout.timeout(30) { applier.value }
    assert_instance_of LearningSkipDateBatchService::StalePreviewError, apply_result,
      "apply must refuse with StalePreviewError when curriculum copy commits under query caching"
    assert_equal 0, LearningSkipDate.where(school_id: @school.id).count
    assert_equal 0, CohortLearningDateAdjustment.where(school_id: @school.id).count

    fresh_lesson_ids = apply_result.preview[:cohorts].sole[:modules].sole[:lessons].map { |l| l[:lesson_id] }.sort
    copied_lesson_ids = copy_result.lesson_ids.values.map(&:to_i).sort
    assert_equal copied_lesson_ids, fresh_lesson_ids,
      "fresh preview must reference the copied curriculum's lessons, not the old curriculum's"
  end

  test "apply restarts lock acquisition without deadlocking when CurriculumCopyForCohort moves a cohort onto a new curriculum" do
    add_payload = [ { "skip_on" => @future_monday.iso8601, "label" => "Holiday" } ]

    context = SchoolContext.resolve(user: @admin, selector: @slug)
    preview = LearningSkipDateBatchService.new(context: context).preview(add: add_payload)

    after_initial_curricula = Queue.new
    release_for_locks = Queue.new
    applier_holds_cohorts = Queue.new
    release_after_cohorts = Queue.new

    applier = Thread.new do
      my_thread = Thread.current
      paused_initial = false
      paused_cohorts = false
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do |connection|
        apply_context = SchoolContext.resolve(user: @admin, selector: @slug)
        callback = lambda do |*, payload|
          next unless Thread.current == my_thread
          sql = payload[:sql].to_s
          if !paused_initial && sql.include?("DISTINCT") && sql.include?('"curriculum_id"') && sql.include?('FROM "cohorts"')
            paused_initial = true
            after_initial_curricula << true
            release_for_locks.pop
          elsif paused_initial && !paused_cohorts && sql.include?('FROM "cohorts"') && sql.include?("FOR NO KEY UPDATE")
            paused_cohorts = true
            applier_holds_cohorts << connection.select_value("SELECT pg_backend_pid()").to_i
            release_after_cohorts.pop
          end
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          begin
            LearningSkipDateBatchService.new(context: apply_context).apply!(
              add: add_payload,
              fingerprint: preview[:fingerprint],
              cutoff_date: preview[:cutoff_date],
              actor: @admin
            ) { |&attempt| School.find(@school.id).with_lock("FOR NO KEY UPDATE", &attempt) }
            :applied
          rescue LearningSkipDateBatchService::StalePreviewError => e
            e
          end
        end
      end
    end
    @threads << applier

    Timeout.timeout(10) { after_initial_curricula.pop }

    # Copy #1 moves @cohort_b off @curriculum onto its own curriculum (c2),
    # then share c2 with another cohort so copy #2 can lock c2 FOR UPDATE and
    # request @cohort_b FOR NO KEY UPDATE.
    c2_id = nil
    ActiveRecord::Base.with_connection do
      copy_context = SchoolContext.resolve(user: @admin, selector: @slug)
      first_copy = CurriculumCopyForCohort.new(
        cohort: Cohort.find(@cohort_b.id),
        user: @admin,
        source_curriculum_id: @curriculum.id,
        context: copy_context
      ).copy!
      c2_id = first_copy.copy.copy_curriculum_id
      Cohort.create!(
        curriculum_id: c2_id, school_id: @school.id, name: "Cohort B2",
        start_date: @future_monday, end_date: @future_monday + 45,
        status: :upcoming, course_delivery: "program"
      )
    end

    copier_holds_c2 = Queue.new
    release_copier = Queue.new

    copier = Thread.new do
      my_thread = Thread.current
      paused_c2 = false
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        copy_context = SchoolContext.resolve(user: @admin, selector: @slug)
        callback = lambda do |*, payload|
          next unless Thread.current == my_thread
          next if paused_c2
          sql = payload[:sql].to_s
          next unless sql.include?('FROM "curricula"') && sql.include?("FOR UPDATE")

          paused_c2 = true
          copier_holds_c2 << true
          release_copier.pop
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          CurriculumCopyForCohort.new(
            cohort: Cohort.find(@cohort_b.id),
            user: @admin,
            source_curriculum_id: c2_id,
            context: copy_context
          ).copy!
        end
      end
      :copied
    end
    @threads << copier

    Timeout.timeout(10) { copier_holds_c2.pop }

    # Let applier lock C1 FOR SHARE and lock cohorts (@cohort_a, @cohort_b, Cohort B2) FOR NO KEY UPDATE.
    release_for_locks << true
    applier_pid = Timeout.timeout(10) { applier_holds_cohorts.pop }

    # Now let copier request @cohort_b FOR NO KEY UPDATE while holding C2 FOR UPDATE.
    release_copier << true
    wait_for_lock_waiters(applier_pid, workers: [ copier ])

    # Release applier: without restart-from-scratch it requests C2 FOR SHARE while holding @cohort_b -> deadlock.
    release_after_cohorts << true

    assert_equal :copied, Timeout.timeout(30) { copier.value },
      "CurriculumCopyForCohort must finish cleanly without deadlocking against apply"
    apply_result = Timeout.timeout(30) { applier.value }
    assert_instance_of LearningSkipDateBatchService::StalePreviewError, apply_result,
      "apply must restart lock acquisition cleanly and refuse the stale preview with zero writes"
    assert_equal 0, LearningSkipDate.where(school_id: @school.id).count
    assert_equal 0, CohortLearningDateAdjustment.where(school_id: @school.id).count
    assert_not_equal c2_id, @cohort_b.reload.curriculum_id
  end

  test "apply aborts cleanly with BusyError after MAX_LOCK_ATTEMPTS when cohorts keep switching curricula" do
    add_payload = [ { "skip_on" => @future_monday.iso8601, "label" => "Holiday" } ]

    context = SchoolContext.resolve(user: @admin, selector: @slug)
    preview = LearningSkipDateBatchService.new(context: context).preview(cohort_id: @cohort_a.id, add: add_payload)

    attempts = 0
    attempt_ready = Queue.new
    release_attempt = Queue.new

    applier = Thread.new do
      my_thread = Thread.current
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        apply_context = SchoolContext.resolve(user: @admin, selector: @slug)
        callback = lambda do |*, payload|
          next unless Thread.current == my_thread
          sql = payload[:sql].to_s
          next unless sql.include?("DISTINCT") && sql.include?('"curriculum_id"') && sql.include?('FROM "cohorts"')

          attempts += 1
          attempt_ready << attempts
          release_attempt.pop
        end

        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
          begin
            LearningSkipDateBatchService.new(context: apply_context).apply!(
              cohort_id: @cohort_a.id,
              add: add_payload,
              fingerprint: preview[:fingerprint],
              cutoff_date: preview[:cutoff_date],
              actor: @admin
            ) { |&attempt| School.find(@school.id).with_lock("FOR NO KEY UPDATE", &attempt) }
            :applied
          rescue LearningSkipDateBatchService::BusyError => e
            e
          end
        end
      end
    end
    @threads << applier

    # On each attempt, move @cohort_a to a newly created curriculum before apply locks the cohort.
    LearningSkipDateBatchService::MAX_LOCK_ATTEMPTS.times do |idx|
      seen_attempt = Timeout.timeout(10) { attempt_ready.pop }
      assert_equal idx + 1, seen_attempt

      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        next_curriculum = Curriculum.create!(name: "Moved Core #{idx} #{@slug}", school_id: @school.id)
        CohortModuleSchedule.where(cohort_id: @cohort_a.id).delete_all
        Cohort.where(id: @cohort_a.id).update_all(curriculum_id: next_curriculum.id)
      end

      release_attempt << true
    end

    apply_result = Timeout.timeout(30) { applier.value }
    assert_instance_of LearningSkipDateBatchService::BusyError, apply_result
    assert_equal "busy", apply_result.code
    assert_equal :conflict, apply_result.status
    assert_equal LearningSkipDateBatchService::MAX_LOCK_ATTEMPTS, attempts
    assert_equal 0, LearningSkipDate.where(school_id: @school.id).count
    assert_equal 0, CohortLearningDateAdjustment.where(school_id: @school.id).count
  end

  test "legacy create_exercise with hosted video key takes storage lock before module lock and does not deadlock with LessonDuplicate" do
    original_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    original_configured = S3Service.method(:configured?)
    original_exists = S3Service.method(:object_exists?)
    original_clerk_verify = ClerkAuth.method(:verify)

    legacy_admin = nil
    legacy_curriculum = nil
    legacy_mod = nil
    source_lesson = nil
    shared_key = "content_videos/#{SecureRandom.uuid}/shared_lock_order.mp4"

    begin
      ENV["ACTIVE_SCHOOL_SLUGS"] = ""
      S3Service.define_singleton_method(:configured?) { true }
      S3Service.define_singleton_method(:object_exists?) { |key| key == shared_key }
      legacy_admin = User.create!(
        clerk_id: "sr_legacy_admin_#{@slug}",
        email: "sr-legacy-admin-#{@slug}@example.invalid",
        role: :admin
      )
      ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => legacy_admin.clerk_id, "email" => legacy_admin.email } }

      legacy_curriculum = Curriculum.create!(name: "Legacy Lock Order #{@slug}")
      legacy_mod = CurriculumModule.create!(
        curriculum: legacy_curriculum, name: "Legacy Module",
        position: 0, day_offset: 0, schedule_days: "weekdays"
      )
      source_lesson = Lesson.create!(
        curriculum_module: legacy_mod, title: "Source Video Lesson",
        position: 0, release_day: 0, published: true
      )
      source_lesson.content_blocks.create!(
        block_type: :video, position: 0, title: "Demo Video",
        s3_video_key: shared_key, s3_video_content_type: "video/mp4", s3_video_size: 1024
      )

      duplicator_holds_key = Queue.new
      release_duplicator = Queue.new

      # Thread 1: LessonDuplicate takes storage advisory lock first, then pauses before locking CurriculumModule.
      duplicator = Thread.new do
        my_thread = Thread.current
        paused = false
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do |connection|
          callback = lambda do |*, payload|
            next unless Thread.current == my_thread
            next if paused
            sql = payload[:sql].to_s
            next unless sql.include?("pg_advisory_xact_lock")

            paused = true
            duplicator_holds_key << connection.select_value("SELECT pg_backend_pid()").to_i
            release_duplicator.pop
          end

          ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
            LessonDuplicate.new(lesson: Lesson.find(source_lesson.id), user: legacy_admin, context: nil).duplicate!
          end
        end
      end
      @threads << duplicator
      dup_pid = Timeout.timeout(10) { duplicator_holds_key.pop }

      # Thread 2: Legacy LessonsController#create_exercise referencing the same S3 key in the same module.
      # Without verifying/locking the key before inserting the lesson, this acquires CurriculumModule FOR NO KEY UPDATE
      # first and then waits on duplicator's advisory lock, deadlocking when duplicator requests CurriculumModule.
      exercise_creator = Thread.new do
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
          session = ActionDispatch::Integration::Session.new(Rails.application)
          session.post(
            "/api/v1/modules/#{legacy_mod.id}/exercises",
            params: {
              title: "Concurrent Video Exercise",
              release_day: 1,
              instructions: "Complete the lab.",
              submission_type: "manual_complete",
              s3_video_key: shared_key,
              s3_video_content_type: "video/mp4",
              s3_video_size: 1024
            },
            headers: { "Authorization" => "Bearer legacy_lock_test" },
            as: :json
          )
          { status: session.response.status, body: session.response.parsed_body }
        end
      end
      @threads << exercise_creator

      wait_for_lock_waiters(dup_pid, workers: [ exercise_creator ])
      release_duplicator << true

      duplicated_lesson = Timeout.timeout(30) { duplicator.value }
      exercise_result = Timeout.timeout(30) { exercise_creator.value }

      assert_instance_of Lesson, duplicated_lesson,
        "LessonDuplicate must complete without deadlocking against create_exercise"
      assert_equal 201, exercise_result[:status],
        "legacy create_exercise must complete cleanly (got #{exercise_result.inspect})"
      created_blocks = exercise_result.dig(:body, "lesson", "content_blocks")
      assert created_blocks.any? { |b| b["s3_video_key"] == shared_key }
    ensure
      finish_test_threads(@threads)
      ENV["ACTIVE_SCHOOL_SLUGS"] = original_slugs
      S3Service.define_singleton_method(:configured?, original_configured)
      S3Service.define_singleton_method(:object_exists?, original_exists)
      ClerkAuth.define_singleton_method(:verify, original_clerk_verify)
      if legacy_mod
        lesson_ids = Lesson.where(module_id: legacy_mod.id).pluck(:id)
        ContentBlock.where(lesson_id: lesson_ids).delete_all
        Lesson.where(id: lesson_ids).delete_all
        CurriculumModule.where(id: legacy_mod.id).delete_all
      end
      Curriculum.where(id: legacy_curriculum&.id).delete_all
      delete_test_users(legacy_admin)
    end
  end

  test "direct CohortModuleSchedule creation locks cohort before paused enrollment capture without deadlocking" do
    mod2 = CurriculumModule.create!(
      curriculum: @curriculum, school_id: @school.id, name: "Second Module",
      position: 1, day_offset: 7, schedule_days: "weekdays"
    )
    @paused_student = User.create!(
      clerk_id: "sr_paused_#{@slug}", email: "sr-paused-#{@slug}@example.invalid", role: :student
    )
    @school.school_memberships.create!(user: @paused_student, role: :student, state: :active)
    paused_enrollment = Enrollment.create!(
      user: @paused_student, cohort: @cohort_a,
      school_id: @school.id, curriculum_id: @curriculum.id, status: :active
    )
    # Simulate a pre-rollout paused enrollment whose paused_lesson_ids needs capture on schedule create.
    paused_enrollment.update_columns(
      status: Enrollment.statuses.fetch("paused"),
      paused_at: Time.current,
      paused_lesson_ids: nil,
      paused_library_cutoff_at: nil
    )

    holding_cohort = Queue.new
    release_holder = Queue.new

    # Thread 1 mirrors CurriculumCopyForCohort#lock!: Cohort FOR NO KEY UPDATE -> Enrollment FOR NO KEY UPDATE.
    cohort_holder = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do |connection|
        ApplicationRecord.transaction do
          Cohort.where(id: @cohort_a.id).lock("FOR NO KEY UPDATE").pick(:id)
          holding_cohort << connection.select_value("SELECT pg_backend_pid()").to_i
          release_holder.pop
          Enrollment.where(id: paused_enrollment.id).lock("FOR NO KEY UPDATE").pick(:id)
        end
      end
      :locked_both
    end
    @threads << cohort_holder
    holder_pid = Timeout.timeout(10) { holding_cohort.pop }

    # Thread 2 creates CohortModuleSchedule directly. Without locking Cohort before
    # preserve_missing_paused_libraries runs, it locks paused_enrollment FOR UPDATE in before_save
    # and then waits on @cohort_a FOR NO KEY UPDATE in before_create -> deadlock.
    schedule_creator = Thread.new do
      ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
        CohortModuleSchedule.create!(
          cohort: Cohort.find(@cohort_a.id),
          curriculum_module: CurriculumModule.find(mod2.id),
          start_date: @future_monday,
          school_id: @school.id,
          curriculum_id: @curriculum.id
        )
      end
    end
    @threads << schedule_creator

    wait_for_lock_waiters(holder_pid, workers: [ schedule_creator ])
    release_holder << true

    assert_equal :locked_both, Timeout.timeout(30) { cohort_holder.value }
    created_schedule = Timeout.timeout(30) { schedule_creator.value }
    assert_instance_of CohortModuleSchedule, created_schedule
    assert created_schedule.persisted?
    assert_not_nil paused_enrollment.reload.paused_lesson_ids,
      "paused enrollment library must still be captured during CohortModuleSchedule creation"
  end
end
