require "test_helper"
require "minitest/mock"
require_relative "../support/row_lock_race_helpers"

# "Also email" on a cohort Update. A school admin confirms the email an Update
# would send; posting it queues one email occasion, and each learner gets their
# own copy at the next eligible hourly tick. Posting again or editing never
# sends twice, and lost authority holds unsent mail for reassignment.
class CohortEmailUpdateEmailTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  KEY_ENV = CohortEmails::RecipientKey::ENV_NAME
  ENV_KEYS = [ "ACTIVE_SCHOOL_SLUGS", "PUBLIC_FRONTEND_URL", "RESEND_FROM_EMAIL", "SCHOOL_SEND_BUDGETS", KEY_ENV ].freeze
  NOW = Time.utc(2027, 3, 15, 8, 30) # a Monday, before the 09:00-12:00 UTC window
  TICK = Time.utc(2027, 3, 15, 9)
  START = Date.new(2027, 3, 15)
  WINDOW = { "weekdays" => CohortEmails::TemplateRules::WEEKDAYS, "start_minute" => 540, "end_minute" => 720 }.freeze
  EMAIL_WRITE = /\b(?:INSERT\s+INTO|UPDATE|DELETE\s+FROM)\s+"?cohort_email_/i
  OPTIONS_WRITE = /\AUPDATE "announcements" SET .*"cohort_email_options"/i
  RACE_LOCK_TIMEOUT = "5s".freeze
  TITLE = "Room change tonight".freeze
  BODY = "Class meets in room 4 tonight. Bring your laptop.".freeze

  # With prepared statements off (the transaction-pooler CI mode), binds arrive as literals.
  # Both forms compare equal once every bind or integer literal reads "?".
  def self.binds(sql) = sql.gsub(/\$\d+|(?<=[=(,\s])\d+(?=[),\s]|\z)/, "?")

  setup do
    @threads, @users, @schools = [], [], []
    @elapsed = 0
    @prefix = "update-email-#{SecureRandom.hex(4)}"
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    ENV["PUBLIC_FRONTEND_URL"] = "https://learn.example.test"
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    ENV[KEY_ENV] = { current: "k1", keys: { k1: "cd" * 32 } }.to_json
    ENV.delete("SCHOOL_SEND_BUDGETS")
    @created_csg = School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: "UTC") unless School.csg
    @school = school("North")
    @other = school("West")
    @setting = SchoolSetting.find_by!(school_id: @school.id)
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Synthetic course")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Synthetic cohort", start_date: START,
      end_date: START + 30, status: :active)
    @admin = person("Avery-Admin", @school, :admin)
    @backup = person("Blake-Backup", @school, :admin)
    @instructor = person("Indy-Instructor", @school, :instructor)
    CohortInstructorAssignment.create!(cohort: @cohort, user: @instructor)
    CohortEmailConfiguration.create!(school: @school, cohort: @cohort, send_window_override: WINDOW)
    @mapping = CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: "program_lead", staff_user: @admin)
    CohortEmailRoleAssignment.create!(school: @school, cohort: @cohort, role_key: "lead_instructor", staff_user: @instructor)
  end

  teardown do
    finish_test_threads(@threads)
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] } if @original_env
    @schools.each do |school|
      cohort_ids = Cohort.where(school_id: school.id).ids
      Notification.where(school_id: school.id).delete_all
      Announcement.where(school_id: school.id).delete_all
      [
        CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailScheduleRevision,
        CohortEmailDispatchControl, CohortEmailRoleAssignment, CohortEmailConfiguration, CohortEmailTriggerEvent,
        CohortEmailTemplateVersion, PendingSchoolMailAcceptance, SchoolMailDelivery, SchoolSendHold, CohortInstructorAssignment,
        Enrollment, CalendarSubscription, SchoolAuditEvent, SchoolSetting
      ].each { |model| model.where(school_id: school.id).delete_all }
      ActivityEvent.where(cohort_id: cohort_ids).delete_all
      SchoolMembership.where(school_id: school.id).delete_all
      Cohort.where(id: cohort_ids).delete_all
      Curriculum.where(school_id: school.id).delete_all
    end
    DataDeletionRequest.where(user_id: @users.map(&:id)).delete_all
    DataDeletionRequest.where(resolved_by_id: @users.map(&:id)).delete_all
    delete_test_users(*@users)
    @schools.each(&:delete)
    if @created_csg
      SchoolAuditEvent.where(school_id: @created_csg.id).delete_all
      @created_csg.delete
    end
    NonTransactionalTestCleanup.clean_delivery_signals!
  end

  test "an admin confirms, posting queues one email, and posting again or editing adds no send" do
    learners = %w[Ada Grace].map { |name| learner(name) }
    travel_to(NOW) do
      options = email_options(@admin)
      assert_response :ok
      assert_equal [ [ "school", "North School" ], [ "program_lead", @admin.full_name ] ],
        options.fetch("signers").map { |signer| signer.values_at("role_key", "name") }
      assert_equal({ "students" => 2 }, options.fetch("audience"))

      preview = email_preview(@admin)
      assert_response :ok
      OpenapiContract.validate_request!(request)
      assert_equal TITLE, preview.dig("preview", "subject")
      assert_includes preview.dig("preview", "body"), "room 4"
      assert_equal [ @admin.full_name, "program_lead" ], [ preview.dig("preview", "signature", "name"), preview.dig("preview", "signer", "role_key") ]

      created = post_update(@admin, cohort_email: confirmation(preview))
      assert_response :created
      OpenapiContract.validate_request!(request)
      assert_equal "queued", created.dig("announcement", "cohort_email", "state")
      assert_equal({ "queued" => 2, "sent" => 0, "needs_review" => 0, "not_sent" => 0 }, created.dig("announcement", "cohort_email", "counts"))
      @update = Announcement.find(created.dig("announcement", "id"))

      # Posting again, a retried create and an edit with the same words add nothing.
      patch_update(@admin, @update.id, status: "published")
      assert_response :ok
      as(@admin) do |headers|
        post "/api/v1/announcements", headers:, as: :json, params: { title: TITLE, body: BODY, audience: "cohort",
          cohort_id: @cohort.id, status: "published", client_request_id: @update.client_request_id, cohort_email: confirmation(preview) }
      end
      assert_equal [ 201, @update.id ], [ response.status, payload.dig("announcement", "id") ]
      patch_update(@admin, @update.id, pinned: true)
      assert_response :ok
    end

    occurrence = update_occurrence(@update)
    assert_equal [ "announcement", "_ad_hoc", "announcement:#{@update.id}", @admin.id, "active" ],
      occurrence.values_at(:source_kind, :template_key, :occurrence_key, :created_by_id, :state)
    assert_equal 1, CohortEmailOccurrence.where(school: @school).count
    rows = deliveries(occurrence)
    assert_equal learners.map(&:id).sort, rows.map(&:recipient_user_id)
    assert_equal [ [ "planned", TICK ] ], rows.map { |row| [ row.state, row.next_eligible_at ] }.uniq
    assert_equal learners.map(&:id).sort, Notification.where(notifiable: @update).pluck(:user_id).sort & learners.map(&:id),
      "The Update appears in the app as usual"
    options = @update.reload.cohort_email_options
    assert_equal [ true, @admin.id, "program_lead", @admin.id, "required_logistics", occurrence.id ],
      options.values_at("consent", "actor_id", "signer_role_key", "signer_user_id", "category", "occurrence_id")
    assert_equal WINDOW, options.fetch("send_window")
    assert_equal @setting.reload.cohort_email_activation_version, options.fetch("activation_version")
    assert_equal 1, SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.update_email_queued").count

    # A new process at the next tick finds the committed intent.
    sent = []
    dispatch(NOW + 20.minutes, sent, transport: refusing_transport)
    dispatch(TICK, sent)
    dispatch(TICK + 5.minutes, sent, transport: refusing_transport)
    assert_equal learners.map(&:email).sort, sent.pluck("to").sort
    assert_equal [ TITLE ], sent.pluck("subject").uniq
    assert sent.all? { |mail| mail.fetch("html").include?(@admin.full_name) && mail.fetch("html").include?("room 4") }

    # Editing the words after the email went changes nothing for the sent copies.
    travel_to(TICK + 10.minutes) do
      patch_update(@admin, @update.id, title: TITLE, body: "Class meets in room 5 tonight.")
      assert_response :ok
      assert_equal "sent", payload.dig("announcement", "cohort_email", "state")
    end
    dispatch(TICK + 1.hour, sent, transport: refusing_transport)
    assert_equal 2, sent.size
    assert_equal 1, CohortEmailOccurrence.where(school: @school).count
  end

  test "also email starts off, material edits clear consent and a draft's confirmation posts later" do
    learner("Ada")
    travel_to(NOW) do
      plain = post_update(@admin, title: "No email")
      assert_response :created
      assert_nil plain.dig("announcement", "cohort_email"), "Unchecked: no email, no options"
      assert_equal({}, Announcement.find(plain.dig("announcement", "id")).cohort_email_options)

      draft = post_update(@admin, status: "draft", cohort_email: confirmation(email_preview(@admin, signer_role_key: "school")))
      assert_response :created
      assert_equal "confirmed", draft.dig("announcement", "cohort_email", "state")
      assert_equal @admin.full_name, draft.dig("announcement", "cohort_email", "confirmed_by")
      @draft = Announcement.find(draft.dig("announcement", "id"))

      patch_update(@backup, @draft.id, pinned: true)
      assert_equal true, @draft.reload.cohort_email_options["consent"], "Pinning isn't a material edit"
      patch_update(@backup, @draft.id, body: "#{BODY} Edited.")
      assert_response :ok
      assert_equal [ false, nil, "material_edit" ], @draft.reload.cohort_email_options.values_at("consent", "actor_id", "cleared_reason")
      assert_equal "off", payload.dig("announcement", "cohort_email", "state")
      patch_update(@admin, @draft.id, status: "published")
      assert_response :ok
      assert_nil update_occurrence(@draft), "Without a fresh confirmation the post is in-app only"

      second = post_update(@admin, title: "Second", status: "draft",
        cohort_email: confirmation(email_preview(@admin, title: "Second", signer_role_key: "school")))
      second_id = second.dig("announcement", "id")
      patch_update(@backup, second_id, status: "published")
      assert_response :ok
      assert_equal "queued", payload.dig("announcement", "cohort_email", "state"), "Another admin posts the confirmed draft"
      assert_equal @admin.id, update_occurrence(Announcement.find(second_id)).created_by_id

      third = post_update(@admin, title: "Third", status: "draft",
        cohort_email: confirmation(email_preview(@admin, title: "Third", signer_role_key: "school")))
      patch_update(@admin, third.dig("announcement", "id"), status: "published", cohort_email: { enabled: false })
      assert_response :ok
      assert_nil update_occurrence(Announcement.find(third.dig("announcement", "id"))), "Turned off before posting"

      # A stored confirmation from before cohort email was switched off and on again.
      fourth_id = post_update(@admin, title: "Fourth", status: "draft",
        cohort_email: confirmation(email_preview(@admin, title: "Fourth", signer_role_key: "school"))).dig("announcement", "id")
      @setting.reload.update_columns(cohort_email_activation_version: @setting.cohort_email_activation_version + 1)
      patch_update(@backup, fourth_id, status: "published")
      assert_equal [ 409, "update_email_reconfirm" ], [ response.status, payload.fetch("code") ]
      assert_equal "draft", Announcement.find(fourth_id).status, "Nothing posts until the admin confirms again or turns email off"
      patch_update(@backup, fourth_id, status: "published", cohort_email: { enabled: false })
      assert_response :ok
      assert_nil update_occurrence(Announcement.find(fourth_id))
    end
  end

  test "an instructor posting clears consent and posts in app, and instructors cannot email a cohort" do
    ada = learner("Ada")
    travel_to(NOW) do
      email_options(@instructor)
      assert_response :forbidden
      email_preview(@instructor, signer_role_key: "lead_instructor")
      assert_response :forbidden
      other_admin = person("Olive-Other", @other, :admin)
      email_options(other_admin, school: @other)
      assert_response :not_found
      email_preview(other_admin, school: @other)
      assert_response :not_found
      post_update(@instructor, cohort_email: { enabled: true, category: "optional", signer_role_key: "lead_instructor",
        preview_digest: "x", activation_version: @setting.cohort_email_activation_version })
      assert_equal [ 403, "forbidden" ], [ response.status, payload.fetch("code") ]
      assert_equal 0, Announcement.where(school_id: @school.id).count, "A refused email refuses the whole post"

      # The instructor's own draft, which an admin confirmed email for.
      @id = post_update(@instructor, status: "draft").dig("announcement", "id")
      patch_update(@admin, @id, cohort_email: confirmation(email_preview(@admin)))
      assert_equal "confirmed", payload.dig("announcement", "cohort_email", "state")
      patch_update(@instructor, @id, status: "published")
      assert_response :ok
      assert_equal "published", payload.dig("announcement", "status")
      assert_nil payload.dig("announcement", "cohort_email"), "Instructors don't see email status"
    end
    update = Announcement.find(@id)
    assert_equal [ false, nil, nil, "instructor_post" ], update.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason")
    assert_nil update_occurrence(update)
    assert Notification.exists?(notifiable: update, user_id: ada.id), "The in-app Update still reaches the cohort"
    assert_equal 0, CohortEmailOccurrence.where(school: @school).count
  end

  test "global, scheduled and already posted Updates refuse email, and previews explain bad copy" do
    learner("Ada")
    travel_to(NOW) do
      request = confirmation(email_preview(@admin))
      as(@admin) do |headers|
        post "/api/v1/announcements", headers:, as: :json,
          params: { title: TITLE, body: BODY, audience: "global", status: "published", cohort_email: request }
      end
      assert_equal [ 422, "cohort_only" ], [ response.status, payload.fetch("code") ]
      post_update(@admin, status: "draft", cohort_email: request, extra: { scheduled_for: (NOW + 1.day).iso8601 })
      assert_equal [ 422, "schedule_without_email" ], [ response.status, payload.fetch("code") ]
      posted = post_update(@admin)
      patch_update(@admin, posted.dig("announcement", "id"), cohort_email: request)
      assert_equal [ 422, "already_posted" ], [ response.status, payload.fetch("code") ]

      post_update(@admin, body: "#{BODY} Changed after preview.", cohort_email: request)
      assert_equal [ 409, "preview_changed" ], [ response.status, payload.fetch("code") ]
      post_update(@admin, cohort_email: request.merge(activation_version: request[:activation_version] + 1))
      assert_equal [ 409, "activation_changed" ], [ response.status, payload.fetch("code") ]
      post_update(@admin, cohort_email: { enabled: "yes" })
      assert_equal [ 422, "invalid_request" ], [ response.status, payload.fetch("code") ]

      email_preview(@admin, signer_role_key: "lead_instructor")
      assert_equal [ 422, "signer_unavailable" ], [ response.status, payload.fetch("code") ]
      email_preview(@admin, title: "T" * 151)
      assert_equal [ 422, "invalid_draft", "Shorten the title to 150 characters to email this Update." ],
        [ response.status, payload.fetch("code"), payload.fetch("error") ]
      email_preview(@admin, body: "Use {last_name}")
      assert_equal [ 422, "invalid_draft" ], [ response.status, payload.fetch("code") ]
      email_preview(@admin, body: "Join at https://meet.example.test/room today.")
      assert_equal [ 422, "unsafe_preview_link" ], [ response.status, payload.fetch("code") ]
    end
    assert_equal 0, CohortEmailOccurrence.where(school: @school).count
    assert_equal 1, Announcement.where(school_id: @school.id).count
  end

  test "a pause holds email while the Update appears in app, and required mail at cutoff alerts with a resolution" do
    learners = %w[Ada Grace].map { |name| learner(name) }
    pause(true)
    travel_to(NOW) { @update = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id")) }
    assert_response :created
    assert_equal learners.map(&:id).sort, Notification.where(notifiable: @update, user_id: learners.map(&:id)).pluck(:user_id).sort
    sent = []
    dispatch(TICK, sent, transport: refusing_transport)
    dispatch(TICK + 1.day, sent, transport: refusing_transport)
    assert_equal %w[planned], deliveries(update_occurrence(@update)).map(&:state).uniq, "Paused mail waits"

    cutoff = update_occurrence(@update).expires_at
    travel_to(cutoff + 1.hour) do
      CohortEmails::TickRunner.new(clock: -> { cutoff + 1.hour }, live_clock: -> { cutoff + 1.hour }, transport: refusing_transport).call
    end
    rows = deliveries(update_occurrence(@update))
    assert_equal %w[expired], rows.map(&:state).uniq
    items = CohortEmailAttentionItem.open.where(cohort: @cohort, reason_code: "required_mail_at_cutoff")
    assert_equal rows.map(&:id).sort, items.pluck(:recipient_delivery_id).sort
    item = CohortEmails::AttentionResolution.payload(items.first, actionable: true)
    assert item.fetch(:can_resolve_separately), "The usual resolution action is offered"
    assert item.fetch(:can_record_replacement)
    refute item.fetch(:can_reconfirm_update)
    assert_nil item.fetch(:announcement_id)
    travel_to(cutoff + 2.hours) do
      patch_update(@admin, @update.id, pinned: true)
      assert_equal "stopped", payload.dig("announcement", "cohort_email", "state")
    end
  end

  test "archiving the Update or turning its email off stops unsent mail" do
    learner("Ada")
    travel_to(NOW) do
      @archived = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id"))
      @turned_off = Announcement.find(post_update(@admin, title: "Second", cohort_email: confirmation(email_preview(@admin, title: "Second")))
        .dig("announcement", "id"))
      as(@admin) { |headers| delete "/api/v1/announcements/#{@archived.id}", headers: }
      assert_response :ok
      assert_equal [ "archived", "stopped" ], [ payload.dig("announcement", "status"), payload.dig("announcement", "cohort_email", "state") ]
      patch_update(@admin, @turned_off.id, cohort_email: { enabled: false })
      assert_response :ok
      assert_equal "stopped", payload.dig("announcement", "cohort_email", "state")
    end
    [ @archived, @turned_off ].each do |update|
      assert_equal "cancelled", update_occurrence(update).state
      assert_equal [ [ "cancelled", "update_archived" ] ], deliveries(update_occurrence(update)).map { |row| row.values_at(:state, :reason_code) }.uniq
    end
    dispatch(TICK, [], transport: refusing_transport)
    assert_equal 1, SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.update_email_stopped", subject_id: update_occurrence(@archived).id).count
  end

  test "stopping an Update retires private copies and closes ordinary and private hold alerts" do
    excluded, public_recipient = %w[Ada Grace].map { |name| learner(name) }
    travel_to(NOW) do
      posted = post_update(@admin, cohort_email: confirmation(email_preview(@admin)))
      assert_response :created
      @update = Announcement.find(posted.dig("announcement", "id"))
    end
    occurrence = update_occurrence(@update)
    by_user = deliveries(occurrence).index_by(&:recipient_user_id)
    alerts = by_user.values.map do |delivery|
      delivery.update!(state: "held", reason_code: "email_budget")
      CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, dedupe_key: "required_mail_held:delivery:#{delivery.id}",
        reason_code: "required_mail_held", occurrence_id: occurrence.id, recipient_delivery_id: delivery.id)
    end
    private_alert = alerts.find { |alert| alert.recipient_delivery_id == by_user.fetch(excluded.id).id }
    hold = DataDeletionRequest.create!(user: excluded)

    travel_to(NOW + 5.minutes) do
      patch_update(@admin, @update.id, cohort_email: { enabled: false })
      assert_response :ok
      assert_equal "stopped", payload.dig("announcement", "cohort_email", "state")
      assert_equal [ "skipped", "not_eligible_for_email" ], by_user.fetch(excluded.id).reload.values_at(:state, :reason_code)
      assert_equal [ "cancelled", "update_archived" ], by_user.fetch(public_recipient.id).reload.values_at(:state, :reason_code)
      assert_equal [ "no_longer_applicable" ], alerts.map { |alert| alert.reload.resolution_code }.uniq
      assert_empty CohortEmailAttentionItem.open.where(occurrence_id: occurrence.id)
      event = SchoolAuditEvent.find_by!(school_id: @school.id, action: "cohort_email.update_email_stopped", subject_id: occurrence.id)
      assert_equal 1, event.details.fetch("stopped")
      hold.update!(status: :declined, resolved_by: @backup, resolved_at: Time.current, retention_note: "Synthetic")
      refute CohortEmails::AttentionManager.visible_scope(@cohort).exists?(private_alert.id)
    end
    dispatch(TICK, [], transport: refusing_transport)
  end

  test "new words without a fresh confirmation hold unsent email until an admin confirms them" do
    learners = %w[Ada Grace].map { |name| learner(name) }
    travel_to(NOW) do
      @update = Announcement.find(post_update(@instructor, status: "draft").dig("announcement", "id"))
      patch_update(@admin, @update.id, status: "published", cohort_email: confirmation(email_preview(@admin)))
      assert_equal "queued", payload.dig("announcement", "cohort_email", "state")
    end
    occurrence = update_occurrence(@update)
    travel_to(NOW + 5.minutes) do
      patch_update(@instructor, @update.id, cohort_email: { enabled: false })
      assert_response :forbidden
      assert @update.reload.cohort_email_options.fetch("consent")
      assert_equal %w[planned], deliveries(occurrence).map(&:state).uniq

      patch_update(@instructor, @update.id, title: TITLE, body: "Class meets in room 5 tonight.")
      assert_response :ok
    end
    assert_equal "review_required", occurrence.reload.state
    assert_equal [ [ "review_required", "reapproval_required" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }.uniq
    assert_equal deliveries(occurrence).map { |row| "reapproval_required:delivery:#{row.id}" }.sort,
      CohortEmailAttentionItem.open.where(cohort: @cohort).pluck(:dedupe_key).sort
    assert_equal [ false, "material_edit" ], @update.reload.cohort_email_options.values_at("consent", "cleared_reason")
    travel_to(NOW + 5.minutes) do
      as(@admin) do |headers|
        get "/api/v1/cohorts/#{@cohort.id}/email_attention_items", headers:
      end
      assert_response :ok
      items = payload.fetch("items")
      assert_equal learners.size, items.size
      assert items.none? { |item| item.fetch("can_reconfirm_one_off") || item.fetch("can_reapprove") }
      assert items.all? { |item| item.fetch("can_reconfirm_update") && item.fetch("announcement_id") == @update.id }

      as(@backup) do |headers|
        post "/api/v1/cohorts/#{@cohort.id}/email_one_offs/#{occurrence.id}/confirm", headers:, as: :json,
          params: { signer_role_key: "school", message_digest: occurrence.message_snapshot.fetch("message_digest"),
            activation_version: @setting.reload.cohort_email_activation_version }
      end
      assert_response :not_found
      assert_equal "review_required", occurrence.reload.state
    end
    sent = []
    dispatch(TICK, sent, transport: refusing_transport)

    travel_to(TICK + 10.minutes) do
      patch_update(@backup, @update.id, pinned: true)
      assert_equal "needs_confirmation", payload.dig("announcement", "cohort_email", "state")
      request = confirmation(email_preview(@backup, body: "Class meets in room 5 tonight.", signer_role_key: "school"), user: @backup)
      patch_update(@backup, @update.id, title: TITLE, body: "Class meets in room 5 tonight.", cohort_email: request)
      assert_response :ok
      assert_equal "queued", payload.dig("announcement", "cohort_email", "state")
    end
    assert_equal [ "active", @backup.id ], occurrence.reload.values_at(:state, :created_by_id)
    assert_equal [ [ "planned", Time.utc(2027, 3, 15, 10) ] ], deliveries(occurrence).map { |row| [ row.state, row.next_eligible_at ] }.uniq
    assert_empty CohortEmailAttentionItem.open.where(cohort: @cohort)
    dispatch(Time.utc(2027, 3, 15, 10), sent)
    dispatch(Time.utc(2027, 3, 15, 10, 5), sent, transport: refusing_transport)
    assert_equal learners.map(&:email).sort, sent.pluck("to").sort
    assert sent.all? { |mail| mail.fetch("html").include?("room 5") && mail.fetch("html").include?("North School") }
    assert_equal 1, SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.update_email_reconfirmed").count
  end

  test "editing an Update retires privately excluded copies and closes their old alerts" do
    recipient = learner("Ada")
    travel_to(NOW) do
      posted = post_update(@admin, cohort_email: confirmation(email_preview(@admin)))
      assert_response :created
      @update = Announcement.find(posted.dig("announcement", "id"))
    end
    occurrence = update_occurrence(@update)
    delivery = deliveries(occurrence).sole
    assert_equal recipient.id, delivery.recipient_user_id
    issue = CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, dedupe_key: "required_mail_held:delivery:#{delivery.id}",
      reason_code: "required_mail_held", occurrence_id: occurrence.id, recipient_delivery_id: delivery.id)
    hold = DataDeletionRequest.create!(user: recipient)

    travel_to(NOW + 5.minutes) do
      patch_update(@admin, @update.id, body: "Use the downstairs classroom tonight.")
      assert_response :ok
      assert_equal "stopped", payload.dig("announcement", "cohort_email", "state")
      assert_equal [ "skipped", "not_eligible_for_email" ], delivery.reload.values_at(:state, :reason_code)
      assert_equal "no_longer_applicable", issue.reload.resolution_code
      assert_empty CohortEmailAttentionItem.open.where(recipient_delivery_id: delivery.id)
      hold.update!(status: :declined, resolved_by: @backup, resolved_at: Time.current, retention_note: "Synthetic")
      refute CohortEmails::AttentionManager.visible_scope(@cohort).exists?(issue.id)
    end
    dispatch(TICK, [], transport: refusing_transport)
  end

  test "learners with a pending or processing deletion request are left out of the estimates and the send alike" do
    learners = %w[Ada Grace].map { |name| learner(name) }
    DataDeletionRequest.create!(user: learner("Lee"))
    DataDeletionRequest.create!(user: learner("Mo")).update!(status: :processing)
    travel_to(NOW) do
      assert_equal({ "students" => 2 }, email_options(@admin).fetch("audience"))
      preview = email_preview(@admin)
      assert_equal({ "students" => 2 }, preview.fetch("audience"))
      created = post_update(@admin, cohort_email: confirmation(preview))
      assert_equal 2, created.dig("announcement", "cohort_email", "counts", "queued")
      @update = Announcement.find(created.dig("announcement", "id"))
    end
    assert_equal learners.map(&:id).sort, deliveries(update_occurrence(@update)).map(&:recipient_user_id)
  end

  test "optional Update preview and queue exclude existing opt-outs while required preview includes them" do
    opted_out, reader, invalid = %w[Ada Grace Lee].map { |name| learner(name) }
    SchoolMembership.find_by!(school: @school, user: opted_out).update!(optional_cohort_email_enabled: false)
    invalid.update_columns(email: "invalid-address")

    travel_to(NOW) do
      assert_equal({ "students" => 2 }, email_preview(@admin).fetch("audience"))
      preview = email_preview(@admin, category: "optional")
      assert_equal({ "students" => 1 }, preview.fetch("audience"))
      created = post_update(@admin, cohort_email: confirmation(preview))
      assert_response :created
      assert_equal 1, created.dig("announcement", "cohort_email", "counts", "queued")
      @update = Announcement.find(created.dig("announcement", "id"))
    end

    assert_equal [ reader.id ], deliveries(update_occurrence(@update)).map(&:recipient_user_id)
  end

  test "confirming held Update email again is refused when no waiting copy can go out before it expires" do
    learner("Ada")
    travel_to(NOW) do
      @update = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id"))
      patch_update(@backup, @update.id, title: TITLE, body: "Class meets in room 5 tonight.")
      assert_response :ok
    end
    occurrence = update_occurrence(@update)
    assert_equal "review_required", occurrence.reload.state
    snapshot = occurrence.message_snapshot

    build = CohortEmails::EnrollmentPolicy.method(:new)
    untimed = lambda do |*args, **kwargs|
      build.call(*args, **kwargs).tap { |policy| policy.define_singleton_method(:timing) { |**| nil } }
    end
    travel_to(NOW + 10.minutes) do
      request = confirmation(email_preview(@backup, body: "Class meets in room 5 tonight.", signer_role_key: "school"), user: @backup)
      CohortEmails::EnrollmentPolicy.stub(:new, untimed) do
        patch_update(@backup, @update.id, title: TITLE, body: "Class meets in room 5 tonight.", cohort_email: request)
      end
      assert_equal [ 422, "update_email_closed" ], [ response.status, payload.fetch("code") ]
    end
    assert_equal [ "review_required", @admin.id, snapshot ], occurrence.reload.values_at(:state, :created_by_id, :message_snapshot)
    assert_equal [ [ "review_required", "reapproval_required" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }
    assert CohortEmailAttentionItem.open.exists?(occurrence_id: occurrence.id, reason_code: "reapproval_required")
    assert_equal [ false, "material_edit" ], @update.reload.cohort_email_options.values_at("consent", "cleared_reason")
    assert_empty SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.update_email_reconfirmed")
  end

  test "pending and processing deletion keep authority; revocation, demotion and completion scrub the confirmation" do
    learners = %w[Ada Grace].map { |name| learner(name) }
    other_cohort = Cohort.create!(school_id: @other.id, curriculum: Curriculum.create!(school_id: @other.id, name: "West course"),
      name: "West cohort", start_date: START, end_date: START + 30, status: :active)
    @other_membership = @other.school_memberships.create!(user: @admin, role: :admin, state: :active)
    CohortEmailConfiguration.create!(school: @other, cohort: other_cohort, send_window_override: WINDOW)
    other_draft = Announcement.create!(school_id: @other.id, author: @admin, title: "West draft", body: BODY, audience: :cohort,
      cohort: other_cohort, status: :draft, cohort_email_options: { "consent" => true, "actor_id" => @admin.id,
        "signer_role_key" => "school", "signer_user_id" => nil, "fingerprint" => "x" })

    deletion = DataDeletionRequest.create!(user: @admin)
    travel_to(NOW) { @queued = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id")) }
    deletion.update!(status: :processing)
    sent = []
    dispatch(TICK, sent)
    assert_equal 2, sent.size, "A processing request keeps the confirming admin's authority"
    deletion.update!(status: :declined, resolved_by: @backup, resolved_at: Time.current, retention_note: "Synthetic")

    # Revocation in this school: a queued Update's unsent mail goes to reassignment, a draft's confirmation is withdrawn.
    travel_to(NOW + 1.day) do
      @second = Announcement.find(post_update(@admin, title: "Second", cohort_email: confirmation(email_preview(@admin, title: "Second")))
        .dig("announcement", "id"))
      @draft = Announcement.find(post_update(@admin, title: "Draft", status: "draft",
        cohort_email: confirmation(email_preview(@admin, title: "Draft"))).dig("announcement", "id"))
    end
    SchoolDirectory.new(admin_context(@backup)).revoke(@admin.id)
    occurrence = update_occurrence(@second)
    assert_equal "review_required", occurrence.reload.state
    rows = deliveries(occurrence)
    assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], rows.map { |row| row.values_at(:state, :reason_code) }.uniq
    assert_equal learners.map(&:id).sort, rows.map(&:recipient_user_id), "Recipients are kept for reassignment"
    assert_equal rows.map { |row| "signer_needs_reassignment:delivery:#{row.id}" }.sort,
      CohortEmailAttentionItem.open.where(cohort: @cohort).pluck(:dedupe_key).sort
    [ @second, @draft ].each do |update|
      assert_equal [ false, nil, nil, "authority_lost" ], update.reload.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason")
    end
    assert_equal @second.cohort_email_options.fetch("occurrence_id"), occurrence.id
    refute_includes occurrence.message_snapshot.to_json, @admin.full_name
    assert_equal @admin.id, other_draft.reload.cohort_email_options["actor_id"], "Revocation stays within the revoked school"
    dispatch(TICK + 1.day, sent, transport: refusing_transport)

    # Another admin confirms the held email again from the Update.
    travel_to(TICK + 1.day + 10.minutes) do
      as(@backup) { |headers| get "/api/v1/cohorts/#{@cohort.id}/email_attention_items", headers: }
      assert_response :ok
      alerts = payload.fetch("items").select { |item| item["resolved_at"].nil? }
      assert_equal learners.size, alerts.size
      assert alerts.all? { |item| item.fetch("can_reconfirm_update") && item.fetch("announcement_id") == @second.id }

      request = confirmation(email_preview(@backup, title: "Second", signer_role_key: "school"), user: @backup)
      patch_update(@backup, @second.id, cohort_email: request)
      assert_response :ok
    end
    assert_equal [ "active", @backup.id ], occurrence.reload.values_at(:state, :created_by_id)
    dispatch(Time.utc(2027, 3, 16, 10), sent)
    assert_equal 4, sent.size

    # Demotion withdraws a confirmation the person can no longer give.
    travel_to(Time.utc(2027, 3, 17, 8)) do
      @demoted_draft = Announcement.find(post_update(@backup, title: "Backup draft", status: "draft",
        cohort_email: confirmation(email_preview(@backup, title: "Backup draft", signer_role_key: "school"), user: @backup))
        .dig("announcement", "id"))
    end
    third = person("Tess-Third", @school, :admin)
    SchoolDirectory.new(admin_context(third)).update(@backup.id, role: "instructor")
    assert_equal [ false, nil, "authority_lost" ], @demoted_draft.reload.cohort_email_options.values_at("consent", "actor_id", "cleared_reason")

    # Completion scrubs the person in every school.
    completion = DataDeletionRequest.create!(user: @admin).tap { |row| row.update!(status: :processing) }
    completion.update!(status: :completed, resolved_by: third, resolved_at: Time.current, retention_note: "Synthetic deletion")
    assert_equal [ false, nil, "authority_lost" ], other_draft.reload.cohort_email_options.values_at("consent", "actor_id", "cleared_reason")
    refute Announcement.where("cohort_email_options @> ?", { actor_id: @admin.id }.to_json).exists?
    refute Announcement.where("cohort_email_options @> ?", { signer_user_id: @admin.id }.to_json).exists?
  end

  test "an admin whose deletion completed cannot confirm an Update's email while their membership stays active" do
    learner("Ada")
    room5 = "Class meets in room 5 tonight."
    draft_id, posted_id = travel_to(NOW) do
      draft_id = post_update(@instructor, title: "Instructor draft", status: "draft").dig("announcement", "id")
      posted_id = post_update(@backup, title: "Posted",
        cohort_email: confirmation(email_preview(@backup, title: "Posted", signer_role_key: "school"), user: @backup)).dig("announcement", "id")
      # New words without a fresh confirmation hold the posted Update's email.
      patch_update(@backup, posted_id, body: room5)
      assert_response :ok
      [ draft_id, posted_id ]
    end
    occurrence = update_occurrence(Announcement.find(posted_id))
    assert_equal "review_required", occurrence.state
    fresh, for_draft, for_posted = travel_to(NOW) do
      [ confirmation(email_preview(@admin, title: "Fresh", signer_role_key: "school")),
        confirmation(email_preview(@admin, title: "Instructor draft", signer_role_key: "school")),
        confirmation(email_preview(@admin, title: "Posted", body: room5, signer_role_key: "school")) ]
    end

    complete_deletion(@admin)
    assert SchoolMembership.find_by!(school: @school, user: @admin).active?
    travel_to(NOW + 5.minutes) do
      post_update(@admin, title: "Fresh", cohort_email: fresh)
      assert_equal [ 403, "forbidden" ], [ response.status, payload["code"] ], "Posting with email is refused"
      patch_update(@admin, draft_id, cohort_email: for_draft)
      assert_equal [ 403, "forbidden" ], [ response.status, payload["code"] ], "Confirming a draft's email is refused"
      patch_update(@admin, draft_id, status: "published", cohort_email: for_draft)
      assert_equal [ 403, "forbidden" ], [ response.status, payload["code"] ], "Posting a draft with email is refused"
      patch_update(@admin, posted_id, cohort_email: for_posted)
      assert_equal [ 403, "forbidden" ], [ response.status, payload["code"] ], "Confirming held email again is refused"
    end
    refute Announcement.exists?(school_id: @school.id, title: "Fresh")
    assert_equal [ "draft", {} ], Announcement.find(draft_id).values_at(:status, :cohort_email_options)
    assert_equal [ "review_required", @backup.id ], occurrence.reload.values_at(:state, :created_by_id)
    assert_empty attributed_to(@admin)
    dispatch(TICK, [], transport: refusing_transport)

    # A current admin still confirms.
    travel_to(NOW + 10.minutes) do
      patch_update(@backup, draft_id, status: "published",
        cohort_email: confirmation(email_preview(@backup, title: "Instructor draft", signer_role_key: "school"), user: @backup))
    end
    assert_response :ok
    assert_equal @backup.id, update_occurrence(Announcement.find(draft_id)).created_by_id
  end

  test "a stored confirmation whose admin's deletion completed without the hook cannot post its email" do
    learner("Ada")
    id = travel_to(NOW) do
      post_update(@admin, title: "Confirmed draft", status: "draft",
        cohort_email: confirmation(email_preview(@admin, title: "Confirmed draft", signer_role_key: "school"))).dig("announcement", "id")
    end
    # Recorded without DeletionHandler, so the stored confirmation still names the admin.
    DataDeletionRequest.create!(user: @admin).update_columns(status: DataDeletionRequest.statuses.fetch("completed"))
    assert_equal @admin.id, Announcement.find(id).cohort_email_options["actor_id"]

    travel_to(NOW + 5.minutes) { patch_update(@backup, id, status: "published") }
    assert_equal [ 409, "update_email_reconfirm" ], [ response.status, payload["code"] ]
    assert_equal "draft", Announcement.find(id).status
    assert_nil update_occurrence(Announcement.find(id))
    assert_empty CohortEmailOccurrence.where(created_by_id: @admin.id)
  end

  test "with cohort email off everywhere Updates post as before and nothing is written or sent" do
    ada = learner("Ada")
    travel_to(NOW) { @queued = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id")) }
    stale = Announcement.create!(school_id: @school.id, author: @instructor, title: "Stale draft", body: BODY, audience: :cohort, cohort: @cohort,
      status: :draft, cohort_email_options: { "consent" => true, "actor_id" => @admin.id, "signer_role_key" => "school", "fingerprint" => "x" })
    SchoolSetting.where(school_id: @schools.map(&:id)).update_all(features: { "cohort_emails" => false })
    occurrence = update_occurrence(@queued)

    requests = []
    statements = capture_sql do
      requests = capture_sql do
        travel_to(NOW + 5.minutes) do
          email_options(@admin)
          assert_equal [ 403, "cohort_email_unavailable" ], [ response.status, payload.fetch("code") ]
          email_preview(@admin)
          assert_equal [ 403, "cohort_email_unavailable" ], [ response.status, payload.fetch("code") ]
          post_update(@admin, cohort_email: { enabled: true, category: "optional", signer_role_key: "school", preview_digest: "x",
            activation_version: 1 })
          assert_equal [ 403, "cohort_email_unavailable" ], [ response.status, payload.fetch("code") ]

          created = post_update(@admin, title: "Plain", cohort_email: { enabled: false })
          assert_response :created
          assert_equal main_keys, created.fetch("announcement").keys.sort, "The Update's JSON is unchanged"
          patch_update(@instructor, stale.id, status: "published")
          assert_response :ok
          patch_update(@admin, @queued.id, body: "Class meets in room 5 tonight.")
          assert_response :ok
          assert_equal main_keys, payload.fetch("announcement").keys.sort
          as(@admin) { |headers| get "/api/v1/announcements", headers:, params: { scope: "manage" } }
          assert payload.fetch("announcements").all? { |item| item.keys.sort == main_keys }
          as(@admin) { |headers| delete "/api/v1/announcements/#{@queued.id}", headers: }
          assert_response :ok
        end
      end
      CohortEmails::TickRunner.new(clock: -> { TICK }, live_clock: -> { TICK }, transport: refusing_transport).call
    end
    assert_empty statements.grep(EMAIL_WRITE)
    assert_empty statements.grep(OPTIONS_WRITE)
    assert_empty requests.grep(/FROM "cohort_email_|cohort_email_options @>/), "The Update requests don't read cohort email either"
    assert_equal({ "consent" => true, "actor_id" => @admin.id, "signer_role_key" => "school", "fingerprint" => "x" }, stale.reload.cohort_email_options)
    assert Notification.exists?(notifiable: stale, user_id: ada.id), "The stale draft posts in app"
    assert_equal 1, CohortEmailOccurrence.where(school: @school).count
    assert_equal %w[planned], deliveries(occurrence).map(&:state).uniq, "The school's disable handler owns queued mail"
  end

  test "a switch turned off after the unlocked check refuses email under the locks and writes nothing" do
    learner("Ada")
    request = travel_to(NOW) { confirmation(email_preview(@admin)) }
    @setting.reload.update!(features: { "cohort_emails" => false })
    # The unlocked read still saw the switch on.
    statements = capture_sql do
      CohortEmails::UpdateEmail.stub(:enabled_for?, true) do
        travel_to(NOW) { post_update(@admin, cohort_email: request) }
      end
    end
    assert_equal [ 403, "cohort_email_unavailable" ], [ response.status, payload.fetch("code") ]
    assert_empty statements.grep(EMAIL_WRITE)
    assert_equal 0, Announcement.where(school_id: @school.id).count
  end

  test "posting with email takes the school, setting, people, cohort, Update and then cohort email locks in canonical order" do
    learner("Ada")
    statements = travel_to(NOW) do
      draft = post_update(@admin, status: "draft", cohort_email: confirmation(email_preview(@admin)))
      @draft_id = draft.dig("announcement", "id")
      capture_sql { patch_update(@admin, @draft_id, status: "published") }
    end
    assert_response :ok

    order = [
      /\ASELECT "schools"\.\* FROM "schools" WHERE "schools"\."id" = \? LIMIT \? FOR SHARE\z/,
      /\ASELECT "school_settings"\.\* FROM "school_settings" WHERE "school_settings"\."id" = \? LIMIT \? FOR SHARE\z/,
      /\ASELECT "users"\.\* FROM "users" WHERE "users"\."id" IN \(\?, \?\) ORDER BY "users"\."id" ASC FOR SHARE\z/,
      /\ASELECT "school_memberships"\.\* FROM "school_memberships" .*ORDER BY "school_memberships"\."id" ASC FOR SHARE\z/,
      /\ASELECT "cohorts"\.\* FROM "cohorts" WHERE .*ORDER BY "cohorts"\."id" ASC FOR SHARE\z/,
      /\ASELECT "announcements"\.\* FROM "announcements" WHERE "announcements"\."id" = \? LIMIT \? FOR UPDATE\z/,
      /FROM "cohort_email_dispatch_controls" .*FOR SHARE\z/,
      /FROM "cohort_email_configurations" .*FOR SHARE\z/,
      /FROM "cohort_email_role_assignments" .*ORDER BY "cohort_email_role_assignments"\."id" ASC FOR SHARE\z/,
      /\AUPDATE "announcements" SET .*"status" = /,
      /\AINSERT INTO "cohort_email_occurrences"/,
      /\AINSERT INTO "cohort_email_recipient_deliveries"/,
      /\AUPDATE "announcements" SET "cohort_email_options" = /,
      /\AINSERT INTO "school_audit_events"/
    ].map { |pattern| statements.index { |sql| sql.match?(pattern) } }
    assert order.all?, statements.grep(/FOR |INSERT|UPDATE/).inspect
    assert_equal order.sort, order
    assert_equal 1, statements.grep(/\AINSERT INTO "cohort_email_occurrences"/).size
  end

  test "deletion completion takes the person, cohorts and then the Updates that name them" do
    learner("Ada")
    travel_to(NOW) { post_update(@admin, status: "draft", cohort_email: confirmation(email_preview(@admin))) }
    request = DataDeletionRequest.create!(user: @admin).tap { |row| row.update!(status: :processing) }
    statements = capture_sql do
      request.update!(status: :completed, resolved_by: @backup, resolved_at: Time.current, retention_note: "Synthetic deletion")
    end
    order = [
      /\ASELECT "users"\.\* FROM "users" WHERE "users"\."id" = \? LIMIT \? FOR NO KEY UPDATE\z/,
      /\ASELECT "cohorts"\.\* FROM "cohorts" WHERE "cohorts"\."id" = \? ORDER BY "cohorts"\."id" ASC FOR NO KEY UPDATE\z/,
      /\ASELECT "announcements"\.\* FROM "announcements" WHERE .*cohort_email_options @> .*ORDER BY "announcements"\."id" ASC FOR NO KEY UPDATE\z/,
      /\AUPDATE "announcements" SET "cohort_email_options" = /,
      /FROM "cohort_email_role_assignments" .*FOR UPDATE\z/
    ].map { |pattern| statements.index { |sql| sql.match?(pattern) } }
    assert order.all?, statements.grep(/FOR |UPDATE/).inspect
    assert_equal order.sort, order
  end

  test "a save is refused unless its type of email, signer and words are the ones the admin previewed" do
    learner("Ada")
    travel_to(NOW) do
      request = confirmation(email_preview(@admin))
      # The preview was for required class information signed as the program lead.
      post_update(@admin, cohort_email: request.merge(category: "optional"))
      assert_equal [ 409, "preview_changed" ], [ response.status, payload.fetch("code") ]
      post_update(@admin, cohort_email: request.merge(signer_role_key: "school"))
      assert_equal [ 409, "preview_changed" ], [ response.status, payload.fetch("code") ]
      post_update(@admin, title: "#{TITLE} now", cohort_email: request)
      assert_equal [ 409, "preview_changed" ], [ response.status, payload.fetch("code") ]

      # A stored confirmation keeps the type and signer it was confirmed with.
      id = post_update(@admin, status: "draft", cohort_email: request).dig("announcement", "id")
      patch_update(@admin, id, cohort_email: request.merge(category: "optional"))
      assert_equal [ 409, "preview_changed" ], [ response.status, payload.fetch("code") ]
      assert_equal [ true, "required_logistics", "program_lead" ],
        Announcement.find(id).cohort_email_options.values_at("consent", "category", "signer_role_key")
    end
    assert_equal 0, CohortEmailOccurrence.where(school: @school).count
  end

  test "archiving with a PATCH stops unsent mail like DELETE, and an archived Update cannot email" do
    learner("Ada")
    travel_to(NOW) do
      @archived = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id"))
      request = confirmation(email_preview(@admin, title: "Second"))
      @second = Announcement.find(post_update(@admin, title: "Second", cohort_email: request).dig("announcement", "id"))
      @draft = Announcement.find(post_update(@admin, title: "Draft", status: "draft",
        cohort_email: confirmation(email_preview(@admin, title: "Draft"))).dig("announcement", "id"))

      patch_update(@backup, @archived.id, status: "archived")
      assert_response :ok
      assert_equal "archived", @archived.reload.status
      patch_update(@admin, @second.id, status: "archived", cohort_email: request)
      assert_equal [ 422, "update_archived" ], [ response.status, payload.fetch("code") ]
      assert_equal "published", @second.reload.status, "A refused email refuses the whole save"
      patch_update(@admin, @draft.id, status: "archived")
      assert_response :ok
    end
    occurrence = update_occurrence(@archived)
    assert_equal "cancelled", occurrence.state
    assert_equal [ [ "cancelled", "update_archived" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }.uniq
    assert_equal [ false, "archived" ], @archived.reload.cohort_email_options.values_at("consent", "cleared_reason")
    assert_equal [ false, nil, "archived" ], @draft.reload.cohort_email_options.values_at("consent", "actor_id", "cleared_reason")
    assert_equal [ "cohort_email.update_email_stopped" ],
      SchoolAuditEvent.where(school_id: @school.id, subject_id: occurrence.id, action: "cohort_email.update_email_stopped").pluck(:action)
    sent = []
    dispatch(TICK, sent)
    assert_equal [ "Second" ], sent.pluck("subject"), "Only the Update still posted sends"
  end

  test "an admin whose deletion completed posts another admin's confirmed draft in the app only" do
    learner("Ada")
    id, queued_id = travel_to(NOW) do
      [ post_update(@backup, title: "Backup draft", status: "draft",
          cohort_email: confirmation(email_preview(@backup, title: "Backup draft", signer_role_key: "school"), user: @backup)).dig("announcement", "id"),
        post_update(@backup, title: "Queued", cohort_email: confirmation(email_preview(@backup, title: "Queued", signer_role_key: "school"), user: @backup))
          .dig("announcement", "id") ]
    end
    complete_deletion(@admin)
    assert SchoolMembership.find_by!(school: @school, user: @admin).active?
    travel_to(NOW + 5.minutes) do
      patch_update(@admin, id, status: "published")
      assert_response :ok
      as(@admin) { |headers| delete "/api/v1/announcements/#{queued_id}", headers: }
      assert_response :ok
    end
    update = Announcement.find(id)
    assert_equal "published", update.status
    assert_nil update_occurrence(update), "No email goes under the deleted admin's post"
    assert_equal [ false, nil, nil, "authority_lost" ], update.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason")
    assert_equal "cancelled", update_occurrence(Announcement.find(queued_id)).state, "Stopping email is still allowed"
    assert_empty attributed_to(@admin)
    assert_empty SchoolAuditEvent.where(school_id: @school.id, actor_id: @admin.id).where("action LIKE 'cohort_email.%'")
    assert_equal [ nil ], SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.update_email_stopped").pluck(:actor_id)
    dispatch(TICK, [], transport: refusing_transport)
  end

  test "deletion and revocation scrub a confirmation whose Update moved to everyone or staff while cohort email was off" do
    learner("Ada")
    ids = travel_to(NOW) do
      %w[Everyone Staff Revoked].map do |title|
        post_update(@admin, title:, status: "draft", cohort_email: confirmation(email_preview(@admin, title:))).dig("announcement", "id")
      end
    end
    @setting.reload.update!(features: { "cohort_emails" => false })
    travel_to(NOW + 1.minute) do
      patch_update(@admin, ids[0], audience: "global")
      assert_response :ok
      patch_update(@admin, ids[1], audience: "staff")
      assert_response :ok
      patch_update(@admin, ids[2], audience: "global")
      assert_response :ok
    end
    assert_equal [ nil, nil, nil ], Announcement.where(id: ids).order(:id).pluck(:cohort_id)
    assert(Announcement.where(id: ids).all? { |update| update.cohort_email_options["actor_id"] == @admin.id })

    # Revocation in this school withdraws a confirmation they gave, whatever the audience.
    revoked = person("Remy-Revoked", @school, :admin)
    revoked_id = Announcement.create!(school_id: @school.id, author: revoked, title: "Revoked draft", body: BODY, audience: :global,
      status: :draft, cohort_email_options: { "consent" => true, "actor_id" => revoked.id, "signer_user_id" => revoked.id,
        "signer_role_key" => "program_lead", "fingerprint" => "x" }).id
    SchoolDirectory.new(admin_context(@backup)).revoke(revoked.id)
    assert_equal [ false, nil, nil, "authority_lost" ],
      Announcement.find(revoked_id).cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason")
    assert_equal @admin.id, Announcement.find(ids[0]).cohort_email_options["actor_id"], "Revocation touches only the person"

    complete_deletion(@admin)
    Announcement.where(id: ids).find_each do |update|
      assert_equal [ false, nil, nil, "authority_lost" ],
        update.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason"), update.title
    end
    assert_empty attributed_to(@admin)
    assert_empty attributed_to(revoked)
  end

  test "confirming a posted Update's email again is refused once every copy has gone" do
    learners = %w[Ada Grace].map { |name| learner(name) }
    travel_to(NOW) { @update = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id")) }
    sent = []
    dispatch(TICK, sent)
    assert_equal learners.size, sent.size
    occurrence = update_occurrence(@update).reload
    before = occurrence.attributes.slice("state", "message_snapshot", "created_by_id", "scheduled_at", "expires_at")
    options = @update.reload.cohort_email_options
    travel_to(TICK + 10.minutes) do
      request = confirmation(email_preview(@backup, body: "Class meets in room 5 tonight.", signer_role_key: "school"), user: @backup)
      patch_update(@backup, @update.id, body: "Class meets in room 5 tonight.", cohort_email: request)
      assert_equal [ 422, "update_email_closed" ], [ response.status, payload.fetch("code") ]
    end
    assert_equal before, occurrence.reload.attributes.slice("state", "message_snapshot", "created_by_id", "scheduled_at", "expires_at")
    assert_equal [ BODY, options ], @update.reload.values_at(:body, :cohort_email_options)
    assert_empty SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.update_email_reconfirmed")
  end

  # Two posts of one confirmed draft at once: one occasion, one copy each.
  def test_double_post_queues_one_occasion
    learner("Ada")
    id = travel_to(NOW) { post_update(@admin, status: "draft", cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id") }
    statuses = travel_to(NOW) do
      as(@admin) do |headers|
        workers = []
        race_transaction do
          Announcement.lock("FOR UPDATE").find(id)
          2.times do
            workers << in_thread { patch_in_session(id, { status: "published" }, headers) }
            wait_until_blocked_or_done(workers.last)
          end
          assert workers.all?(&:alive?), "Both posts wait on the Update"
        end
        workers.map { |worker| Timeout.timeout(20) { worker.value } }
      end
    end
    assert_equal [ 200, 200 ], statuses.map(&:first)
    assert_equal 1, CohortEmailOccurrence.where(school: @school, occurrence_key: "announcement:#{id}").count
    assert_equal 1, CohortEmailRecipientDelivery.where(school_id: @school.id).count
    assert_equal 1, SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.update_email_queued").count
  end

  # Posting a confirmed draft against the confirming admin's revocation or
  # deletion completion, in both start orders. No deadlock or lock timeout.
  def test_posting_races_revocation_and_deletion
    changes = {
      revocation: ->(fixture) { SchoolDirectory.new(admin_context(@backup)).revoke(fixture.fetch(:confirmer).id) },
      deletion: ->(fixture) {
        DataDeletionRequest.find(fixture.fetch(:request).id).update!(status: :completed, resolved_by: @instructor,
          resolved_at: Time.current, retention_note: "Synthetic deletion")
      }
    }
    learner("Ada")
    changes.each do |name, change|
      %i[change_first post_first].each do |order|
        label = "#{name} #{order}"
        reset_race_fixture
        confirmer = person("Cory-#{name}-#{order}", @school, :admin)
        fixture = { confirmer:, request: (DataDeletionRequest.create!(user: confirmer).tap { |row| row.update!(status: :processing) } if name == :deletion) }
        id = travel_to(NOW) do
          post_update(confirmer, title: label, status: "draft",
            cohort_email: confirmation(email_preview(confirmer, title: label, signer_role_key: "school"), user: confirmer)).dig("announcement", "id")
        end
        status, = as(@backup) do |headers|
          posting = -> { travel_to(NOW) { patch_in_session(id, { status: "published" }, headers) } }
          if order == :change_first
            worker = nil
            race_transaction do
              change.call(fixture)
              worker = in_thread { posting.call }
              wait_until_blocked_or_done(worker)
              assert worker.alive?, "#{label}: the post waits for the change"
            end
            Timeout.timeout(20) { worker.value }
          else
            posted = writer = nil
            race_transaction do
              # The barrier: the post holds L1-L6a and waits at the configuration.
              CohortEmailConfiguration.lock("FOR UPDATE").find_by!(cohort: @cohort)
              posted = in_thread { posting.call }
              wait_until_blocked_or_done(posted)
              writer = in_thread { race_transaction { change.call(fixture) } }
              wait_until_blocked_or_done(writer)
              assert writer.alive?, "#{label}: the change waits for the post"
            end
            Timeout.timeout(20) { writer.value }
            Timeout.timeout(20) { posted.value }
          end
        end
        update = Announcement.find(id)
        occurrence = update_occurrence(update)
        assert_equal "published", update.status, label
        if order == :change_first
          assert_equal [ 200, nil ], [ status, occurrence ], "#{label}: posted in app without email"
          assert_equal [ false, "authority_lost" ], update.cohort_email_options.values_at("consent", "cleared_reason"), label
        else
          assert_equal 200, status, label
          assert_equal "review_required", occurrence.state, label
          assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }.uniq, label
          assert_nil update.cohort_email_options["actor_id"], label
        end
        dispatch(TICK, [], transport: refusing_transport)
      end
    end
  end

  # An admin whose deletion completes at the same moment confirms a draft's
  # email, posting it or saving it, in both orders, with the test holding the
  # configuration as the barrier. No cohort email row or stored confirmation
  # is left naming them, and no deadlock or lock timeout occurs.
  def test_deleted_admin_confirming_an_update_races_completion_in_both_orders
    learner("Ada")
    %i[post draft].each do |action|
      %i[completion_first confirmation_first].each do |order|
        label = "#{action} #{order}"
        reset_race_fixture
        confirmer = person("Cory-#{action}-#{order}", @school, :admin)
        request = DataDeletionRequest.create!(user: confirmer).tap { |row| row.update!(status: :processing) }
        id, email = travel_to(NOW) do
          [ post_update(@instructor, title: label, status: "draft").dig("announcement", "id"),
            confirmation(email_preview(confirmer, title: label, signer_role_key: "school"), user: confirmer) ]
        end
        params = { cohort_email: email }
        params[:status] = "published" if action == :post
        completing = -> { complete_deletion(confirmer, request:) }

        status, = as(confirmer) do |headers|
          confirming = -> { travel_to(NOW) { patch_in_session(id, params, headers) } }
          if order == :completion_first
            worker = nil
            race_transaction do
              completing.call
              worker = in_thread { confirming.call }
              wait_until_blocked_or_done(worker)
              assert worker.alive?, "#{label}: the confirmation waits for completion"
            end
            Timeout.timeout(20) { worker.value }
          else
            confirmed = writer = nil
            race_transaction do
              # The barrier: the save holds L1-L7, the admin's users row among
              # them, and waits at the configuration.
              CohortEmailConfiguration.lock("FOR UPDATE").find_by!(cohort: @cohort)
              confirmed = in_thread { confirming.call }
              wait_until_blocked_or_done(confirmed)
              writer = in_thread { race_transaction { completing.call } }
              wait_until_blocked_or_done(writer)
              assert writer.alive?, "#{label}: completion waits for the confirmation"
            end
            Timeout.timeout(20) { writer.value }
            Timeout.timeout(20) { confirmed.value }
          end
        end

        update = Announcement.find(id)
        occurrence = update_occurrence(update)
        assert DataDeletionRequest.find(request.id).status_completed?, label
        if order == :completion_first
          assert_equal 403, status, "#{label}: refused under the users row lock"
          assert_equal [ "draft", {}, nil ], [ update.status, update.cohort_email_options, occurrence ], label
        else
          assert_equal 200, status, label
          assert_equal [ false, nil, nil, "authority_lost" ],
            update.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason"), "#{label}: completion withdrew it"
          if action == :post
            assert_equal [ "review_required", nil ], occurrence.values_at(:state, :created_by_id), label
            assert_equal [ [ "review_required", "signer_needs_reassignment" ] ], deliveries(occurrence).map { |row| row.values_at(:state, :reason_code) }.uniq, label
          else
            assert_equal [ "draft", nil ], [ update.status, occurrence ], label
          end
        end
        assert_empty attributed_to(confirmer), "#{label}: nothing names the deleted admin"
        dispatch(TICK, [], transport: refusing_transport)
      end
    end
  end

  # An admin whose deletion completes at the same moment posts a draft another
  # current admin confirmed, in both orders. Completion first: the post goes in
  # the app only and nothing names the deleted admin. Post first: the email
  # queues under the confirming admin. No deadlock or lock timeout.
  def test_deleted_admin_posting_a_confirmed_draft_races_completion_in_both_orders
    learner("Ada")
    %i[completion_first post_first].each do |order|
      label = order.to_s
      reset_race_fixture
      poster = person("Pat-#{order}", @school, :admin)
      request = DataDeletionRequest.create!(user: poster).tap { |row| row.update!(status: :processing) }
      id = travel_to(NOW) do
        post_update(@backup, title: label, status: "draft",
          cohort_email: confirmation(email_preview(@backup, title: label, signer_role_key: "school"), user: @backup)).dig("announcement", "id")
      end
      completing = -> { complete_deletion(poster, request:) }
      status, = as(poster) do |headers|
        posting = -> { travel_to(NOW) { patch_in_session(id, { status: "published" }, headers) } }
        if order == :completion_first
          worker = nil
          race_transaction do
            completing.call
            worker = in_thread { posting.call }
            wait_until_blocked_or_done(worker)
            assert worker.alive?, "#{label}: the post waits for completion"
          end
          Timeout.timeout(20) { worker.value }
        else
          posted = writer = nil
          race_transaction do
            # The barrier: the post holds L1-L7, the poster's users row among
            # them, and waits at the configuration.
            CohortEmailConfiguration.lock("FOR UPDATE").find_by!(cohort: @cohort)
            posted = in_thread { posting.call }
            wait_until_blocked_or_done(posted)
            writer = in_thread { race_transaction { completing.call } }
            wait_until_blocked_or_done(writer)
            assert writer.alive?, "#{label}: completion waits for the post"
          end
          Timeout.timeout(20) { writer.value }
          Timeout.timeout(20) { posted.value }
        end
      end

      update = Announcement.find(id)
      occurrence = update_occurrence(update)
      assert DataDeletionRequest.find(request.id).status_completed?, label
      assert_equal [ 200, "published" ], [ status, update.status ], label
      if order == :completion_first
        assert_nil occurrence, "#{label}: no email under the deleted admin's post"
        assert_equal [ false, nil, nil, "authority_lost" ],
          update.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason"), label
        assert_empty SchoolAuditEvent.where(school_id: @school.id, actor_id: poster.id).where("action LIKE 'cohort_email.%'"), label
      else
        assert_equal [ "active", @backup.id ], occurrence.values_at(:state, :created_by_id), "#{label}: queued under the confirming admin"
        assert_equal [ [ "planned" ] ], deliveries(occurrence).map { |row| [ row.state ] }.uniq, label
      end
      assert_empty attributed_to(poster), "#{label}: no email row or stored confirmation names the deleted admin"
      dispatch(TICK, [], transport: refusing_transport) if order == :completion_first
    end
  end

  # An edit of a posted Update against dispatch of its email, in both orders.
  def test_editing_races_dispatch
    %i[edit_first dispatch_first].each do |order|
      reset_race_fixture
      ada = learner("Ada-#{order}")
      id = travel_to(NOW) do
        draft_id = post_update(@instructor, title: "Race #{order}", status: "draft").dig("announcement", "id")
        patch_update(@admin, draft_id, status: "published", cohort_email: confirmation(email_preview(@admin, title: "Race #{order}")))
        draft_id
      end
      occurrence = update_occurrence(Announcement.find(id))
      row = deliveries(occurrence).find { |delivery| delivery.recipient_user_id == ada.id }
      sent = Queue.new
      edit = ->(headers) { travel_to(TICK) { patch_in_session(id, { title: "Race #{order}", body: "Class meets in room 5 tonight." }, headers) } }
      as(@instructor) do |headers|
        if order == :edit_first
          editor = dispatcher = nil
          race_transaction do
            # Hold L11 so the edit acquires L10 (occurrence) and blocks on L11,
            # while dispatch blocks behind the edit on L10 (true overlap).
            CohortEmailRecipientDelivery.lock("FOR UPDATE").find(row.id)
            editor = in_thread { edit.call(headers) }
            wait_until_blocked_or_done(editor)
            assert editor.alive?, "#{order}: the edit holds the occurrence and waits on the delivery"
            dispatcher = in_thread do
              attempt(row, transport: accepting_transport(sent), confirmer: @admin) do
                JSON.generate(to: ada.email, subject: "Synthetic")
              end
            end
            wait_until_blocked_or_done(dispatcher)
            assert dispatcher.alive?, "#{order}: dispatch overlaps and waits on the edit's occurrence lock"
          end
          assert_equal 200, Timeout.timeout(20) { editor.value }.first
          assert_nil Timeout.timeout(20) { dispatcher.value }
          assert_equal 0, sent.size, "#{order}: held mail is not sent"
          assert_equal [ "review_required", "reapproval_required" ], row.reload.values_at(:state, :reason_code), order
          dispatch(TICK, [], transport: refusing_transport)
        else
          locked, release = Queue.new, Queue.new
          worker = in_thread do
            attempt(row, transport: accepting_transport(sent), confirmer: @admin) do
              locked << true
              release.pop
              JSON.generate(to: ada.email, subject: "Synthetic")
            end
          end
          Timeout.timeout(20) { locked.pop }
          editor = in_thread { edit.call(headers) }
          wait_until_blocked_or_done(editor)
          assert editor.alive?, "#{order}: the edit waits for authorization"
          release << true
          result = Timeout.timeout(20) { worker.value }
          assert_equal 200, Timeout.timeout(20) { editor.value }.first
          assert_equal "authorized", row.reload.state, "#{order}: the committed call is left to settle"
          CohortEmails::Settlement.new(clock: -> { TICK }).call(result.attempt, result.response)
          assert_equal [ 1, "accepted" ], [ sent.size, row.reload.state ], order
        end
      end
      dispatch(TICK + 1.minute, [], transport: refusing_transport)
      assert_equal 1, CohortEmailOccurrence.where(school: @school, occurrence_key: "announcement:#{id}").count, order
    end
  end

  test "stopping an Update fences retryable, attempted, and in-flight deliveries while allowing receipts to settle" do
    retryable_user, attempted_user, in_flight_accept, in_flight_fail, private_retryable =
      %w[Ada Grace Lee Mo Sam].map { |name| learner(name) }
    travel_to(NOW) do
      @update = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id"))
    end
    occurrence = update_occurrence(@update)
    by_user = deliveries(occurrence).index_by(&:recipient_user_id)
    approval_digest = CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { TICK })
      .send(:approval_digest, occurrence, by_user.fetch(retryable_user.id))
    body_for = ->(user) { JSON.generate(to: user.email, subject: TITLE, html: "<div>room 4</div>") }

    by_user.fetch(retryable_user.id).update!(state: "retryable_uncertain", ever_ambiguous: true, attempt_number: 1,
      first_attempted_at: TICK, next_eligible_at: TICK + 15.minutes, replay_deadline_at: TICK + 23.hours,
      replay_body: body_for.call(retryable_user), attempt_approval_digest: approval_digest, attempt_required_logistics: true)
    by_user.fetch(attempted_user.id).update!(state: "planned", ever_ambiguous: false, attempt_number: 1,
      first_attempted_at: TICK, next_eligible_at: TICK + 15.minutes, replay_deadline_at: TICK + 23.hours,
      replay_body: body_for.call(attempted_user), attempt_approval_digest: approval_digest, attempt_required_logistics: true)
    accept_attempt = by_user.fetch(in_flight_accept.id).tap do |delivery|
      delivery.update!(state: "authorized", attempt_number: 1, first_attempted_at: TICK, attempt_token: SecureRandom.uuid,
        attempt_lease_expires_at: TICK + 2.minutes, replay_deadline_at: TICK + 23.hours,
        replay_body: body_for.call(in_flight_accept), attempt_approval_digest: approval_digest, attempt_required_logistics: true)
    end
    fail_attempt = by_user.fetch(in_flight_fail.id).tap do |delivery|
      delivery.update!(state: "authorized", attempt_number: 1, first_attempted_at: TICK, attempt_token: SecureRandom.uuid,
        attempt_lease_expires_at: TICK + 2.minutes, replay_deadline_at: TICK + 23.hours,
        replay_body: body_for.call(in_flight_fail), attempt_approval_digest: approval_digest, attempt_required_logistics: true)
    end
    by_user.fetch(private_retryable.id).update!(state: "retryable_uncertain", ever_ambiguous: true, attempt_number: 1,
      first_attempted_at: TICK, next_eligible_at: TICK + 15.minutes, replay_deadline_at: TICK + 23.hours,
      replay_body: body_for.call(private_retryable), attempt_approval_digest: approval_digest, attempt_required_logistics: true)
    DataDeletionRequest.create!(user: private_retryable)
    old_hold = CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, occurrence_id: occurrence.id,
      recipient_delivery_id: fail_attempt.id, reason_code: "required_mail_held",
      dedupe_key: "required_mail_held:delivery:#{fail_attempt.id}")

    travel_to(TICK + 1.minute) do
      as(@admin) { |headers| delete "/api/v1/announcements/#{@update.id}", headers: }
      assert_response :ok
      assert_equal "stopped", payload.dig("announcement", "cohort_email", "state")
    end

    assert_equal "cancelled", occurrence.reload.state
    assert_equal [ "uncertain", "update_archived", nil ],
      by_user.fetch(retryable_user.id).reload.values_at(:state, :reason_code, :replay_body)
    assert_equal [ "cancelled", "update_archived", nil ],
      by_user.fetch(attempted_user.id).reload.values_at(:state, :reason_code, :replay_body)
    assert_equal [ "uncertain", "not_eligible_for_email", nil ],
      by_user.fetch(private_retryable.id).reload.values_at(:state, :reason_code, :replay_body)
    assert_equal [ "authorized", "update_archived" ], accept_attempt.reload.values_at(:state, :reason_code)
    assert_equal [ "authorized", "update_archived" ], fail_attempt.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: by_user.fetch(retryable_user.id).id,
      reason_code: "required_mail_uncertain")
    refute CohortEmailAttentionItem.open.exists?(recipient_delivery_id: by_user.fetch(private_retryable.id).id)

    # Committed in-flight attempt can still settle as accepted.
    settlement = CohortEmails::Settlement.new(clock: -> { TICK + 90.seconds }, live_clock: -> { TICK + 90.seconds })
    settlement.call(accept_attempt, CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "accepted-after-stop"), headers: ""))
    assert_equal "accepted", accept_attempt.reload.state

    # Transient failure within the lease on the other fenced in-flight attempt cancels rather than retrying.
    settlement.call(fail_attempt, :transient)
    assert_equal [ "cancelled", "update_archived", nil ], fail_attempt.reload.values_at(:state, :reason_code, :replay_body)
    assert_equal "no_longer_applicable", old_hold.reload.resolution_code
    assert_not_nil old_hold.resolved_at

    # No subsequent tick can authorize any new provider attempt.
    dispatch(TICK + 1.hour, [], transport: refusing_transport)
  end

  test "turning Update email off stops an only-remaining retryable_uncertain copy and blocks retries" do
    ada = learner("Ada")
    travel_to(NOW) do
      @update = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id"))
    end
    occurrence = update_occurrence(@update)
    row = deliveries(occurrence).sole
    approval_digest = CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { TICK })
      .send(:approval_digest, occurrence, row)
    row.update!(state: "retryable_uncertain", ever_ambiguous: true, attempt_number: 1, first_attempted_at: TICK,
      next_eligible_at: TICK + 15.minutes, replay_deadline_at: TICK + 23.hours,
      replay_body: JSON.generate(to: ada.email, subject: TITLE, html: "<div>room 4</div>"),
      attempt_approval_digest: approval_digest, attempt_required_logistics: true)

    travel_to(TICK + 1.minute) do
      patch_update(@admin, @update.id, cohort_email: { enabled: false })
      assert_response :ok
      assert_equal "stopped", payload.dig("announcement", "cohort_email", "state")
    end

    assert_equal "cancelled", occurrence.reload.state
    assert_equal [ "uncertain", "update_archived", nil ], row.reload.values_at(:state, :reason_code, :replay_body)
    alert = CohortEmailAttentionItem.open.find_by!(recipient_delivery_id: row.id, reason_code: "required_mail_uncertain")
    item = CohortEmails::AttentionResolution.payload(alert, actionable: true)
    assert item.fetch(:can_resolve_separately)
    assert item.fetch(:can_record_replacement)
    dispatch(TICK + 1.hour, [], transport: refusing_transport)
  end

  test "a confirmed draft cannot post to a cohort from another school" do
    other_curriculum = Curriculum.create!(school_id: @other.id, name: "Other school course")
    other_cohort = Cohort.create!(school_id: @other.id, curriculum: other_curriculum, name: "Other school cohort",
      start_date: START, end_date: START + 30, status: :active)
    travel_to(NOW) do
      draft = post_update(@admin, status: "draft", cohort_email: confirmation(email_preview(@admin)))
      assert_response :created
      id = draft.dig("announcement", "id")

      assert_no_difference -> { CohortEmailOccurrence.count } do
        patch_update(@admin, id, status: "published", cohort_id: other_cohort.id)
      end
      assert_response :not_found
      assert_equal "Cohort not found", payload.fetch("error")
      assert_equal [ "draft", @cohort.id ], Announcement.find(id).values_at(:status, :cohort_id)
    end
  end

  test "replaying a current reconfirmation preserves attempts and the saved confirmation" do
    learner("Ada")
    learner("Grace")
    edited_body = "Class meets in room 5 tonight."
    travel_to(NOW) do
      @update = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id"))
    end
    travel_to(NOW + 1.minute) do
      @reconfirmation = confirmation(email_preview(@admin, body: edited_body))
      patch_update(@admin, @update.id, body: edited_body, cohort_email: @reconfirmation)
      assert_response :ok
    end
    occurrence = update_occurrence(@update)
    saved_snapshot = occurrence.message_snapshot.deep_dup
    saved_options = @update.reload.cohort_email_options.deep_dup
    row = deliveries(occurrence).first
    approval_digest = CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { TICK })
      .send(:approval_digest, occurrence, row)
    row.update!(state: "retryable_uncertain", ever_ambiguous: true, attempt_number: 1, first_attempted_at: TICK,
      next_eligible_at: TICK + 15.minutes, replay_deadline_at: TICK + 23.hours,
      replay_body: JSON.generate(to: row.recipient_user.email, subject: TITLE, html: "<div>room 5</div>"),
      attempt_approval_digest: approval_digest, attempt_required_logistics: true)
    attempt_state = row.attributes.slice("state", "attempt_approval_digest", "replay_body", "next_eligible_at")

    travel_to(TICK + 1.minute) do
      assert_no_difference -> { SchoolAuditEvent.where(school_id: @school.id, action: "cohort_email.update_email_reconfirmed").count } do
        patch_update(@admin, @update.id, body: edited_body, cohort_email: @reconfirmation)
      end
      assert_response :ok
    end

    assert_equal saved_snapshot, occurrence.reload.message_snapshot
    assert_equal saved_options, @update.reload.cohort_email_options
    assert_equal attempt_state, row.reload.attributes.slice(*attempt_state.keys)
  end

  test "material body edit fences retries even when no never-attempted delivery remains" do
    ada, grace, lee = %w[Ada Grace Lee].map { |name| learner(name) }
    travel_to(NOW) do
      @update = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id"))
    end
    occurrence = update_occurrence(@update)
    by_user = deliveries(occurrence).index_by(&:recipient_user_id)
    approval_digest = CohortEmails::DeliveryAttempt.new(transport: refusing_transport, clock: -> { TICK })
      .send(:approval_digest, occurrence, by_user.fetch(ada.id))
    body_for = ->(user) { JSON.generate(to: user.email, subject: TITLE, html: "<div>room 4</div>") }

    by_user.fetch(ada.id).update!(state: "retryable_uncertain", ever_ambiguous: true, attempt_number: 1,
      first_attempted_at: TICK, next_eligible_at: TICK + 15.minutes, replay_deadline_at: TICK + 23.hours,
      replay_body: body_for.call(ada), attempt_approval_digest: approval_digest, attempt_required_logistics: true)
    by_user.fetch(grace.id).update!(state: "planned", ever_ambiguous: false, attempt_number: 1,
      first_attempted_at: TICK, next_eligible_at: TICK + 15.minutes, replay_deadline_at: TICK + 23.hours,
      replay_body: body_for.call(grace), attempt_approval_digest: approval_digest, attempt_required_logistics: true)
    in_flight = by_user.fetch(lee.id).tap do |delivery|
      delivery.update!(state: "authorized", attempt_number: 1, first_attempted_at: TICK, attempt_token: SecureRandom.uuid,
        attempt_lease_expires_at: TICK + 2.minutes, replay_deadline_at: TICK + 23.hours,
        replay_body: body_for.call(lee), attempt_approval_digest: approval_digest, attempt_required_logistics: true)
    end

    old_hold = CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, occurrence_id: occurrence.id,
      recipient_delivery_id: in_flight.id, reason_code: "required_mail_held",
      dedupe_key: "required_mail_held:delivery:#{in_flight.id}")

    travel_to(TICK + 1.minute) do
      patch_update(@admin, @update.id, body: "Class meets in room 5 tonight.")
      assert_response :ok
    end

    assert_equal "review_required", occurrence.reload.state
    assert_equal [ "uncertain", "reapproval_after_ambiguous_attempt", nil ],
      by_user.fetch(ada.id).reload.values_at(:state, :reason_code, :replay_body)
    assert_equal [ "failed", "reapproval_required", nil ],
      by_user.fetch(grace.id).reload.values_at(:state, :reason_code, :replay_body)
    assert_equal [ "authorized", "reapproval_required" ], in_flight.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: by_user.fetch(ada.id).id, reason_code: "required_mail_uncertain")
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: by_user.fetch(grace.id).id, reason_code: "required_mail_failed")

    # Reclaiming the expired in-flight authorization quarantines it rather than replaying old copy.
    dispatch(TICK + 10.minutes, [], transport: refusing_transport)
    assert_equal [ "uncertain", "reapproval_required", nil ], in_flight.reload.values_at(:state, :reason_code, :replay_body)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: in_flight.id, reason_code: "required_mail_uncertain")
    assert_equal "no_longer_applicable", old_hold.reload.resolution_code
    assert_not_nil old_hold.resolved_at
  end

  test "confirming new Update copy closes an in-flight delivery's old hold" do
    first = learner("Ada")
    learner("Grace")
    body = "Class meets in room 5 tonight."
    travel_to(NOW) do
      @update = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id"))
    end
    occurrence = update_occurrence(@update)
    delivery = deliveries(occurrence).index_by(&:recipient_user_id).fetch(first.id)
    delivery.update!(state: "authorized", attempt_number: 1, first_attempted_at: TICK, attempt_token: SecureRandom.uuid,
      attempt_lease_expires_at: TICK + 2.minutes, replay_deadline_at: TICK + 23.hours,
      replay_body: JSON.generate(to: first.email, subject: TITLE, html: "<div>room 4</div>"), attempt_required_logistics: true)
    old_hold = CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, occurrence_id: occurrence.id,
      recipient_delivery_id: delivery.id, reason_code: "required_mail_held", dedupe_key: "required_mail_held:delivery:#{delivery.id}")

    travel_to(TICK + 1.minute) do
      patch_update(@admin, @update.id, body:, cohort_email: confirmation(email_preview(@admin, body:)))
      assert_response :ok
    end

    assert_equal [ "authorized", "reapproval_required" ], delivery.reload.values_at(:state, :reason_code)
    assert_equal "no_longer_applicable", old_hold.reload.resolution_code
    settlement = CohortEmails::Settlement.new(clock: -> { TICK + 90.seconds }, live_clock: -> { TICK + 90.seconds })
    settlement.call(delivery, :transient)
    assert_equal [ "failed", "reapproval_required" ], delivery.reload.values_at(:state, :reason_code)
    assert CohortEmailAttentionItem.open.exists?(recipient_delivery_id: delivery.id, reason_code: "required_mail_failed")
  end

  test "in-app edits stay allowed after the cohort is archived and its Update email was cancelled" do
    ada = learner("Ada")
    travel_to(NOW) do
      @update = Announcement.find(post_update(@admin, cohort_email: confirmation(email_preview(@admin))).dig("announcement", "id"))
    end
    occurrence = update_occurrence(@update)
    @cohort.transaction do
      @cohort.lock!
      @cohort.update!(status: :archived)
      CohortEmails::CohortLifecycleHandler.new([ @cohort ], now: NOW + 5.minutes).stop!("cohort_archived")
    end
    assert_equal "cancelled", occurrence.reload.state

    travel_to(NOW + 10.minutes) do
      patch_update(@admin, @update.id, title: TITLE, body: "Class meets in room 5 tonight.")
      assert_response :ok
      assert_equal "Class meets in room 5 tonight.", payload.dig("announcement", "body")
      assert_equal "stopped", payload.dig("announcement", "cohort_email", "state")
      assert_equal "Class meets in room 5 tonight.", Notification.find_by!(notifiable: @update, user_id: ada.id).body

      # Actions that would start or resume email in an archived cohort remain refused.
      post_update(@admin, title: "New in archived", cohort_email: { enabled: true, category: "required_logistics",
        signer_role_key: "school", preview_digest: "x", activation_version: @setting.cohort_email_activation_version })
      assert_equal [ 422, "archived_cohort" ], [ response.status, payload.fetch("code") ]
    end
  end

  test "a published or scheduled Update without an email occurrence never reports confirmed" do
    learner("Ada")
    draft_id = travel_to(NOW) do
      post_update(@admin, title: "Scheduled while off", status: "draft",
        cohort_email: confirmation(email_preview(@admin, title: "Scheduled while off", signer_role_key: "school"))).dig("announcement", "id")
    end
    version_draft_id = travel_to(NOW) do
      post_update(@admin, title: "Stale activation", status: "draft",
        cohort_email: confirmation(email_preview(@admin, title: "Stale activation", signer_role_key: "school"))).dig("announcement", "id")
    end

    # Cohort email goes off, the draft is scheduled and published in-app by the tick, then cohort email returns.
    @setting.reload.update!(features: { "cohort_emails" => false })
    travel_to(NOW + 1.minute) do
      patch_update(@admin, draft_id, scheduled_for: (NOW + 1.hour).iso8601)
      assert_response :ok
    end
    ScheduledAnnouncementPublisher.new.call(now: NOW + 1.hour)
    assert_equal "published", Announcement.find(draft_id).status
    assert_nil update_occurrence(Announcement.find(draft_id))

    @setting.reload.update!(features: { "cohort_emails" => true }, cohort_email_activation_version: @setting.cohort_email_activation_version + 1)
    travel_to(NOW + 2.hours) do
      as(@admin) { |headers| get "/api/v1/announcements/#{draft_id}", headers: }
      assert_response :ok
      assert_equal [ "off", false, nil ], payload.dig("announcement", "cohort_email").values_at("state", "consent", "confirmed_by")

      as(@admin) { |headers| get "/api/v1/announcements/#{version_draft_id}", headers: }
      assert_response :ok
      assert_equal [ "needs_confirmation", true ], payload.dig("announcement", "cohort_email").values_at("state", "consent")
    end
  end

  # Admin C starts posting a draft whose unlocked confirmation named A while
  # admin B commits a fresh confirmation of the same copy before C locks the
  # Update. C detects the unlocked confirmer and retries from L1 cleanly.
  def test_posting_retries_from_l1_when_confirmer_changes_before_row_lock
    learner("Ada")
    third = person("Tess-Third", @school, :admin)
    id = travel_to(NOW) do
      post_update(@admin, title: "Retried confirmer", status: "draft",
        cohort_email: confirmation(email_preview(@admin, title: "Retried confirmer", signer_role_key: "school"))).dig("announcement", "id")
    end
    backup_preview = travel_to(NOW) { email_preview(@backup, title: "Retried confirmer", signer_role_key: "school") }
    fingerprint = CohortEmails::UpdateEmail.fingerprint(title: "Retried confirmer", body: BODY, audience: "cohort", cohort_id: @cohort.id)
    backup_options = Announcement.find(id).cohort_email_options.merge(
      "consent" => true, "fingerprint" => fingerprint, "digest" => backup_preview.fetch("preview_digest"),
      "actor_id" => @backup.id, "signer_role_key" => "school", "signer_user_id" => nil,
      "activation_version" => backup_preview.fetch("activation_version")
    )

    status, body = travel_to(NOW) do
      as(third) do |headers|
        poster = nil
        race_transaction do
          locked = Announcement.lock("FOR UPDATE").find(id)
          poster = in_thread { patch_in_session(id, { status: "published" }, headers) }
          wait_until_blocked_or_done(poster)
          assert poster.alive?, "Poster locked [third, admin] and now waits on the Update row"
          locked.update_columns(cohort_email_options: backup_options)
        end
        Timeout.timeout(20) { poster.value }
      end
    end
    assert_equal 200, status, "Poster retried from L1 and locked backup: #{body}"
    assert_equal "queued", body.dig("announcement", "cohort_email", "state")
    assert_equal @backup.id, update_occurrence(Announcement.find(id)).created_by_id
  end

  # Revocation while another admin moves a confirmed Update to everyone
  # (cohort_id = nil) with cohort email off still clears the revoked admin's
  # confirmation under the row lock.
  def test_revocation_clears_update_moved_to_everyone_concurrently
    learner("Ada")
    revoked = person("Remy-Move", @school, :admin)
    id = travel_to(NOW) do
      post_update(revoked, title: "Moving to global", status: "draft",
        cohort_email: confirmation(email_preview(revoked, title: "Moving to global", signer_role_key: "school"), user: revoked))
        .dig("announcement", "id")
    end
    @setting.reload.update!(features: { "cohort_emails" => false })

    revoker = nil
    race_transaction do
      locked = Announcement.lock("FOR UPDATE").find(id)
      revoker = in_thread do
        SchoolDirectory.new(admin_context(@backup)).revoke(revoked.id)
      end
      wait_until_blocked_or_done(revoker)
      assert revoker.alive?, "Revocation read the cohort id unlocked and now waits on the Update row"
      locked.update!(audience: :global, cohort_id: nil)
    end
    Timeout.timeout(20) { revoker.value }

    update = Announcement.find(id)
    assert_equal [ "global", nil ], [ update.audience, update.cohort_id ]
    assert_equal [ false, nil, nil, "authority_lost" ],
      update.cohort_email_options.values_at("consent", "actor_id", "signer_user_id", "cleared_reason")
    assert_empty attributed_to(revoked)
  end

  private

  def school(name)
    school = School.create!(name: "#{name} School", slug: "#{@prefix}-#{@schools.size}", time_zone: "UTC")
    @schools << school
    ENV["ACTIVE_SCHOOL_SLUGS"] = @schools.map(&:slug).join(",")
    SchoolSetting.create!(school_id: school.id, features: { "cohort_emails" => true }, cohort_email_reply_to: "help@example.test")
    school
  end

  def person(name, school, role)
    identity = "#{@prefix}-#{name.parameterize}"
    first, last = name.split("-", 2)
    user = User.create!(clerk_id: identity, email: "#{identity}@example.test", role: :student, first_name: first, last_name: last || "Synthetic")
    @users << user
    school.school_memberships.create!(user:, role:, state: :active) if school
    user
  end

  def learner(name)
    person("#{name}-Learner", @school, :student).tap do |user|
      Enrollment.create!(school_id: @school.id, cohort: @cohort, user:, status: :active)
    end
  end

  def admin_context(user)
    SchoolContext.from_membership(SchoolMembership.find_by!(school: @school, user:))
  end

  def as(user, school: @school)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email }) do
      yield({ "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug })
    end
  end

  def email_options(user, school: @school)
    as(user, school:) { |headers| get "/api/v1/cohorts/#{@cohort.id}/update_email", headers: }
    payload
  end

  def email_preview(user, title: TITLE, body: BODY, category: "required_logistics", signer_role_key: "program_lead", school: @school)
    as(user, school:) do |headers|
      post "/api/v1/cohorts/#{@cohort.id}/update_email/preview", headers:, as: :json,
        params: { title:, body:, category:, signer_role_key: }
    end
    payload
  end

  def confirmation(preview, user: @admin)
    assert_response :ok, "preview by #{user.full_name}: #{response.body}"
    { enabled: true, category: preview.dig("preview", "category"), signer_role_key: preview.dig("preview", "signer", "role_key"),
      preview_digest: preview.fetch("preview_digest"), activation_version: preview.fetch("activation_version") }
  end

  def post_update(user, title: TITLE, body: BODY, status: "published", cohort_email: nil, extra: {})
    params = { title:, body:, audience: "cohort", cohort_id: @cohort.id, status:, send_push: false,
      client_request_id: SecureRandom.uuid }.merge(extra)
    params[:cohort_email] = cohort_email if cohort_email
    as(user) { |headers| post "/api/v1/announcements", headers:, as: :json, params: }
    payload
  end

  def patch_update(user, id, params)
    as(user) { |headers| patch "/api/v1/announcements/#{id}", headers:, as: :json, params: }
    payload
  end

  def patch_in_session(id, params, headers)
    session = open_session
    session.patch "/api/v1/announcements/#{id}", headers:, as: :json, params: params
    [ session.response.status, session.response.parsed_body ]
  end

  def complete_deletion(user, request: nil)
    request ||= DataDeletionRequest.create!(user:).tap { |row| row.update!(status: :processing) }
    DataDeletionRequest.find(request.id).update!(status: :completed, resolved_by: @instructor, resolved_at: Time.current,
      retention_note: "Synthetic deletion")
  end

  # Cohort email rows and stored Update confirmations that still name the person.
  def attributed_to(user)
    options = ->(key) { Announcement.where("cohort_email_options @> CAST(? AS jsonb)", { key => user.id }.to_json).ids }
    {
      confirmed: CohortEmailOccurrence.where(created_by_id: user.id).ids,
      signed: CohortEmailOccurrence.where("message_snapshot -> 'signer_inputs' @> CAST(? AS jsonb)", [ { staff_user_id: user.id } ].to_json).ids,
      resolved: CohortEmailAttentionItem.where(resolved_by_id: user.id).ids,
      paused: CohortEmailDispatchControl.where(paused_by_id: user.id).ids,
      update_actor: options.call("actor_id"),
      update_signer: options.call("signer_user_id")
    }.reject { |_, ids| ids.empty? }
  end

  def update_occurrence(update)
    CohortEmailOccurrence.find_by(school: @school, occurrence_key: "announcement:#{update.id}")
  end

  def deliveries(occurrence)
    CohortEmailRecipientDelivery.where(occurrence_id: occurrence.id).order(:recipient_user_id).to_a
  end

  def pause(paused)
    CohortEmails::DispatchControl.new(Cohort.find(@cohort.id), actor: @admin, school: @school).change!(pause: paused, setting: @setting)
  end

  # The Update JSON keys on main, before "Also email".
  def main_keys
    %w[archived_at audience author body can_archive can_edit cohort_id cohort_name created_at edited_at edited_by id pinned
      published_at read_at read_summary schedule_failure schedule_time_zone scheduled_for scheduled_send_push status title
      unread updated_at].sort
  end

  # Each race starts from an enabled school with no email and no pause.
  def reset_race_fixture
    [ CohortEmailAttentionItem, CohortEmailRecipientDelivery, CohortEmailOccurrence, CohortEmailDispatchControl ]
      .each { |model| model.where(school_id: @school.id).delete_all }
    @setting.reload.update!(features: { "cohort_emails" => true })
  end

  def dispatch(instant, sent, transport: accepting_transport(sent))
    CohortEmails::Dispatcher.new(transport:, clock: -> { instant }, live_clock: -> { instant }, monotonic: -> { @elapsed },
      sleeper: ->(seconds) { @elapsed += seconds }).call(school_id: @school.id)
  end

  # Tx Auth for one delivery with the dispatcher's prefetched ids, so a test can
  # hold the authorization open.
  def attempt(row, transport:, confirmer:, &authorize)
    candidate = CohortEmailRecipientDelivery.includes(:occurrence).find(row.id)
    CohortEmails::DeliveryAttempt.new(transport:, clock: -> { TICK })
      .call(candidate, signer_ids: {}, approved_signer_ids: [ confirmer.id ], &authorize)
  end

  def accepting_transport(sent)
    Object.new.tap do |stub|
      stub.define_singleton_method(:post!) do |attempt, **|
        CohortEmails::Transport.require_committed_transaction!
        sent << JSON.parse(attempt.replay_body)
        CohortEmails::Transport::Response.new(status: 200, body: JSON.generate(id: "update-#{attempt.id}-#{attempt.attempt_number}"), headers: "")
      end
    end
  end

  def refusing_transport
    Object.new.tap { |stub| stub.define_singleton_method(:post!) { |*, **| raise "No provider call is expected" } }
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
      queries << self.class.binds(event.fetch(:sql).gsub(/\s+/, " ").strip) unless event[:name] == "SCHEMA" || event[:cached]
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    queries
  end

  def payload = response.parsed_body
end
