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

  test "an alert only a newer release understands is left out" do
    row = Notification.create!(user: staff, notifiable: sample_message, notification_type: :system, title: "Payment", path: "/channels/1")
    assert_includes Notification.visible_to(staff), row
    row.update_columns(notifiable_type: "CoursePaymentEvent")
    assert_not Notification.visible_to(staff).exists?(row.id)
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

  test "unscoped AiSpendLedger warning notification is visible to PlatformOwner without membership in warned school and hidden from all non-owners" do
    saved_active = ENV["ACTIVE_SCHOOL_SLUGS"]
    saved_owner = ENV["PLATFORM_OWNER_USER_ID"]
    begin
      school_a = School.create!(slug: "notif-a-#{SecureRandom.hex(4)}", name: "Notif School A", time_zone: "America/Chicago")
      school_b = School.create!(slug: "notif-b-#{SecureRandom.hex(4)}", name: "Notif School B", time_zone: "America/Chicago")
      ENV["ACTIVE_SCHOOL_SLUGS"] = "#{school_a.slug},#{school_b.slug}"

      owner = User.create!(clerk_id: "notif_owner_#{SecureRandom.hex(4)}", email: "notif-owner-#{SecureRandom.hex(4)}@example.test", role: :admin)
      ENV["PLATFORM_OWNER_USER_ID"] = owner.id.to_s
      admin_a = User.create!(clerk_id: "notif_admin_a_#{SecureRandom.hex(4)}", email: "notif-admin-a-#{SecureRandom.hex(4)}@example.test", role: :admin)
      admin_b = User.create!(clerk_id: "notif_admin_b_#{SecureRandom.hex(4)}", email: "notif-admin-b-#{SecureRandom.hex(4)}@example.test", role: :admin)
      instructor_a = User.create!(clerk_id: "notif_instr_a_#{SecureRandom.hex(4)}", email: "notif-instr-a-#{SecureRandom.hex(4)}@example.test", role: :instructor)
      student_a = User.create!(clerk_id: "notif_stud_a_#{SecureRandom.hex(4)}", email: "notif-stud-a-#{SecureRandom.hex(4)}@example.test", role: :student)
      observer_a = User.create!(clerk_id: "notif_obs_a_#{SecureRandom.hex(4)}", email: "notif-obs-a-#{SecureRandom.hex(4)}@example.test", role: :student)

      # Owner is ONLY a member of School A, NOT School B
      school_a.school_memberships.create!(user: owner, role: :admin, state: :active)
      school_a.school_memberships.create!(user: admin_a, role: :admin, state: :active)
      school_b.school_memberships.create!(user: admin_b, role: :admin, state: :active)
      school_a.school_memberships.create!(user: instructor_a, role: :instructor, state: :active)
      school_a.school_memberships.create!(user: student_a, role: :student, state: :active)
      school_a.school_memberships.create!(user: observer_a, role: :observer, state: :active)

      school_b_ledger = AiSpendLedger.create!(
        school: school_b, feature_key: "grading", billing_month: "2026-12",
        settled_microdollars: 0, held_microdollars: 20_000_000
      )

      # Unscoped (school_id: nil) AiSpendLedger notification for owner AND even if erroneously addressed to non-owners
      owner_notice = Notification.create!(
        user: owner, notifiable: school_b_ledger, school_id: nil,
        notification_type: :system, title: "80% warning", path: "/admin/settings"
      )
      [ admin_a, admin_b, instructor_a, student_a, observer_a ].each do |non_owner|
        Notification.create!(
          user: non_owner, notifiable: school_b_ledger, school_id: nil,
          notification_type: :system, title: "80% warning", path: "/admin/settings"
        )
      end

      assert Notification.visible_to(owner, context: SchoolContext.for_school(owner, school_a.id)).exists?(id: owner_notice.id)
      assert owner.notifications.visible_to(owner, context: SchoolContext.for_school(owner, school_a.id)).exists?(id: owner_notice.id)

      # Non-owners NEVER see school_id: nil AiSpendLedger notifications (not their own, not owner's)
      assert_not Notification.visible_to(admin_a, context: SchoolContext.for_school(admin_a, school_a.id)).exists?(notifiable: school_b_ledger)
      assert_not Notification.visible_to(admin_b, context: SchoolContext.for_school(admin_b, school_b.id)).exists?(notifiable: school_b_ledger)
      assert_not Notification.visible_to(instructor_a, context: SchoolContext.for_school(instructor_a, school_a.id)).exists?(notifiable: school_b_ledger)
      assert_not Notification.visible_to(student_a, context: SchoolContext.for_school(student_a, school_a.id)).exists?(notifiable: school_b_ledger)
      assert_not Notification.visible_to(observer_a, context: SchoolContext.for_school(observer_a, school_a.id)).exists?(notifiable: school_b_ledger)
    ensure
      if saved_active.nil?
        ENV.delete("ACTIVE_SCHOOL_SLUGS")
      else
        ENV["ACTIVE_SCHOOL_SLUGS"] = saved_active
      end
      if saved_owner.nil?
        ENV.delete("PLATFORM_OWNER_USER_ID")
      else
        ENV["PLATFORM_OWNER_USER_ID"] = saved_owner
      end
    end
  end
end
