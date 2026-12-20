require "test_helper"

class StudyHelperReadinessApiTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @csg.update!(time_zone: "Pacific/Guam")
    @school_b = School.create!(slug: "sh-readiness-b", name: "Study Helper Readiness B", time_zone: "America/Chicago")

    @csg_admin = User.create!(clerk_id: "shr_admin", email: "shr-admin@example.test", role: :admin)
    @school_b_admin = User.create!(clerk_id: "shr_b_admin", email: "shr-b-admin@example.test", role: :admin)
    @instructor = User.create!(clerk_id: "shr_inst", email: "shr-inst@example.test", role: :instructor)
    @other_instructor = User.create!(clerk_id: "shr_other_inst", email: "shr-other-inst@example.test", role: :instructor)
    @observer = User.create!(clerk_id: "shr_observer", email: "shr-observer@example.test", role: :student)
    @learner = User.create!(clerk_id: "shr_learner", email: "shr-learner@example.test", role: :student, first_name: "Kelvan", last_name: "Learner")
    @classmate = User.create!(clerk_id: "shr_classmate", email: "shr-classmate@example.test", role: :student)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@school_b.slug}"
    ENV["PLATFORM_OWNER_USER_ID"] = ""

    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @school_b.school_memberships.create!(user: @school_b_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @other_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @csg, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @csg.school_memberships.create!(user: @learner, role: :student, state: :active)
    @school_b.school_memberships.create!(user: @learner, role: :student, state: :active)
    @csg.school_memberships.create!(user: @classmate, role: :student, state: :active)

    curriculum = Curriculum.create!(name: "Readiness Curriculum", school_id: @csg.id)
    @cohort = Cohort.create!(name: "Readiness Cohort", curriculum: curriculum, school_id: @csg.id, start_date: Date.current, status: :active)
    @other_cohort = Cohort.create!(name: "Other Readiness Cohort", curriculum: curriculum, school_id: @csg.id, start_date: Date.current, status: :active)
    CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @csg.id)
    CohortInstructorAssignment.create!(user: @other_instructor, cohort: @other_cohort, school_id: @csg.id)
    Enrollment.create!(user: @learner, cohort: @cohort, school_id: @csg.id, curriculum_id: curriculum.id)
    Enrollment.create!(user: @classmate, cohort: @cohort, school_id: @csg.id, curriculum_id: curriculum.id)

    curriculum_b = Curriculum.create!(name: "Readiness Curriculum B", school_id: @school_b.id)
    @cohort_b = Cohort.create!(name: "Readiness Cohort B", curriculum: curriculum_b, school_id: @school_b.id, start_date: Date.current, status: :active)
    Enrollment.create!(user: @learner, cohort: @cohort_b, school_id: @school_b.id, curriculum_id: curriculum_b.id)
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "an instructor of the learner's cohort sets and changes readiness, audited only on a real change" do
    assert_difference [ "StudyHelperReadiness.count", "AiAuditEvent.count" ], 1 do
      put_readiness(@instructor, status: "adult", cohort_id: @cohort.id)
      assert_response :success
      assert_equal "adult", response.parsed_body.dig("readiness", "status")
    end
    audit = AiAuditEvent.order(:id).last
    assert_equal "readiness_set", audit.event_type
    assert_equal "study_helper", audit.feature_key
    assert_equal @instructor.id, audit.actor_user_id
    assert_equal @learner.id, audit.subject_user_id
    assert_equal @cohort.id, audit.cohort_id
    assert_equal({ "status" => "adult", "previous_status" => nil, "family_notified_on" => nil }, audit.payload_meta)
    assert_in_delta Time.current, audit.created_at, 5

    # The same value again writes nothing.
    assert_no_difference "AiAuditEvent.count" do
      put_readiness(@instructor, status: "adult")
      assert_response :success
    end

    put_readiness(@instructor, status: "minor_family_notified", family_notified_on: "2026-12-01")
    assert_response :success
    assert_equal "2026-12-01", response.parsed_body.dig("readiness", "family_notified_on")
    audit = AiAuditEvent.order(:id).last
    assert_nil audit.cohort_id
    assert_equal({ "status" => "minor_family_notified", "previous_status" => "adult", "family_notified_on" => "2026-12-01" }, audit.payload_meta)

    # A new notification date is a real change.
    assert_difference "AiAuditEvent.count", 1 do
      put_readiness(@instructor, status: "minor_family_notified", family_notified_on: "2026-12-03")
    end
    record = StudyHelperReadiness.find_by!(school_id: @csg.id, user_id: @learner.id)
    assert_equal Date.new(2026, 12, 3), record.family_notified_on
    assert_equal @instructor.id, record.set_by_user_id
  end

  test "a school admin sets and clears readiness, and clearing deletes the row" do
    put_readiness(@csg_admin, status: "adult")
    assert_response :success

    assert_difference [ "StudyHelperReadiness.count" ], -1 do
      assert_difference "AiAuditEvent.count", 1 do
        delete_readiness(@csg_admin, cohort_id: @cohort.id)
        assert_response :success
        assert_nil response.parsed_body["readiness"]
      end
    end
    audit = AiAuditEvent.order(:id).last
    assert_equal "readiness_cleared", audit.event_type
    assert_equal @csg_admin.id, audit.actor_user_id
    assert_equal @learner.id, audit.subject_user_id
    assert_equal({ "reason" => "cleared", "previous_status" => "adult" }, audit.payload_meta)

    # Clearing again changes nothing and writes no audit.
    assert_no_difference "AiAuditEvent.count" do
      delete_readiness(@csg_admin)
      assert_response :success
    end
  end

  test "an instructor of another cohort, an observer, another school's staff and learners can't set or clear it" do
    StudyHelperReadiness.create!(school: @csg, user: @learner, status: "adult")

    [ @other_instructor, @learner, @classmate ].each do |user|
      put_readiness(user, status: "minor_family_notified", family_notified_on: "2026-12-01")
      assert_response :forbidden, "#{user.email} should not set readiness"
      delete_readiness(user)
      assert_response :forbidden, "#{user.email} should not clear readiness"
    end

    # The other cohort's instructor can't use the learner's cohort id either.
    put_readiness(@other_instructor, status: "adult", cohort_id: @cohort.id)
    assert_response :forbidden

    put_readiness(@observer, status: "adult")
    assert_response :forbidden
    delete_readiness(@observer)
    assert_response :forbidden

    # Another school's admin, in their own school or claiming CSG.
    put_readiness(@school_b_admin, status: "adult", school: @csg)
    assert_response :forbidden
    delete_readiness(@school_b_admin, school: @csg)
    assert_response :forbidden

    record = StudyHelperReadiness.find_by!(school_id: @csg.id, user_id: @learner.id)
    assert_equal "adult", record.status
    assert_equal 0, AiAuditEvent.where(event_type: %w[readiness_set readiness_cleared]).count
  end

  test "a learner whose membership is revoked or paused is off the roster and can't be set or cleared" do
    StudyHelperReadiness.create!(school: @csg, user: @learner, status: "adult")

    %w[revoked paused].each do |state|
      @csg.school_memberships.find_by!(user: @learner).update!(state: state)

      [ @csg_admin, @instructor ].each do |actor|
        put_readiness(actor, status: "minor_family_notified", family_notified_on: "2026-12-01")
        assert_response :not_found, "#{actor.email} should not set readiness for a #{state} learner"
        put_readiness(actor, status: "adult", cohort_id: @cohort.id)
        assert_response :not_found
        delete_readiness(actor)
        assert_response :not_found, "#{actor.email} should not clear readiness for a #{state} learner"
        delete_readiness(actor, cohort_id: @cohort.id)
        assert_response :not_found
      end
    end

    assert_equal "adult", StudyHelperReadiness.find_by!(school_id: @csg.id, user_id: @learner.id).status
    assert_equal 0, AiAuditEvent.where(event_type: %w[readiness_set readiness_cleared]).count

    # Back on the roster, and pending learners are on it too, the same writes work.
    @csg.school_memberships.find_by!(user: @learner).update!(state: "active")
    put_readiness(@instructor, status: "minor_family_notified", family_notified_on: "2026-12-01")
    assert_response :success
    @csg.school_memberships.find_by!(user: @learner).update!(state: "pending")
    delete_readiness(@instructor)
    assert_response :success
    refute StudyHelperReadiness.exists?(school_id: @csg.id, user_id: @learner.id)
  end

  test "the documented set and clear request bodies and responses match what the API sends" do
    put_readiness(@instructor, status: "minor_family_notified", family_notified_on: "2026-12-01", cohort_id: @cohort.id)
    assert_response :success
    OpenapiContract.validate_request!(request)
    assert_equal %w[family_notified_on set_by_user_id status updated_at user_id], response.parsed_body.fetch("readiness").keys.sort

    delete_readiness(@instructor, cohort_id: @cohort.id)
    assert_response :success
    OpenapiContract.validate_request!(request)
    assert_nil response.parsed_body.fetch("readiness")

    put_readiness(@csg_admin, status: "adult")
    assert_response :success
    OpenapiContract.validate_request!(request)
  end

  test "readiness is per learner per school" do
    put_readiness(@instructor, status: "adult")
    assert_response :success

    # School B's admin sees nothing of CSG's record and keeps their own.
    put_readiness(@school_b_admin, status: "minor_family_notified", family_notified_on: "2026-11-30", school: @school_b)
    assert_response :success
    delete_readiness(@school_b_admin, school: @school_b)
    assert_response :success

    assert_equal "adult", StudyHelperReadiness.find_by!(school_id: @csg.id, user_id: @learner.id).status
    refute StudyHelperReadiness.exists?(school_id: @school_b.id, user_id: @learner.id)

    # A learner with no enrollment at the school isn't found there.
    as_user(@school_b_admin, school: @school_b) do
      put "/api/v1/study_helper/readiness/#{@classmate.id}", headers: @headers, params: { status: "adult" }, as: :json
      assert_response :not_found
    end
    # A cohort from another school can't be named.
    put_readiness(@csg_admin, status: "adult", cohort_id: @cohort_b.id)
    assert_response :not_found
  end

  test "there is no under-13 value and no age, birth date or ID is stored" do
    [
      { status: "under_13" },
      { status: "minor" },
      { status: "minor_family_notified" },
      { status: "minor_family_notified", family_notified_on: "not-a-date" },
      { status: "minor_family_notified", family_notified_on: "2026-02-30" },
      { status: "adult", family_notified_on: "2026-12-01" },
      {}
    ].each do |payload|
      put_readiness(@csg_admin, **payload)
      assert_response :unprocessable_entity, "#{payload.inspect} should be refused"
    end

    travel_to Time.utc(2026, 12, 6, 13, 0, 0) do # 23:00 on Dec 6 in Guam
      put_readiness(@csg_admin, status: "minor_family_notified", family_notified_on: "2026-12-07")
      assert_response :unprocessable_entity
      put_readiness(@csg_admin, status: "minor_family_notified", family_notified_on: "2026-12-06")
      assert_response :success
    end

    # Extra fields are ignored; the table has nowhere to keep them.
    put_readiness(@csg_admin, status: "adult", birth_date: "2012-01-01", age: 14, id_number: "X1")
    assert_response :success
    assert_equal %w[created_at family_notified_on id school_id set_by_user_id status updated_at user_id],
      StudyHelperReadiness.column_names.sort

    assert_raises(ActiveRecord::StatementInvalid) do
      StudyHelperReadiness.transaction(requires_new: true) do
        StudyHelperReadiness.insert!({ school_id: @csg.id, user_id: @classmate.id, status: "under_13" })
      end
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      StudyHelperReadiness.transaction(requires_new: true) do
        StudyHelperReadiness.insert!({ school_id: @csg.id, user_id: @classmate.id, status: "minor_family_notified" })
      end
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      StudyHelperReadiness.transaction(requires_new: true) do
        StudyHelperReadiness.insert!({ school_id: @csg.id, user_id: @classmate.id, status: "adult", family_notified_on: Date.current })
      end
    end
  end

  test "the cohort roster shows each learner's readiness" do
    StudyHelperReadiness.create!(school: @csg, user: @learner, status: "minor_family_notified", family_notified_on: Date.new(2026, 12, 1))
    StudyHelperReadiness.create!(school: @school_b, user: @classmate, status: "adult")

    as_user(@instructor, school: @csg) do
      get "/api/v1/cohorts/#{@cohort.id}", headers: @headers
      assert_response :success
    end
    students = response.parsed_body.dig("cohort", "students").index_by { |row| row["user_id"] }
    assert_equal({ "status" => "minor_family_notified", "family_notified_on" => "2026-12-01" }, students[@learner.id]["study_helper_readiness"])
    assert_nil students[@classmate.id]["study_helper_readiness"], "another school's record doesn't show here"

    as_user(@observer, school: @csg) do
      get "/api/v1/cohorts/#{@cohort.id}", headers: @headers
      assert_response :success
      assert_nil response.parsed_body.dig("cohort", "students")
    end

    # Without an active school context there is no readiness to show or set.
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    as_user(@csg_admin, school: @csg) do
      get "/api/v1/cohorts/#{@cohort.id}", headers: @headers
      assert_response :success
      response.parsed_body.dig("cohort", "students").each { |row| refute row.key?("study_helper_readiness") }

      put "/api/v1/study_helper/readiness/#{@learner.id}", headers: @headers, params: { status: "adult" }, as: :json
      assert_response :forbidden
    end
  end

  test "deleting the learner deletes readiness and deleting the staff member keeps it" do
    setter = User.create!(clerk_id: "shr_setter", email: "shr-setter@example.test", role: :instructor)
    learner = User.create!(clerk_id: "shr_gone", email: "shr-gone@example.test", role: :student)
    kept = StudyHelperReadiness.create!(school: @csg, user: @learner, status: "adult", set_by_user: setter)
    gone = StudyHelperReadiness.create!(school: @csg, user: learner, status: "adult")

    setter.destroy!
    learner.destroy!

    assert_nil kept.reload.set_by_user_id
    refute StudyHelperReadiness.exists?(gone.id)
  end

  private

  def put_readiness(actor, school: @csg, user: @learner, **payload)
    as_user(actor, school: school) do
      put "/api/v1/study_helper/readiness/#{user.id}", headers: @headers, params: payload, as: :json
    end
  end

  def delete_readiness(actor, school: @csg, user: @learner, **payload)
    as_user(actor, school: school) do
      delete "/api/v1/study_helper/readiness/#{user.id}", headers: @headers, params: payload, as: :json
    end
  end

  def as_user(user, school:, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
