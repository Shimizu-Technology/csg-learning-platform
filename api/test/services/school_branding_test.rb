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
    School.csg.school_memberships.create!(user: @person, role: "student", state: "active")
    brand = SchoolBranding.for(@person)

    assert_equal "deployment", brand.source
    assert_equal School::CSG_ID, brand.school_id
    assert_equal "Code School of Guam", brand.name
    assert_equal "Pacific/Guam", brand.time_zone
  end

  test "school sender keeps the deployment mailbox with the school's display name" do
    ENV["RESEND_FROM_EMAIL"] = "CSG <noreply@shimizu-technology.com>"
    @demo.update!(email_sender_name: "Synthetic demo via Hafa Class")
    @demo.school_memberships.create!(user: @person, role: "student", state: "active")

    assert_equal "Synthetic demo via Hafa Class <noreply@shimizu-technology.com>", SchoolBranding.for(@person).email_sender
    assert_equal "Synthetic demo via Hafa Class", SchoolBranding.for(@person).sender_display_name
    assert_equal "CSG <noreply@shimizu-technology.com>", SchoolBranding.deployment.email_sender
  end

  test "school mail swaps CSG's ruby for the school's action shade; deployment mail is untouched" do
    html = %(<td style="background-color: #9c292b;"><p style="color: #842225;">Hi</p>)
    @demo.update!(accent_color: "#0b98d8")
    assert_equal %(<td style="background-color: #097db1;"><p style="color: #097db1;">Hi</p>), SchoolBranding.for_school(@demo).paint_email(html)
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
    School.where(id: School::CSG_ID).delete_all

    assert_nil SchoolBranding.school_for(@person)
    assert_equal "deployment", SchoolBranding.for(@person).source
  end

  test "a person who is not saved gets the deployment brand without a query" do
    assert_equal "deployment", SchoolBranding.for(User.new).source
    assert_equal "deployment", SchoolBranding.for(nil).source
  end
end
