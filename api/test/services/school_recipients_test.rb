require "test_helper"

class SchoolRecipientsTest < ActiveSupport::TestCase
  setup do
    @previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @other = School.create!(slug: "recipients-other", name: "Other School", time_zone: "UTC")

    @csg_admin = make_user("csg-admin", :admin)
    @csg_instructor = make_user("csg-instructor", :instructor)
    @unassigned_instructor = make_user("unassigned-instructor", :instructor)
    @csg_student = make_user("csg-student", :student)
    @paused_student = make_user("paused-student", :student)
    @dropped_student = make_user("dropped-student", :student)
    @revoked_admin = make_user("revoked-admin", :admin)
    @paused_staff = make_user("paused-staff", :instructor)
    @pending_member = make_user("pending-member", :student)
    @archived_member = make_user("archived-member", :admin)
    @foreign_admin = make_user("foreign-admin", :admin)
    @foreign_student = make_user("foreign-student", :student)
    @dual_user = make_user("dual-user", :admin)

    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @csg_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @unassigned_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @csg_student, role: :student, state: :active)
    @csg.school_memberships.create!(user: @paused_student, role: :student, state: :active)
    @csg.school_memberships.create!(user: @dropped_student, role: :student, state: :active)
    @csg.school_memberships.create!(user: @revoked_admin, role: :admin, state: :revoked)
    @csg.school_memberships.create!(user: @paused_staff, role: :instructor, state: :paused)
    @csg.school_memberships.create!(user: @pending_member, role: :student, state: :pending)
    @csg.school_memberships.create!(user: @archived_member, role: :admin, state: :active)
    @archived_member.update_column(:archived_at, Time.current)
    @csg.school_memberships.create!(user: @dual_user, role: :student, state: :active)

    @other.school_memberships.create!(user: @foreign_admin, role: :admin, state: :active)
    @other.school_memberships.create!(user: @foreign_student, role: :student, state: :active)
    @other.school_memberships.create!(user: @dual_user, role: :admin, state: :active)

    @csg_curriculum = Curriculum.create!(name: "CSG Curriculum", school_id: @csg.id)
    @other_curriculum = Curriculum.create!(name: "Other Curriculum", school_id: @other.id)
    @csg_cohort = Cohort.create!(name: "CSG Cohort", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current, status: :active)
    @other_cohort = Cohort.create!(name: "Other Cohort", curriculum: @other_curriculum, school_id: @other.id, start_date: Date.current, status: :active)

    @csg_cohort.cohort_instructor_assignments.create!(user: @csg_instructor, school_id: @csg.id)
    @csg_cohort.cohort_instructor_assignments.create!(user: @paused_staff, school_id: @csg.id)
    @csg_cohort.enrollments.create!(user: @csg_student, school_id: @csg.id, curriculum_id: @csg_curriculum.id, status: :active)
    @csg_cohort.enrollments.create!(user: @dual_user, school_id: @csg.id, curriculum_id: @csg_curriculum.id, status: :active)
    @csg_cohort.enrollments.create!(user: @paused_student, school_id: @csg.id, curriculum_id: @csg_curriculum.id, status: :paused, paused_at: Time.current)
    @csg_cohort.enrollments.create!(user: @dropped_student, school_id: @csg.id, curriculum_id: @csg_curriculum.id, status: :dropped)
    @other_cohort.enrollments.create!(user: @foreign_student, school_id: @other.id, curriculum_id: @other_curriculum.id, status: :active)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,recipients-other"
    @csg_context = SchoolContext.resolve(user: @csg_admin, selector: "csg")
    @other_context = SchoolContext.resolve(user: @foreign_admin, selector: "recipients-other")
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @previous_slugs
  end

  test "school_wide audience returns only active enrolled students and active staff of that school" do
    ids = SchoolRecipients.school_wide(school: @csg_context).pluck(:id).sort
    assert_equal [ @csg_admin.id, @csg_instructor.id, @unassigned_instructor.id, @csg_student.id, @dual_user.id ].sort, ids

    all_ids = SchoolRecipients.school_wide(school: @csg_context, all_members: true).pluck(:id).sort
    assert_includes all_ids, @dropped_student.id
    assert_includes all_ids, @paused_student.id
    refute_includes all_ids, @revoked_admin.id
    refute_includes all_ids, @paused_staff.id
    refute_includes all_ids, @pending_member.id
    refute_includes all_ids, @archived_member.id
    refute_includes all_ids, @foreign_admin.id
    refute_includes all_ids, @foreign_student.id
  end

  test "staff and admins audiences enforce active school-local roles" do
    staff_ids = SchoolRecipients.staff(school: @csg_context).pluck(:id).sort
    assert_equal [ @csg_admin.id, @csg_instructor.id, @unassigned_instructor.id ].sort, staff_ids
    refute_includes staff_ids, @dual_user.id, "dual_user is admin in Other but student in CSG"

    admin_ids = SchoolRecipients.admins(school: @csg_context).pluck(:id).sort
    assert_equal [ @csg_admin.id ], admin_ids

    other_admin_ids = SchoolRecipients.admins(school: @other_context).pluck(:id).sort
    assert_equal [ @foreign_admin.id, @dual_user.id ].sort, other_admin_ids
  end

  test "cohort and cohort_staff audiences enforce cohort school ownership and exclusions" do
    cohort_ids = SchoolRecipients.cohort(school: @csg_context, cohort: @csg_cohort).pluck(:id).sort
    assert_equal [ @csg_student.id, @dual_user.id ].sort, cohort_ids

    with_paused_ids = SchoolRecipients.cohort(school: @csg_context, cohort: @csg_cohort, include_paused: true).pluck(:id).sort
    assert_equal [ @csg_student.id, @dual_user.id, @paused_student.id ].sort, with_paused_ids

    assert_empty SchoolRecipients.cohort(school: @csg_context, cohort: @other_cohort).pluck(:id)

    staff_ids = SchoolRecipients.cohort_staff(school: @csg_context, cohort: @csg_cohort).pluck(:id).sort
    assert_equal [ @csg_admin.id, @csg_instructor.id ].sort, staff_ids
    assert_empty SchoolRecipients.cohort_staff(school: @csg_context, cohort: @other_cohort).pluck(:id)

    excluded = SchoolRecipients.cohort_staff(school: @csg_context, cohort: @csg_cohort, exclude: @csg_admin).pluck(:id)
    assert_equal [ @csg_instructor.id ], excluded

    # Untaggged cohort fails closed under activation (exact cohort ownership required).
    untagged_cohort = Cohort.create!(name: "Untagged Cohort", curriculum: @csg_curriculum, start_date: Date.current - 2, status: :active)
    assert_empty SchoolRecipients.cohort(school: @csg_context, cohort: untagged_cohort).pluck(:id)
    assert_empty SchoolRecipients.cohort_staff(school: @csg_context, cohort: untagged_cohort).pluck(:id)
    refute SchoolRecipients.eligible?(school: @csg_context, user: @csg_admin, cohort: untagged_cohort)

    # Missing cohort on cohort_staff raises ArgumentError instead of expanding to school-wide admins.
    assert_raises(ArgumentError) { SchoolRecipients.cohort_staff(school: @csg_context, cohort: nil) }
    assert_raises(ArgumentError) { SchoolRecipients.for(audience: :cohort_staff, school: @csg_context) }

    # Empty or unknown role lists raise ArgumentError.
    assert_raises(ArgumentError) { SchoolRecipients.staff(school: @csg_context, roles: []) }
    assert_raises(ArgumentError) { SchoolRecipients.internal(school: @csg_context, users: [ @csg_admin ], roles: [ :wizard ]) }
    assert_raises(ArgumentError) { SchoolRecipients.cohort_staff(school: @csg_context, cohort: @csg_cohort, roles: []) }

    # Role filter intersects after resolving the cohort audience.
    assert_equal [ @csg_instructor.id ], SchoolRecipients.cohort_staff(school: @csg_context, cohort: @csg_cohort, roles: :instructor).pluck(:id)
    assert_equal [ @csg_admin.id ], SchoolRecipients.cohort_staff(school: @csg_context, cohort: @csg_cohort, roles: :admin).pluck(:id)
    assert_empty SchoolRecipients.cohort_staff(school: @csg_context, cohort: @csg_cohort, roles: :student).pluck(:id)
    assert SchoolRecipients.eligible?(school: @csg_context, user: @csg_student, cohort: @csg_cohort, roles: :student)
    refute SchoolRecipients.eligible?(school: @csg_context, user: @csg_admin, cohort: @csg_cohort, roles: :student)
    assert SchoolRecipients.eligible?(school: @csg_context, user: @csg_admin, cohort: @csg_cohort, roles: :admin)
  end

  test "internal and user audiences intersect candidates with active school memberships and fail closed without school" do
    candidates = [ @csg_admin, @csg_student, @revoked_admin, @foreign_admin, @archived_member ]
    ids = SchoolRecipients.internal(school: @csg_context, users: candidates).pluck(:id).sort
    assert_equal [ @csg_admin.id, @csg_student.id ].sort, ids

    staff_only = SchoolRecipients.internal(school: @csg_context, users: candidates, roles: %w[instructor admin]).pluck(:id)
    assert_equal [ @csg_admin.id ], staff_only

    assert SchoolRecipients.eligible?(school: @csg_context, user: @csg_student, cohort: @csg_cohort)
    refute SchoolRecipients.eligible?(school: @csg_context, user: @foreign_student)
    refute SchoolRecipients.eligible?(school: @csg_context, user: @revoked_admin)
    refute SchoolRecipients.eligible?(school: @csg_context, user: @dual_user, roles: :admin)
    assert SchoolRecipients.eligible?(school: @other_context, user: @dual_user, roles: :admin)
    assert_empty SchoolRecipients.for(school: nil, audience: :staff).pluck(:id)
  end

  test "NotificationDeliveryService.cohort_file_for_school writes school-owned notices only for active school recipients" do
    file = CohortFile.create!(cohort: @csg_cohort, title: "Syllabus", kind: "doc", doc_content: "Welcome")
    notifications = NotificationDeliveryService.cohort_file_for_school(
      school_id: @csg.id,
      file: file,
      actor: @csg_student,
      recipients: [ @csg_admin, @csg_instructor, @csg_student, @foreign_admin, @revoked_admin ],
      title: "File ready for review",
      body: "Ready",
      path: "/admin/cohorts/#{@csg_cohort.id}?tab=files&file=#{file.id}"
    )

    assert_equal [ @csg_admin.id, @csg_instructor.id ].sort, notifications.map(&:user_id).sort
    assert_equal [ @csg.id ], notifications.map(&:school_id).uniq
  end

  test "database composite foreign keys and check constraints reject cross-school and invalid writes" do
    csg_ws = Workspace.create!(name: "CSG Space", slug: "csg-db-space", workspace_type: :community, school_id: @csg.id)
    other_ws = Workspace.create!(name: "Other Space", slug: "other-db-space", workspace_type: :community, school_id: @other.id)
    csg_channel = csg_ws.channels.create!(name: "CSG General", school_id: @csg.id)
    other_channel = other_ws.channels.create!(name: "Other General", school_id: @other.id)

    # Cross-school channel under foreign workspace rejected by fk_channels_workspace_school
    assert_db_error(ActiveRecord::InvalidForeignKey) do
      Channel.insert!({ workspace_id: other_ws.id, school_id: @csg.id, name: "Bad", visibility: 0, status: 0, position: 0, created_at: Time.current, updated_at: Time.current })
    end

    # Foreign author without school membership rejected by fk_messages_author_membership
    assert_db_error(ActiveRecord::InvalidForeignKey) do
      Message.insert!({ channel_id: csg_channel.id, school_id: @csg.id, author_id: @foreign_admin.id, body: "Spoof", created_at: Time.current, updated_at: Time.current })
    end

    # Cross-channel thread parent rejected by fk_messages_parent_channel_school
    parent = csg_channel.messages.create!(author: @csg_admin, body: "Root", school_id: @csg.id)
    other_same_school_ch = csg_ws.channels.create!(name: "Second", school_id: @csg.id)
    assert_db_error(ActiveRecord::InvalidForeignKey) do
      Message.insert!({ channel_id: other_same_school_ch.id, parent_message_id: parent.id, school_id: @csg.id, author_id: @csg_admin.id, body: "Cross-channel reply", created_at: Time.current, updated_at: Time.current })
    end

    # Cross-school message preference rejected by fk_message_preferences_channel_school
    assert_db_error(ActiveRecord::InvalidForeignKey) do
      MessagePreference.insert!({ user_id: @csg_admin.id, school_id: @csg.id, target_type: "Channel", target_id: other_channel.id, channel_id: other_channel.id, muted: true, created_at: Time.current, updated_at: Time.current })
    end

    # Platform data_deletion_request notification with school_id rejected by notifications_scope_shape
    assert_db_error(ActiveRecord::StatementInvalid) do
      Notification.insert!({
        user_id: @csg_admin.id, school_id: @csg.id, notifiable_type: "User", notifiable_id: @csg_admin.id,
        notification_type: Notification.notification_types[:data_deletion_request],
        title: "Bad", path: "/safety", created_at: Time.current, updated_at: Time.current
      })
    end

    # Announcement cohort audience without cohort_id rejected by announcements_audience_shape
    assert_db_error(ActiveRecord::StatementInvalid) do
      Announcement.insert!({
        school_id: @csg.id, author_id: @csg_admin.id, title: "Bad", body: "Missing cohort",
        audience: Announcement.audiences[:cohort], status: Announcement.statuses[:published],
        created_at: Time.current, updated_at: Time.current
      })
    end
  end

  private

  def assert_db_error(error_class)
    assert_raises(error_class) do
      ActiveRecord::Base.transaction(requires_new: true) { yield }
    end
  end

  def make_user(name, role)
    User.create!(clerk_id: "sr-#{name}", email: "sr-#{name}@example.test", first_name: name, last_name: "User", role: role)
  end
end
