require "test_helper"

# W3-A: mail about a school uses that school's sender display name, name and
# support email on the same deployment mailbox. CSG mail is unchanged.
class SchoolBrandedEmailTest < ActiveSupport::TestCase
  setup do
    @originals = ENV.to_h.slice("RESEND_API_KEY", "RESEND_FROM_EMAIL", "PUBLIC_FRONTEND_URL")
    ENV["RESEND_API_KEY"] = "re_test"
    ENV["RESEND_FROM_EMAIL"] = "CSG Learn <noreply@shimizu-technology.com>"
    ENV["PUBLIC_FRONTEND_URL"] = "https://learn.example.test"
    @original_send = Resend::Emails.method(:send)
    @sent = []
    sent = @sent
    Resend::Emails.define_singleton_method(:send) { |params, options: {}| sent << params; { id: "synthetic" } }

    CsgSchoolBootstrap.new(apply: true).run
    @demo = School.create!(name: "Synthetic demo", slug: "synthetic-demo", time_zone: "America/Chicago", accent_color: "#0b98d8",
                           support_email: "support@example.com", email_sender_name: "Synthetic demo via Hafa Class")
    @csg_learner = User.create!(clerk_id: "email_csg", email: "email-csg@example.com", first_name: "Student", last_name: "CSG")
    @demo_learner = User.create!(clerk_id: "email_demo", email: "email-demo@example.com", first_name: "Student", last_name: "Demo")
    @demo.school_memberships.create!(user: @demo_learner, role: "student", state: "active")
    @inviter = User.create!(clerk_id: "email_admin", email: "email-admin@example.com", first_name: "Admin", last_name: "One", role: :admin)
    @cohort = Cohort.create!(name: "Synthetic cohort", curriculum: Curriculum.create!(name: "Synthetic lab"), start_date: Date.current)
  end

  teardown do
    Resend::Emails.define_singleton_method(:send, @original_send)
    @originals.each { |key, value| ENV[key] = value }
    %w[RESEND_API_KEY RESEND_FROM_EMAIL PUBLIC_FRONTEND_URL].each { |key| ENV.delete(key) unless @originals.key?(key) }
  end

  test "a CSG learner's reminder is exactly today's sender, subject and footer" do
    assert nudge(@csg_learner)
    mail = @sent.last
    assert_equal "CSG Learn <noreply@shimizu-technology.com>", mail[:from]
    assert_equal "Keep going - Code School of Guam", mail[:subject]
    assert_includes mail[:html], "turn reminders off in your CSG Learn profile"
    assert_includes mail[:html], "#9c292b"
  end

  test "a demo learner's reminder uses the school's sender name and name" do
    assert nudge(@demo_learner)
    mail = @sent.last
    assert_equal %("Synthetic demo via Hafa Class" <noreply@shimizu-technology.com>), mail[:from]
    assert_equal "Keep going - Synthetic demo", mail[:subject]
    assert_includes mail[:html], "turn reminders off in your Synthetic demo profile"
    assert_not_includes mail[:html], "Code School of Guam"
    assert_not_includes mail[:html], "CSG Learn"
    assert_includes mail[:html], "background-color: #0874a4"
    assert_not_includes mail[:html], "#9c292b"
  end

  test "invites carry the invitee's school and support address" do
    assert UserInviteEmailService.send_invite(user: @csg_learner, invited_by: @inviter)
    csg = @sent.last
    sender = Mail::Address.new(csg[:from])
    assert_equal "Hafa Class", sender.display_name
    assert_equal "noreply@shimizu-technology.com", sender.address
    assert_equal "You're invited to Hafa Class at Code School of Guam", csg[:subject]
    assert_includes csg[:html], "in Code School of Guam's learning workspace on Hafa Class"
    assert_includes csg[:html], "codeschoolofguam@gmail.com"

    assert UserInviteEmailService.send_invite(user: @demo_learner, invited_by: @inviter)
    demo = @sent.last
    assert_equal %("Synthetic demo via Hafa Class" <noreply@shimizu-technology.com>), demo[:from]
    assert_equal "You're invited to Synthetic demo", demo[:subject]
    assert_includes demo[:html], "in Synthetic demo's learning workspace"
    assert_includes demo[:html], "support@example.com"
    assert_not_includes demo[:html], "Code School of Guam"
    assert_not_includes demo[:html], "codeschoolofguam"
  end

  test "each delivery resolves the recipient's brand once" do
    learners = Array.new(4) do |i|
      User.create!(clerk_id: "email_many_#{i}", email: "email-many-#{i}@example.com", first_name: "Learner", last_name: i.to_s).tap do |user|
        @demo.school_memberships.create!(user: user, role: "student", state: "active") if i.even?
      end
    end
    counts = learners.map do |learner|
      brand_queries = 0
      # The send budget's one round trip reads the school's slug too; it is not brand resolution (SendBudget).
      callback = ->(*, payload) { brand_queries += 1 if payload[:sql].match?(/\b(schools|school_memberships)\b/) && !payload[:cached] && !payload[:sql].include?("delivery_counters") }
      ActiveRecord::Base.uncached { ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { assert nudge(learner) } }
      brand_queries
    end
    assert_equal [ 2 ], counts.uniq, "one CSG check and one membership lookup (school included) per email, for CSG and school recipients alike"
  end

  test "a school email is skipped, not sent from another mailbox" do
    ENV["RESEND_FROM_EMAIL"] = "CSG Learn <notifications@codeschoolofguam.com>"
    assert_not nudge(@demo_learner)
    assert_not UserInviteEmailService.send_invite(user: @demo_learner, invited_by: @inviter)
    assert_empty @sent
    assert nudge(@csg_learner), "CSG mail still goes out from its configured sender"
    assert_equal "CSG Learn <notifications@codeschoolofguam.com>", @sent.last[:from]
  end

  test "deployment invite uses the platform name even when the school and deployment product names match" do
    invitee = User.new(email: "invitee@example.com", first_name: "Rowan", last_name: "Example", role: :student)
    inviter = User.new(email: "inviter@example.com", first_name: "Admin", last_name: "Example", role: :admin)
    fixtures = Rails.root.join("test/fixtures/files/deployment_brand_mail")
    render = -> { [ UserInviteEmailService.send(:subject), UserInviteEmailService.send(:invite_html, user: invitee, invited_by: inviter, button_link: "https://learn.example.com/invite") ] }

    assert_equal [ fixtures.join("default.subject.txt").read, fixtures.join("default.html").read ], render.call

    school = Rails.application.config.x.school
    original = [ school.name, school.product_name ]
    school.name = school.product_name = "Example Academy"
    assert_equal [ fixtures.join("same_name.subject.txt").read, fixtures.join("same_name.html").read ], render.call
  ensure
    school.name, school.product_name = original if original
  end

  private

  def nudge(user)
    NotificationEmailService.send_learner_nudge(user: user, cohort: @cohort, title: "Keep going", body: "Your next synthetic lab is ready.",
                                                path: "/dashboard", essential: false)
  end
end
