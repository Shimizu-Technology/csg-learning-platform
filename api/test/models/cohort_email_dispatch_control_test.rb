require "test_helper"

class CohortEmailDispatchControlTest < ActiveSupport::TestCase
  setup do
    @school = School.create!(slug: "control-school", name: "Control School", time_zone: "UTC")
    @other_school = School.create!(slug: "other-control-school", name: "Other Control School", time_zone: "UTC")
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Controls curriculum")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "First cohort", start_date: Date.current)
  end

  test "each cohort stores its own pause separately from school activation" do
    setting = SchoolSetting.create!(id: @school.id, school_id: @school.id, cohort_email_activation_version: 2)
    second_cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Second cohort", start_date: Date.current)
    first = CohortEmailDispatchControl.find_or_create_for_cohort!(@cohort)
    second = CohortEmailDispatchControl.find_or_create_for_cohort!(second_cohort)

    assert_nil first.paused_at
    first.update!(paused_at: Time.current)
    assert_equal first.id, CohortEmailDispatchControl.find_or_create_for_cohort!(@cohort).id
    assert_nil second.reload.paused_at
    assert_equal 2, setting.reload.cohort_email_activation_version
    assert_raises(ActiveRecord::RecordNotUnique) do
      CohortEmailDispatchControl.transaction(requires_new: true) do
        CohortEmailDispatchControl.insert!({ school_id: @school.id, cohort_id: @cohort.id })
      end
    end

    @cohort.destroy!
    refute CohortEmailDispatchControl.exists?(first.id)
    assert CohortEmailDispatchControl.exists?(second.id)
  end

  test "the composite foreign key rejects a cohort in a different school" do
    control = CohortEmailDispatchControl.new(school: @other_school, cohort: @cohort)
    assert_not control.valid?
    assert_includes control.errors[:cohort], "must belong to the school"

    error = assert_raises(ActiveRecord::InvalidForeignKey) do
      CohortEmailDispatchControl.transaction(requires_new: true) do
        CohortEmailDispatchControl.insert!({ school_id: @other_school.id, cohort_id: @cohort.id })
      end
    end
    assert_includes error.message, "fk_cohort_email_dispatch_controls_cohort_school"
  end

  test "a pause actor cannot be deleted until the nullable reference is cleared" do
    actor = User.create!(clerk_id: "pause-actor", email: "pause-actor@example.test", role: :admin)
    control = CohortEmailDispatchControl.find_or_create_for_cohort!(@cohort)
    control.update!(paused_by: actor, paused_at: Time.current)

    error = assert_raises(ActiveRecord::InvalidForeignKey) do
      User.transaction(requires_new: true) { User.where(id: actor.id).delete_all }
    end
    assert_includes error.message, "fk_cohort_email_dispatch_controls_paused_by"

    control.update!(paused_by: nil)
    assert_equal 1, User.where(id: actor.id).delete_all
    assert_nil control.reload.paused_by_id
    assert control.paused_at
  end

  test "optional email choices stay on the learner's membership for each school" do
    learner = User.create!(clerk_id: "school-learner", email: "school-learner@example.test", learner_nudges_enabled: true)
    first = SchoolMembership.create!(school: @school, user: learner, role: :student)
    second = SchoolMembership.create!(school: @other_school, user: learner, role: :student)

    assert_nil first.optional_cohort_email_enabled
    assert_nil second.optional_cohort_email_enabled
    first.update!(optional_cohort_email_enabled: false)
    assert_equal false, first.reload.optional_cohort_email_enabled
    assert_nil second.reload.optional_cohort_email_enabled
    assert learner.reload.learner_nudges_enabled
  end
end
