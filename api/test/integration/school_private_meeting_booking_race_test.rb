require "test_helper"
require_relative "../support/non_transactional_test_cleanup"
require "timeout"

class SchoolPrivateMeetingBookingRaceTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup

  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @slug = "bookrace#{SecureRandom.hex(3)}"
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,#{@slug}"

    @created_csg = School.csg.nil?
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @school = School.create!(slug: @slug, name: "Race School #{@slug}", time_zone: "America/Chicago")

    @instructor = User.create!(clerk_id: "br_inst_#{@slug}", email: "br-inst-#{@slug}@example.invalid", role: :instructor, first_name: "Coach")
    @student_a = User.create!(clerk_id: "br_stua_#{@slug}", email: "br-stua-#{@slug}@example.invalid", role: :student, first_name: "Alice")
    @student_b = User.create!(clerk_id: "br_stub_#{@slug}", email: "br-stub-#{@slug}@example.invalid", role: :student, first_name: "Bob")

    @school.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @school.school_memberships.create!(user: @student_a, role: :student, state: :active)
    @school.school_memberships.create!(user: @student_b, role: :student, state: :active)

    @curriculum = Curriculum.create!(name: "Race Cur #{@slug}", school_id: @school.id, status: :active)
    @cohort = Cohort.create!(name: "Race Cohort #{@slug}", curriculum: @curriculum, school_id: @school.id, start_date: Date.current - 3, status: :active)
    @cohort.cohort_instructor_assignments.create!(user: @instructor)
    @enrollment_a = @cohort.enrollments.create!(user: @student_a, status: :active)
    @enrollment_b = @cohort.enrollments.create!(user: @student_b, status: :active)

    @config = PrivateMeetingConfig.create!(
      cohort: @cohort, instructor: @instructor, enabled: true,
      duration_minutes: 30, timezone: "America/Chicago"
    )
    start_time = 2.days.from_now.change(min: 0, sec: 0)
    @slot = @config.private_meeting_slots.create!(
      instructor: @instructor, starts_at: start_time, ends_at: start_time + 30.minutes
    )
    @threads = []
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
    finish_test_threads(@threads)

    booking_ids = PrivateMeetingBooking.where(cohort_id: @cohort&.id).ids
    PrivateMeetingBookingEvent.where(private_meeting_booking_id: booking_ids).delete_all
    PrivateMeetingBooking.where(id: booking_ids).delete_all
    PrivateMeetingSlot.where(private_meeting_config_id: @config&.id).delete_all
    PrivateMeetingConfig.where(id: @config&.id).delete_all
    CohortInstructorAssignment.where(cohort_id: @cohort&.id).delete_all
    Enrollment.where(cohort_id: @cohort&.id).delete_all
    Cohort.where(id: @cohort&.id).delete_all
    Curriculum.where(id: @curriculum&.id).delete_all
    Notification.where(school_id: @school.id).delete_all if @school
    SchoolMembership.where(school_id: @school&.id).delete_all
    SchoolAuditEvent.where(school_id: [ @school&.id, (School::CSG_ID if @created_csg) ].compact).delete_all
    School.where(id: @school&.id).delete_all
    School.where(id: School::CSG_ID).delete_all if @created_csg
    delete_test_users(@instructor, @student_a, @student_b)
  end

  test "concurrent school-scoped bookings on the same slot produce one confirmed booking and one conflict" do
    ready = Queue.new
    go = Queue.new
    results = Queue.new

    [ [ @student_a, @enrollment_a ], [ @student_b, @enrollment_b ] ].each do |student, enrollment|
      @threads << Thread.new do
        ActiveRecord::Base.with_connection(prevent_permanent_checkout: true) do
          ready << true
          go.pop
          begin
            booking = PrivateMeetingScheduler.book!(
              student: student,
              slot: @slot,
              context: SchoolContext.resolve(user: student, selector: @slug)
            )
            results << [ :ok, booking.id, booking.school_id ]
          rescue PrivateMeetingScheduler::Conflict => e
            results << [ :conflict, e.message ]
          end
        end
      end
    end

    2.times { Timeout.timeout(5) { ready.pop } }
    2.times { go << true }

    outcomes = 2.times.map { Timeout.timeout(10) { results.pop } }
    oks = outcomes.select { |o| o[0] == :ok }
    conflicts = outcomes.select { |o| o[0] == :conflict }

    assert_equal 1, oks.size, "Expected exactly 1 successful booking, got #{outcomes.inspect}"
    assert_equal 1, conflicts.size, "Expected exactly 1 conflict, got #{outcomes.inspect}"
    assert_equal @school.id, oks.first[2]

    confirmed = PrivateMeetingBooking.where(private_meeting_slot_id: @slot.id, status: :confirmed)
    assert_equal 1, confirmed.count
    assert_equal @school.id, confirmed.first.school_id
    assert_equal @cohort.id, confirmed.first.cohort_id
  end
  test "booking and reschedule recheck the host after taking the instructor lock" do
    context = SchoolContext.resolve(user: @student_a, selector: @slug)
    membership = @school.school_memberships.find_by!(user: @instructor)
    revoke_at_instructor_lock(@slot) { membership.update!(state: :revoked) }

    assert_raises(PrivateMeetingScheduler::InvalidRequest) do
      PrivateMeetingScheduler.book!(student: @student_a, slot: @slot, context: context)
    end
    refute @slot.booked?

    booking = PrivateMeetingScheduler.book!(student: @student_a, slot: PrivateMeetingSlot.find(@slot.id), context: context)
    next_slot = @config.private_meeting_slots.create!(
      instructor: @instructor, starts_at: @slot.starts_at + 2.hours, ends_at: @slot.ends_at + 2.hours
    )
    assignment = @cohort.cohort_instructor_assignments.find_by!(user: @instructor)
    revoke_at_instructor_lock(next_slot) { assignment.destroy! }

    assert_raises(PrivateMeetingScheduler::InvalidRequest) do
      PrivateMeetingScheduler.reschedule!(booking: booking, slot: next_slot, actor: @student_a, context: context)
    end
    assert_equal @slot.id, booking.reload.private_meeting_slot_id
    refute next_slot.booked?
  end

  private

  def revoke_at_instructor_lock(slot, &revoke)
    config = slot.private_meeting_config
    host = User.find(config.instructor_id)
    config.association(:instructor).target = host
    original = host.method(:with_lock)
    host.define_singleton_method(:with_lock) do |&operation|
      original.call do
        revoke.call
        operation.call
      end
    end
  end
end
