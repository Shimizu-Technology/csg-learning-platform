require "test_helper"
require "minitest/mock"

class StudyHelper::SupportLineTest < ActiveSupport::TestCase
  setup { @original_slugs = ENV["ACTIVE_SCHOOL_SLUGS"] }
  teardown { ENV["ACTIVE_SCHOOL_SLUGS"] = @original_slugs }

  test "the support line reads the switches of the context's school, not whichever school is current" do
    school = School.create!(slug: "sh-support-#{SecureRandom.hex(3)}", name: "Support School", time_zone: "Pacific/Guam")
    ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug
    curriculum = Curriculum.create!(name: "Support Course", school_id: school.id)
    cohort = Cohort.create!(name: "Support Cohort", curriculum: curriculum, school_id: school.id, start_date: Date.current - 7, status: :active)
    learner = User.create!(clerk_id: "sh_support_#{SecureRandom.hex(3)}", email: "support-#{SecureRandom.hex(3)}@example.test", role: :student)
    membership = school.school_memberships.create!(user: learner, role: :student, state: :active)
    Enrollment.create!(user: learner, cohort: cohort, status: :active, joined_at: 2.days.ago)
    SchoolSetting.create!(school_id: school.id, features: { "help_requests" => false })
    context = SchoolContext.from_membership(membership)
    assert_nil SchoolContext.current, "no request school is set"

    read = []
    original = FeatureSwitches.method(:for_school_id)
    line = FeatureSwitches.stub(:for_school_id, ->(school_id) { read << school_id && original.call(school_id) }) do
      StudyHelper::SupportLine.for(user: learner, context: context, cohort: cohort)
    end

    assert_equal [ school.id ], read
    assert_equal "unavailable", line.mode, "help requests are off at the context's school"
  end
end
