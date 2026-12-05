require "test_helper"
require "minitest/mock"
require "webmock"

class NotificationEmailServiceTest < ActiveSupport::TestCase
  include WebMock::API
  setup do
    @original_provenance_enabled = ENV["EMAIL_APPLICATION_PROVENANCE_ENABLED"]
    ENV["EMAIL_APPLICATION_PROVENANCE_ENABLED"] = "true"
  end

  teardown do
    ENV["EMAIL_APPLICATION_PROVENANCE_ENABLED"] = @original_provenance_enabled
  end

  test "daily unlock links every lesson to its page in that cohort with an absolute URL" do
    originals = ENV.to_h.slice("RESEND_API_KEY", "RESEND_FROM_EMAIL", "PUBLIC_FRONTEND_URL")
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = "CSG <notifications@codeschoolofguam.com>"
    ENV["PUBLIC_FRONTEND_URL"] = "https://learn.example.test"
    original_send = Resend::Emails.method(:send)
    sent = nil
    Resend::Emails.define_singleton_method(:send) { |params, options: {}| sent = params; { id: "unlock" } }
    user, cohort, lessons = daily_unlock_records(cohort_name: "Cohort <Teal>", titles: [ "Loops & lists", "Functions" ])

    assert NotificationEmailService.send_daily_unlock(user: user, cohort: cohort, lessons: lessons)
    html = sent.fetch(:html)
    assert_includes html, %(<a href="https://learn.example.test/lessons/#{lessons[0].id}?cohort_id=#{cohort.id}")
    assert_includes html, %(<a href="https://learn.example.test/lessons/#{lessons[1].id}?cohort_id=#{cohort.id}")
    assert_includes html, "#{lessons[0].id} · Loops &amp; lists</a>"
    assert_includes html, "Open Learn"
    assert_not_includes html, "Dashboard"
  ensure
    Resend::Emails.define_singleton_method(:send, original_send) if original_send
    %w[RESEND_API_KEY RESEND_FROM_EMAIL PUBLIC_FRONTEND_URL].each { |key| ENV[key] = originals&.[](key) }
  end

  test "daily unlock links, counts and sends only the lessons the learner can open in that cohort" do
    originals = ENV.to_h.slice("RESEND_API_KEY", "RESEND_FROM_EMAIL", "PUBLIC_FRONTEND_URL")
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = "CSG <notifications@codeschoolofguam.com>"
    ENV["PUBLIC_FRONTEND_URL"] = "https://learn.example.test"
    original_send = Resend::Emails.method(:send)
    sent = []
    Resend::Emails.define_singleton_method(:send) { |params, options: {}| sent << params; { id: "unlock" } }
    user, cohort, (open, locked) = daily_unlock_records(cohort_name: "Readable", titles: [ "Open today", "Locked for you" ])
    enrollment = user.enrollments.find_by!(cohort: cohort)
    LessonAssignment.create!(enrollment: enrollment, lesson: locked, unlocked: false)

    assert NotificationEmailService.send_daily_unlock(user: user, cohort: cohort, lessons: [ open, locked ])
    html = sent.fetch(0).fetch(:html)
    assert_includes html, "/lessons/#{open.id}?cohort_id=#{cohort.id}"
    assert_not_includes html, "/lessons/#{locked.id}"
    assert_not_includes html, "Locked for you"
    assert_includes html, "1 new lesson unlocked!"

    # Nothing readable (access expired): no email at all.
    enrollment.update_columns(access_expires_at: 1.minute.ago)
    assert_nil NotificationEmailService.send_daily_unlock(user: user, cohort: cohort, lessons: [ open ])
    assert_equal 1, sent.size

    # A lesson from a cohort the learner isn't in never links, even with a readable one elsewhere.
    enrollment.update_columns(access_expires_at: nil)
    other = Cohort.create!(curriculum: cohort.curriculum, name: "Not yours", start_date: cohort.start_date, status: :active)
    assert_nil NotificationEmailService.send_daily_unlock(user: user, cohort: other, lessons: [ open ])
    assert_equal 1, sent.size
  ensure
    Resend::Emails.define_singleton_method(:send, original_send) if original_send
    %w[RESEND_API_KEY RESEND_FROM_EMAIL PUBLIC_FRONTEND_URL].each { |key| ENV[key] = originals&.[](key) }
  end

  test "daily unlock and nudge transport strip CR and LF from a legacy school name" do
    originals = ENV.to_h.slice("RESEND_API_KEY", "RESEND_FROM_EMAIL")
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = SchoolBranding::SCHOOL_FROM_MAILBOX
    original_send = Resend::Emails.method(:send)
    sent = []
    Resend::Emails.define_singleton_method(:send) { |params, options: {}| sent << params; { id: "unlock" } }
    user, cohort, lessons = daily_unlock_records(cohort_name: "Synthetic", titles: [ "Open today" ])
    CsgSchoolBootstrap.new(apply: true).run
    school = School.create!(name: "Synthetic School", slug: "synthetic-school", time_zone: "UTC")
    school.school_memberships.create!(user: user, role: "student", state: "active")
    school.update_column(:name, "Synthetic\r\n School")

    assert NotificationEmailService.send_daily_unlock(user: user, cohort: cohort, lessons: lessons)
    assert NotificationEmailService.send_learner_nudge(user: user, cohort: cohort, title: "Keep going", body: "Check your course",
                                                        path: "/dashboard", essential: false)
    assert_equal [ "New content unlocked - Synthetic School", "Keep going - Synthetic School" ], sent.pluck(:subject)
  ensure
    Resend::Emails.define_singleton_method(:send, original_send) if original_send
    %w[RESEND_API_KEY RESEND_FROM_EMAIL].each { |key| ENV[key] = originals&.[](key) }
  end

  test "mention delivery uses a stable provider idempotency key" do
    curriculum = Curriculum.create!(name: "Reliable Mention Email")
    cohort = Cohort.create!(curriculum: curriculum, name: "Mention Provider Cohort", start_date: Date.current, status: :active)
    author = User.create!(clerk_id: "mention_provider_author", email: "mention-author@example.com", first_name: "Mention", last_name: "Author", role: :student)
    recipient = User.create!(clerk_id: "mention_provider_recipient", email: "mention-recipient@example.com", first_name: "Mention", last_name: "Recipient", role: :student)
    message = Message.create!(channel: cohort.channels.find_by!(name: "Class Chat"), author: author, body: "@Mention Recipient hello")
    request = nil
    original_key = ENV["RESEND_API_KEY"]
    original_from = ENV["RESEND_FROM_EMAIL"]
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = "CSG <notifications@codeschoolofguam.com>"
    original_send = Resend::Emails.method(:send)
    Resend::Emails.define_singleton_method(:send) do |params, options: {}|
      request = { params: params, options: options }
      { id: "mention-provider-message-id" }
    end

    assert NotificationEmailService.send_message_mention(user: recipient, message: message)
    assert_includes request.dig(:params, :html), "?message_id=#{message.id}"
    assert_equal [ { name: "application", value: "csg_learn" } ], request.dig(:params, :tags)
    assert_equal "Mention Author mentioned you - Code School of Guam", request.dig(:params, :subject)
    assert_equal "CSG <notifications@codeschoolofguam.com>", request.dig(:params, :from)
    assert_equal recipient.email, request.dig(:params, :to)
    assert_equal "message-mention/#{message.id}/#{recipient.id}", request.dig(:options, :idempotency_key)
    assert_csg_learn_footer request.dig(:params, :html), "CSG Learn &middot; Code School of Guam"
  ensure
    Resend::Emails.define_singleton_method(:send, original_send) if defined?(original_send) && original_send
    ENV["RESEND_API_KEY"] = original_key
    ENV["RESEND_FROM_EMAIL"] = original_from
  end

  test "direct message delivery is idempotent and returns a verified provider id" do
    curriculum = Curriculum.create!(name: "Reliable Email")
    cohort = Cohort.create!(curriculum: curriculum, name: "Provider Cohort", start_date: Date.current, status: :active)
    author = User.create!(clerk_id: "provider_author", email: "author@example.com", first_name: "Email", last_name: "Author", role: :student)
    recipient = User.create!(clerk_id: "provider_recipient", email: "recipient@example.com", first_name: "Email", last_name: "Recipient", role: :student)
    conversation = DirectConversation.find_or_create_for!(workspace: cohort.workspace, users: [ author, recipient ])
    message = Message.create!(direct_conversation: conversation, author: author, body: "Provider check")
    notification = Notification.create!(
      user: recipient,
      actor: author,
      notifiable: message,
      notification_type: :direct_message,
      title: "Email Author sent you a message",
      body: message.body,
      path: "/messages/dm/#{conversation.id}"
    )
    request = nil
    original_key = ENV["RESEND_API_KEY"]
    original_from = ENV["RESEND_FROM_EMAIL"]
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = "CSG <notifications@codeschoolofguam.com>"

    original_send = Resend::Emails.method(:send)
    Resend::Emails.define_singleton_method(:send) do |params, options: {}|
      request = { params: params, options: options }
      { id: "provider-message-id" }
    end

    delivered = NotificationEmailService.send_message_notification(
      user: recipient,
      message: message,
      notification: notification
    )

    assert delivered
    assert_includes request.dig(:params, :html), "?message_id=#{message.id}"
    assert_equal [ { name: "application", value: "csg_learn" } ], request.dig(:params, :tags)
    assert_equal recipient.email, request.dig(:params, :to)
    assert_equal "message-notification/#{notification.id}", request.dig(:options, :idempotency_key)
    assert_csg_learn_footer request.dig(:params, :html), "message notifications are enabled in CSG Learn."
  ensure
    Resend::Emails.define_singleton_method(:send, original_send) if original_send
    ENV["RESEND_API_KEY"] = original_key
    ENV["RESEND_FROM_EMAIL"] = original_from
  end

  test "reply email anchors are delivery-only and preserve the stored clearing path" do
    curriculum = Curriculum.create!(name: "Reply email")
    cohort = Cohort.create!(curriculum: curriculum, name: "Reply", start_date: Date.current, status: :active)
    author = User.create!(clerk_id: "reply_email", email: "reply-email@example.com", role: :admin)
    channel = cohort.channels.find_by!(name: "Class Chat")
    root = Message.create!(channel: channel, author: author, body: "Root")
    reply = Message.create!(channel: channel, author: author, body: "Reply", parent_message: root)
    notification = Notification.create!(user: author, notifiable: reply, notification_type: :message, title: "Mention", path: "/messages/#{channel.id}")
    html = NotificationEmailService.send(:message_notification_html, user: author, message: reply, notification: notification)
    mention = NotificationEmailService.send(:mention_html, user: author, message: reply)
    [ html, mention ].each { |body| assert_includes body, "/messages/#{channel.id}?message_id=#{reply.id}" }
    assert_equal "/messages/#{channel.id}", notification.reload.path
  end

  # Daily-unlock and redo emails are rendered directly: their delivery paths are
  # exercised elsewhere and need lesson/submission graphs that add nothing here.
  test "daily unlock and redo emails use the CSG Learn footer and escape cohort names" do
    user = Struct.new(:first_name, :email).new("Maria", "maria@example.com")
    cohort = Struct.new(:name, :id).new("Pilot <Dec>", 7)
    lesson = Struct.new(:title, :id).new("Lesson 1", 1)

    unlock = NotificationEmailService.send(:daily_unlock_html, user: user, cohort: cohort, lesson_list: "<li>Lesson 1</li>", count: 1)
    assert_csg_learn_footer unlock, "CSG Learn &middot; Code School of Guam &mdash; Pilot &lt;Dec&gt;"
    refute_includes unlock, "Pilot <Dec>"
    assert_includes unlock, "/materials?cohort_id=7"

    redo_email = NotificationEmailService.send(:redo_html, user: user, lesson: lesson, exercise_title: "Exercise 1", feedback: "Check the boundary", destination: "/lessons/1?cohort_id=7#block-9")
    assert_includes redo_email, "/lessons/1?cohort_id=7#block-9"
    assert_csg_learn_footer redo_email, "CSG Learn &middot; Code School of Guam"
  end

  test "daily unlock and redo transport identify their source application" do
    original_key = ENV["RESEND_API_KEY"]
    original_from = ENV["RESEND_FROM_EMAIL"]
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = "CSG <notifications@codeschoolofguam.com>"
    original_send = Resend::Emails.method(:send)
    requests = []
    Resend::Emails.define_singleton_method(:send) do |params, options: {}|
      requests << params
      { id: "source-contract-message" }
    end
    user, cohort, (lesson, *) = daily_unlock_records(cohort_name: "Source contract", titles: [ "Lesson" ])
    block = Struct.new(:lesson, :lesson_id, :display_title, :id).new(lesson, lesson.id, "Exercise", 13)
    submission = Struct.new(:content_block, :content_block_id, :enrollment).new(block, 13, nil)

    assert NotificationEmailService.send_daily_unlock(user: user, cohort: cohort, lessons: [ lesson ])
    assert NotificationEmailService.send_redo_notification(user: user, submission: submission, feedback: "Please retry")
    assert_equal 2, requests.length
    requests.each do |request|
      assert_equal [ { name: "application", value: "csg_learn" } ], request[:tags]
      assert_equal user.email, request[:to]
      assert_includes request[:html], "CSG Learn"
    end
  ensure
    Resend::Emails.define_singleton_method(:send, original_send) if original_send
    ENV["RESEND_API_KEY"] = original_key
    ENV["RESEND_FROM_EMAIL"] = original_from
  end

  test "scoped grading mail stays sent when Resend accepts it and tracking fails" do
    keys = %w[RESEND_API_KEY RESEND_FROM_EMAIL]
    originals = ENV.to_h.slice(*keys)
    ENV.update("RESEND_API_KEY" => "re_test", "RESEND_FROM_EMAIL" => "CSG <notifications@example.test>")
    WebMock.enable!
    user, _cohort, (lesson, *) = daily_unlock_records(cohort_name: "Scoped grading", titles: [ "Lesson" ])
    block = Struct.new(:lesson, :lesson_id, :display_title).new(lesson, lesson.id, "Exercise")
    submission = Struct.new(:content_block, :content_block_id, :enrollment, :feedback).new(block, 13, nil, "Please retry")
    school = School.csg || School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: "UTC")
    request = stub_request(:post, "https://api.resend.com/emails")
      .with(headers: { "Idempotency-Key" => "grade-test" })
      .to_return(status: 200, body: '{"id":"accepted-grade"}', headers: { "Content-Type" => "application/json" })

    SchoolMailDelivery.stub(:record_acceptance, ->(*) { raise ActiveRecord::ConnectionNotEstablished }) do
      assert_equal :sent, NotificationEmailService.send_scoped_redo_notification(
        user: user, submission: submission, school: school, idempotency_key: "grade-test")
    end
    assert_requested request, times: 1
    assert_equal "accepted-grade", PendingSchoolMailAcceptance.sole.provider_id
    PendingSchoolMailAcceptance.drain!(metrics: {})
    assert SchoolMailDelivery.exists?(provider_id: "accepted-grade", school_id: school.id)
    assert_requested request, times: 1
  ensure
    keys&.each { |key| ENV[key] = originals[key] }
    WebMock.reset!
    WebMock.disable!
  end

  test "legacy message sends keep their original untagged payload and keys on retry" do
    curriculum = Curriculum.create!(name: "Legacy retry")
    cohort = Cohort.create!(curriculum: curriculum, name: "Legacy retry", start_date: Date.current, status: :active)
    author = User.create!(clerk_id: "legacy_sender", email: "legacy-sender@example.com", role: :student)
    recipient = User.create!(clerk_id: "legacy_recipient", email: "legacy-recipient@example.com", role: :student)
    message = Message.create!(channel: cohort.channels.find_by!(name: "Class Chat"), author: author, body: "Legacy send")
    notification = Notification.create!(user: recipient, actor: author, notifiable: message, notification_type: :message,
      title: "Legacy send", path: "/messages/#{message.channel_id}")
    # Simulate rows written by old binaries, which omit these nullable columns.
    Message.connection.execute("UPDATE messages SET email_application = NULL WHERE id = #{message.id}")
    Notification.connection.execute("UPDATE notifications SET email_application = NULL WHERE id = #{notification.id}")
    message.reload
    notification.reload
    original_key = ENV["RESEND_API_KEY"]
    original_from = ENV["RESEND_FROM_EMAIL"]
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = "CSG <notifications@codeschoolofguam.com>"
    original_send = Resend::Emails.method(:send)
    accepted = {}
    calls = []
    Resend::Emails.define_singleton_method(:send) do |params, options: {}|
      raise "invalid_idempotent_request" if params.key?(:tags)
      key = options.fetch(:idempotency_key)
      raise "invalid_idempotent_request" if accepted.key?(key) && accepted[key] != params
      accepted[key] = params.deep_dup
      calls << key
      { id: "legacy-provider-id" }
    end

    2.times do
      assert NotificationEmailService.send_message_mention(user: recipient, message: message)
      assert NotificationEmailService.send_message_notification(user: recipient, message: message, notification: notification)
    end
    assert_equal [ "message-mention/#{message.id}/#{recipient.id}", "message-notification/#{notification.id}" ] * 2, calls
    assert_nil message.reload.email_application
    assert_nil notification.reload.email_application
  ensure
    Resend::Emails.define_singleton_method(:send, original_send) if original_send
    ENV["RESEND_API_KEY"] = original_key
    ENV["RESEND_FROM_EMAIL"] = original_from
  end

  private

  def assert_csg_learn_footer(html, footer)
    assert_includes html, footer
    assert_includes html, "#9c292b"
    refute_match(/#2563eb|#e84545|linear-gradient|CSG Connect|CSG Learning/, html)
  end

  # A learner in a running cohort whose module is open, with lessons released today.
  def daily_unlock_records(cohort_name:, titles:)
    tag = SecureRandom.hex(4)
    curriculum = Curriculum.create!(name: "Daily unlock #{tag}")
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    lessons = titles.each_with_index.map { |title, i| Lesson.create!(curriculum_module: mod, title: title, position: i, release_day: 0) }
    cohort = Cohort.create!(curriculum: curriculum, name: cohort_name, start_date: LearningCalendar.today, status: :active)
    user = User.create!(clerk_id: "daily_unlock_#{tag}", email: "daily-unlock-#{tag}@example.test", first_name: "Learner", role: :student)
    enrollment = Enrollment.create!(user: user, cohort: cohort, status: :active, joined_at: 1.day.ago)
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: mod, unlocked: true)
    [ user, cohort, lessons ]
  end
end
