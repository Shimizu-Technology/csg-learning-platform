require "test_helper"

# Captured on origin/main at 13444c76edb55d7c465d899f117cca099edf6fd1.
# To regenerate, fetch origin and export that pinned main commit into a
# disposable scratch directory (git archive 13444c76edb55d7c465d899f117cca099edf6fd1 api docs
# | tar -x -C "$scratch"), copy this test to the same path inside "$scratch/api",
# assert and print both DATABASE_URL and PRIMARY_DATABASE_URL for a unique local test DB, then run
# RAILS_ENV=test bin/rails db:schema:load and:
# CAPTURE_SAFETY_AND_DELETION_GOLDENS=/absolute/path/to/school_safety_and_deletion_legacy.json \
#   bin/rails test test/integration/school_safety_and_deletion_legacy_parity_test.rb
# Point the output at api/test/fixtures in the PR worktree, update the baseline
# SHA above, and drop the disposable database. CI reads the committed fixture.
class SchoolSafetyAndDeletionLegacyParityTest < ActionDispatch::IntegrationTest
  # x-maintenance-mode reports the platform maintenance switch on every response; maintenance_mode_test covers it.
  VOLATILE_HEADERS = %w[x-request-id x-runtime date x-maintenance-mode].freeze
  SEQUENCE_TABLES = %w[content_reports data_deletion_requests user_blocks notifications].freeze

  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @owner = ENV.delete("PLATFORM_OWNER_USER_ID")
    @old_details = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ENV["PLATFORM_OWNER_USER_ID"] = @owner
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @old_details
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "flag-off CSG safety and deletion bytes survive memberships, other-school roles and stale selectors" do
    travel_to Time.utc(2026, 11, 29, 10) do
      school = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
      admin = User.create!(id: 46001, email: "parity-s-admin@example.test", clerk_id: "parity-s-admin", role: :admin, first_name: "CSG", last_name: "Admin")
      teacher = User.create!(id: 46002, email: "parity-s-teacher@example.test", clerk_id: "parity-s-teacher", role: :instructor, first_name: "CSG", last_name: "Inst")
      student = User.create!(id: 46003, email: "parity-s-student@example.test", clerk_id: "parity-s-student", role: :student, first_name: "CSG", last_name: "Student")
      peer = User.create!(id: 46004, email: "parity-s-peer@example.test", clerk_id: "parity-s-peer", role: :student, first_name: "CSG", last_name: "Peer")
      outsider = User.create!(id: 46005, email: "parity-s-outsider@example.test", clerk_id: "parity-s-outsider", role: :student, first_name: "No", last_name: "Class")
      other = School.create!(id: 46501, name: "Other school", slug: "other-safety", time_zone: "UTC")
      SchoolMembership.where(user_id: [ admin, teacher, student, peer, outsider ].map(&:id)).delete_all

      curriculum = Curriculum.create!(id: 46101, name: "CSG Safety Parity Curriculum", status: :active)
      cohort = Cohort.create!(id: 46201, name: "CSG Safety Parity Cohort", curriculum: curriculum, start_date: Date.new(2026, 11, 24), status: :active)
      cohort.cohort_instructor_assignments.create!(id: 46251, user: teacher)
      cohort.enrollments.create!(id: 46261, user: student, status: :active)
      cohort.enrollments.create!(id: 46262, user: peer, status: :active)
      channel = cohort.workspace.channels.create!(id: 46301, name: "Parity Chat", cohort: cohort)
      message = channel.messages.create!(id: 46401, author: peer, body: "Please review this message")
      hidden_channel = Workspace.create!(id: 46351, name: "Hidden", slug: "safety-parity-hidden", workspace_type: :community)
        .channels.create!(id: 46302, name: "Hidden Chat")
      hidden_message = hidden_channel.messages.create!(id: 46402, author: outsider, body: "Not visible")
      resolved = ContentReport.create!(id: 46601, reporter: peer, reported_user: student, reason: :spam, status: :dismissed,
        reviewed_by: admin, resolution_note: "Old report", resolved_at: Time.utc(2026, 11, 28, 9))
      ContentReport.where(id: resolved.id).update_all(created_at: Time.utc(2026, 11, 27, 9), updated_at: Time.utc(2026, 11, 28, 9))
      UserBlock.create!(id: 46701, blocker: peer, blocked_user: outsider)
      old_request = DataDeletionRequest.create!(id: 46801, user: outsider, status: :declined, resolved_by: admin,
        resolved_at: Time.utc(2026, 11, 28, 9), retention_note: "Kept for records")

      report_id = ->(offset) { resolved.id + offset }
      requests = [
        # Content reports
        [ :post, "/api/v1/content_reports", student, { content_report: { message_id: message.id, reason: "harassment", details: "Rude" } }, :created ],
        [ :post, "/api/v1/content_reports", student, { content_report: { message_id: message.id, reason: "spam" } }, :created ],
        [ :post, "/api/v1/content_reports", student, { content_report: { reported_user_id: peer.id, reason: "safety_concern" } }, :created ],
        [ :post, "/api/v1/content_reports", student, { content_report: { reported_user_id: peer.id, reason: "other" } }, :created ],
        [ :post, "/api/v1/content_reports", student, { content_report: { reported_user_id: outsider.id, reason: "spam" } }, :forbidden ],
        [ :post, "/api/v1/content_reports", student, { content_report: { message_id: hidden_message.id, reason: "spam" } }, :forbidden ],
        [ :post, "/api/v1/content_reports", student, { content_report: { reported_user_id: student.id, reason: "spam" } }, :unprocessable_entity ],
        [ :post, "/api/v1/content_reports", admin, { content_report: { reported_user_id: outsider.id, reason: "spam" } }, :created ],
        [ :get, "/api/v1/content_reports", admin, nil, :ok ],
        [ :get, "/api/v1/content_reports?view=open", admin, nil, :ok ],
        [ :get, "/api/v1/content_reports?view=resolved&per_page=1", admin, nil, :ok ],
        [ :get, "/api/v1/content_reports?user_id=#{student.id}", admin, nil, :ok ],
        [ :get, "/api/v1/content_reports?user_id=999999", admin, nil, :ok ],
        [ :get, "/api/v1/content_reports?all_schools=true", admin, nil, :ok ],
        [ :get, "/api/v1/content_reports/#{resolved.id}", admin, nil, :ok ],
        [ :patch, "/api/v1/content_reports/#{report_id.call(1)}", admin, { content_report: { status: "reviewing" } }, :ok ],
        [ :patch, "/api/v1/content_reports/#{report_id.call(1)}", admin, { content_report: { status: "pending" } }, :unprocessable_entity ],
        [ :patch, "/api/v1/content_reports/#{report_id.call(2)}", admin, { content_report: { status: "actioned", resolution_note: "Warned" } }, :ok ],
        [ :get, "/api/v1/content_reports/999999", admin, nil, :not_found ],
        [ :get, "/api/v1/content_reports", teacher, nil, :forbidden ],
        [ :get, "/api/v1/content_reports/#{resolved.id}", student, nil, :forbidden ],

        # Blocks
        [ :post, "/api/v1/user_blocks", student, { blocked_user_id: peer.id }, :created ],
        [ :post, "/api/v1/user_blocks", student, { blocked_user_id: peer.id }, :unprocessable_entity ],
        [ :post, "/api/v1/user_blocks", student, { blocked_user_id: outsider.id }, :forbidden ],
        [ :post, "/api/v1/user_blocks", teacher, { blocked_user_id: outsider.id }, :created ],
        [ :get, "/api/v1/user_blocks", student, nil, :ok ],
        [ :get, "/api/v1/safety/user_blocks", admin, nil, :ok ],
        [ :get, "/api/v1/safety/user_blocks?user_id=#{outsider.id}&per_page=1", admin, nil, :ok ],
        [ :get, "/api/v1/safety/user_blocks?user_id=abc", admin, nil, :ok ],
        [ :get, "/api/v1/safety/user_blocks", teacher, nil, :forbidden ],
        [ :delete, "/api/v1/user_blocks/#{peer.id}", student, nil, :no_content ],
        [ :delete, "/api/v1/user_blocks/#{peer.id}", student, nil, :not_found ],

        # Deletion requests
        [ :post, "/api/v1/data_deletion_requests", student, nil, :created ],
        [ :post, "/api/v1/data_deletion_requests", student, nil, :created ],
        [ :get, "/api/v1/data_deletion_requests", admin, nil, :ok ],
        [ :get, "/api/v1/data_deletion_requests/#{old_request.id}", admin, nil, :ok ],
        [ :patch, "/api/v1/data_deletion_requests/#{old_request.id + 1}", admin, { data_deletion_request: { status: "processing" } }, :ok ],
        [ :patch, "/api/v1/data_deletion_requests/#{old_request.id + 1}", admin, { data_deletion_request: { status: "completed" } }, :unprocessable_entity ],
        [ :patch, "/api/v1/data_deletion_requests/#{old_request.id + 1}", admin, { data_deletion_request: { status: "done" } }, :unprocessable_entity ],
        [ :get, "/api/v1/data_deletion_requests", teacher, nil, :forbidden ],
        [ :get, "/api/v1/data_deletion_requests/#{old_request.id}", student, nil, :forbidden ]
      ]

      baseline = legacy_responses(requests)
      [ admin, teacher, student, peer ].each do |user|
        school.school_memberships.create!(user: user, role: user.role, state: :active)
      end
      other.school_memberships.create!(user: admin, role: :student, state: :revoked)
      other.school_memberships.create!(user: student, role: :admin, state: :active)
      stale_selector = legacy_responses(requests, selector: "stale-school")

      if (output = ENV["CAPTURE_SAFETY_AND_DELETION_GOLDENS"]).present?
        File.write(output, JSON.pretty_generate(baseline) + "\n")
      end
      golden_path = output.presence || Rails.root.join("test/fixtures/school_safety_and_deletion_legacy.json")
      expected = JSON.parse(File.read(golden_path))
      assert_equal expected.size, baseline.size
      requests.each_with_index do |(method, path, _, _, _), idx|
        assert_equal expected[idx], baseline[idx], "#{method} #{path}"
        assert_equal expected[idx], stale_selector[idx], "#{method} #{path} with memberships and stale selector"
      end
    end
  end

  private

  def legacy_responses(requests, selector: nil)
    captured = nil
    reset_deterministic_sequences!
    ActiveRecord::Base.transaction(requires_new: true) do
      captured = requests.map do |method, path, user, params, expected_status|
        headers = { "Authorization" => "Bearer #{user.clerk_id}" }
        headers["X-School-Slug"] = selector if selector
        public_send(method, path, headers: headers, params: params, as: :json)
        assert_response expected_status, "#{method} #{path}"
        [ response.status, response.body.dup, normalized_headers(response) ]
      end
      raise ActiveRecord::Rollback
    end
    captured
  end

  def reset_deterministic_sequences!
    conn = ActiveRecord::Base.connection
    SEQUENCE_TABLES.each do |table|
      max_id = conn.select_value("SELECT COALESCE(MAX(id), 0) FROM #{conn.quote_table_name(table)}").to_i
      seq = conn.default_sequence_name(table, "id")
      conn.execute("SELECT setval(#{conn.quote(seq)}, #{max_id > 0 ? max_id : 1}, #{max_id > 0})")
    end
  end

  def normalized_headers(resp)
    resp.headers.to_h
      .reject { |key, _| VOLATILE_HEADERS.include?(key.downcase) }
      .sort.to_h
  end
end
