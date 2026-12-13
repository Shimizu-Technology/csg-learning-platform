require "test_helper"
require "minitest/mock"
require_relative "../support/non_transactional_test_cleanup"
require_relative "../support/row_lock_race_helpers"

# LearningSkipDateBatchService#apply! locks the actor's users row FOR SHARE at
# L4 (after L1 School, L2 SchoolSetting, L3 Curricula and before L6 Cohorts) and
# refuses an actor whose account deletion has completed, so a completed deletion
# can never be followed by a new learning_skip_dates.created_by_id reference.
class LearningSkipDatesActorDeletionTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  RACE_LOCK_TIMEOUT = "5s".freeze
  LOCK_FAILURES = [
    PG::TRDeadlockDetected,
    PG::LockNotAvailable,
    ActiveRecord::Deadlocked,
    ActiveRecord::LockWaitTimeout
  ].freeze

  # With prepared statements off (the transaction-pooler CI mode), binds arrive as literals.
  def self.binds(sql) = sql.gsub(/\$\d+|(?<=[=(,\s])\d+(?=[),\s]|\z)/, "?")

  setup do
    @threads = []
    @users = []
    @schools = []
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @prefix = "skipactor#{SecureRandom.hex(3)}"

    @created_csg = School.csg.nil?
    if @created_csg
      School.create!(id: School::CSG_ID, slug: School::CSG_SLUG, name: School::CSG_NAME, time_zone: "America/Chicago")
    end

    @school = create_school("main")
    @admin = create_person("admin", :admin)
    @backup = create_person("backup", :admin)
    @student = create_person("student", :student)

    school_today = LearningCalendar.today(school_id: @school.id)
    days_until_monday = ((1 - school_today.wday) % 7) + 14
    @future_monday = school_today + days_until_monday

    @curriculum = Curriculum.create!(name: "Core #{@prefix}", school_id: @school.id)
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
    @cohort = Cohort.create!(
      curriculum: @curriculum, school_id: @school.id, name: "Cohort A",
      start_date: @future_monday, end_date: @future_monday + 45,
      status: :upcoming, course_delivery: "program"
    )
    CohortModuleSchedule.create!(
      cohort: @cohort, curriculum_module: @mod, start_date: @future_monday,
      school_id: @school.id, curriculum_id: @curriculum.id
    )
    @enrollment = Enrollment.create!(
      user: @student, cohort: @cohort, school_id: @school.id, curriculum_id: @curriculum.id
    )
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
    finish_test_threads(@threads)
    @schools.each do |school|
      school_id = school.id
      [
        CohortEmailAttentionItem,
        CohortEmailRecipientDelivery,
        CohortEmailOccurrence,
        CohortEmailScheduleRevision,
        CohortEmailDispatchControl,
        CohortEmailTriggerEvent,
        CohortEmailRoleAssignment,
        CohortEmailConfiguration,
        CohortEmailTemplateVersion,
        CohortLearningDateAdjustment,
        LearningSkipDate,
        CohortModuleSubmissionWindow,
        CohortModuleSchedule,
        Enrollment,
        Cohort,
        Lesson,
        CurriculumModule,
        Curriculum,
        SchoolSetting,
        SchoolAuditEvent,
        SchoolMembership
      ].each { |model| model.where(school_id: school_id).delete_all }
      School.where(id: school_id).delete_all
    end
    user_ids = @users.map(&:id)
    DataDeletionRequest.where(user_id: user_ids).delete_all
    DataDeletionRequest.where(resolved_by_id: user_ids).delete_all
    CalendarSubscription.where(user_id: user_ids).delete_all
    delete_test_users(*@users)
    if @created_csg
      SchoolAuditEvent.where(school_id: School::CSG_ID).delete_all
      School.where(id: School::CSG_ID).delete_all
    end
  end

  test "apply locks School, SchoolSetting, Curricula (L3), actor User FOR SHARE (L4), then Cohorts (L6) and Enrollments" do
    add = [ { skip_on: @future_monday.iso8601, label: "Holiday" } ]
    preview = preview_via_http(@admin, add:)

    statements = capture_sql do
      status, body = patch_apply(@admin, add:, fingerprint: preview["fingerprint"], cutoff_date: preview["cutoff_date"])
      assert_equal 200, status, body.inspect
    end

    assert_empty statements.grep(/FROM "users".*FOR UPDATE/), "warm ClerkIdentity must not lock users FOR UPDATE during apply"

    order = [
      /\ASELECT "schools"\.\* FROM "schools" WHERE "schools"\."id" = \? LIMIT \? FOR NO KEY UPDATE\z/,
      /\ASELECT "school_settings"\.\* FROM "school_settings" WHERE "school_settings"\."id" = \? LIMIT \? FOR UPDATE\z/,
      /FROM "curricula" .*ORDER BY "curricula"\."id" ASC FOR SHARE\z/,
      /\ASELECT "users"\.\* FROM "users" WHERE "users"\."id" = \? LIMIT \? FOR SHARE\z/,
      /FROM "cohorts" .*ORDER BY "cohorts"\."id" ASC FOR NO KEY UPDATE\z/,
      /FROM "enrollments" .*ORDER BY "enrollments"\."id" ASC FOR NO KEY UPDATE\z/,
      /\AINSERT INTO "learning_skip_dates"/
    ].map { |pattern| statements.index { |sql| sql.match?(pattern) } }

    assert order.all?, statements.grep(/FOR |INSERT INTO "learning_skip_dates"/).inspect
    assert_equal order.sort, order, "lock acquisition must strictly follow L1 -> L2 -> L3 -> L4 -> L6 -> L6b -> insert"

    skip_date = LearningSkipDate.find_by!(school_id: @school.id, skip_on: @future_monday)
    assert_equal @admin.id, skip_date.created_by_id
    assert CohortLearningDateAdjustment.exists?(school_id: @school.id, cohort_id: @cohort.id)
  end

  test "an admin whose deletion completed cannot add or remove skip dates while their membership stays active, and another admin still can" do
    existing = LearningSkipDate.create!(
      school: @school, cohort: @cohort, skip_on: @future_monday + 7, label: "Existing", created_by: @backup
    )
    add = [ { skip_on: @future_monday.iso8601, label: "Blocked Holiday" } ]
    add_preview = preview_via_service(@admin, add:)
    remove_preview = preview_via_service(@admin, cohort_id: @cohort.id, remove_ids: [ existing.id ])

    complete(open_request(@admin), operator: @backup)
    assert SchoolMembership.find_by!(school: @school, user: @admin).active?

    add_status, add_body = patch_apply(
      @admin, add:, fingerprint: add_preview[:fingerprint], cutoff_date: add_preview[:cutoff_date]
    )
    assert_equal 403, add_status, add_body.inspect
    refute LearningSkipDate.exists?(school_id: @school.id, skip_on: @future_monday)
    assert_empty LearningSkipDate.where(created_by_id: @admin.id)
    assert_empty CohortLearningDateAdjustment.where(school_id: @school.id)

    remove_status, remove_body = patch_apply(
      @admin,
      cohort_id: @cohort.id,
      remove_ids: [ existing.id ],
      fingerprint: remove_preview[:fingerprint],
      cutoff_date: remove_preview[:cutoff_date]
    )
    assert_equal 403, remove_status, remove_body.inspect
    assert LearningSkipDate.exists?(id: existing.id)

    # Direct service call is also refused, even in a school with zero cohorts.
    empty_school = create_school("empty")
    empty_school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    empty_ctx = SchoolContext.resolve(user: @admin, selector: empty_school.slug)
    empty_service = LearningSkipDateBatchService.new(context: empty_ctx)
    empty_preview = empty_service.preview(add:)
    assert_raises(SchoolContext::Denied) do
      empty_service.apply!(add:, fingerprint: empty_preview[:fingerprint], cutoff_date: empty_preview[:cutoff_date], actor: @admin)
    end
    assert_empty LearningSkipDate.where(school_id: empty_school.id)

    # A current admin without a completed deletion can still apply skip dates.
    backup_preview = preview_via_service(@backup, add:)
    backup_status, backup_body = patch_apply(
      @backup, add:, fingerprint: backup_preview[:fingerprint], cutoff_date: backup_preview[:cutoff_date]
    )
    assert_equal 200, backup_status, backup_body.inspect
    created = LearningSkipDate.find_by!(school_id: @school.id, skip_on: @future_monday)
    assert_equal @backup.id, created.created_by_id
  end

  test "pending, processing, and declined deletion requests keep apply working, archived actors are refused, and later completion scrubs created_by_id" do
    request = DataDeletionRequest.create!(user: @admin, status: :pending)

    [
      [ :pending, @future_monday, "Pending OK" ],
      [ :processing, @future_monday + 1, "Processing OK" ],
      [ :declined, @future_monday + 2, "Declined OK" ]
    ].each do |status, date, label|
      if status == :processing
        request.update!(status: :processing)
      elsif status == :declined
        request.update!(status: :declined, resolved_by: @backup, resolved_at: Time.current, retention_note: "Synthetic decline")
      end

      add = [ { skip_on: date.iso8601, label: } ]
      preview = preview_via_service(@admin, cohort_id: @cohort.id, add:)
      http_status, body = patch_apply(
        @admin, cohort_id: @cohort.id, add:, fingerprint: preview[:fingerprint], cutoff_date: preview[:cutoff_date]
      )
      assert_equal 200, http_status, "#{status}: #{body.inspect}"
      row = LearningSkipDate.find_by!(school_id: @school.id, cohort_id: @cohort.id, skip_on: date)
      assert_equal @admin.id, row.created_by_id, status
    end

    # Completing a subsequent deletion scrubs attribution while preserving skip dates and adjustments.
    complete(open_request(@admin), operator: @backup)
    rows = LearningSkipDate.where(school_id: @school.id, cohort_id: @cohort.id).order(:skip_on).to_a
    assert_equal 3, rows.size
    assert_equal [ nil, nil, nil ], rows.map(&:created_by_id)
    assert CohortLearningDateAdjustment.exists?(school_id: @school.id, cohort_id: @cohort.id)

    # An archived actor is also refused directly by the service.
    archived_admin = create_person("archived-admin", :admin)
    archived_ctx = SchoolContext.resolve(user: archived_admin, selector: @school.slug)
    archived_service = LearningSkipDateBatchService.new(context: archived_ctx)
    add = [ { skip_on: (@future_monday + 3).iso8601, label: "Archived" } ]
    archived_preview = archived_service.preview(cohort_id: @cohort.id, add:)
    archived_admin.update!(archived_at: Time.current)
    assert_raises(SchoolContext::Denied) do
      archived_service.apply!(
        cohort_id: @cohort.id, add:,
        fingerprint: archived_preview[:fingerprint], cutoff_date: archived_preview[:cutoff_date],
        actor: archived_admin
      )
    end
    refute LearningSkipDate.exists?(school_id: @school.id, skip_on: @future_monday + 3)
  end

  def test_skip_date_apply_and_actor_deletion_completion_race_in_both_orders
    lock_errors = Queue.new
    watch = lambda do |*, payload|
      error = payload[:exception_object]
      if [ error, error&.cause ].any? { |raised| LOCK_FAILURES.any? { |kind| raised.is_a?(kind) } }
        lock_errors << "#{Thread.current[:skipdate_race_role]}: #{error.class}: #{error.message.lines.first}"
      end
      pause = Thread.current[:skipdate_race_pause]
      next unless pause && payload[:sql].match?(pause.fetch(:after))

      Thread.current[:skipdate_race_pause] = nil
      pause.fetch(:paused) << true
      pause.fetch(:release).pop
    end

    ActiveSupport::Notifications.subscribed(watch, "sql.active_record") do
      %i[cohort_scoped school_wide].product(%i[completion_first apply_first]).each_with_index do |(scope_kind, order), idx|
        label = "#{scope_kind}/#{order}"
        tag = "#{scope_kind}-#{order}".tr("_", "-")

        # Alternate operator vs actor ID order so both L4 ascending sort orders are exercised.
        operator, actor = if idx.even?
          [ create_person("op-#{tag}", :admin), create_person("act-#{tag}", :admin) ]
        else
          create_person("act-#{tag}", :admin).then { |created| [ create_person("op-#{tag}", :admin), created ] }
        end

        # Give the actor an active schedule revision and an existing skip date on @cohort so
        # DeletionHandler.complete! must lock @cohort (L6), insert a CohortEmailAttentionItem
        # (taking FOR KEY SHARE on schools), and scrub learning_skip_dates.
        existing_date = @future_monday + 14 + idx
        target_date = @future_monday + idx
        LearningSkipDate.create!(
          school: @school, cohort: @cohort, skip_on: existing_date, label: "Prior #{idx}", created_by: actor
        )
        CohortEmailScheduleRevision.create!(
          school_id: @school.id, cohort: @cohort, revision: idx + 1, draft_fingerprint: "a" * 64,
          activation_version: 1, approved_at: Time.current, approval_seq: idx + 1,
          epoch_first_approval_seq: 1, approved_by: actor
        )
        CohortEmailAttentionItem.where(cohort: @cohort, dedupe_key: "signer_needs_reassignment:cohort").delete_all

        cohort_id = scope_kind == :cohort_scoped ? @cohort.id : nil
        add = [ { skip_on: target_date.iso8601, label: "Race #{tag}" } ]
        # Preview over HTTP first (matching real clients) so ClerkIdentity is already warm
        # and authenticate_user! takes no users lock during PATCH /api/v1/learning_skip_dates.
        preview = preview_via_http(actor, cohort_id:, add:)
        request = open_request(actor)

        completion = -> { race_transaction { complete(request, operator:) } }
        applier = lambda do
          session = open_session
          session.patch(
            "/api/v1/learning_skip_dates",
            params: {
              cohort_id: cohort_id,
              add: add,
              fingerprint: preview["fingerprint"],
              cutoff_date: preview["cutoff_date"]
            }.compact,
            headers: { "Authorization" => "Bearer #{actor.clerk_id}", "X-School-Slug" => @school.slug },
            as: :json
          )
          [ session.response.status, session.response.parsed_body ]
        end

        # Completion pauses holding L4 (users) before DeletionHandler takes L6 and inserts an attention item.
        # Apply pauses holding L1..L6 (including L4 User FOR SHARE) before inserting learning_skip_dates.
        after, first, second, first_role, second_role = if order == :completion_first
          [ /\ASELECT "data_deletion_requests"\."status" FROM/, completion, applier, "completion", "apply" ]
        else
          [ /FROM "cohorts" .*ORDER BY "cohorts"\."id" ASC FOR NO KEY UPDATE\z/, applier, completion, "apply", "completion" ]
        end
        paused, release = Queue.new, Queue.new

        ClerkAuth.stub(:verify, { "sub" => actor.clerk_id, "email" => actor.email }) do
          leader = in_thread do
            Thread.current[:skipdate_race_role] = first_role
            Thread.current[:skipdate_race_pause] = { after:, paused:, release: }
            first.call
          end
          Timeout.timeout(20) { paused.pop }

          follower = in_thread do
            Thread.current[:skipdate_race_role] = second_role
            second.call
          end
          wait_until_blocked_or_done(follower)
          assert follower.alive?, "#{label}: #{second_role} must wait on L4 User lock held by #{first_role}"
          release << true

          outcomes = [ leader, follower ].map do |thread|
            thread.join(25) ? thread.value : flunk("#{label}: worker did not finish")
          rescue StandardError => error
            error
          end

          errors = []
          errors << lock_errors.pop until lock_errors.empty?
          assert_empty errors, "#{label}: no deadlock or lock timeout"
          assert_empty outcomes.grep(Exception), label

          status, body = outcomes.fetch(order == :apply_first ? 0 : 1)
          assert_not_equal "busy", body["code"], "#{label}: apply must not hit BusyError: #{body.inspect}"
          if order == :completion_first
            assert_equal 403, status, "#{label}: refused after deletion committed: #{body.inspect}"
            refute LearningSkipDate.exists?(school_id: @school.id, skip_on: target_date),
              "#{label}: refused apply must write zero skip dates"
          else
            assert_equal 200, status, "#{label}: apply committed before deletion: #{body.inspect}"
            created = LearningSkipDate.find_by!(school_id: @school.id, skip_on: target_date)
            assert_nil created.created_by_id, "#{label}: completion scrubbed the newly inserted skip date"
            assert CohortLearningDateAdjustment.exists?(school_id: @school.id, cohort_id: @cohort.id),
              "#{label}: adjustments stay persisted after attribution scrub"
          end
        end

        assert DataDeletionRequest.find(request.id).status_completed?, label
        assert_empty LearningSkipDate.where(created_by_id: actor.id),
          "#{label}: no learning_skip_dates row may name the deleted actor"
        assert CohortEmailAttentionItem.open.exists?(cohort: @cohort, dedupe_key: "signer_needs_reassignment:cohort"),
          "#{label}: completion's attention insert succeeded cleanly alongside L1 FOR NO KEY UPDATE"
      end
    end
  end

  def test_school_wide_apply_with_no_cohorts_races_actor_deletion_in_both_orders
    lock_errors = Queue.new
    watch = lambda do |*, payload|
      error = payload[:exception_object]
      if [ error, error&.cause ].any? { |raised| LOCK_FAILURES.any? { |kind| raised.is_a?(kind) } }
        lock_errors << "#{Thread.current[:skipdate_race_role]}: #{error.class}: #{error.message.lines.first}"
      end
      pause = Thread.current[:skipdate_race_pause]
      next unless pause && payload[:sql].match?(pause.fetch(:after))

      Thread.current[:skipdate_race_pause] = nil
      pause.fetch(:paused) << true
      pause.fetch(:release).pop
    end

    ActiveSupport::Notifications.subscribed(watch, "sql.active_record") do
      %i[completion_first apply_first].each_with_index do |order, idx|
        label = "no_cohorts/#{order}"
        school = create_school("nocohort#{idx}")
        actor = create_person("nc-actor-#{idx}", :admin, school:)
        operator = create_person("nc-op-#{idx}", :admin, school:)
        target_date = @future_monday + 21 + idx
        add = [ { skip_on: target_date.iso8601, label: "Schoolwide #{idx}" } ]
        preview = preview_via_http(actor, school:, add:)
        request = open_request(actor)

        completion = -> { race_transaction { complete(request, operator:) } }
        applier = lambda do
          session = open_session
          session.patch(
            "/api/v1/learning_skip_dates",
            params: { add:, fingerprint: preview["fingerprint"], cutoff_date: preview["cutoff_date"] },
            headers: { "Authorization" => "Bearer #{actor.clerk_id}", "X-School-Slug" => school.slug },
            as: :json
          )
          [ session.response.status, session.response.parsed_body ]
        end

        # In completion_first, pause AFTER DeletionHandler's references probe (still holding L4
        # before commit): without L4 FOR SHARE, apply would commit created_by_id after the scrub probe!
        after, first, second, first_role, second_role = if order == :completion_first
          [ /FROM learning_skip_dates WHERE created_by_id =/, completion, applier, "completion", "apply" ]
        else
          [ /FROM "cohorts" .*ORDER BY "cohorts"\."id" ASC FOR NO KEY UPDATE\z/, applier, completion, "apply", "completion" ]
        end
        paused, release = Queue.new, Queue.new

        ClerkAuth.stub(:verify, { "sub" => actor.clerk_id, "email" => actor.email }) do
          leader = in_thread do
            Thread.current[:skipdate_race_role] = first_role
            Thread.current[:skipdate_race_pause] = { after:, paused:, release: }
            first.call
          end
          Timeout.timeout(20) { paused.pop }

          follower = in_thread do
            Thread.current[:skipdate_race_role] = second_role
            second.call
          end
          wait_until_blocked_or_done(follower)
          assert follower.alive?, "#{label}: #{second_role} waits on L4 even when school has zero cohorts"
          release << true

          outcomes = [ leader, follower ].map do |thread|
            thread.join(25) ? thread.value : flunk("#{label}: worker did not finish")
          rescue StandardError => error
            error
          end

          errors = []
          errors << lock_errors.pop until lock_errors.empty?
          assert_empty errors, "#{label}: no deadlock or lock timeout"
          assert_empty outcomes.grep(Exception), label

          status, body = outcomes.fetch(order == :apply_first ? 0 : 1)
          if order == :completion_first
            assert_equal 403, status, "#{label}: #{body.inspect}"
            refute LearningSkipDate.exists?(school_id: school.id, skip_on: target_date)
          else
            assert_equal 200, status, "#{label}: #{body.inspect}"
            created = LearningSkipDate.find_by!(school_id: school.id, skip_on: target_date)
            assert_nil created.created_by_id
          end
        end

        assert DataDeletionRequest.find(request.id).status_completed?, label
        assert_empty LearningSkipDate.where(created_by_id: actor.id), label
      end
    end
  end

  private

  def create_school(suffix)
    slug = "#{@prefix}-#{suffix}"
    school = School.create!(slug:, name: "Skip Actor #{slug}", time_zone: "America/Chicago")
    SchoolSetting.create!(school_id: school.id, features: { "learning_skip_dates" => true, "cohort_emails" => true })
    @schools << school
    ENV["ACTIVE_SCHOOL_SLUGS"] = @schools.map(&:slug).join(",")
    school
  end

  def create_person(suffix, role, school: @school)
    identity = "#{@prefix}-#{suffix}"
    user = User.create!(clerk_id: identity, email: "#{identity}@example.invalid", role:)
    @users << user
    school.school_memberships.create!(user:, role:, state: :active) if school
    user
  end

  def preview_via_service(user, cohort_id: nil, add: [], remove_ids: [])
    context = SchoolContext.resolve(user:, selector: @school.slug)
    LearningSkipDateBatchService.new(context:).preview(cohort_id:, add:, remove_ids:)
  end

  def preview_via_http(user, school: @school, cohort_id: nil, add: [], remove_ids: [])
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      post(
        "/api/v1/learning_skip_dates/preview",
        params: { cohort_id:, add:, remove_ids: }.compact,
        headers: { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => school.slug },
        as: :json
      )
      assert_response :ok
      response.parsed_body
    end
  end

  def patch_apply(user, cohort_id: nil, add: [], remove_ids: [], fingerprint:, cutoff_date:)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      patch(
        "/api/v1/learning_skip_dates",
        params: { cohort_id:, add:, remove_ids:, fingerprint:, cutoff_date: }.compact,
        headers: { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => @school.slug },
        as: :json
      )
      [ response.status, response.parsed_body ]
    end
  end

  def open_request(user)
    DataDeletionRequest.create!(user:).tap { |request| request.update!(status: :processing) }
  end

  def complete(request, operator:)
    DataDeletionRequest.find(request.id).update!(
      status: :completed,
      resolved_by: operator,
      resolved_at: Time.current,
      retention_note: "Synthetic deletion completed"
    )
  end

  def race_transaction(&)
    ApplicationRecord.transaction do
      ApplicationRecord.connection.execute("SET LOCAL lock_timeout = '#{RACE_LOCK_TIMEOUT}'")
      yield
    end
  end

  def capture_sql
    queries = []
    callback = lambda do |*, event|
      next if event[:name] == "SCHEMA" || event[:cached]

      queries << self.class.binds(event.fetch(:sql).gsub(/\s+/, " ").strip)
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    queries
  end
end
