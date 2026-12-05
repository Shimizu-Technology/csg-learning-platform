require "test_helper"

class SubmissionNotificationDeliveryServiceTest < ActiveJob::TestCase
  def setup
    curriculum = Curriculum.create!(name: "Notification curriculum")
    @cohort = Cohort.create!(curriculum: curriculum, name: "Notification cohort", start_date: Date.current, status: :active)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Module", position: 0, day_offset: 0, schedule_days: "weekdays")
    lesson = Lesson.create!(curriculum_module: mod, title: "Deploy safely", position: 0, release_day: 0)
    block = ContentBlock.create!(lesson: lesson, block_type: :exercise, position: 0, title: "Production checklist")
    @student = User.create!(clerk_id: "submission_notify_student", email: "submission-notify-student@example.com", role: :student)
    @instructor = User.create!(clerk_id: "submission_notify_instructor", email: "submission-notify-instructor@example.com", role: :instructor)
    @cohort.cohort_instructor_assignments.create!(user: @instructor)
    @unassigned_instructor = User.create!(clerk_id: "submission_notify_unassigned", email: "submission-notify-unassigned@example.com", role: :instructor)
    @admin = User.create!(clerk_id: "submission_notify_admin", email: "submission-notify-admin@example.com", role: :admin)
    @archived_staff = User.create!(clerk_id: "submission_notify_archived", email: "submission-notify-archived@example.com", role: :instructor, archived_at: Time.current)
    enrollment = Enrollment.create!(user: @student, cohort: @cohort, status: :active)
    @submission = Submission.create!(user: @student, enrollment: enrollment, content_block: block, text: "Ready")
  end

  test "legacy notification path stays unscoped while destination recovers exact context" do
    notification = @student.notifications.create!(notifiable: @submission, notification_type: :submission, title: "Graded", path: "/lessons/#{@submission.content_block.lesson_id}")
    assert_equal "/lessons/#{@submission.content_block.lesson_id}", notification.legacy_path
    assert_equal "/lessons/#{@submission.content_block.lesson_id}?cohort_id=#{@cohort.id}#block-#{@submission.content_block_id}", notification.destination_path
    notification.update!(path: notification.destination_path)
    assert_equal "/lessons/#{@submission.content_block.lesson_id}", notification.legacy_path
  end

  test "a new submission alerts active staff and queues push delivery" do
    expected_args = ->(args) { args[0] == "Submission" && args[1] == @submission.id && args[2].length == 2 }
    assert_enqueued_with(job: PushNotificationJob, args: expected_args) do
      NotificationDeliveryService.submission_created(@submission)
    end

    recipients = Notification.where(notifiable: @submission).order(:user_id).pluck(:user_id)
    assert_equal [ @instructor.id, @admin.id ].sort, recipients.sort
    assert_not_includes recipients, @archived_staff.id
    assert_not_includes recipients, @unassigned_instructor.id
    assert Notification.where(notifiable: @submission).all?(&:submission?)
    notification = @instructor.notifications.find_by!(notifiable: @submission)
    assert_equal "#{@student.full_name} submitted Production checklist", notification.title
    assert_equal "#{@submission.content_block.lesson_id} · Deploy safely · Attempt 1", notification.body
    assert_equal "/admin/submissions/#{@submission.id}?cohort_id=#{@cohort.id}&student_id=#{@student.id}", notification.path
  end

  test "grading alerts the student and refreshes an existing unread notification" do
    @submission.update!(grade: "R", feedback: "Add rollback steps", grader: @instructor, graded_at: Time.current)

    assert_enqueued_with(job: PushNotificationJob) do
      NotificationDeliveryService.submission_graded(@submission)
    end

    notification = @student.notifications.find_by!(notifiable: @submission)
    assert_equal "#{@instructor.full_name} requested a redo on Production checklist", notification.title
    assert_equal "Add rollback steps", notification.body
    assert_equal "/lessons/#{@submission.content_block.lesson_id}?cohort_id=#{@cohort.id}#block-#{@submission.content_block_id}", notification.path

    notification.mark_read!
    travel 1.second do
      @submission.update!(grade: "A", feedback: "Ready to ship", graded_at: Time.current)
      NotificationDeliveryService.submission_graded(@submission, push: false)
    end
    assert_nil notification.reload.read_at
    assert_equal "#{@instructor.full_name} graded Production checklist: A", notification.title
  end

  test "an untitled imported block falls back to its lesson title, then to your exercise" do
    @submission.content_block.update!(title: "")
    @submission.update!(grade: "R", feedback: "Check line 3", grader: @instructor, graded_at: Time.current)
    NotificationDeliveryService.submission_graded(@submission, push: false)
    notification = @student.notifications.find_by!(notifiable: @submission)
    lesson_id = @submission.content_block.lesson_id
    assert_equal "#{@instructor.full_name} requested a redo on #{lesson_id} · Deploy safely", notification.title

    NotificationDeliveryService.submission_created(@submission, push: false)
    assert_equal "#{@student.full_name} submitted #{lesson_id} · Deploy safely", @instructor.notifications.find_by!(notifiable: @submission).title

    @submission.content_block.lesson.update_column(:title, "")
    @submission.content_block.reload
    travel 1.second do
      @submission.update!(feedback: "Try again", graded_at: Time.current)
      NotificationDeliveryService.submission_graded(@submission.reload, push: false)
    end
    assert_equal "#{@instructor.full_name} requested a redo on your exercise", notification.reload.title
    assert_no_match(/redo on\s*\z/, notification.title)
  end

  test "a create race refreshes the winning notification before push" do
    @submission.update!(grade: "B", feedback: "Ship it", grader: @instructor, graded_at: Time.current)
    existing = @student.notifications.create!(
      notifiable: @submission,
      notification_type: :submission,
      title: "Old review",
      body: "Old body",
      path: "/updates",
      read_at: Time.current
    )
    losing_record = Notification.new(notifiable: @submission, user: @student)
    original_find_or_initialize = Notification.method(:find_or_initialize_by)
    Notification.define_singleton_method(:find_or_initialize_by) { |*| losing_record }
    losing_record.define_singleton_method(:save!) { raise ActiveRecord::RecordNotUnique }

    NotificationDeliveryService.submission_graded(@submission, push: false, event_at: 1.second.from_now)

    existing.reload
    assert_equal "#{@instructor.full_name} graded Production checklist: B", existing.title
    assert_equal "Ship it", existing.body
    assert_equal "/lessons/#{@submission.content_block.lesson_id}?cohort_id=#{@cohort.id}#block-#{@submission.content_block_id}", existing.path
    assert_nil existing.read_at
  ensure
    Notification.define_singleton_method(:find_or_initialize_by, original_find_or_initialize) if original_find_or_initialize
  end
end
