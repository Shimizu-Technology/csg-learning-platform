require "test_helper"

class BulkOptionalExtrasTest < ActionDispatch::IntegrationTest
  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      user = User.find_by!(clerk_id: token)
      { "sub" => token, "email" => user.email, "iss" => "https://test.clerk.invalid" }
    end
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"

    @admin = member(@csg, :admin, "admin")
    @granted = member(@csg, :instructor, "granted")
    @ungranted = member(@csg, :instructor, "ungranted")
    @student = member(@csg, :student, "student")
    @foreign_admin = member(@other, :admin, "foreign-admin")

    @curriculum = Curriculum.create!(name: "Synthetic React", status: :active, school_id: @csg.id)
    @week_one = @curriculum.modules.create!(name: "Week 1", position: 0, day_offset: 0, schedule_days: "daily")
    @week_two = @curriculum.modules.create!(name: "Week 2", position: 1, day_offset: 7, schedule_days: "daily")
    cohort = Cohort.create!(name: "Synthetic cohort", curriculum: @curriculum, school_id: @csg.id, start_date: Date.current, status: :active)
    cohort.cohort_instructor_assignments.create!(user: @granted, can_edit_lessons: true, edit_granted_by: @admin, edit_granted_at: Time.current)
    cohort.cohort_instructor_assignments.create!(user: @ungranted, can_edit_lessons: false)

    # A reading with a class recording and an uploaded walkthrough.
    @mixed = lesson(@week_one, "Build a task list", 0)
    @mixed.content_blocks.create!(block_type: :text, position: 0, body: "## Read first")
    @recording = @mixed.content_blocks.create!(block_type: :recording, position: 1, title: "Class recording", video_url: "https://example.invalid/class-1")
    @upload = @mixed.content_blocks.create!(block_type: :video, position: 2, title: "Walkthrough", s3_video_key: nil)
    # Only recordings: making them optional would leave a required lesson with nothing required.
    @recordings_only = lesson(@week_one, "Monday class", 1)
    @only_a = @recordings_only.content_blocks.create!(block_type: :recording, position: 0, title: "Part 1", video_url: "https://example.invalid/mon-1")
    @only_b = @recordings_only.content_blocks.create!(block_type: :recording, position: 1, title: "Part 2", video_url: "https://example.invalid/mon-2")
    # The same, but not required: nothing to protect.
    @optional_lesson = lesson(@week_two, "Bonus class", 0, required: false)
    @bonus = @optional_lesson.content_blocks.create!(block_type: :video, position: 0, title: "Bonus", video_url: "https://example.invalid/bonus")
    # Already optional, and archived: neither is offered.
    @already = @mixed.content_blocks.create!(block_type: :video, position: 3, title: "Old", video_url: "https://example.invalid/old", metadata: { optional_extra: true })
    archived = lesson(@week_two, "Retired", 1)
    archived.content_blocks.create!(block_type: :text, position: 0, body: "Old reading")
    archived.content_blocks.create!(block_type: :video, position: 1, video_url: "https://example.invalid/retired")
    archived.update!(archived_at: Time.current)

    @foreign_curriculum = Curriculum.create!(name: "Foreign", status: :active, school_id: @other.id)
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify)
  end

  test "the preview counts class recordings and names lessons the guard protects" do
    get path, params: { filter: "class_recordings" }, headers: auth(@admin)
    assert_response :ok
    preview = response.parsed_body.fetch("optional_extras")
    assert_equal 2, preview["video_count"]
    assert_equal 2, preview["lesson_count"]
    assert_equal [ [ @mixed.id, [ @recording.id ] ], [ @optional_lesson.id, [ @bonus.id ] ] ],
      preview["lessons"].map { |item| [ item["id"], item["blocks"].map { |block| block["id"] } ] }
    skipped = preview["skipped"].sole
    assert_equal [ @recordings_only.id, [ @only_a.id, @only_b.id ] ], [ skipped["id"], skipped["blocks"].map { |block| block["id"] } ]
    assert_equal BulkOptionalExtras::ALL_OPTIONAL, skipped["reason"]

    get path, params: { filter: "all", module_id: @week_one.id }, headers: auth(@admin)
    preview = response.parsed_body.fetch("optional_extras")
    assert_equal [ @recording.id, @upload.id ], preview["lessons"].sole["blocks"].map { |block| block["id"] }
    assert_equal [ @recordings_only.id ], preview["skipped"].map { |item| item["id"] }
    assert_not @recording.reload.optional_extra?, "a preview changes nothing"
  end

  test "applying changes only previewed blocks, keeps the guard, and touches each changed lesson" do
    before = @mixed.reload.updated_at
    blocked_before = @recordings_only.reload.updated_at
    post path, params: { filter: "class_recordings", block_ids: [ @recording.id, @bonus.id, @only_a.id, @only_b.id, @upload.id ] }, headers: auth(@granted), as: :json
    assert_response :ok
    result = response.parsed_body.fetch("optional_extras")
    assert_equal [ 2, 2 ], [ result["video_count"], result["lesson_count"] ]
    assert_equal [ @recordings_only.id ], result["skipped"].map { |item| item["id"] }

    assert @recording.reload.optional_extra?
    assert @bonus.reload.optional_extra?
    assert_not @upload.reload.optional_extra?, "the upload has no link and wasn't in the filter"
    assert_not @only_a.reload.optional_extra?
    assert_not @only_b.reload.optional_extra?
    assert_operator @mixed.reload.updated_at, :>, before
    assert_equal blocked_before, @recordings_only.reload.updated_at
    assert_not_includes @mixed.completion_block_ids, @recording.id
    assert @mixed.valid?
  end

  test "a lesson that changed after the preview is checked again under its lock" do
    @mixed.content_blocks.where(block_type: :text).destroy_all
    @upload.update!(metadata: { optional_extra: true })
    post path, params: { filter: "class_recordings", block_ids: [ @recording.id ] }, headers: auth(@admin), as: :json
    assert_response :ok
    result = response.parsed_body.fetch("optional_extras")
    assert_equal 0, result["video_count"]
    assert_equal [ [ @mixed.id, BulkOptionalExtras::ALL_OPTIONAL ] ], result["skipped"].map { |item| [ item["id"], item["reason"] ] }
    assert_not @recording.reload.optional_extra?

    post path, params: { filter: "class_recordings", block_ids: [ @already.id ] }, headers: auth(@admin), as: :json
    assert_match(/after the preview/, response.parsed_body.dig("optional_extras", "skipped").sole["reason"])
  end

  test "only staff who may edit the curriculum's lessons, in its school, can preview or apply" do
    get path, headers: auth(@student)
    assert_response :forbidden
    get path, headers: auth(@ungranted)
    assert_response :forbidden
    post path, params: { block_ids: [ @recording.id ] }, headers: auth(@ungranted), as: :json
    assert_response :forbidden
    assert_not @recording.reload.optional_extra?

    get path, headers: auth(@foreign_admin)
    assert_response :forbidden
    get "/api/v1/curricula/#{@foreign_curriculum.id}/optional_extras", headers: auth(@admin)
    assert_response :not_found
    foreign_module = @foreign_curriculum.modules.create!(name: "Foreign week", position: 0, schedule_days: "daily")
    get path, params: { module_id: foreign_module.id }, headers: auth(@admin)
    assert_response :not_found

    post path, params: { block_ids: "all" }, headers: auth(@admin), as: :json
    assert_response :unprocessable_entity
  end

  private

  def path = "/api/v1/curricula/#{@curriculum.id}/optional_extras"

  def member(school, role, slug)
    user = User.create!(email: "#{slug}-bulk-optional@example.test", clerk_id: "bulk-optional-#{slug}", role: role == :student ? :student : role,
      first_name: slug.titleize, last_name: "Tester")
    school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def lesson(mod, title, position, required: true)
    mod.all_lessons.create!(title: title, position: position, release_day: 0, published: true, required: required)
  end

  def auth(user, slug = "csg")
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => slug }
  end
end
