require "test_helper"
require "minitest/mock"

# Slice 10 under activation: content reports belong to the reported content's
# school, blocks are account-level with school-scoped discovery and staff
# views, and account deletion is handled only by the platform owner.
class SchoolSafetyAndDeletionTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @previous_owner = ENV["PLATFORM_OWNER_USER_ID"]
    # Production error bodies, so a 404's bytes can be compared.
    @old_details = Rails.application.env_config["action_dispatch.show_detailed_exceptions"]
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = false
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end

    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @act = School.create!(slug: "actualize", name: "Actualize", short_name: "Actualize", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"

    @csg_admin = person("csg-admin", :admin, @csg => :admin)
    @csg_teacher = person("csg-teacher", :instructor, @csg => :instructor)
    @csg_student = person("csg-student", :student, @csg => :student)
    @csg_peer = person("csg-peer", :student, @csg => :student)
    @act_admin = person("act-admin", :student, @act => :admin)
    @act_student = person("act-student", :student, @act => :student)
    @dual = person("dual", :student, @csg => :student, @act => :student)
    @observer = person("observer", :student, @csg => :observer)
    @owner = person("owner", :admin, @csg => :admin)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    @csg_cohort, @csg_channel = classroom(@csg, [ @csg_student, @csg_peer, @dual ])
    _act_cohort, @act_channel = classroom(@act, [ @act_student, @dual ])
    @csg_message = @csg_channel.messages.create!(school_id: @csg.id, author: @csg_peer, body: "CSG message")
    @act_message = @act_channel.messages.create!(school_id: @act.id, author: @act_student, body: "Actualize message")

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
    ENV["PLATFORM_OWNER_USER_ID"] = @previous_owner
    Rails.application.env_config["action_dispatch.show_detailed_exceptions"] = @old_details
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "a CSG member files reports stamped with CSG and only CSG admins hear about them" do
    perform_enqueued_jobs(only: AdminAlertJob) do
      post "/api/v1/content_reports", headers: auth(@csg_student, "csg"), as: :json,
        params: { content_report: { message_id: @csg_message.id, reason: "harassment" } }
    end
    assert_response :created
    report = ContentReport.find(json.dig("content_report", "id"))
    assert_equal @csg.id, report.school_id
    alerts = Notification.where(notifiable: report)
    assert_equal [ @csg_admin.id, @owner.id ].sort, alerts.pluck(:user_id).sort
    assert_equal [ @csg.id ], alerts.distinct.pluck(:school_id)
    assert_enqueued_with(job: PushNotificationJob, args: [ "ContentReport", report.id, alerts.order(:id).ids ])

    post "/api/v1/content_reports", headers: auth(@csg_student, "csg"), as: :json,
      params: { content_report: { reported_user_id: @csg_peer.id, reason: "spam" } }
    assert_response :created
    assert_equal @csg.id, ContentReport.find(json.dig("content_report", "id")).school_id
    # A same-school repeat still returns the reporter's real open report.
    person_report_id = json.dig("content_report", "id")
    post "/api/v1/content_reports", headers: auth(@csg_student, "csg"), as: :json,
      params: { content_report: { reported_user_id: @csg_peer.id, reason: "other" } }
    assert_response :created
    assert_equal [ person_report_id, "spam" ], json["content_report"].values_at("id", "reason")

    # Foreign content is not reportable from the CSG context.
    post "/api/v1/content_reports", headers: auth(@csg_student, "csg"), as: :json,
      params: { content_report: { message_id: @act_message.id, reason: "harassment" } }
    assert_response :not_found
    # Someone in another school answers exactly like an unknown or archived
    # account, so create can't be used to probe other schools.
    archived = person("archived", :student, @csg => :student)
    archived.update!(archived_at: Time.current)
    [ @csg_student, @csg_admin ].each do |reporter|
      bodies = [ @act_student.id, archived.id, 999_999 ].map do |user_id|
        post "/api/v1/content_reports", headers: auth(reporter, "csg"), as: :json,
          params: { content_report: { reported_user_id: user_id, reason: "spam" } }
        assert_response :not_found
        response.body
      end
      assert_equal 1, bodies.uniq.size, bodies.inspect
    end
  end

  test "an Actualize report reaches only Actualize admins, including the push" do
    perform_enqueued_jobs(only: AdminAlertJob) do
      post "/api/v1/content_reports", headers: auth(@dual, "actualize"), as: :json,
        params: { content_report: { message_id: @act_message.id, reason: "harassment" } }
    end
    assert_response :created
    report = ContentReport.find(json.dig("content_report", "id"))
    assert_equal @act.id, report.school_id
    alerts = Notification.where(notifiable: report)
    assert_equal [ [ @act_admin.id, @act.id ] ], alerts.pluck(:user_id, :school_id)

    # The push re-checks admins at send time: a CSG admin's stray row is dropped.
    stray = Notification.create!(notifiable: report, user: @csg_admin, school_id: @csg.id, notification_type: :content_report, title: "Stray", path: "/admin/moderation")
    delivered = []
    capture = ->(*args) { delivered << args[1].pluck(:user_id) }
    WebPushNotificationService.stub(:admin_alert, capture) do
      ExpoPushNotificationService.stub(:admin_alert, capture) do
        PushNotificationJob.perform_now("ContentReport", report.id, (alerts.ids + [ stray.id ]))
      end
    end
    assert_equal 2, delivered.size
    assert delivered.all? { |user_ids| user_ids == [ @act_admin.id ] }, delivered.inspect
  end

  test "school admins see and moderate only their school's reports and the platform owner sees all" do
    csg_report = ContentReport.create!(school: @csg, reporter: @csg_student, reported_user: @csg_peer, message: @csg_message, reason: :harassment)
    act_report = ContentReport.create!(school: @act, reporter: @act_student, reported_user: @dual, reason: :spam)
    unowned = ContentReport.create!(reporter: @csg_peer, reported_user: @csg_student, reason: :other)

    get "/api/v1/content_reports", headers: auth(@csg_admin, "csg")
    assert_response :ok
    assert_equal [ csg_report.id ], json["content_reports"].pluck("id")
    get "/api/v1/content_reports/#{act_report.id}", headers: auth(@csg_admin, "csg")
    assert_response :not_found
    patch "/api/v1/content_reports/#{act_report.id}", headers: auth(@csg_admin, "csg"), as: :json,
      params: { content_report: { status: "dismissed", resolution_note: "Nope" } }
    assert_response :not_found
    assert act_report.reload.status_pending?
    get "/api/v1/content_reports?user_id=#{@act_student.id}", headers: auth(@csg_admin, "csg")
    assert_equal [], json["content_reports"]
    refute json.key?("person")
    get "/api/v1/content_reports?all_schools=true", headers: auth(@csg_admin, "csg")
    assert_equal [ csg_report.id ], json["content_reports"].pluck("id")
    # Pre-activation rows stay hidden until the ownership backfill stamps them.
    get "/api/v1/content_reports/#{unowned.id}", headers: auth(@csg_admin, "csg")
    assert_response :not_found

    get "/api/v1/content_reports", headers: auth(@act_admin, "actualize")
    assert_equal [ act_report.id ], json["content_reports"].pluck("id")
    get "/api/v1/content_reports/#{csg_report.id}", headers: auth(@act_admin, "actualize")
    assert_response :not_found
    get "/api/v1/content_reports?user_id=#{@dual.id}", headers: auth(@act_admin, "actualize")
    assert_equal [ act_report.id ], json["content_reports"].pluck("id")
    assert_equal @dual.id, json.dig("person", "id")

    get "/api/v1/content_reports", headers: auth(@csg_teacher, "csg")
    assert_response :forbidden
    get "/api/v1/content_reports", headers: auth(@dual, "actualize")
    assert_response :forbidden

    get "/api/v1/content_reports", headers: auth(@owner, "csg")
    assert_equal [ csg_report.id ], json["content_reports"].pluck("id")
    get "/api/v1/content_reports?all_schools=true", headers: auth(@owner, "csg")
    assert_equal [ unowned.id, act_report.id, csg_report.id ], json["content_reports"].pluck("id")
    get "/api/v1/content_reports/#{act_report.id}", headers: auth(@owner, "csg")
    assert_response :ok
    patch "/api/v1/content_reports/#{act_report.id}", headers: auth(@owner, "csg"), as: :json,
      params: { content_report: { status: "actioned", resolution_note: "Handled by platform" } }
    assert_response :ok
    assert_equal [ "actioned", @owner.id ], act_report.reload.values_at(:status, :reviewed_by_id)
  end

  test "blocks are account-level, found in the selected school, and staff see same-school blocks" do
    post "/api/v1/user_blocks", headers: auth(@csg_student, "csg"), params: { blocked_user_id: @csg_peer.id }, as: :json
    assert_response :created
    archived = person("archived", :student, @csg => :student)
    archived.update!(archived_at: Time.current)
    [ @csg_student, @csg_admin ].each do |blocker|
      bodies = [ @act_student.id, archived.id, 999_999 ].map do |user_id|
        post "/api/v1/user_blocks", headers: auth(blocker, "csg"), params: { blocked_user_id: user_id }, as: :json
        assert_response :not_found
        response.body
      end
      assert_equal 1, bodies.uniq.size, bodies.inspect
    end

    post "/api/v1/user_blocks", headers: auth(@dual, "actualize"), params: { blocked_user_id: @act_student.id }, as: :json
    assert_response :created
    post "/api/v1/user_blocks", headers: auth(@dual, "csg"), params: { blocked_user_id: @csg_peer.id }, as: :json
    assert_response :created
    # A dual member lists and lifts blocks without choosing a school.
    get "/api/v1/user_blocks", headers: auth(@dual)
    assert_response :ok
    assert_equal [ @csg_peer.id, @act_student.id ], json["blocked_users"].pluck("id")
    # The block protects the person in every school: a CSG-made block hides
    # an Actualize classmate's messages too, because it is one account row.
    assert UserBlock.exists?(blocker: @dual, blocked_user: @act_student)

    get "/api/v1/safety/user_blocks", headers: auth(@csg_admin, "csg")
    assert_response :ok
    assert_equal [ [ @dual.id, @csg_peer.id ], [ @csg_student.id, @csg_peer.id ] ],
      json["user_blocks"].map { |block| [ block.dig("blocker", "id"), block.dig("blocked_user", "id") ] }
    get "/api/v1/safety/user_blocks?user_id=#{@act_student.id}", headers: auth(@csg_admin, "csg")
    assert_equal [], json["user_blocks"]
    refute json.key?("person")

    get "/api/v1/safety/user_blocks", headers: auth(@act_admin, "actualize")
    assert_equal [ [ @dual.id, @act_student.id ] ],
      json["user_blocks"].map { |block| [ block.dig("blocker", "id"), block.dig("blocked_user", "id") ] }
    get "/api/v1/safety/user_blocks", headers: auth(@csg_teacher, "csg")
    assert_response :forbidden

    # Leaving one school keeps the other membership and every block usable.
    @act.school_memberships.find_by!(user: @dual).update!(state: :revoked)
    delete "/api/v1/user_blocks/#{@act_student.id}", headers: auth(@dual)
    assert_response :no_content
    post "/api/v1/user_blocks", headers: auth(@dual, "csg"), params: { blocked_user_id: @csg_student.id }, as: :json
    assert_response :created
    post "/api/v1/user_blocks", headers: auth(@dual, "actualize"), params: { blocked_user_id: @act_student.id }, as: :json
    assert_response :forbidden
  end

  test "person safety counts stay inside the admin's school" do
    ContentReport.create!(school: @csg, reporter: @csg_student, reported_user: @dual, reason: :spam)
    ContentReport.create!(school: @act, reporter: @act_student, reported_user: @dual, reason: :spam)
    UserBlock.create!(blocker: @act_student, blocked_user: @dual)
    UserBlock.create!(blocker: @csg_peer, blocked_user: @dual)

    csg_context = SchoolContext.from_membership(@csg.school_memberships.find_by!(user: @csg_admin))
    counts = PersonSafety.for(viewer: @csg_admin, user_id: @dual.id, context: csg_context)
    assert_equal({ reports_about: 1, open_reports_about: 1, reports_by: 0, blocks_made: 0, blocked_by: 1 }, counts)
    teacher_context = SchoolContext.from_membership(@csg.school_memberships.find_by!(user: @csg_teacher))
    assert_nil PersonSafety.for(viewer: @csg_teacher, user_id: @dual.id, context: teacher_context)
    assert_nil PersonSafety.for(viewer: @csg_admin, user_id: @dual.id, context: nil)
  end

  test "members request their own deletion and only the platform owner processes it" do
    perform_enqueued_jobs(only: AdminAlertJob) do
      post "/api/v1/data_deletion_requests", headers: auth(@csg_student, "csg")
      assert_response :created
      csg_request_id = json.dig("data_deletion_request", "id")
      post "/api/v1/data_deletion_requests", headers: auth(@csg_student)
      assert_equal csg_request_id, json.dig("data_deletion_request", "id")
      # A dual member files once for the whole account, no school needed.
      post "/api/v1/data_deletion_requests", headers: auth(@dual)
      assert_response :created
    end
    csg_request = DataDeletionRequest.find_by!(user: @csg_student)
    dual_request = DataDeletionRequest.find_by!(user: @dual)

    # School admins never hear about a deletion request; the owner does, as a
    # platform alert with no school.
    alerts = Notification.where(notifiable_type: "DataDeletionRequest")
    assert_equal [ [ @owner.id, nil ] ], alerts.distinct.pluck(:user_id, :school_id)
    assert_equal 2, alerts.count
    stray = Notification.create!(notifiable: csg_request, user: @csg_admin, notification_type: :data_deletion_request, title: "Stray", path: "/admin/moderation")
    delivered = []
    capture = ->(*args) { delivered << args[1].pluck(:user_id) }
    WebPushNotificationService.stub(:admin_alert, capture) do
      ExpoPushNotificationService.stub(:admin_alert, capture) do
        PushNotificationJob.perform_now("DataDeletionRequest", csg_request.id, alerts.where(notifiable: csg_request).ids + [ stray.id ])
      end
    end
    assert_equal 2, delivered.size
    assert delivered.all? { |user_ids| user_ids == [ @owner.id ] }, delivered.inspect

    [ [ @csg_admin, "csg" ], [ @act_admin, "actualize" ] ].each do |admin, slug|
      get "/api/v1/data_deletion_requests", headers: auth(admin, slug)
      assert_response :forbidden
      get "/api/v1/data_deletion_requests/#{csg_request.id}", headers: auth(admin, slug)
      assert_response :forbidden
      patch "/api/v1/data_deletion_requests/#{csg_request.id}", headers: auth(admin, slug), as: :json,
        params: { data_deletion_request: { status: "processing" } }
      assert_response :forbidden
    end
    assert csg_request.reload.status_pending?

    get "/api/v1/data_deletion_requests", headers: auth(@owner)
    assert_response :ok
    assert_equal [ dual_request.id, csg_request.id ], json["data_deletion_requests"].pluck("id")
    patch "/api/v1/data_deletion_requests/#{csg_request.id}", headers: auth(@owner), as: :json,
      params: { data_deletion_request: { status: "processing" } }
    assert_response :ok
    patch "/api/v1/data_deletion_requests/#{csg_request.id}", headers: auth(@owner), as: :json,
      params: { data_deletion_request: { status: "completed", retention_note: "Deleted per runbook" } }
    assert_response :ok
    assert_equal [ "completed", @owner.id ], csg_request.reload.values_at(:status, :resolved_by_id)

    # Without a configured owner nobody processes or hears about the queue.
    ENV["PLATFORM_OWNER_USER_ID"] = nil
    get "/api/v1/data_deletion_requests", headers: auth(@owner)
    assert_response :forbidden
    assert_no_difference -> { Notification.count } do
      perform_enqueued_jobs(only: AdminAlertJob) do
        post "/api/v1/data_deletion_requests", headers: auth(@act_student)
        assert_response :created
      end
    end
  end

  test "F7 scoped sessions identify the deletion operator for the Safety page" do
    SchoolCommunityPolicy.create!(school: @act, version: "test-v1",
      privacy_url: "https://school.example.test/privacy", terms_url: "https://school.example.test/terms",
      deletion_url: "https://school.example.test/account-deletion")
    [ [ @owner, "csg", true ], [ @csg_admin, "csg", false ], [ @act_admin, "actualize", false ] ].each do |user, slug, allowed|
      post "/api/v1/sessions", headers: auth(user, slug)
      assert_response :ok
      assert_equal allowed, json.dig("user", "is_platform_owner")
      get "/api/v1/session", headers: auth(user, slug)
      assert_response :ok
      assert_equal allowed, json.dig("user", "is_platform_owner")
    end
    ENV["ACTIVE_SCHOOL_SLUGS"] = nil
    get "/api/v1/session", headers: auth(@csg_admin)
    assert_response :ok
    refute json.fetch("user").key?("is_platform_owner")
  end

  test "observers are denied every safety and deletion endpoint" do
    ObserverAcknowledgement.create!(school: @csg, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    report = ContentReport.create!(school: @csg, reporter: @csg_student, reported_user: @csg_peer, reason: :spam)
    request = DataDeletionRequest.create!(user: @csg_student)
    [
      [ :post, "/api/v1/content_reports", { content_report: { reported_user_id: @csg_peer.id, reason: "spam" } } ],
      [ :get, "/api/v1/content_reports", nil ],
      [ :get, "/api/v1/content_reports/#{report.id}", nil ],
      [ :patch, "/api/v1/content_reports/#{report.id}", { content_report: { status: "dismissed" } } ],
      [ :get, "/api/v1/user_blocks", nil ],
      [ :post, "/api/v1/user_blocks", { blocked_user_id: @csg_peer.id } ],
      [ :delete, "/api/v1/user_blocks/#{@csg_peer.id}", nil ],
      [ :get, "/api/v1/safety/user_blocks", nil ],
      [ :post, "/api/v1/data_deletion_requests", nil ],
      [ :get, "/api/v1/data_deletion_requests", nil ],
      [ :get, "/api/v1/data_deletion_requests/#{request.id}", nil ],
      [ :patch, "/api/v1/data_deletion_requests/#{request.id}", { data_deletion_request: { status: "processing" } } ]
    ].each do |method, path, params|
      [ "csg", nil ].each do |slug|
        public_send(method, path, headers: auth(@observer, slug), params: params, as: :json)
        assert_response :forbidden, "#{method} #{path} (#{slug.inspect})"
        assert_equal "observer_read_only", json["code"], "#{method} #{path} (#{slug.inspect})"
      end
    end
    assert_equal 1, ContentReport.count
    assert_equal 1, DataDeletionRequest.count
    assert_equal 0, UserBlock.count
  end

  test "a dual reporter re-reporting from another school sees nothing of the first school's report" do
    # An Actualize admin who is also a CSG student, already reported by @dual in Actualize.
    target = person("target", :student, @csg => :student, @act => :admin)
    @csg_cohort.enrollments.create!(user: target, school_id: @csg.id, curriculum_id: @csg_cohort.curriculum_id, status: :active)
    existing = ContentReport.create!(school: @act, reporter: @dual, reported_user: target, reason: :harassment, details: "First report",
      status: :reviewing, reviewed_by: @act_admin, resolution_note: "Actualize-only note")

    expected = {
      "id" => 0, "reason" => "spam", "details" => "Again", "status" => "pending", "resolved_at" => nil,
      "reporter" => { "id" => @dual.id, "full_name" => @dual.full_name, "email" => @dual.email, "role" => "student" },
      "reported_user" => { "id" => target.id, "full_name" => target.full_name, "email" => target.email, "role" => "student" },
      "message" => nil, "reviewed_by" => nil
    }
    2.times do |attempt|
      # The second attempt comes after @dual lost access to Actualize.
      @act.school_memberships.find_by!(user: @dual).update!(state: :revoked) if attempt == 1
      travel 1.hour
      assert_no_difference -> { ContentReport.count } do
        post "/api/v1/content_reports", headers: auth(@dual, "csg"), as: :json,
          params: { content_report: { reported_user_id: target.id, reason: "spam", details: "Again" } }
      end
      assert_response :created
      receipt = json["content_report"]
      assert_equal expected, receipt.except("created_at")
      refute_equal existing.id, receipt["id"]
      assert_in_delta Time.current, Time.iso8601(receipt["created_at"]), 5
      assert_operator Time.iso8601(receipt["created_at"]), :>, existing.created_at + 30.minutes
      [ "Actualize-only note", "First report", "harassment", "reviewing", @act_admin.email ].each { |text| refute_includes response.body, text }
    end
    # The receipt is validated like a new report.
    post "/api/v1/content_reports", headers: auth(@dual, "csg"), as: :json,
      params: { content_report: { reported_user_id: target.id, reason: "spam", details: "x" * 1001 } }
    assert_response :unprocessable_entity
    assert_equal [ @act.id, "reviewing" ], existing.reload.values_at(:school_id, :status)
  end

  test "after a rollback to flag-off, CSG moderation never reaches another school's reports" do
    csg_report = ContentReport.create!(school: @csg, reporter: @csg_student, reported_user: @dual, reason: :spam)
    unowned = ContentReport.create!(reporter: @csg_peer, reported_user: @dual, reason: :other)
    act_report = ContentReport.create!(school: @act, reporter: @act_student, reported_user: @dual, reason: :harassment)
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""

    get "/api/v1/content_reports", headers: auth(@csg_admin)
    assert_response :ok
    assert_equal [ unowned.id, csg_report.id ], json["content_reports"].pluck("id")
    get "/api/v1/content_reports/#{act_report.id}", headers: auth(@csg_admin)
    assert_response :not_found
    patch "/api/v1/content_reports/#{act_report.id}", headers: auth(@csg_admin), as: :json, params: { content_report: { status: "dismissed", resolution_note: "x" } }
    assert_response :not_found
    assert_equal 2, PersonSafety.for(viewer: @csg_admin, user_id: @dual.id)[:reports_about]
  end

  test "moderation payloads show each person's role in that school, not the global one" do
    # A CSG admin who is a student at Actualize.
    crossover = person("crossover", :admin, @csg => :admin, @act => :student)
    report = ContentReport.create!(school: @act, reporter: @act_student, reported_user: crossover, reason: :spam, reviewed_by: @owner, status: :reviewing)
    UserBlock.create!(blocker: @act_student, blocked_user: crossover)

    get "/api/v1/content_reports", headers: auth(@act_admin, "actualize")
    entry = json["content_reports"].sole
    assert_equal [ "student", "student", nil ], [ entry.dig("reporter", "role"), entry.dig("reported_user", "role"), entry.dig("reviewed_by", "role") ]
    get "/api/v1/content_reports/#{report.id}", headers: auth(@act_admin, "actualize")
    assert_equal "student", json.dig("content_report", "reported_user", "role")
    get "/api/v1/safety/user_blocks", headers: auth(@act_admin, "actualize")
    assert_equal %w[student student], json["user_blocks"].sole.values_at("blocker", "blocked_user").map { |user| user["role"] }

    # Across schools the owner sees each report's own-school roles.
    csg_report = ContentReport.create!(school: @csg, reporter: @csg_student, reported_user: crossover, reason: :spam)
    get "/api/v1/content_reports?all_schools=true", headers: auth(@owner, "csg")
    roles = json["content_reports"].to_h { |row| [ row["id"], row.dig("reported_user", "role") ] }
    assert_equal({ csg_report.id => "admin", report.id => "student" }, roles)
  end

  test "the platform owner's moderation access is logged and a school admin's is not" do
    report = ContentReport.create!(school: @act, reporter: @act_student, reported_user: @dual, reason: :spam)
    log = StringIO.new
    logger = ActiveSupport::Logger.new(log)
    Rails.logger.broadcast_to(logger)
    get "/api/v1/content_reports/#{report.id}", headers: auth(@owner, "csg")
    assert_response :ok
    get "/api/v1/content_reports", headers: auth(@csg_admin, "csg")
    assert_response :ok
    lines = log.string.lines.grep(/\[PlatformOwner\]/)
    assert_equal [ "[PlatformOwner] authorized user_id=#{@owner.id} action=api/v1/content_reports#show\n" ], lines
  ensure
    Rails.logger.stop_broadcasting_to(logger) if logger
  end

  test "a malformed platform owner ID names nobody for alerts, pushes or the queue" do
    request = DataDeletionRequest.create!(user: @csg_student)
    [ "#{@owner.id}-disabled", " #{@owner.id} ", "0#{@owner.id}", "#{@owner.id}.0", "+#{@owner.id}", "", "owner" ].each do |value|
      ENV["PLATFORM_OWNER_USER_ID"] = value
      assert_nil PlatformOwner.user, value.inspect
      refute PlatformOwner.granted_to?(@owner), value.inspect
      assert_empty NotificationDeliveryService.admin_alert(request, push: false), value.inspect
      get "/api/v1/data_deletion_requests", headers: auth(@owner)
      assert_response :forbidden, value.inspect
    end

    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
    assert_equal @owner, PlatformOwner.user
    @owner.update!(archived_at: Time.current)
    assert_nil PlatformOwner.user
  end

  private

  def person(name, legacy_role, memberships)
    user = User.create!(clerk_id: "safety10-#{name}", email: "safety10-#{name}@example.test", first_name: name.titleize, last_name: "User", role: legacy_role)
    user.school_memberships.where.not(school_id: memberships.keys.map(&:id)).delete_all
    memberships.each { |school, role| school.school_memberships.find_or_initialize_by(user: user).update!(role: role, state: :active) }
    user
  end

  def classroom(school, students)
    curriculum = Curriculum.create!(name: "#{school.name} Safety Cur", school_id: school.id)
    cohort = Cohort.create!(name: "#{school.name} Safety Cohort", curriculum: curriculum, school_id: school.id, start_date: Date.current - 5, status: :active)
    students.each { |student| cohort.enrollments.create!(user: student, school_id: school.id, curriculum_id: curriculum.id, status: :active) }
    workspace = Workspace.create!(name: "#{school.name} Safety WS", slug: "safety10-ws-#{school.slug}", workspace_type: :cohort, cohort: cohort, school_id: school.id)
    channel = workspace.channels.create!(name: "Safety Chat", cohort: cohort, school_id: school.id)
    [ cohort, channel ]
  end

  def auth(user, slug = nil)
    headers = { "Authorization" => "Bearer #{user.clerk_id}" }
    headers["X-School-Slug"] = slug if slug
    headers
  end

  def json
    JSON.parse(response.body)
  end
end
