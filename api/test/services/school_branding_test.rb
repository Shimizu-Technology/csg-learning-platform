require "test_helper"

class SchoolBrandingTest < ActiveSupport::TestCase
  setup do
    CsgSchoolBootstrap.new(apply: true).run
    @demo = School.create!(name: "Synthetic demo", slug: "synthetic-demo", time_zone: "America/Chicago",
                           accent_color: "#0f766e", support_email: "support@example.com")
    @other = School.create!(name: "Second synthetic", slug: "second-synthetic", time_zone: "America/New_York")
    @person = User.create!(clerk_id: "branding_person", email: "branding-person@example.com")
    @sender = ENV["RESEND_FROM_EMAIL"]
  end

  teardown do
    ENV["RESEND_FROM_EMAIL"] = @sender
  end

  test "deployment brand reproduces today's CSG values" do
    brand = SchoolBranding.for(@person)

    assert_equal "deployment", brand.source
    assert_nil brand.school_id
    assert_equal "Code School of Guam", brand.name
    assert_equal "CSG Learn", brand.product_name
    assert_equal "CSG", brand.abbreviation
    assert_equal "Code School", brand.short_name
    assert_equal "codeschoolofguam@gmail.com", brand.support_email
    assert_equal "https://codeschoolofguam.com/", brand.site_url
    assert_equal "Pacific/Guam", brand.time_zone
    assert_equal "ChST", brand.time_zone_label
    assert_nil brand.logo_url
    assert_nil brand.accent_color
    assert_equal "Hafa Class", brand.platform_name
    assert_equal "Hafa Class by Shimizu Technology", brand.platform_byline
    assert_equal SchoolBrand.email_sender.inspect, brand.email_sender.inspect
  end

  test "exactly one active membership selects that school" do
    @demo.school_memberships.create!(user: @person, role: "student", state: "active")
    brand = SchoolBranding.for(@person)

    assert_equal "school", brand.source
    assert_equal @demo.id, brand.school_id
    assert_equal "synthetic-demo", brand.slug
    assert_equal "Synthetic demo", brand.name
    assert_equal "Synthetic demo", brand.product_name
    assert_equal "support@example.com", brand.support_email
    assert_equal "America/Chicago", brand.time_zone
    assert_includes %w[CST CDT], brand.time_zone_label
    assert_equal "#0f766e", brand.accent_color
    assert_equal "#0f766e", brand.action_color
    assert_equal "Synthetic demo via Hafa Class", brand.sender_name
  end

  test "invite subjects strip CR and LF from legacy school and deployment product names" do
    @demo.update_column(:name, "Synthetic\r\n demo")
    assert_equal "You're invited to Synthetic demo", SchoolBranding.for_school(@demo).invite_subject

    deployment = SchoolBranding.deployment.with(name: "Code School\n of Guam", product_name: "CSG\r Learn")
    assert_equal "You're invited to Hafa Class at Code School of Guam", deployment.invite_subject
  end

  test "pending, paused and revoked memberships fall back to the deployment brand" do
    membership = @demo.school_memberships.create!(user: @person, role: "student")
    %w[pending paused revoked].each do |state|
      membership.update!(state: state)
      assert_equal "deployment", SchoolBranding.for(@person).source, state
    end
  end

  test "two active memberships fall back until a school chooser exists" do
    @demo.school_memberships.create!(user: @person, role: "student", state: "active")
    @other.school_memberships.create!(user: @person, role: "instructor", state: "active")

    assert_nil SchoolBranding.school_for(@person)
    assert_equal "deployment", SchoolBranding.for(@person).source
  end

  test "an active CSG membership keeps the deployment brand" do
    original_slugs = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    School.csg.school_memberships.create!(user: @person, role: "student", state: "active")
    assert_equal SchoolBranding.deployment, SchoolBranding.for(@person)
    assert_equal SchoolBranding.deployment, SchoolBranding.for_users([ @person ]).fetch(@person.id)
    assert_equal School::CSG_ID, SchoolBranding.for_school(School.csg).school_id

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    brand = SchoolBranding.for(@person)
    assert_equal "deployment", brand.source
    assert_equal School::CSG_ID, brand.school_id
    assert_equal "csg", brand.slug
    assert_equal "Code School of Guam", brand.name
    assert_equal "Pacific/Guam", brand.time_zone
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = original_slugs
  end

  test "school sender is the school mailbox with the display name as literal text; CSG's sender is untouched" do
    ENV["RESEND_FROM_EMAIL"] = "CSG <noreply@shimizu-technology.com>"
    @demo.update!(email_sender_name: "Synthetic demo via Hafa Class")
    @demo.school_memberships.create!(user: @person, role: "student", state: "active")

    assert_equal %("Synthetic demo via Hafa Class" <noreply@shimizu-technology.com>), SchoolBranding.for(@person).email_sender
    assert_equal "Synthetic demo via Hafa Class", SchoolBranding.for(@person).sender_display_name
    assert_equal "CSG <noreply@shimizu-technology.com>", SchoolBranding.deployment.email_sender
  end

  test "school mail is refused unless the configured mailbox is the school mailbox" do
    @demo.school_memberships.create!(user: @person, role: "student", state: "active")
    [ "CSG <notifications@codeschoolofguam.com>", "", "not an address" ].each do |configured|
      ENV["RESEND_FROM_EMAIL"] = configured
      assert_nil SchoolBranding.for(@person).email_sender, configured
    end
  end

  test "sender formatting treats the name as text: commas and Unicode pass, quotes, encoded words and line breaks do not" do
    mailbox = SchoolBranding::SCHOOL_FROM_MAILBOX
    assert_equal %("Smith, Jones via Hafa Class" <#{mailbox}>), SchoolBranding.format_sender("Smith, Jones via Hafa Class", mailbox)
    assert_equal %("Escuela Ñandú via Hafa Class" <#{mailbox}>), SchoolBranding.format_sender("Escuela Ñandú via Hafa Class", mailbox)
    [ %(Say "hi"), "=?UTF-8?B?ZXZpbEBleGFtcGxlLmNvbQ==?=", "a\r\nBcc: x@example.com", "a\nb", "back\\slash", "x@example.com", "<x>", "a" * 81, " " ].each do |name|
      assert_nil SchoolBranding.format_sender(name, mailbox), name.inspect
    end
  end

  test "a derived sender name drops unsafe characters; a stored name must also be safe" do
    ENV["RESEND_FROM_EMAIL"] = "noreply@shimizu-technology.com"
    @other.update_columns(short_name: %(Q"=?x@y<z>\r\nA), email_sender_name: nil)
    brand = SchoolBranding.for_school(@other.reload)
    assert_equal "QxyzA via Hafa Class", brand.sender_name
    assert_equal %("QxyzA via Hafa Class" <noreply@shimizu-technology.com>), brand.email_sender

    @other.update_columns(short_name: %("@<>), email_sender_name: "=?UTF-8?B?ZXZpbA==?=")
    assert_equal "Hafa Class", SchoolBranding.for_school(@other.reload).sender_name, "unsafe stored and derived names fall back to the platform name"
  end

  test "brands for many people resolve in a fixed number of queries" do
    people = Array.new(6) { |i| User.create!(clerk_id: "branding_batch_#{i}", email: "branding-batch-#{i}@example.com") }
    people.first(3).each { |user| @demo.school_memberships.create!(user: user, role: "student", state: "active") }
    @other.school_memberships.create!(user: people[3], role: "student", state: "active")
    @demo.school_memberships.create!(user: people[3], role: "student", state: "active")

    counts = [ people.first(2), people ].map do |group|
      queries = 0
      callback = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      brands = ActiveRecord::Base.uncached { ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { SchoolBranding.for_users(group) } }
      assert_equal group.map(&:id).sort, brands.keys.sort
      queries
    end
    assert_equal counts.first, counts.last
    brands = SchoolBranding.for_users(people)
    assert_equal [ "school", "school", "school", "deployment", "deployment", "deployment" ], people.map { |user| brands.fetch(user.id).source }
  end

  test "school mail swaps CSG's ruby for the school's action shade; deployment mail is untouched" do
    html = %(<td style="background-color: #9c292b;"><p style="color: #842225;">Hi</p>)
    @demo.update!(accent_color: "#0b98d8")
    assert_equal %(<td style="background-color: #0874a4;"><p style="color: #0874a4;">Hi</p>), SchoolBranding.for_school(@demo).paint_email(html)
    assert_equal html, SchoolBranding.deployment.paint_email(html)
    assert_equal html, SchoolBranding.for_school(@other).paint_email(html), "no accent, no change"
  end

  test "the default sender name uses the short name and the platform name" do
    @other.update!(short_name: "Second")
    assert_equal "Second via Hafa Class", SchoolBranding.for_school(@other).sender_name
    assert_equal SchoolBrand.current.platform_support_email, SchoolBranding.for_school(@other).support_email
  end

  test "fails closed to the deployment brand while the CSG row is missing" do
    @demo.school_memberships.create!(user: @person, role: "student", state: "active")
    # A missing CSG row predates bootstrap, so it has no ledger history yet.
    SchoolAuditEvent.where(school_id: School::CSG_ID).delete_all
    School.where(id: School::CSG_ID).delete_all

    assert_nil SchoolBranding.school_for(@person)
    assert_equal "deployment", SchoolBranding.for(@person).source
  end

  test "a person who is not saved gets the deployment brand without a query" do
    assert_equal "deployment", SchoolBranding.for(User.new).source
    assert_equal "deployment", SchoolBranding.for(nil).source
  end
end
