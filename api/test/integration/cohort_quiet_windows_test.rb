require "test_helper"

class CohortQuietWindowsTest < ActionDispatch::IntegrationTest
  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: Rails.application.config.x.school.time_zone)
    @school = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    curriculum = Curriculum.create!(name: "Demo curriculum", school_id: @school.id)
    @cohort = Cohort.create!(name: "Demo cohort", curriculum: curriculum, school_id: @school.id, start_date: Date.current - 7,
      settings: { "features" => { "learner_nudges" => true } })
    @admin = member(:admin)
    @instructor = member(:instructor)
    @cohort.cohort_instructor_assignments.create!(user: @instructor)
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      { "sub" => token, "email" => User.find_by!(clerk_id: token).email, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ClerkAuth.define_singleton_method(:verify, @verify) if @verify
  end

  test "defaults off, assigned instructors can save and admins can clear just this setting" do
    get path, headers: auth(@instructor)
    assert_response :ok
    assert_nil response.parsed_body.fetch("quiet_window")
    assert_equal "America/Chicago", response.parsed_body.fetch("time_zone")

    patch path, params: { quiet_window: CohortQuietWindow::DEFAULT }, headers: auth(@instructor), as: :json
    assert_response :ok
    assert_equal CohortQuietWindow::DEFAULT, @cohort.reload.settings.fetch("quiet_window")
    assert_equal({ "learner_nudges" => true }, @cohort.settings.fetch("features"))

    patch path, params: { quiet_window: nil }, headers: auth(@admin), as: :json
    assert_response :ok
    assert_not @cohort.reload.settings.key?("quiet_window")
    assert_equal({ "learner_nudges" => true }, @cohort.settings.fetch("features"))
  end

  test "invalid times and unauthorized mutations leave settings intact" do
    patch path, params: { quiet_window: CohortQuietWindow::DEFAULT.merge("start_time" => "noon") }, headers: auth(@admin), as: :json
    assert_response :unprocessable_entity

    %i[instructor student observer].each do |role|
      patch path, params: { quiet_window: CohortQuietWindow::DEFAULT }, headers: auth(member(role)), as: :json
      assert_response :forbidden
    end
    assert_nil @cohort.reload.quiet_window
  end

  test "warns for deadlines, extension endpoints and meeting overlap using class time" do
    @cohort.update!(settings: @cohort.settings.merge("quiet_window" => CohortQuietWindow::DEFAULT))
    [
      [ { at: "2027-03-12T18:00:00Z" }, true ],
      [ { at: "2027-03-13T23:59:59-06:00" }, true ],
      [ { at: "2027-03-13T23:59:00-06:00" }, true ],
      [ { at: "2027-03-14T00:00:00-06:00" }, false ],
      [ { at: "2027-03-13T23:58:59-06:00" }, true ],
      [ { at: "2027-03-12T17:30:00Z", ends_at: "2027-03-12T18:30:00Z" }, true ],
      [ { at: "2027-03-12T17:30:00Z", ends_at: "2027-03-12T18:00:00Z" }, false ]
    ].each do |params, expected|
      get path, params: params, headers: auth(@instructor)
      assert_response :ok
      assert_equal expected, response.parsed_body.fetch("warning"), params.inspect
    end
  end

  test "checks configured meeting length and repeats across the fall clock change" do
    @cohort.update!(settings: @cohort.settings.merge("quiet_window" => CohortQuietWindow::DEFAULT))
    @cohort.create_private_meeting_config!(instructor: @instructor, duration_minutes: 45, weeks: 3)
    # At 11 AM before the fall change, the same UTC weekly time starts at 10 AM after it.
    get path, params: { at: "2027-11-05T16:00:00Z", meeting_slot: "true", repeat_weeks: 3 }, headers: auth(@instructor)
    assert_response :ok
    assert_equal false, response.parsed_body.fetch("warning")
    get path, params: { at: "2027-11-05T16:30:00Z", meeting_slot: "true", repeat_weeks: 3 }, headers: auth(@instructor)
    assert_response :ok
    assert_equal true, response.parsed_body.fetch("warning")
  end

  test "GET treats malformed stored configuration as off and staff can replace it" do
    @cohort.update_columns(settings: @cohort.settings.merge("quiet_window" => { "days" => "Friday" }))
    get path, params: { at: "2027-03-13T23:59:59-06:00" }, headers: auth(@instructor)
    assert_response :ok
    assert_equal({ "quiet_window" => nil, "time_zone" => "America/Chicago", "warning" => false }, response.parsed_body)

    patch path, params: { quiet_window: CohortQuietWindow::DEFAULT }, headers: auth(@instructor), as: :json
    assert_response :ok
    assert_equal CohortQuietWindow::DEFAULT, response.parsed_body.fetch("quiet_window")
  end

  test "quiet window is unavailable with the school boundary disabled" do
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    patch path, params: { quiet_window: CohortQuietWindow::DEFAULT }, headers: auth(@admin), as: :json
    assert_response :forbidden
    assert_nil @cohort.reload.settings["quiet_window"]
  end

  private

  def member(role)
    id = SecureRandom.hex(6)
    user = User.create!(email: "#{id}@example.test", clerk_id: "user_#{id}", role: :admin)
    @school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def auth(user)
    { "Authorization" => "Bearer #{user.clerk_id}", "X-School-Slug" => @school.slug }
  end

  def path
    "/api/v1/cohorts/#{@cohort.id}/quiet_window"
  end
end
