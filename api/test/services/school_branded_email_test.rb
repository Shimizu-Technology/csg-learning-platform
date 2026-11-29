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
    assert_equal "Synthetic demo via Hafa Class <noreply@shimizu-technology.com>", mail[:from]
    assert_equal "Keep going - Synthetic demo", mail[:subject]
    assert_includes mail[:html], "turn reminders off in your Synthetic demo profile"
    assert_not_includes mail[:html], "Code School of Guam"
    assert_not_includes mail[:html], "CSG Learn"
    assert_includes mail[:html], "background-color: #097db1"
    assert_not_includes mail[:html], "#9c292b"
  end

  test "invites carry the invitee's school and support address" do
    assert UserInviteEmailService.send_invite(user: @csg_learner, invited_by: @inviter)
    csg = @sent.last
    assert_equal "CSG Learn <noreply@shimizu-technology.com>", csg[:from]
    assert_equal "You're invited to CSG Learn at Code School of Guam", csg[:subject]
    assert_includes csg[:html], "in CSG Learn, Code School of Guam's learning workspace"
    assert_includes csg[:html], "codeschoolofguam@gmail.com"

    assert UserInviteEmailService.send_invite(user: @demo_learner, invited_by: @inviter)
    demo = @sent.last
    assert_equal "Synthetic demo via Hafa Class <noreply@shimizu-technology.com>", demo[:from]
    assert_equal "You're invited to Synthetic demo", demo[:subject]
    assert_includes demo[:html], "in Synthetic demo's learning workspace"
    assert_includes demo[:html], "support@example.com"
    assert_not_includes demo[:html], "Code School of Guam"
    assert_not_includes demo[:html], "codeschoolofguam"
  end

  private

  def nudge(user)
    NotificationEmailService.send_learner_nudge(user: user, cohort: @cohort, title: "Keep going", body: "Your next synthetic lab is ready.",
                                                path: "/dashboard", essential: false)
  end
end
