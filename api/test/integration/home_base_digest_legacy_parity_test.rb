require "test_helper"

# Captured on origin/main at b8ecf519b7b044fd81eb3f74d43a6ad91d908142.
# To regenerate, export that pinned main commit into a disposable scratch directory,
# copy this test to the same path inside "$scratch/api", assert and print DATABASE_URL
# for a unique local test DB, load the schema, and run:
#   CAPTURE_HOME_BASE_DIGEST_GOLDENS=/absolute/path/to/home_base_digest_legacy.json \
#     PARALLEL_WORKERS=1 RAILS_ENV=test bundle exec rails test test/integration/home_base_digest_legacy_parity_test.rb
class HomeBaseDigestLegacyParityTest < ActionDispatch::IntegrationTest
  # x-maintenance-mode reports the platform maintenance switch on every response; maintenance_mode_test covers it.
  VOLATILE_HEADERS = %w[x-request-id x-runtime date x-maintenance-mode].freeze

  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @owner = ENV.delete("PLATFORM_OWNER_USER_ID")
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ENV["PLATFORM_OWNER_USER_ID"] = @owner
  end

  test "flag-off home base digest bytes survive memberships, other-school roles and stale selectors" do
    travel_to Time.utc(2026, 11, 29, 10) do
      CsgSchoolBootstrap.new(apply: true).run unless School.csg
      csg = School.csg
      other = School.create!(id: 47501, name: "Other School", slug: "other-home-base", time_zone: "UTC")

      admin = User.create!(id: 47001, email: "hb-parity-admin@example.test", clerk_id: "hb-parity-admin", role: :admin, first_name: "Leon", last_name: "Owner")
      other_admin = User.create!(id: 47002, email: "hb-parity-other@example.test", clerk_id: "hb-parity-other", role: :admin, first_name: "Other", last_name: "Admin")
      student = User.create!(id: 47003, email: "hb-parity-student@example.test", clerk_id: "hb-parity-student", role: :student, first_name: "Jane", last_name: "Learner")
      blocked_student = User.create!(id: 47004, email: "hb-parity-blocked@example.test", clerk_id: "hb-parity-blocked", role: :student, first_name: "Blocked", last_name: "Learner")
      SchoolMembership.where(user_id: [ admin, other_admin, student, blocked_student ].map(&:id)).delete_all

      curriculum = Curriculum.create!(id: 47101, name: "HB Parity Curriculum", status: :active)
      cohort = Cohort.create!(id: 47201, name: "HB Parity Cohort", curriculum: curriculum, start_date: Date.new(2026, 11, 24), status: :active)
      enrollment = Enrollment.create!(id: 47261, user: student, cohort: cohort, status: :active)
      Enrollment.create!(id: 47262, user: blocked_student, cohort: cohort, status: :active)

      channel = cohort.workspace.channels.find_by!(name: "Class Chat")
      channel.update_columns(id: 47301) if channel.id != 47301
      channel = Channel.find(47301)

      dm = DirectConversation.create!(id: 47311, workspace: cohort.workspace, cohort: cohort, member_key: DirectConversation.member_key_for([ admin.id, student.id ]))
      dm.direct_conversation_members.create!(id: 47321, user: admin)
      dm.direct_conversation_members.create!(id: 47322, user: student)

      blocked_dm = DirectConversation.create!(id: 47312, workspace: cohort.workspace, cohort: cohort, member_key: DirectConversation.member_key_for([ admin.id, blocked_student.id ]))
      blocked_dm.direct_conversation_members.create!(id: 47323, user: admin)
      blocked_dm.direct_conversation_members.create!(id: 47324, user: blocked_student)
      UserBlock.create!(id: 47330, blocker: admin, blocked_user: blocked_student)

      at = Time.utc(2026, 11, 29, 8)
      dm.messages.create!(id: 47401, author: student, body: "Email me at secret@example.test or +1 (671) 555-0199", created_at: at + 1.minute)
      dm.messages.create!(id: 47402, author: admin, body: "Self message", created_at: at + 2.minutes)
      dm.messages.create!(id: 47403, author: student, body: "Deleted msg", deleted_at: at + 3.minutes, created_at: at + 3.minutes)
      blocked_dm.messages.create!(id: 47404, author: blocked_student, body: "Should be hidden", created_at: at)

      read_mention = channel.messages.create!(id: 47410, author: student, body: "@Leon Owner old", mention_user_ids: [ admin.id ], created_at: at)
      channel.messages.create!(id: 47411, author: student, body: "Hello explicit", mention_user_ids: [ admin.id ], created_at: at + 1.minute)
      channel.messages.create!(id: 47412, author: student, body: "@everyone please check", created_at: at + 2.minutes)
      channel.messages.create!(id: 47413, author: blocked_student, body: "@Leon Owner blocked", mention_user_ids: [ admin.id ], created_at: at + 3.minutes)
      admin.channel_read_states.create!(id: 47420, channel: channel, last_read_at: at, last_read_message: read_mention)

      HelpRequest.create!(id: 47511, student: student, cohort: cohort, context_type: :lesson, context_source: :primary,
        context_id: 1, context_label: "Lesson 1", context_path: "/lessons/1", category: :technical,
        urgency: :urgent, message: "Private help text", created_at: Time.utc(2026, 11, 27, 10))
      resolved_help = HelpRequest.create!(id: 47512, student: student, cohort: cohort, context_type: :lesson, context_source: :primary,
        context_id: 2, context_label: "Lesson 2", context_path: "/lessons/2", category: :technical,
        message: "Resolved help")
      resolved_help.resolve!(admin, response: "Done")

      mod = CurriculumModule.create!(id: 47601, curriculum: curriculum, name: "Parity Module", position: 0, day_offset: 0, schedule_days: "daily")
      lesson = Lesson.create!(id: 47611, curriculum_module: mod, title: "Parity Lesson", position: 0, release_day: 0)
      pending_block = lesson.content_blocks.create!(id: 47621, block_type: :exercise, position: 0, title: "Pending Ex")
      graded_block = lesson.content_blocks.create!(id: 47622, block_type: :exercise, position: 1, title: "Graded Ex")
      Submission.create!(id: 47631, user: student, enrollment: enrollment, content_block: pending_block, created_at: Time.utc(2026, 11, 26, 10))
      Submission.create!(id: 47632, user: student, enrollment: enrollment, content_block: graded_block, created_at: Time.utc(2026, 11, 25, 10))
      Submission.create!(id: 47633, user: student, enrollment: enrollment, content_block: graded_block, grade: :A, created_at: Time.utc(2026, 11, 26, 10))

      config = cohort.create_private_meeting_config!(id: 47701, instructor: admin, duration_minutes: 30)
      slot_soon = config.private_meeting_slots.create!(id: 47711, instructor: admin, starts_at: Time.utc(2026, 11, 29, 12), ends_at: Time.utc(2026, 11, 29, 12, 30))
      PrivateMeetingBooking.create!(id: 47721, private_meeting_slot: slot_soon, enrollment: enrollment, cohort: cohort,
        instructor: admin, student: student, starts_at: slot_soon.starts_at, ends_at: slot_soon.ends_at, week_number: 1)

      Intervention.create!(id: 47801, enrollment: enrollment, owner: admin, created_by: admin, trigger_type: :manual, next_follow_up_at: Time.utc(2026, 11, 28, 10))
      Intervention.create!(id: 47802, enrollment: enrollment, owner: other_admin, created_by: admin, trigger_type: :redo, next_follow_up_at: Time.utc(2026, 11, 28, 10))
      RecoveryPlan.create!(id: 47811, enrollment: enrollment, owner: admin, created_by: admin, source: :manual,
        target_pace: "Pace", required_scope: "Scope", check_in_cadence: "Weekly", next_check_in_at: Time.utc(2026, 11, 27, 10))

      _, active_token = HomeBaseToken.issue!(user: admin)
      revoked_record, revoked_token = HomeBaseToken.issue!(user: admin)
      revoked_record.revoke!

      requests = [
        [ "valid_digest", { "Authorization" => "Bearer #{active_token}" }, :ok ],
        [ "missing_auth", {}, :unauthorized ],
        [ "invalid_bearer", { "Authorization" => "Bearer invalid" }, :unauthorized ],
        [ "revoked_token", { "Authorization" => "Bearer #{revoked_token}" }, :unauthorized ]
      ]

      baseline = capture_responses(requests)

      csg.school_memberships.create!(user: admin, role: :admin, state: :active)
      other.school_memberships.create!(user: admin, role: :student, state: :revoked)
      with_memberships_and_selector = capture_responses(requests, extra_headers: { "X-School-Slug" => "stale-school" })

      if (output = ENV["CAPTURE_HOME_BASE_DIGEST_GOLDENS"]).present?
        File.write(output, JSON.pretty_generate(baseline) + "\n")
      end
      golden_path = output.presence || Rails.root.join("test/fixtures/home_base_digest_legacy.json")
      expected = JSON.parse(File.read(golden_path))
      assert_equal expected.size, baseline.size
      requests.each_with_index do |(label, _, _), idx|
        assert_equal expected[idx], baseline[idx], label
        assert_equal expected[idx], with_memberships_and_selector[idx], "#{label} with memberships and stale selector"
      end
    end
  end

  private

  def capture_responses(requests, extra_headers: {})
    requests.map do |label, headers, expected_status|
      get "/api/v1/home_base/digest", headers: headers.merge(extra_headers)
      assert_response expected_status, label
      [ response.status, response.body.dup, normalized_headers(response) ]
    end
  end

  def normalized_headers(resp)
    resp.headers.to_h
      .reject { |key, _| VOLATILE_HEADERS.include?(key.downcase) }
      .sort.to_h
  end
end
