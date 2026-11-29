require "test_helper"

class SchoolBrandFieldsTest < ActiveSupport::TestCase
  def school(**attributes)
    School.new({ name: "Synthetic demo", slug: "synthetic-demo", time_zone: "America/Chicago" }.merge(attributes))
  end

  test "brand fields are optional and normalized" do
    record = school(short_name: "  Demo  ", accent_color: " #0F766E ", support_email: " ", logo_url: "")
    assert record.valid?, record.errors.full_messages.to_sentence
    assert_equal "Demo", record.short_name
    assert_equal "#0f766e", record.accent_color
    assert_nil record.support_email
    assert_nil record.logo_url
  end

  test "accent must be a readable six-digit hex color" do
    %w[red #fff #0f766 #12345g].each do |value|
      assert_not school(accent_color: value).valid?, value
    end
    light = school(accent_color: "#ffcc00")
    assert_not light.valid?
    assert_includes light.errors[:accent_color].join, "too light"
    assert school(accent_color: "#9c292b").valid?
    assert school(accent_color: "#0b98d8").valid?, "3:1 is enough for an accent; fills use the action shade"
  end

  test "the action shade darkens an accent only as far as AA for white text" do
    assert_equal "#0f766e", School.action_color("#0f766e")
    action = School.action_color("#0b98d8")
    assert_equal "#0874a4", action
    assert_operator School.contrast_on_white(action), :>=, 5.1
    assert_nil School.action_color(nil)
  end

  test "support email must be an address" do
    assert_not school(support_email: "not an email").valid?
    assert school(support_email: "support@example.com").valid?
  end

  test "sender display name cannot carry a mailbox or header break" do
    [ "Demo <evil@example.com>", "Demo\r\nBcc: x", "x@example.com", 'Say "hi"', "a" * 81, "=?UTF-8?B?ZXZpbA==?=", "back\\slash", "tab\there" ].each do |value|
      assert_not school(email_sender_name: value).valid?, value.inspect
    end
    assert school(email_sender_name: "Demo via Hafa Class").valid?
    assert school(email_sender_name: "Escuela Ñandú, Norte via Hafa Class").valid?
  end

  test "logo is an https URL or an app path" do
    assert school(logo_url: "https://example.com/logo.svg").valid?
    assert school(logo_url: "/school-logos/demo.svg").valid?
    [ "http://example.com/logo.svg", "javascript:alert(1)", "//example.com/logo.svg", "/a b.svg", "https://user:pw@example.com/logo.png",
      "https:///logo.png", "https://exa mple.com/x.png" ].each do |value|
      assert_not school(logo_url: value).valid?, value
    end
  end

  test "the database holds the same rules" do
    CsgSchoolBootstrap.new(apply: true).run
    record = School.create!(name: "Synthetic demo", slug: "synthetic-demo", time_zone: "America/Chicago")
    { accent_color: "#FFF", support_email: "nope", email_sender_name: "a<b", logo_url: "http://x" }.each do |column, value|
      assert_raises(ActiveRecord::StatementInvalid, column.to_s) do
        School.transaction(requires_new: true) { record.update_column(column, value) }
      end
    end
  end
end
