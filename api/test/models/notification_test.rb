require_relative "../support/model_coverage"

class NotificationTest < ModelCoverageTestCase
  test "mark read is idempotent and unread scope excludes read notifications" do
    row = Notification.create!(user: student, notifiable: sample_message, notification_type: :message, title: "Message", path: "/channels/1")
    assert_includes Notification.unread, row
    row.mark_read!
    read_at = row.read_at
    travel 1.hour
    row.mark_read!
    assert_equal read_at, row.reload.read_at
    assert row.read?
    assert_not Notification.unread.exists?(row.id)
    assert_invalid row, :title, ""
    assert_invalid row, :path, ""
    other = Notification.create!(user: person, notifiable: sample_message, notification_type: :message, title: "Message", path: "/channels/1")
    assert_database_rejects other, { user_id: student.id }, ActiveRecord::RecordNotUnique, constraint: "index_notifications_unique_source_per_user"
  end

  test "legacy path removes context only for supported destinations" do
    row = Notification.new(path: "/meetings?cohort_id=10&week=1")
    assert_equal "/meetings", row.legacy_path
    row.path = "/channels/1?message_id=5"
    assert_equal row.path, row.legacy_path
  end

  test "an update notification opens the update in its own cohort (L-1.10)" do
    update = Announcement.create!(cohort: course, author: staff, title: "Week 3", body: "Bring laptops", audience: :cohort, status: :published)
    row = Notification.create!(user: student, notifiable: update, notification_type: :announcement, title: "Week 3", path: "/announcements/#{update.id}")
    assert_equal "/announcements/#{update.id}?cohort_id=#{course.id}", row.destination_path
    assert_equal({ kind: "announcement", id: update.id.to_s, context: { "cohort_id" => course.id.to_s }, anchor: {} }, row.destination)
    assert_equal "/updates?cohort_id=#{course.id}&announcement_id=#{update.id}", RecordDestination.to_native_href(row.destination)
    school_wide = Announcement.create!(author: staff, title: "Holiday", body: "Closed Friday", audience: :global, status: :published)
    assert_equal "/announcements/#{school_wide.id}", Notification.new(user: student, notifiable: school_wide, notification_type: :announcement, title: "Holiday", path: "/x").destination_path
  end

  test "AiSpendLedger notifications are admin-only under Notification.visible_to" do
    assert_includes Notification::ADMIN_ONLY_NOTIFIABLES, "AiSpendLedger"

    saved_active = ENV["ACTIVE_SCHOOL_SLUGS"]
    begin
      school = School.create!(slug: "notif-ai-#{SecureRandom.hex(4)}", name: "AI Notif School", time_zone: "America/Chicago")
      ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug

      admin_user = User.create!(clerk_id: "notif_ai_admin_#{SecureRandom.hex(4)}", email: "notif-ai-admin-#{SecureRandom.hex(4)}@example.test", role: :admin)
      instructor_user = User.create!(clerk_id: "notif_ai_instr_#{SecureRandom.hex(4)}", email: "notif-ai-instr-#{SecureRandom.hex(4)}@example.test", role: :instructor)
      learner_user = User.create!(clerk_id: "notif_ai_student_#{SecureRandom.hex(4)}", email: "notif-ai-student-#{SecureRandom.hex(4)}@example.test", role: :student)
      observer_user = User.create!(clerk_id: "notif_ai_obs_#{SecureRandom.hex(4)}", email: "notif-ai-obs-#{SecureRandom.hex(4)}@example.test", role: :student)

      school.school_memberships.create!(user: admin_user, role: :admin, state: :active)
      school.school_memberships.create!(user: instructor_user, role: :instructor, state: :active)
      school.school_memberships.create!(user: learner_user, role: :student, state: :active)
      school.school_memberships.create!(user: observer_user, role: :observer, state: :active)

      ledger = AiSpendLedger.create!(school: school, feature_key: "grading", billing_month: "2026-12", settled_microdollars: 0, held_microdollars: 20_000_000)

      [ admin_user, instructor_user, learner_user, observer_user ].each do |recipient|
        Notification.create!(
          user: recipient,
          notifiable: ledger,
          school_id: school.id,
          notification_type: :system,
          title: "AI grading assistant reached 80% of monthly budget",
          body: "AI grading assistant usage for 2026-12 has reached the 80% monthly budget warning threshold.",
          path: "/admin/settings"
        )
      end

      assert Notification.visible_to(admin_user, context: SchoolContext.for_school(admin_user, school.id)).exists?(notifiable: ledger)
      assert_not Notification.visible_to(instructor_user, context: SchoolContext.for_school(instructor_user, school.id)).exists?(notifiable: ledger)
      assert_not Notification.visible_to(learner_user, context: SchoolContext.for_school(learner_user, school.id)).exists?(notifiable: ledger)
      assert_not Notification.visible_to(observer_user, context: SchoolContext.for_school(observer_user, school.id)).exists?(notifiable: ledger)
    ensure
      if saved_active.nil?
        ENV.delete("ACTIVE_SCHOOL_SLUGS")
      else
        ENV["ACTIVE_SCHOOL_SLUGS"] = saved_active
      end
    end
  end
end
