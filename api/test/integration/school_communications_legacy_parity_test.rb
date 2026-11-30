require "test_helper"

# Flag-off regression suite for slice 6a (communications, recipients, and realtime).
# Exercises representative requests across every migrated controller, including
# stale/foreign filter IDs that the base ignores, and verifies exact HTTP status,
# headers, raw response bytes, and Cable stream names.
class SchoolCommunicationsLegacyParityTest < ActionDispatch::IntegrationTest
  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "flag-off CSG statuses, headers, bodies, and Cable streams survive equivalent memberships, foreign roles, and stale IDs" do
    travel_to Time.utc(2026, 11, 29, 10) do
      school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
      admin = User.create!(email: "comm-parity-admin@example.test", clerk_id: "comm-parity-admin", first_name: "Ada", last_name: "Admin", role: :admin,
        community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
      teacher = User.create!(email: "comm-parity-teacher@example.test", clerk_id: "comm-parity-teacher", first_name: "Tim", last_name: "Teacher", role: :instructor,
        community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
      student = User.create!(email: "comm-parity-student@example.test", clerk_id: "comm-parity-student", first_name: "Sam", last_name: "Student", role: :student,
        community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current, last_seen_at: Time.current)
      [ admin, teacher, student ].each do |u|
        u.clerk_identities.create!(issuer: "https://test.clerk.invalid", clerk_user_id: u.clerk_id, last_seen_at: Time.current)
        u.update_column(:last_seen_at, Time.current)
      end

      curriculum = Curriculum.create!(name: "Comms Parity Curriculum")
      mod = curriculum.modules.create!(name: "Week 1")
      mod.lessons.create!(title: "Lesson 1")
      cohort = Cohort.create!(name: "CSG Comms Parity", curriculum: curriculum, start_date: Date.current - 2, status: :active)
      cohort.cohort_instructor_assignments.create!(user: teacher)
      cohort.enrollments.create!(user: student, status: :active)

      workspace = cohort.reload.workspace
      channel = workspace.channels.first
      dm = DirectConversation.find_or_create_for!(workspace: workspace, users: [ admin, student ])
      msg = channel.messages.create!(author: admin, body: "Welcome parity_term")
      dm_msg = dm.messages.create!(author: admin, body: "DM parity_term")
      ann = Announcement.create!(author: admin, title: "Parity Update", body: "Body", audience: :cohort, cohort: cohort, status: :published)
      Notification.create!(user: student, actor: admin, notifiable: ann, notification_type: :announcement, title: ann.title, body: ann.body, path: "/announcements/#{ann.id}")
      Notification.create!(user: student, actor: admin, notifiable: dm_msg, notification_type: :direct_message, title: "DM", body: dm_msg.body, path: "/messages/dm/#{dm.id}")
      token_record, = AgentPostingToken.issue!(user: admin, name: "Parity Bot")

      requests = [
        [ :get, "/api/v1/community_policy", student ],
        [ :get, "/api/v1/announcements", student ],
        [ :get, "/api/v1/announcements?cohort_id=999999", student ],
        [ :get, "/api/v1/announcements/#{ann.id}", admin ],
        [ :get, "/api/v1/cohorts/#{cohort.id}/release_communications", teacher ],
        [ :get, "/api/v1/progress/student/#{student.id}/communication?cohort_id=#{cohort.id}", teacher ],
        [ :get, "/api/v1/workspaces", student ],
        [ :get, "/api/v1/workspaces/#{workspace.id}", student ],
        [ :get, "/api/v1/channels", student ],
        [ :get, "/api/v1/channels/#{channel.id}", student ],
        [ :get, "/api/v1/direct_conversations", student ],
        [ :get, "/api/v1/direct_conversations?cohort_id=999999", student ],
        [ :get, "/api/v1/direct_conversations/available_users?workspace_id=#{workspace.id}", student ],
        [ :get, "/api/v1/direct_conversations/#{dm.id}", student ],
        [ :get, "/api/v1/messages/#{msg.id}/destination", student ],
        [ :get, "/api/v1/messages/#{msg.id}/thread", student ],
        [ :get, "/api/v1/messages/search?q=parity_term", student ],
        [ :get, "/api/v1/notifications", student ],
        [ :post, "/api/v1/presence", student ],
        [ :get, "/api/v1/push_subscriptions/config", student ],
        [ :get, "/api/v1/mobile_push_tokens/config", student ],
        [ :get, "/api/v1/nudge_preferences", student ],
        [ :get, "/api/v1/agent_posting_tokens", admin ],
        [ :patch, "/api/v1/message_preferences", student, { target_type: "Channel", target_id: channel.id, muted: false } ]
      ]

      baseline = legacy_responses(requests)
      baseline_streams = [
        PresenceChannel::ADMIN_STREAM,
        PresenceChannel.cohort_stream(cohort.id),
        ChannelMessagesChannel.broadcasting_for(channel),
        DirectMessagesChannel.broadcasting_for(dm),
        UserMessagesChannel.broadcasting_for(student)
      ]

      other = School.create!(name: "Foreign Parity School", slug: "foreign-parity", time_zone: "UTC")
      [ admin, teacher, student ].each do |user|
        school.school_memberships.create!(user: user, role: user.role, state: :active)
      end
      other.school_memberships.create!(user: admin, role: :student, state: :revoked)
      other.school_memberships.create!(user: student, role: :admin, state: :active)

      assert_equal baseline, legacy_responses(requests, selector: "stale-school")
      assert_equal baseline_streams, [
        PresenceChannel.admin_stream(school.id),
        PresenceChannel.cohort_stream(cohort.id, school_id: school.id),
        ChannelMessagesChannel.stream_name(channel, school_id: school.id),
        DirectMessagesChannel.stream_name(dm, school_id: school.id),
        UserMessagesChannel.stream_name(student, school_id: school.id)
      ]
      assert_nil token_record.reload.school_id
    end
  end

  private

  def legacy_responses(requests, selector: nil)
    requests.map do |method, path, user, params|
      headers = { "Authorization" => "Bearer #{user.clerk_id}" }
      headers["X-School-Slug"] = selector if selector
      public_send(method, path, headers: headers, params: params, as: :json)
      assert_response :ok, "#{method} #{path}"
      [ response.status, response.headers["Content-Type"], response.headers["Cache-Control"], response.body.dup ]
    end
  end
end
