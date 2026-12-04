require "test_helper"

class ClassTemplateChatProvisionerTest < ActiveSupport::TestCase
  setup do
    @previous_activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @school = School.create!(slug: "chat-prov-school", name: "Chat Provisioning School", time_zone: "America/Chicago")
    @other = School.create!(slug: "chat-prov-other", name: "Other School", time_zone: "Australia/Brisbane")
    ENV["ACTIVE_SCHOOL_SLUGS"] = [ @school.slug, @other.slug ].join(",")

    @admin = User.create!(clerk_id: "chat-prov-admin", email: "chat-prov-admin@example.test", role: :admin, first_name: "Admin")
    @instructor = User.create!(clerk_id: "chat-prov-inst", email: "chat-prov-inst@example.test", role: :instructor, first_name: "Instructor")
    @school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @school.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @other.school_memberships.create!(user: @admin, role: :admin, state: :active)

    @settings = SchoolSetting.find_or_create_by!(school_id: @school.id)
    @settings.update!(features: { "class_templates" => true })

    @curriculum = Curriculum.create!(school_id: @school.id, name: "Provisioning Curriculum", status: :active)
    @cohort = Cohort.create!(
      school_id: @school.id,
      curriculum: @curriculum,
      name: "Spring Cohort",
      start_date: Date.new(2027, 4, 1),
      cohort_type: :custom,
      status: :upcoming,
      course_delivery: "program"
    )
    @context = SchoolContext.for_school(@admin, @school.id)
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_activation
  end

  test "provisions configured learner and staff conversations once in template order" do
    definitions = [
      { "key" => "general", "label" => "Cohort announcements", "visibility" => "cohort" },
      { "key" => "help", "label" => "Study group", "visibility" => "cohort" },
      { "key" => "staff", "label" => "Instructional team", "visibility" => "staff" }
    ]

    result = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: definitions, context: @context).call

    assert_not result.needs_review?
    assert_empty result.issues
    assert_equal 3, result.created_channels.size
    assert_empty result.existing_channels
    assert_equal [ "Cohort announcements", "Study group", "Instructional team" ], result.channels.map(&:name)
    assert_equal %w[cohort cohort staff_only], result.channels.map(&:visibility)
    assert_equal [ 0, 1, 2 ], result.channels.map(&:position)
    assert_equal [ @school.id ], result.channels.map(&:school_id).uniq
    assert_not result.workspace.channels.exists?(name: "Class Chat")

    replay = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: definitions, context: @context).call
    assert_not replay.needs_review?
    assert_empty replay.created_channels
    assert_equal result.channels.map(&:id), replay.existing_channels.map(&:id)
    assert_equal 3, @cohort.reload.workspace.channels.count
  end

  test "flags missing chat defaults without creating hard-coded channels" do
    result = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: [], context: @context).call

    assert result.needs_review?
    assert_not_nil result.workspace
    assert_empty result.channels
    assert_equal 0, result.workspace.channels.count
    assert_equal [ "missing_defaults" ], result.issues.pluck("code")
    assert_equal [ "chat:missing" ], result.issues.pluck("key")
  end

  test "flags conflicting duplicate names and keeps ambiguous visibility names uncreated" do
    definitions = [
      { "key" => "shared", "label" => "Updates", "visibility" => "cohort" },
      { "key" => "shared-staff", "label" => "updates", "visibility" => "staff" },
      { "key" => "dup-1", "label" => "General", "visibility" => "cohort" },
      { "key" => "dup-2", "label" => "General", "visibility" => "cohort" },
      { "key" => "blank", "label" => "   ", "visibility" => "cohort" },
      { "key" => "bad-vis", "label" => "Ops", "visibility" => "public" },
      { "key" => "staff", "label" => "Staff room", "visibility" => "staff" }
    ]

    result = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: definitions, context: @context).call

    assert result.needs_review?
    assert_equal [ "General", "Staff room" ], result.channels.map(&:name)
    assert_equal %w[cohort staff_only], result.channels.map(&:visibility)
    assert_not result.workspace.channels.exists?(name: "Updates")
    assert_not result.workspace.channels.exists?(name: "updates")
    assert_equal %w[missing_name invalid_visibility duplicate_name_visibility_conflict duplicate_name],
      result.issues.pluck("code")

    replay = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: definitions, context: @context).call
    assert_empty replay.created_channels
    assert_equal [ "General", "Staff room" ], replay.existing_channels.map(&:name)
    assert_equal 2, result.workspace.channels.count
    assert_equal result.issues.pluck("code"), replay.issues.pluck("code")
  end

  test "flags existing channels with conflicting visibility, archived status, or case without overwriting them" do
    workspace = Workspace.find_or_create_for_cohort!(@cohort, context: @context, default_channels: false)
    existing_cohort = workspace.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Team room", visibility: :cohort, status: :active, position: 0)
    archived = workspace.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Archive room", visibility: :cohort, status: :archived, position: 1)
    cased = workspace.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Announcements", visibility: :cohort, status: :active, position: 2)

    definitions = [
      { "key" => "team", "label" => "Team room", "visibility" => "staff" },
      { "key" => "archive", "label" => "Archive room", "visibility" => "cohort" },
      { "key" => "ann", "label" => "announcements", "visibility" => "cohort" },
      { "key" => "fresh", "label" => "Q&A", "visibility" => "cohort" }
    ]

    result = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: definitions, context: @context).call

    assert_equal [ "Q&A" ], result.created_channels.map(&:name)
    assert_equal 3, result.created_channels.sole.position
    assert_equal "cohort", existing_cohort.reload.visibility
    assert archived.reload.archived?
    assert_equal "Announcements", cased.reload.name
    assert_equal %w[visibility_conflict archived_conflict name_case_conflict], result.issues.pluck("code")
  end

  test "extracts reusable definitions from a running cohort for copy workflows without messages" do
    source_ws = Workspace.find_or_create_for_cohort!(@cohort, context: @context, default_channels: false)
    c1 = source_ws.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Welcome", description: "Class intro", visibility: :cohort, status: :active, position: 0)
    source_ws.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Mentors", visibility: :staff_only, status: :active, position: 1)
    source_ws.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Old", visibility: :cohort, status: :archived, position: 2)
    c1.messages.create!(school_id: @school.id, author: @admin, body: "Private source history")

    extracted = ClassTemplateChatProvisioner.definitions_from_cohort(@cohort)
    assert_equal [ "Welcome", "Mentors" ], extracted.pluck("label")
    assert_equal %w[cohort staff], extracted.pluck("visibility")

    copied = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Fall Cohort",
      start_date: Date.new(2027, 9, 1), cohort_type: :custom, status: :upcoming, course_delivery: "program"
    )
    result = ClassTemplateChatProvisioner.new(cohort: copied, definitions: extracted, context: @context).call

    assert_not result.needs_review?
    assert_equal [ "Welcome", "Mentors" ], result.channels.map(&:name)
    assert_equal %w[cohort staff_only], result.channels.map(&:visibility)
    assert_equal "Class intro", result.channels.first.description
    assert_equal 0, Message.where(channel_id: result.channels.map(&:id)).count
  end

  test "rejects disabled school, cross-school, non-admin, and legacy unscoped provisioning" do
    definitions = [ { "key" => "general", "label" => "General", "visibility" => "cohort" } ]

    @settings.update!(features: { "class_templates" => false })
    assert_raises(SchoolContext::Denied) do
      ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: definitions, context: @context).call
    end
    @settings.update!(features: { "class_templates" => true })

    other_context = SchoolContext.for_school(@admin, @other.id)
    assert_raises(SchoolContext::Denied) do
      ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: definitions, context: other_context).call
    end

    instructor_context = SchoolContext.for_school(@instructor, @school.id)
    assert_raises(SchoolContext::Denied) do
      ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: definitions, context: instructor_context).call
    end

    ENV.delete("ACTIVE_SCHOOL_SLUGS")
    assert_raises(SchoolContext::Denied) do
      ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: definitions, context: nil).call
    end
  end
end

class ClassTemplateChatProvisionerConcurrencyTest < ActiveSupport::TestCase
  include NonTransactionalTestCleanup
  self.use_transactional_tests = false

  setup do
    @previous_activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "chat-race-school"
    @school = School.create!(slug: "chat-race-school", name: "Chat Race School", time_zone: "America/Chicago")
    @admin = User.create!(email: "chat-race-admin@example.test", clerk_id: "chat-race-admin", role: :admin)
    @school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    SchoolSetting.create!(school_id: @school.id, features: { "class_templates" => true })
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Chat Race Curriculum")
    @cohort = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Race Cohort",
      start_date: Date.new(2027, 5, 1), cohort_type: :custom, status: :upcoming, course_delivery: "program"
    )
    @definitions = [
      { "key" => "general", "label" => "Announcements", "visibility" => "cohort" },
      { "key" => "staff", "label" => "Teaching team", "visibility" => "staff" }
    ]
  end

  teardown do
    finish_test_threads(@workers)
    if @school
      Cohort.where(school_id: @school.id).find_each(&:destroy!)
      @curriculum&.destroy!
      SchoolSetting.where(school_id: @school.id).delete_all
      SchoolAuditEvent.where(school_id: @school.id).delete_all
      SchoolMembership.where(school_id: @school.id).delete_all
      @school.reload.destroy!
      delete_test_users(@admin)
    end
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_activation
  end

  test "concurrent provisioning on the same cohort leaves one workspace and one of each channel" do
    entered = Queue.new
    release = Queue.new

    @workers = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true) do
          context = SchoolContext.for_school(@admin, @school.id)
          cohort = Cohort.find(@cohort.id)
          entered << true
          raise "Concurrent barrier timed out" unless release.pop(timeout: 10)

          ClassTemplateChatProvisioner.new(cohort: cohort, definitions: @definitions, context: context).call
        end
      end
    end

    2.times { assert entered.pop(timeout: 10) }
    2.times { release << true }

    results = @workers.map do |worker|
      assert worker.join(15), "Concurrent provisioner did not finish"
      worker.value
    end

    assert_equal 1, Workspace.where(cohort_id: @cohort.id).count
    workspace = Workspace.find_by!(cohort_id: @cohort.id)
    assert_equal [ "Announcements", "Teaching team" ], workspace.channels.ordered.pluck(:name)
    assert_equal %w[cohort staff_only], workspace.channels.ordered.pluck(:visibility)
    assert_equal [ 2, 0 ], results.map { |r| r.created_channels.size }.sort.reverse
    assert_equal [ 0, 2 ], results.map { |r| r.existing_channels.size }.sort
    assert results.all? { |r| r.issues.empty? }
  end

  test "handles unique-constraint race as already-exists or visibility conflict without duplicates" do
    workspace = Workspace.find_or_create_for_cohort!(@cohort, context: SchoolContext.for_school(@admin, @school.id), default_channels: false)
    raced_match = workspace.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Matched race", visibility: :cohort, status: :active, position: 0)
    raced_conflict = workspace.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Conflicting race", visibility: :cohort, status: :active, position: 1)

    provisioner = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: [], context: SchoolContext.for_school(@admin, @school.id))
    created, conflict = provisioner.send(:create_channel, workspace, { key: "m", name: "Matched race", normalized_name: "matched race", visibility: "cohort", description: nil }, 2)
    assert_nil created
    assert_equal raced_match.id, conflict.id

    issues = []
    channels = []
    existing = []
    provisioner.send(:reconcile_existing, conflict, { key: "m", name: "Matched race", visibility: "cohort" }, channels:, existing_channels: existing, issues:)
    assert_empty issues
    assert_equal [ raced_match.id ], existing.map(&:id)

    created2, conflict2 = provisioner.send(:create_channel, workspace, { key: "c", name: "Conflicting race", normalized_name: "conflicting race", visibility: "staff_only", description: nil }, 2)
    assert_nil created2
    assert_equal raced_conflict.id, conflict2.id
    provisioner.send(:reconcile_existing, conflict2, { key: "c", name: "Conflicting race", visibility: "staff_only" }, channels:, existing_channels: existing, issues:)
    assert_equal [ "visibility_conflict" ], issues.pluck("code")
  end
end
