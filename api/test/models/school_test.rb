require "test_helper"

class SchoolTest < ActiveSupport::TestCase
  setup do
    CsgSchoolBootstrap.new(apply: true).run
    @csg = School.csg
  end

  test "Code School of Guam is school 1 with its stable slug and Guam time zone" do
    assert_equal [ 1, "Code School of Guam", "csg", "Pacific/Guam" ], [ @csg.id, @csg.name, @csg.slug, @csg.time_zone ]
    assert @csg.csg?
  end

  test "a new school takes a generated ID after CSG" do
    school = School.create!(name: "Actualize demo", slug: "actualize-demo", time_zone: "America/Chicago")

    assert_operator school.id, :>, School::CSG_ID
    assert_not school.csg?
  end

  test "names, slugs and time zones are validated" do
    school = School.new(name: " ", slug: "Bad Slug", time_zone: "Eastern Time (US & Canada)")

    assert_not school.valid?
    assert_includes school.errors[:name], "can't be blank"
    assert_includes school.errors[:slug], "is invalid"
    assert_includes school.errors[:time_zone], "must be an IANA time zone such as America/Chicago or Pacific/Guam"
    assert_not School.new(name: "X" * 121, slug: "x", time_zone: "UTC").valid?
    %w[-lead trail- double--dash a].each do |slug|
      assert_not School.new(name: "Demo", slug: slug, time_zone: "UTC").valid?, slug
    end
  end

  test "route-like slugs are reserved" do
    School::RESERVED_SLUGS.each do |slug|
      school = School.new(name: "Reserved", slug: slug, time_zone: "UTC")
      assert_not school.valid?, slug
      assert_includes school.errors[:slug], "is reserved"
    end
    assert_equal %w[admin api app auth edit health new www], School::RESERVED_SLUGS
  end

  test "school names reject control characters" do
    [ "\r", "\n", "\t", "\0", "\u007f", "\u0085" ].each do |control|
      school = School.new(name: "Actualize#{control} Academy", slug: "actualize", time_zone: "UTC")
      assert_not school.valid?, control.inspect
      assert_includes school.errors[:name], "can't contain control characters"
    end
    assert School.new(name: "Escuela Ñandú", slug: "actualize", time_zone: "UTC").valid?
  end

  test "a slug cannot change after the school is created" do
    school = School.create!(name: "Synthetic", slug: "synthetic", time_zone: "UTC")

    school.slug = "synthetic-renamed"
    assert_not school.valid?
    assert_includes school.errors[:slug], "cannot change after the school is created"
    assert school.reload.update(name: "Synthetic renamed"), "other fields stay editable"
  end

  test "the csg slug and ID 1 are reserved for Code School of Guam" do
    taken = School.new(id: 50, name: "Lookalike", slug: "csg", time_zone: "Pacific/Guam")
    assert_not taken.valid?
    assert_includes taken.errors[:slug].join, "reserved"

    duplicate = School.new(name: "Lookalike", slug: "csg", time_zone: "Pacific/Guam")
    assert_not duplicate.valid?
    assert_includes duplicate.errors[:slug], "has already been taken"

    @csg.slug = "csg-renamed"
    assert_not @csg.valid?
    assert_includes @csg.errors[:id].join, "reserved"
  end

  test "the database enforces the CSG identity and slug rules without model validations" do
    now = Time.current
    row = ->(attributes) { { name: "Lookalike", time_zone: "Pacific/Guam", created_at: now, updated_at: now }.merge(attributes) }
    School.insert!(row.call(id: 71, slug: "csg-demo"))

    assert_db_rejects(ActiveRecord::CheckViolation) { School.insert!(row.call(id: 70, slug: "csg")) }
    assert_db_rejects(ActiveRecord::CheckViolation) { @csg.update_column(:slug, "csg-two") }
    assert_db_rejects(ActiveRecord::RecordNotUnique) { School.insert!(row.call(id: 72, slug: "csg-demo")) }
    assert_db_rejects(ActiveRecord::CheckViolation) { School.insert!(row.call(id: 73, slug: "Upper")) }
    assert_db_rejects(ActiveRecord::CheckViolation) { School.insert!(row.call(id: 74, slug: "blank-name", name: "  ")) }
    assert_db_rejects(ActiveRecord::CheckViolation) { School.insert!(row.call(id: 75, slug: "blank-zone", time_zone: " ")) }
    assert_db_rejects(ActiveRecord::NotNullViolation) { School.insert!(row.call(id: 76, slug: "null-zone", time_zone: nil)) }
    assert_equal [ 1, 71 ], School.order(:id).pluck(:id)
  end

  test "site URL is normalized and accepts only safe HTTPS URLs up to 500 characters" do
    school = School.create!(name: "Website School", slug: "website-school", time_zone: "UTC",
      site_url: "  https://school.example.test/about  ")
    assert_equal "https://school.example.test/about", school.reload.site_url
    school.update!(site_url: " ")
    assert_nil school.reload.site_url

    [ "http://school.example.test", "/about", "https:///about", "https://@school.example.test",
      "https://user:secret@school.example.test", "https://school.example.test/bad path",
      "https://school.example.test/#{'x' * 500}" ].each do |url|
      assert_not school.update(site_url: url), url
      assert school.errors[:site_url].any?, url
    end
  end

  test "a school with members cannot be destroyed" do
    user = User.create!(clerk_id: "school_destroy_member", email: "school-destroy-member@example.com")
    @csg.school_memberships.create!(user: user, role: "student")

    assert_not @csg.destroy
    assert School.exists?(@csg.id)
    assert_db_rejects(ActiveRecord::InvalidForeignKey) { School.where(id: @csg.id).delete_all }
  end

  private

  def assert_db_rejects(error, &block)
    assert_raises(error) { School.transaction(requires_new: true, &block) }
  end
end
