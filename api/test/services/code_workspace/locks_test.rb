require "test_helper"

class CodeWorkspace::LocksTest < ActiveSupport::TestCase
  setup do
    @suffix = SecureRandom.hex(4)
    @school = School.create!(
      slug: "qa-locks-#{@suffix}",
      name: "QA Locks School #{@suffix}",
      time_zone: "Pacific/Guam"
    )
    @school_setting = SchoolSetting.create!(school_id: @school.id, features: {})

    @curriculum_a = Curriculum.create!(name: "QA Course A #{@suffix}", school_id: @school.id)
    @curriculum_b = Curriculum.create!(name: "QA Course B #{@suffix}", school_id: @school.id)

    @instructor = User.create!(
      clerk_id: "qa_instr_#{@suffix}",
      email: "locks+qa-instr-#{@suffix}@example.test",
      first_name: "QA",
      last_name: "Instructor",
      role: :instructor
    )
    @student = User.create!(
      clerk_id: "qa_student_#{@suffix}",
      email: "locks+qa-student-#{@suffix}@example.test",
      first_name: "QA",
      last_name: "Student",
      role: :student
    )

    @membership_a = SchoolMembership.create!(school: @school, user: @instructor, role: :instructor, state: :active)
    @membership_b = SchoolMembership.create!(school: @school, user: @student, role: :student, state: :active)

    today = Date.current
    @cohort_a = Cohort.create!(
      curriculum: @curriculum_a,
      school_id: @school.id,
      name: "QA Cohort A #{@suffix}",
      start_date: today + 14,
      end_date: today + 60,
      status: :upcoming,
      course_delivery: "program"
    )
    @cohort_b = Cohort.create!(
      curriculum: @curriculum_b,
      school_id: @school.id,
      name: "QA Cohort B #{@suffix}",
      start_date: today + 21,
      end_date: today + 70,
      status: :upcoming,
      course_delivery: "program"
    )

    @grant_a = CohortInstructorAssignment.create!(
      cohort: @cohort_a,
      user: @instructor,
      school_id: @school.id
    )
    @grant_b = CohortInstructorAssignment.create!(
      cohort: @cohort_b,
      user: @instructor,
      school_id: @school.id
    )

    @enrollment_a = Enrollment.create!(
      user: @student,
      cohort: @cohort_a,
      school_id: @school.id,
      curriculum_id: @curriculum_a.id
    )
    @enrollment_b = Enrollment.create!(
      user: @student,
      cohort: @cohort_b,
      school_id: @school.id,
      curriculum_id: @curriculum_b.id
    )
  end

  test "acquire! raises outside a joinable transaction" do
    assert_predicate ActiveRecord::Base.connection, :transaction_open?
    refute_predicate ActiveRecord::Base.connection.current_transaction, :joinable?

    statements = capture_sql do
      error = assert_raises(RuntimeError) do
        CodeWorkspace::Locks.acquire!(school: @school)
      end
      assert_match(/inside an open transaction/, error.message)
    end

    assert_empty statements
  end

  test "acquire! locks steps 1 through 6b in strict canonical order with ascending ids and configured modes" do
    locked = nil
    statements = capture_sql do
      ActiveRecord::Base.transaction do
        locked = CodeWorkspace::Locks.acquire!(
          school: { target: @school, mode: :no_key_update },
          school_setting: { target: @school_setting, mode: :update },
          curricula: { target: [ @curriculum_b, @curriculum_a, @curriculum_b ], mode: :update },
          users: { target: [ @student.id, @instructor.id ], mode: :share },
          memberships: { target: [ @membership_b, @membership_a ], mode: :share },
          instructor_grants: [ @grant_b, @grant_a ],
          cohorts: { target: [ @cohort_b, @cohort_a ], mode: :no_key_update },
          enrollments: { target: [ @enrollment_b, @enrollment_a ], mode: :no_key_update },
          baseline_curriculum_ids: {
            @cohort_a.id => @curriculum_a.id,
            @cohort_b.id => @curriculum_b.id
          }
        )
      end
    end

    patterns = [
      /FROM "schools" .*ORDER BY "schools"\."id" ASC LIMIT .*FOR NO KEY UPDATE\z/,
      /FROM "school_settings" .*ORDER BY "school_settings"\."id" ASC LIMIT .*FOR UPDATE\z/,
      /FROM "curricula" .*ORDER BY "curricula"\."id" ASC FOR UPDATE\z/,
      /FROM "users" .*ORDER BY "users"\."id" ASC FOR SHARE\z/,
      /FROM "school_memberships" .*ORDER BY "school_memberships"\."id" ASC FOR SHARE\z/,
      /FROM "cohort_instructor_assignments" .*ORDER BY "cohort_instructor_assignments"\."id" ASC FOR SHARE\z/,
      /FROM "cohorts" .*ORDER BY "cohorts"\."id" ASC FOR NO KEY UPDATE\z/,
      /FROM "enrollments" .*ORDER BY "enrollments"\."id" ASC FOR NO KEY UPDATE\z/
    ]

    indices = patterns.map { |pattern| statements.index { |sql| sql.match?(pattern) } }
    assert indices.all?, "Expected all 8 lock statements in order; saw: #{statements.inspect}"
    assert_equal indices.sort, indices, "Lock statements were acquired out of order: #{statements.inspect}"
    assert_equal 8, statements.size, "Expected exactly one query per requested step; saw: #{statements.inspect}"

    assert_equal @school.id, locked.school.id
    assert_equal @school_setting.id, locked.school_setting.id
    assert_equal [ @curriculum_a.id, @curriculum_b.id ].sort, locked.curricula.map(&:id)
    assert_equal [ @instructor.id, @student.id ].sort, locked.users.map(&:id)
    assert_equal [ @membership_a.id, @membership_b.id ].sort, locked.memberships.map(&:id)
    assert_equal [ @grant_a.id, @grant_b.id ].sort, locked.instructor_grants.map(&:id)
    assert_equal [ @cohort_a.id, @cohort_b.id ].sort, locked.cohorts.map(&:id)
    assert_equal [ @enrollment_a.id, @enrollment_b.id ].sort, locked.enrollments.map(&:id)
  end

  test "acquire! skips omitted steps with zero extra SQL and supports default modes and yield" do
    yielded = nil
    statements = capture_sql do
      ActiveRecord::Base.transaction do
        yielded = CodeWorkspace::Locks.acquire!(
          school_setting: @school_setting,
          curricula: [ @curriculum_a ],
          cohorts: { target: [ @cohort_a.id ], mode: :share },
          baseline_curriculum_ids: { @cohort_a.id => @curriculum_a.id }
        ) { |result| result.cohorts.map(&:id) }
      end
    end

    assert_equal [ @cohort_a.id ], yielded
    assert_equal 3, statements.size, statements.inspect
    assert_match(/FROM "school_settings" .*FOR SHARE\z/, statements[0])
    assert_match(/FROM "curricula" .*ORDER BY "curricula"\."id" ASC FOR SHARE\z/, statements[1])
    assert_match(/FROM "cohorts" .*ORDER BY "cohorts"\."id" ASC FOR SHARE\z/, statements[2])
  end

  test "acquire! scopes lock clause with OF table_name for joined relations" do
    scope = CohortInstructorAssignment.joins(:cohort).where(cohort_id: @cohort_a.id)
    statements = capture_sql do
      ActiveRecord::Base.transaction do
        locked = CodeWorkspace::Locks.acquire!(instructor_grants: { target: scope, mode: :share })
        assert_equal [ @grant_a.id ], locked.instructor_grants.map(&:id)
      end
    end

    assert_equal 1, statements.size
    assert_match(/ORDER BY "cohort_instructor_assignments"\."id" ASC FOR SHARE OF "cohort_instructor_assignments"\z/, statements.first)
  end

  test "acquire! rejects FOR UPDATE on Cohort, invalid modes, and dropped mode or target aliases" do
    ActiveRecord::Base.transaction do
      error = assert_raises(ArgumentError) do
        CodeWorkspace::Locks.acquire!(cohorts: { target: [ @cohort_a.id ], mode: :update })
      end
      assert_match(/:update is not allowed for cohorts/, error.message)

      assert_raises(ArgumentError) do
        CodeWorkspace::Locks.acquire!(school: { target: @school.id, mode: :update })
      end

      assert_raises(ArgumentError) do
        CodeWorkspace::Locks.acquire!(instructor_grants: { target: [ @grant_a.id ], mode: :no_key_update })
      end

      assert_raises(ArgumentError) do
        CodeWorkspace::Locks.acquire!(curricula: { target: [ @curriculum_a.id ], mode: :for_share })
      end

      assert_raises(ArgumentError) do
        CodeWorkspace::Locks.acquire!(curricula: { target: [ @curriculum_a.id ], mode: "FOR SHARE" })
      end

      assert_raises(ArgumentError) do
        CodeWorkspace::Locks.acquire!(school: { id: @school.id, mode: :share })
      end

      assert_raises(ArgumentError) do
        CodeWorkspace::Locks.acquire!(school: { record: @school, mode: :share })
      end

      assert_raises(ArgumentError) do
        CodeWorkspace::Locks.acquire!(cohorts: { ids: [ @cohort_a.id ], mode: :share })
      end

      assert_raises(ArgumentError) do
        CodeWorkspace::Locks.acquire!(cohorts: { records: [ @cohort_a ], mode: :share })
      end

      assert_raises(ArgumentError) do
        CodeWorkspace::Locks.acquire!(cohorts: { scope: Cohort.where(id: @cohort_a.id), mode: :share })
      end

      assert_raises(ArgumentError) do
        CodeWorkspace::Locks.acquire!(cohorts: User.where(id: @student.id))
      end
    end
  end

  test "acquire! rejects relations with eager loading or DISTINCT before taking any lock" do
    statements = capture_sql do
      ActiveRecord::Base.transaction do
        eager_error = assert_raises(ArgumentError) do
          CodeWorkspace::Locks.acquire!(
            school: @school,
            cohorts: Cohort.eager_load(:curriculum).where(school_id: @school.id)
          )
        end
        assert_match(/eager loading/i, eager_error.message)

        includes_ref_error = assert_raises(ArgumentError) do
          CodeWorkspace::Locks.acquire!(
            school: @school,
            cohorts: Cohort.includes(:curriculum).references(:curricula).where(school_id: @school.id)
          )
        end
        assert_match(/eager loading/i, includes_ref_error.message)

        distinct_error = assert_raises(ArgumentError) do
          CodeWorkspace::Locks.acquire!(
            school: @school,
            cohorts: Cohort.where(school_id: @school.id).distinct
          )
        end
        assert_match(/DISTINCT/, distinct_error.message)
      end
    end

    assert_empty statements
  end

  test "acquire! raises RecordNotFound when an explicitly named id is not locked" do
    ActiveRecord::Base.transaction do
      assert_raises(ActiveRecord::RecordNotFound) do
        CodeWorkspace::Locks.acquire!(school: -1)
      end

      assert_raises(ActiveRecord::RecordNotFound) do
        CodeWorkspace::Locks.acquire!(users: [ @student.id, -1 ])
      end

      result = CodeWorkspace::Locks.acquire!(
        school: School.where(id: -1),
        users: User.where(id: -1)
      )
      assert_nil result.school
      assert_equal [], result.users
    end
  end

  test "acquire! raises ArgumentError before any lock when curricula is present and a named cohort has no baseline" do
    statements = capture_sql do
      ActiveRecord::Base.transaction do
        error_by_record = assert_raises(ArgumentError) do
          CodeWorkspace::Locks.acquire!(
            school: @school,
            curricula: [ @curriculum_a ],
            cohorts: [ @cohort_a ]
          )
        end
        assert_match(/baseline_curriculum_ids/, error_by_record.message)

        error_by_id = assert_raises(ArgumentError) do
          CodeWorkspace::Locks.acquire!(
            school: @school,
            curricula: [ @curriculum_a ],
            cohorts: [ @cohort_a.id, @cohort_b.id ],
            baseline_curriculum_ids: { @cohort_a.id => @curriculum_a.id }
          )
        end
        assert_match(/#{@cohort_b.id}/, error_by_id.message)
      end
    end

    assert_empty statements
  end

  test "acquire! raises CurriculumMoved before step 6b for a cohort relation whose unbaselined cohort has an unlocked curriculum_id" do
    statements = capture_sql do
      ActiveRecord::Base.transaction do
        error = assert_raises(CodeWorkspace::Locks::CurriculumMoved) do
          CodeWorkspace::Locks.acquire!(
            curricula: [ @curriculum_a ],
            cohorts: Cohort.where(id: [ @cohort_a.id, @cohort_b.id ]),
            enrollments: [ @enrollment_a ]
          )
        end

        assert_equal "content_moved", error.code
        assert_equal(
          [ { cohort_id: @cohort_b.id, expected_curriculum_id: nil, actual_curriculum_id: @curriculum_b.id } ],
          error.mismatches
        )
      end
    end

    assert_empty statements.grep(/FROM "enrollments"/), "Must fail at step 6 check before locking step 6b"
  end

  test "acquire! succeeds for a cohort relation with no baselines when every locked cohort's curriculum_id is in locked curricula" do
    ActiveRecord::Base.transaction do
      result = CodeWorkspace::Locks.acquire!(
        curricula: [ @curriculum_a ],
        cohorts: Cohort.where(curriculum_id: @curriculum_a.id)
      )
      assert_equal [ @cohort_a.id ], result.cohorts.map(&:id)
    end
  end

  test "acquire! raises content_moved before step 6b when a cohort curriculum_id changed from baseline" do
    moved_cohort = Cohort.create!(
      curriculum: @curriculum_a,
      school_id: @school.id,
      name: "QA Moved Cohort #{@suffix}",
      start_date: Date.current + 28,
      end_date: Date.current + 75,
      status: :upcoming,
      course_delivery: "program"
    )
    baseline = { moved_cohort.id => moved_cohort.curriculum_id }
    Cohort.where(id: moved_cohort.id).update_all(curriculum_id: @curriculum_b.id)

    statements = capture_sql do
      ActiveRecord::Base.transaction do
        error = assert_raises(CodeWorkspace::Locks::CurriculumMoved) do
          CodeWorkspace::Locks.acquire!(
            curricula: [ @curriculum_a ],
            cohorts: [ moved_cohort ],
            enrollments: [ @enrollment_a ],
            baseline_curriculum_ids: baseline
          )
        end

        assert_kind_of Enrollment::StaleLearningWrite, error
        assert_equal "content_moved", error.code
        assert_equal Cohort::CONTENT_MOVED_MESSAGE, error.message
        assert_equal(
          [ { cohort_id: moved_cohort.id, expected_curriculum_id: @curriculum_a.id, actual_curriculum_id: @curriculum_b.id } ],
          error.mismatches
        )
      end
    end

    assert_empty statements.grep(/FROM "enrollments"/), "Must fail at step 6 re-check before locking step 6b"
  end

  test "acquire! checks baseline_curriculum_ids even when curricula was locked in an earlier call" do
    moved_cohort = Cohort.create!(
      curriculum: @curriculum_a,
      school_id: @school.id,
      name: "QA Earlier Lock Cohort #{@suffix}",
      start_date: Date.current + 28,
      end_date: Date.current + 75,
      status: :upcoming,
      course_delivery: "program"
    )
    baseline = { moved_cohort.id => moved_cohort.curriculum_id }
    Cohort.where(id: moved_cohort.id).update_all(curriculum_id: @curriculum_b.id)

    ActiveRecord::Base.transaction do
      error = assert_raises(CodeWorkspace::Locks::CurriculumMoved) do
        CodeWorkspace::Locks.acquire!(
          cohorts: [ moved_cohort ],
          baseline_curriculum_ids: baseline
        )
      end

      assert_equal "content_moved", error.code
      assert_equal(
        [ { cohort_id: moved_cohort.id, expected_curriculum_id: @curriculum_a.id, actual_curriculum_id: @curriculum_b.id } ],
        error.mismatches
      )
    end
  end

  test "acquire! raises content_moved when a baseline cohort is missing from locked cohorts" do
    ActiveRecord::Base.transaction do
      error = assert_raises(CodeWorkspace::Locks::CurriculumMoved) do
        CodeWorkspace::Locks.acquire!(
          curricula: [ @curriculum_a ],
          cohorts: [ @cohort_a ],
          baseline_curriculum_ids: {
            @cohort_a.id => @curriculum_a.id,
            @cohort_b.id => @curriculum_a.id
          }
        )
      end

      assert_equal "content_moved", error.code
      assert_equal(
        [ { cohort_id: @cohort_b.id, expected_curriculum_id: @curriculum_a.id, actual_curriculum_id: nil } ],
        error.mismatches
      )
    end
  end

  private

  def capture_sql
    queries = []
    callback = lambda do |*, event|
      next if event[:name] == "SCHEMA" || event[:cached]

      sql = event.fetch(:sql).gsub(/\s+/, " ").strip
      next unless sql.start_with?("SELECT ")

      queries << sql
    end
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    queries
  end
end
