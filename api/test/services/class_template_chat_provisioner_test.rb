require "test_helper"
require_relative "../support/query_counter"

class ClassTemplateChatProvisionerTest < ActiveSupport::TestCase
  include QueryCounter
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

  test "flags case-insensitive name group conflicts even when an exact match exists" do
    workspace = Workspace.find_or_create_for_cohort!(@cohort, context: @context, default_channels: false)
    staff_planning = workspace.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Planning", visibility: :staff_only, status: :active, position: 0)
    learner_planning = workspace.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "planning", visibility: :cohort, status: :active, position: 1)
    workspace.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Notes", visibility: :staff_only, status: :active, position: 2)
    workspace.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "notes", visibility: :staff_only, status: :active, position: 3)

    definitions = [
      { "key" => "planning", "label" => "Planning", "visibility" => "staff" },
      { "key" => "notes", "label" => "Notes", "visibility" => "staff" }
    ]

    result = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: definitions, context: @context).call

    assert result.needs_review?
    assert_empty result.created_channels
    assert_empty result.existing_channels
    assert_equal %w[visibility_conflict name_case_conflict], result.issues.pluck("code")
    assert_includes result.issues.first.fetch("reason"), "Planning"
    assert_includes result.issues.first.fetch("reason"), "planning"
    assert_equal "staff_only", staff_planning.reload.visibility
    assert_equal "cohort", learner_planning.reload.visibility

    read_issues = ClassTemplateChatProvisioner.review_issues(cohort: @cohort, workspace: workspace, definitions: definitions)
    assert_equal %w[visibility_conflict name_case_conflict], read_issues.pluck("code")
  end

  test "extracts reusable definitions from a running cohort for copy workflows without messages" do
    source_ws = Workspace.find_or_create_for_cohort!(@cohort, context: @context, default_channels: false)
    c1 = source_ws.channels.create!(school_id: @school.id, cohort_id: @cohort.id,
      name: "Welcome zoom.us/j/987654321?pwd=SecretToken", description: "Class intro", visibility: :cohort, status: :active, position: 0)
    source_ws.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Mentors", visibility: :staff_only, status: :active, position: 1)
    source_ws.channels.create!(school_id: @school.id, cohort_id: @cohort.id, name: "Old", visibility: :cohort, status: :archived, position: 2)
    c1.messages.create!(school_id: @school.id, author: @admin, body: "Private source history")

    extracted = ClassTemplateChatProvisioner.definitions_from_cohort(@cohort)
    assert_not extracted.needs_review?
    assert_equal [ "Welcome", "Mentors" ], extracted.definitions.pluck("label")
    assert_equal %w[cohort staff], extracted.definitions.pluck("visibility")
    assert_match(/\Awelcome-[0-9a-f]{12}\z/, extracted.definitions.first.fetch("key"))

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

  test "definitions_from_cohort copies only snapshot entries, narrows visibility on live match, and never copies live text" do
    @cohort.update!(
      class_setup_snapshot: {
        "applied_defaults" => {
          "chat" => [
            { "key" => "announcements", "label" => "Announcements", "visibility" => "cohort", "description" => "Template announcements" },
            { "key" => "mentors", "label" => "Mentors", "visibility" => "staff", "description" => "Template mentors" },
            { "key" => "archive", "label" => "Old room", "visibility" => "cohort", "description" => "Template archive" },
            { "key" => "study", "label" => "Study Hall", "visibility" => "cohort", "description" => "Template study hall" }
          ]
        }
      }
    )
    initial = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: :from_snapshot, context: @context).call
    assert_not initial.needs_review?

    initial.workspace.channels.find_by!(name: "Announcements").update!(visibility: :staff_only, description: "Live narrowed text")
    initial.workspace.channels.find_by!(name: "Mentors").update!(visibility: :cohort, description: "Live widened text")
    initial.workspace.channels.find_by!(name: "Old room").update!(status: :archived, description: "Live archived text")
    initial.workspace.channels.find_by!(name: "Study Hall").update!(name: "study hall", description: "Live renamed text")

    extracted = ClassTemplateChatProvisioner.definitions_from_cohort(@cohort.reload)
    assert extracted.needs_review?
    assert_equal %w[source_visibility_conflict source_visibility_conflict source_channel_archived source_name_changed],
      extracted.issues.pluck("code")

    copied = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Winter Cohort",
      start_date: Date.new(2027, 11, 1), cohort_type: :custom, status: :upcoming, course_delivery: "program"
    )
    result = ClassTemplateChatProvisioner.new(cohort: copied, definitions: extracted, context: @context).call

    assert result.needs_review?
    assert_equal [ "Announcements", "Mentors", "Old room", "Study Hall" ], result.channels.map(&:name)
    assert_equal %w[staff_only staff_only cohort cohort], result.channels.map(&:visibility)
    assert_equal [ "Template announcements", "Template mentors", "Template archive", "Template study hall" ],
      result.channels.map(&:description)
    assert_not copied.workspace.channels.where(name: "Announcements", visibility: :cohort).exists?
    assert_not copied.workspace.channels.where(name: "Mentors", visibility: :cohort).exists?
    assert_equal %w[source_visibility_conflict source_visibility_conflict source_channel_archived source_name_changed],
      result.issues.pluck("code")
  end

  test "definitions_from_cohort blocks name-reuse visibility widening and never copies live staff descriptions" do
    @cohort.update!(
      class_setup_snapshot: {
        "applied_defaults" => {
          "chat" => [
            { "key" => "teaching-team", "label" => "Teaching team", "visibility" => "staff", "description" => "Template staff coordination" },
            { "key" => "announcements", "label" => "Announcements", "visibility" => "cohort", "description" => "Template class announcements" }
          ]
        }
      }
    )
    initial = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: :from_snapshot, context: @context).call
    assert_not initial.needs_review?

    announcements = initial.workspace.channels.find_by!(name: "Announcements")
    teaching_team = initial.workspace.channels.find_by!(name: "Teaching team")
    teaching_team.update!(description: "Confidential staff escalation notes")

    # Admin renames Announcements -> News, then renames Teaching team -> Announcements and makes it learner-visible.
    announcements.update!(name: "News")
    teaching_team.update!(name: "Announcements", visibility: :cohort)

    extracted = ClassTemplateChatProvisioner.definitions_from_cohort(@cohort.reload)
    assert extracted.needs_review?
    assert_equal %w[source_channel_missing source_channel_added], extracted.issues.pluck("code")
    assert_equal [ "Teaching team", "News" ], extracted.issues.pluck("label")

    copied = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Reuse Guard Cohort",
      start_date: Date.new(2027, 12, 1), cohort_type: :custom, status: :upcoming, course_delivery: "program"
    )
    result = ClassTemplateChatProvisioner.new(cohort: copied, definitions: extracted, context: @context).call

    assert result.needs_review?
    assert_equal [ "Teaching team", "Announcements" ], result.channels.map(&:name)
    assert_equal %w[staff_only cohort], result.channels.map(&:visibility)
    assert_equal [ "Template staff coordination", "Template class announcements" ], result.channels.map(&:description)
    assert_nil copied.workspace.channels.find_by(name: "News")
    assert result.channels.none? { |channel| channel.description.to_s.include?("Confidential staff escalation notes") }
  end

  test "definitions_from_cohort narrows same-name case-insensitive live match and never copies live-only channels" do
    @cohort.update!(
      class_setup_snapshot: {
        "applied_defaults" => {
          "chat" => [
            { "key" => "announcements", "label" => "Announcements", "visibility" => "cohort", "description" => "Template announcements" }
          ]
        }
      }
    )
    initial = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: :from_snapshot, context: @context).call
    initial.workspace.channels.find_by!(name: "Announcements").update!(
      name: "announcements",
      visibility: :staff_only,
      description: "Live-only edited description"
    )
    initial.workspace.channels.create!(
      school_id: @school.id,
      cohort_id: @cohort.id,
      name: "Watercooler",
      description: "Live-only off-topic channel",
      visibility: :cohort,
      status: :active,
      position: 1
    )

    extracted = ClassTemplateChatProvisioner.definitions_from_cohort(@cohort.reload)
    assert extracted.needs_review?
    assert_equal %w[source_visibility_conflict source_name_changed source_channel_added],
      extracted.issues.pluck("code")
    assert_equal [ {
      "key" => extracted.definitions.first.fetch("key"),
      "label" => "Announcements",
      "visibility" => "staff",
      "description" => "Template announcements"
    } ], extracted.definitions
    assert_match(/\Aannouncements-[0-9a-f]{12}-1\z/, extracted.definitions.first.fetch("key"))

    copied = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Narrowed Copy Cohort",
      start_date: Date.new(2028, 1, 1), cohort_type: :custom, status: :upcoming, course_delivery: "program"
    )
    result = ClassTemplateChatProvisioner.new(cohort: copied, definitions: extracted, context: @context).call

    assert_equal [ "Announcements" ], result.channels.map(&:name)
    assert_equal [ "staff_only" ], result.channels.map(&:visibility)
    assert_equal [ "Template announcements" ], result.channels.map(&:description)
    assert_nil copied.workspace.channels.find_by(name: "Watercooler")
  end

  test "definitions_from_cohort gives unique conflict keys when distinct groups share a parameterized slug" do
    # Workspace-only path (no class_setup_snapshot): Ops!/OPS! and Ops?/OPS? both parameterize to "ops".
    source_ws = Workspace.find_or_create_for_cohort!(@cohort, context: @context, default_channels: false)
    [
      [ "Ops!", :cohort, 0 ],
      [ "OPS!", :staff_only, 1 ],
      [ "Ops?", :cohort, 2 ],
      [ "OPS?", :staff_only, 3 ]
    ].each do |name, visibility, position|
      source_ws.channels.create!(
        school_id: @school.id, cohort_id: @cohort.id, name: name,
        visibility: visibility, status: :active, position: position
      )
    end

    workspace_only = ClassTemplateChatProvisioner.definitions_from_cohort(@cohort.reload)
    assert workspace_only.needs_review?
    assert_equal %w[source_name_conflict source_name_conflict], workspace_only.issues.pluck("code")
    workspace_keys = workspace_only.issues.pluck("key")
    assert_equal 2, workspace_keys.uniq.size, "Expected distinct keys for Ops! and Ops? conflicts, got #{workspace_keys.inspect}"

    # Snapshot + live-only path: same colliding punctuation groups as live-only channels plus a snapshot channel.
    @cohort.update!(
      class_setup_snapshot: {
        "applied_defaults" => {
          "chat" => [
            { "key" => "announcements", "label" => "Announcements", "visibility" => "cohort" }
          ]
        }
      }
    )
    source_ws.channels.create!(
      school_id: @school.id, cohort_id: @cohort.id, name: "Announcements",
      visibility: :cohort, status: :active, position: 4
    )

    live_only = ClassTemplateChatProvisioner.definitions_from_cohort(@cohort.reload)
    assert live_only.needs_review?
    assert_equal %w[source_name_conflict source_name_conflict], live_only.issues.pluck("code")
    live_keys = live_only.issues.pluck("key")
    assert_equal 2, live_keys.uniq.size, "Expected distinct live-only conflict keys, got #{live_keys.inspect}"
    assert_equal workspace_keys.sort, live_keys.sort

    # Snapshot conflict path: two snapshot groups parameterizing to "ops" also get distinct keys.
    @cohort.update!(
      class_setup_snapshot: {
        "applied_defaults" => {
          "chat" => [
            { "label" => "Ops!", "visibility" => "cohort" },
            { "label" => "Ops?", "visibility" => "cohort" }
          ]
        }
      }
    )
    snapshot_conflicts = ClassTemplateChatProvisioner.definitions_from_cohort(@cohort.reload)
    snapshot_conflict_keys = snapshot_conflicts.issues.select { |issue| issue["code"] == "source_name_conflict" }.pluck("key")
    assert_equal 2, snapshot_conflict_keys.uniq.size, "Expected distinct snapshot conflict keys, got #{snapshot_conflict_keys.inspect}"
  end

  test "setup summary loads workspace channels once for both program and self-paced drafts" do
    snapshot = {
      "source" => { "template_key" => "tpl-1", "version" => 1, "name" => "Foundations" },
      "time_zone" => "America/Chicago",
      "dates" => { "start_date" => "2027-06-01", "end_date" => nil },
      "applied_defaults" => {
        "phases" => [],
        "module_start_dates" => {},
        "chat" => [
          { "key" => "announcements", "label" => "Announcements", "visibility" => "cohort" },
          { "key" => "staff", "label" => "Teaching team", "visibility" => "staff" },
          { "key" => "archived", "label" => "Retro", "visibility" => "cohort" }
        ]
      },
      "confirmed_staff" => {},
      "meetings" => nil,
      "setup_needed" => []
    }

    @cohort.update!(class_setup_snapshot: snapshot)
    program_result = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: :from_snapshot, context: @context).call
    program_result.workspace.channels.find_by!(name: "Retro").update!(status: :archived)

    program_summary = nil
    program_queries = capture_queries { program_summary = ClassTemplateCohortSetup.summary(@cohort.reload) }
    program_channel_queries = program_queries.select { |sql| sql.match?(/FROM\s+"channels"/i) }
    assert_equal 1, program_channel_queries.size, "Expected 1 channels query for program summary, got #{program_channel_queries.size}:\n#{program_channel_queries.join("\n")}"
    assert_equal [ "Announcements", "Teaching team" ], program_summary.dig(:chat, :channels).pluck("name")
    assert_equal [ "archived_conflict" ], program_summary.dig(:chat, :issues).pluck("code")

    self_paced = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Self-paced Query Cohort",
      start_date: Date.new(2027, 6, 1), cohort_type: :custom, status: :upcoming, course_delivery: "self_paced",
      class_setup_snapshot: snapshot
    )
    ClassTemplateChatProvisioner.new(cohort: self_paced, definitions: :from_snapshot, context: @context).call

    self_paced_summary = nil
    self_paced_queries = capture_queries { self_paced_summary = ClassTemplateCohortSetup.summary(self_paced.reload) }
    self_paced_channel_queries = self_paced_queries.select { |sql| sql.match?(/FROM\s+"channels"/i) }
    assert_equal 1, self_paced_channel_queries.size, "Expected 1 channels query for self-paced summary, got #{self_paced_channel_queries.size}:\n#{self_paced_channel_queries.join("\n")}"
    assert_equal [ "Announcements", "Teaching team", "Retro" ], self_paced_summary.dig(:chat, :channels).pluck("name")
    assert_equal [ "self_paced_peer_space_disabled" ], self_paced_summary.dig(:chat, :issues).pluck("code")

    unprovisioned = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "No Workspace Cohort",
      start_date: Date.new(2027, 6, 1), cohort_type: :custom, status: :upcoming, course_delivery: "self_paced",
      class_setup_snapshot: snapshot
    )
    unprovisioned_summary = nil
    unprovisioned_queries = capture_queries { unprovisioned_summary = ClassTemplateCohortSetup.summary(unprovisioned) }
    unprovisioned_channel_queries = unprovisioned_queries.select { |sql| sql.match?(/FROM\s+"channels"/i) }
    assert_equal 0, unprovisioned_channel_queries.size
    assert_empty unprovisioned_summary.dig(:chat, :channels)
    assert_equal %w[not_provisioned self_paced_peer_space_disabled], unprovisioned_summary.dig(:chat, :issues).pluck("code")
  end

  test "flags self-paced peer space opt-in when learner conversations are configured without flipping the setting" do
    self_paced = Cohort.create!(
      school_id: @school.id, curriculum: @curriculum, name: "Self-paced Cohort",
      start_date: Date.new(2027, 6, 1), cohort_type: :custom, status: :upcoming, course_delivery: "self_paced"
    )
    definitions = [
      { "key" => "general", "label" => "Announcements", "visibility" => "cohort" },
      { "key" => "staff", "label" => "Teaching team", "visibility" => "staff" }
    ]

    result = ClassTemplateChatProvisioner.new(cohort: self_paced, definitions: definitions, context: @context).call
    assert result.needs_review?
    assert_equal [ "self_paced_peer_space_disabled" ], result.issues.pluck("code")
    assert_nil self_paced.reload.settings.dig("features", "self_paced_peer_space")

    @settings.update!(features: @settings.features.merge("self_paced_peer_space" => true))
    self_paced.update!(settings: { "features" => { "self_paced_peer_space" => true } })
    assert_empty ClassTemplateChatProvisioner.review_issues(cohort: self_paced, workspace: result.workspace, definitions: definitions)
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

  test "handles real database unique-index collisions via savepoint and continues provisioning without duplicates" do
    context = SchoolContext.for_school(@admin, @school.id)
    workspace = Workspace.find_or_create_for_cohort!(@cohort, context: context, default_channels: false)
    school_id = @school.id
    cohort_id = @cohort.id
    workspace_id = workspace.id

    raced_inserts = {
      "Matched race" => { visibility: :cohort, position: 0 },
      "Conflicting race" => { visibility: :cohort, position: 1 }
    }
    unique_violations = []
    original_create_record = Channel.instance_method(:_create_record)

    Channel.define_method(:_create_record) do |*args, **kwargs, &block|
      if (raced = raced_inserts.delete(name))
        thread = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true) do
            Channel.create!(
              school_id: school_id,
              cohort_id: cohort_id,
              workspace_id: workspace_id,
              name: name,
              visibility: raced.fetch(:visibility),
              status: :active,
              position: raced.fetch(:position)
            )
          end
        end
        thread.join
      end

      begin
        original_create_record.bind_call(self, *args, **kwargs, &block)
      rescue ActiveRecord::RecordNotUnique
        unique_violations << name
        raise
      end
    end

    definitions = [
      { "key" => "match", "label" => "Matched race", "visibility" => "cohort" },
      { "key" => "conflict", "label" => "Conflicting race", "visibility" => "staff" },
      { "key" => "after", "label" => "After race", "visibility" => "cohort" }
    ]

    result = ClassTemplateChatProvisioner.new(cohort: @cohort, definitions: definitions, context: context).call

    assert_equal [ "Matched race", "Conflicting race" ], unique_violations
    assert_equal [ "Matched race" ], result.existing_channels.map(&:name)
    assert_equal [ "After race" ], result.created_channels.map(&:name)
    assert_equal [ "visibility_conflict" ], result.issues.pluck("code")
    assert_equal [
      [ "Matched race", "cohort" ],
      [ "Conflicting race", "cohort" ],
      [ "After race", "cohort" ]
    ], workspace.channels.reload.ordered.pluck(:name, :visibility)
  ensure
    Channel.define_method(:_create_record, original_create_record) if original_create_record
  end
end
