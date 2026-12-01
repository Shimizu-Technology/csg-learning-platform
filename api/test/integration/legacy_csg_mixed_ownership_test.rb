require "test_helper"
require "rake"
require_relative "../support/curriculum_copy_fixture"
require_relative "../support/legacy_csg_stamp"

# After the OK B stamp, flag-off CSG data mixes stamped rows (school 1) with
# rows the flag-off app still creates with a NULL school_id. With the flag
# off, NULL and CSG are one legacy scope (SchoolOwnership), so every CSG flow
# behaves as it did on all-NULL data. Flag on, ownership stays exact.
class LegacyCsgMixedOwnershipTest < ActiveSupport::TestCase
  include CurriculumCopyFixture
  include LegacyCsgStamp

  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    ensure_csg_school!
    CurriculumCopyForCohort.stage_hook = nil
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    CurriculumCopyForCohort.stage_hook = nil
  end

  test "SchoolOwnership treats NULL and CSG as one owner only with the flag off" do
    other = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")

    assert_equal [ nil, School::CSG_ID ], SchoolOwnership.legacy_ids_for(nil)
    assert_equal [ nil, School::CSG_ID ], SchoolOwnership.legacy_ids_for(School::CSG_ID)
    assert_equal [ other.id ], SchoolOwnership.legacy_ids_for(other.id)
    assert SchoolOwnership.same_school?(nil, School::CSG_ID)
    assert SchoolOwnership.same_school?(Cohort.new(school_id: School::CSG_ID), Curriculum.new)
    assert_not SchoolOwnership.same_school?(other.id, nil)
    assert_not SchoolOwnership.same_school?(School::CSG_ID, other.id)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    assert_equal [ nil ], SchoolOwnership.legacy_ids_for(nil)
    assert_equal [ School::CSG_ID ], SchoolOwnership.legacy_ids_for(School::CSG_ID)
    assert_not SchoolOwnership.same_school?(nil, School::CSG_ID)
    assert SchoolOwnership.same_school?(School::CSG_ID, School::CSG_ID)
  end

  test "SchoolOwnership never widens another school's School or partially loaded record" do
    other = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    curriculum = Curriculum.create!(name: "Other school", status: :active)
    cohort = Cohort.create!(curriculum: curriculum, name: "Other cohort", start_date: Date.current, status: :active)
    Curriculum.where(id: curriculum.id).update_all(school_id: other.id)
    Cohort.where(id: cohort.id).update_all(school_id: other.id)

    assert_equal [ other.id ], SchoolOwnership.legacy_ids_for(other)
    assert_equal [ nil, School::CSG_ID ], SchoolOwnership.legacy_ids_for(School.csg)
    partial = Cohort.select(:id).find(cohort.id)
    assert_not partial.has_attribute?(:school_id)
    assert_equal [ other.id ], SchoolOwnership.legacy_ids_for(partial)
    assert_not SchoolOwnership.same_school?(partial, nil)
  end

  test "SchoolOwnership raises when an owned record's school can't be determined" do
    curriculum = Curriculum.create!(name: "Undetermined", status: :active)
    Cohort.create!(curriculum: curriculum, name: "Undetermined cohort", start_date: Date.current, status: :active)

    without_id = Cohort.select(:name).find_by!(name: "Undetermined cohort")
    assert without_id.persisted?
    error = assert_raises(ArgumentError) { SchoolOwnership.legacy_ids_for(without_id) }
    assert_match "without school_id or id", error.message
    assert_raises(ArgumentError) { SchoolOwnership.same_school?(nil, without_id) }

    stray = Curriculum.create!(name: "Deleted", status: :draft)
    deleted = Curriculum.select(:id).find(stray.id)
    Curriculum.where(id: stray.id).delete_all
    error = assert_raises(ArgumentError) { SchoolOwnership.legacy_ids_for(deleted) }
    assert_match "no longer exists", error.message

    error = assert_raises(ArgumentError) { SchoolOwnership.legacy_ids_for(School.new(slug: "pending", name: "Pending")) }
    assert_match "School has no id", error.message
  end

  # Reproduced path 1: lib/tasks/curriculum.rake
  test "the CSG curriculum import reuses a stamped curriculum instead of creating a duplicate" do
    Rails.application.load_tasks unless Rake::Task.task_defined?("curriculum:import_prework")
    name = "CSG Full-Stack Bootcamp 2026"
    stamped = Curriculum.create!(name: name, status: :active)
    stamp_csg!

    assert_no_difference -> { Curriculum.where(name: name).count } do
      assert_equal stamped, send(:find_or_create_csg_bootcamp_curriculum!, School.csg)
    end

    stamped.destroy!
    created = assert_difference(-> { Curriculum.where(name: name).count }, 1) { send(:find_or_create_csg_bootcamp_curriculum!, School.csg) }
    assert_nil created.school_id, "a flag-off import still writes NULL"
    assert_equal created, send(:find_or_create_csg_bootcamp_curriculum!, nil)
  end

  # Reproduced path 2: CurriculumCopyForCohort#incomplete_ownership?
  test "a cohort copy works on stamped data with learners who joined after the stamp" do
    f = build_shared_curriculum
    stamp_csg!
    newcomer = copy_user(:student, "newcomer-#{SecureRandom.hex(3)}", "Nia")
    newcomer_enrollment = Enrollment.create!(user: newcomer, cohort: f.cohort, status: :active)
    ModuleAssignment.create!(enrollment: newcomer_enrollment, curriculum_module: f.modules.first, unlocked: true)
    assert_nil newcomer_enrollment.reload.school_id

    service = CurriculumCopyForCohort.new(cohort: f.cohort, user: f.instructor, source_curriculum_id: f.curriculum.id)
    preview = service.preview
    assert preview[:can_copy], "blockers: #{preview[:blockers].inspect}"

    result = CurriculumCopyForCohort.new(cohort: f.cohort, user: f.instructor, source_curriculum_id: f.curriculum.id).copy!
    copy = result.copy.copy_curriculum
    assert_equal School::CSG_ID, copy.school_id
    assert_equal copy.id, f.cohort.reload.curriculum_id
    stamped = Enrollment.find_by!(cohort: f.cohort, user: f.learner)
    assert_equal [ School::CSG_ID, copy.id ], [ stamped.school_id, stamped.curriculum_id ]
    assert_equal [ nil, nil ], [ newcomer_enrollment.reload.school_id, newcomer_enrollment.curriculum_id ]
    assert_equal copy.id, newcomer_enrollment.module_assignments.first.curriculum_module.curriculum_id
    assert_equal f.curriculum.id, f.other_cohort.reload.curriculum_id
  end

  test "a cohort created after the stamp gets a NULL copy of a stamped curriculum" do
    f = build_shared_curriculum
    stamp_csg!
    late = Cohort.create!(curriculum: f.curriculum, name: "Late cohort", start_date: Date.current, status: :active)
    CohortInstructorAssignment.create!(cohort: late, user: f.instructor).set_lesson_editing!(true, by: f.admin)
    learner = copy_user(:student, "late-#{SecureRandom.hex(3)}", "Lani")
    Enrollment.create!(user: learner, cohort: late, status: :active)
    assert_nil late.reload.school_id

    result = CurriculumCopyForCohort.new(cohort: late, user: f.admin, source_curriculum_id: f.curriculum.id).copy!
    copy = result.copy.copy_curriculum
    assert_nil copy.school_id
    assert_equal copy.id, late.reload.curriculum_id
    assert_nil result.copy.school_id
    assert CurriculumModule.where(curriculum_id: copy.id).all? { |mod| mod.school_id.nil? }
  end

  test "flag on, a cohort copy still refuses mixed ownership" do
    f = build_shared_curriculum
    stamp_csg!
    Enrollment.create!(user: copy_user(:student, "flagon-#{SecureRandom.hex(3)}", "Flo"), cohort: f.cohort, status: :active)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg"
    context = SchoolContext.for_school(f.admin, School::CSG_ID)

    preview = CurriculumCopyForCohort.new(cohort: f.cohort, user: f.admin, source_curriculum_id: f.curriculum.id, context: context).preview
    assert_includes preview[:blockers].pluck(:code), "ownership_incomplete"
  end

  test "flag off, another school's copy still refuses NULL rows" do
    other = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    f = build_shared_curriculum
    stamp_csg!(school_id: other.id)
    Enrollment.create!(user: copy_user(:student, "foreign-#{SecureRandom.hex(3)}", "Fen"), cohort: f.cohort, status: :active)
    assert_equal other.id, f.cohort.reload.school_id

    preview = CurriculumCopyForCohort.new(cohort: f.cohort, user: f.admin, source_curriculum_id: f.curriculum.id).preview
    assert_includes preview[:blockers].pluck(:code), "ownership_incomplete"

    service = CurriculumCopyForCohort.new(cohort: f.cohort, user: f.admin, source_curriculum_id: f.curriculum.id)
    service.define_singleton_method(:incomplete_ownership?) { |*| false }
    error = assert_raises(CurriculumCopyForCohort::VerificationFailed) { service.copy! }
    assert_match "not repointed", error.message
    assert_equal f.curriculum.id, f.cohort.reload.curriculum_id
  end

  # Reproduced path 3: CurriculumModule and Lesson enrollment filters
  test "a new module reaches alumni who enrolled before and after the stamp" do
    curriculum = Curriculum.create!(name: "Alumni library", status: :active)
    CurriculumModule.create!(curriculum: curriculum, name: "First", position: 0)
    alumni = Cohort.create!(curriculum: curriculum, name: "Alumni", start_date: Date.current - 30, status: :active, cohort_type: :alumni)
    before = Enrollment.create!(user: copy_user(:student, "before-#{SecureRandom.hex(3)}", "Bea"), cohort: alumni, status: :active)
    stamp_csg!
    after = Enrollment.create!(user: copy_user(:student, "after-#{SecureRandom.hex(3)}", "Ari"), cohort: alumni, status: :active)
    assert_equal [ School::CSG_ID, nil ], [ before.reload.school_id, after.reload.school_id ]

    created = CurriculumModule.create!(curriculum: curriculum.reload, name: "New", position: 1)
    assert_equal School::CSG_ID, created.school_id, "content under a stamped curriculum keeps deriving its school"
    assert before.module_assignments.exists?(curriculum_module: created)
    assert after.module_assignments.exists?(curriculum_module: created)
  end

  test "calendar edits capture paused libraries for learners enrolled after the stamp" do
    curriculum = Curriculum.create!(name: "Paused library", status: :active)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Week", position: 0, day_offset: 0, schedule_days: "weekdays")
    lesson = Lesson.create!(curriculum_module: mod, title: "Lesson", position: 0, release_day: 1)
    cohort = Cohort.create!(curriculum: curriculum, name: "Paused", start_date: Date.current - 30, status: :active)
    stamp_csg!
    enrollment = Enrollment.create!(user: copy_user(:student, "paused-#{SecureRandom.hex(3)}", "Pua"), cohort: cohort, status: :active)
    ModuleAssignment.create!(enrollment: enrollment, curriculum_module: mod, unlocked: true)
    enrollment.update_columns(status: Enrollment.statuses.fetch("paused"), paused_lesson_ids: nil)

    mod.reload.update!(day_offset: 7)
    assert_not_nil enrollment.reload.paused_lesson_ids

    enrollment.update_columns(paused_lesson_ids: nil)
    lesson.reload.update!(release_day: 2)
    assert_not_nil enrollment.reload.paused_lesson_ids
  end

  # Reproduced path 4: Cohort#curriculum_belongs_to_school (open decision)
  test "a stamped cohort is refused a NULL curriculum with a validation error, not an FK error" do
    old = Curriculum.create!(name: "Old", status: :active)
    stamped_cohort = Cohort.create!(curriculum: old, name: "Stamped", start_date: Date.current, status: :upcoming)
    stamp_csg!
    fresh = Curriculum.create!(name: "Fresh", status: :active)
    assert_nil fresh.school_id

    stamped_cohort.reload.curriculum = fresh
    assert_not stamped_cohort.valid?
    assert_includes stamped_cohort.errors[:curriculum], "must belong to the same school"

    late = Cohort.create!(curriculum: old, name: "Late", start_date: Date.current, status: :upcoming)
    assert_nil late.school_id
    assert late.update(curriculum: fresh), late.errors.full_messages.to_sentence
  end

  # Cluster: notifications and pushes
  test "announcements and their pushes reach stamped and new learners alike" do
    f = build_shared_curriculum
    stamped_ann = Announcement.create!(author: f.admin, title: "Before", body: "Stamped", audience: :cohort, cohort: f.cohort, status: :draft)
    stamp_csg!
    newcomer = copy_user(:student, "ann-#{SecureRandom.hex(3)}", "Ana")
    Enrollment.create!(user: newcomer, cohort: f.cohort, status: :active)
    new_ann = Announcement.create!(author: f.admin, title: "After", body: "New", audience: :cohort, cohort: f.cohort, status: :draft)
    assert_equal [ School::CSG_ID, nil ], [ stamped_ann.reload.school_id, new_ann.school_id ]

    [ stamped_ann, new_ann ].each do |announcement|
      assert_empty [ f.learner.id, f.classmate.id, newcomer.id ] - announcement.recipients.pluck(:id)
    end

    pushed = []
    stubs = [ WebPushNotificationService, ExpoPushNotificationService ].map do |service|
      original = service.method(:announcement_published)
      service.define_singleton_method(:announcement_published) { |_record, notices| pushed << notices.map(&:user_id).sort; true }
      [ service, original ]
    end
    stamped_ann.update!(status: :published)
    ids = NotificationDeliveryService.announcement_published(stamped_ann.reload, push: false)
    assert_includes Notification.where(id: ids).pluck(:user_id), newcomer.id
    PushNotificationJob.perform_now("Announcement", stamped_ann.id, ids)
    assert_equal 2, pushed.size
    assert pushed.all? { |users| users.include?(newcomer.id) }
  ensure
    stubs&.each { |service, original| service.define_singleton_method(:announcement_published, original) }
  end

  test "channel messages notify stamped and new members of a stamped cohort workspace" do
    f = build_shared_curriculum
    workspace = Workspace.find_or_create_for_cohort!(f.cohort)
    stamp_csg!
    newcomer = copy_user(:student, "msg-#{SecureRandom.hex(3)}", "Moana")
    Enrollment.create!(user: newcomer, cohort: f.cohort, status: :active)
    channel = workspace.reload.channels.first
    assert_equal School::CSG_ID, channel.school_id

    message = channel.messages.create!(author: f.admin, body: "Hello class")
    assert_nil message.school_id
    notified = Notification.where(id: NotificationDeliveryService.message_created(message).map(&:id)).pluck(:user_id)
    assert_includes notified, newcomer.id
    assert_includes notified, f.learner.id
  end

  # Cluster: support access
  test "help requests in a stamped cohort reach the same staff as before the stamp" do
    f = build_shared_curriculum
    stamp_csg!
    newcomer = copy_user(:student, "help-#{SecureRandom.hex(3)}", "Hoku")
    Enrollment.create!(user: newcomer, cohort: f.cohort, status: :active)
    lesson = f.lessons.fetch(:intro)
    question = HelpRequest.create!(student: newcomer, cohort: f.cohort, category: :concept, context_type: :lesson, context_id: lesson.id,
      context_label: "Intro", context_path: "/lessons/#{lesson.id}", message: "Synthetic question")
    assert_nil question.school_id

    staff = Notification.where(id: NotificationDeliveryService.help_request_created(question, push: false).map(&:id)).pluck(:user_id)
    assert_includes staff, f.instructor.id
    assert_includes staff, f.admin.id
    assert SupportStaffAccess.staff_in_school?(f.instructor, school_id: f.cohort.reload.school_id)
    assert SupportStaffAccess.staff_in_school?(f.instructor, school_id: nil)
  end

  # Cluster: cohort files and storage grants
  test "cohort file cleanup accepts CSG keys whether the owner is stamped or NULL" do
    f = build_shared_curriculum
    stamp_csg!
    key = "cohort_files/cohort_#{f.cohort.id}/shared/#{SecureRandom.uuid}/notes.pdf"
    assert StorageGrant.deletion_allowed_for_school?(key, school_id: School::CSG_ID)
    assert StorageGrant.deletion_allowed_for_school?(key, school_id: nil)

    late = Cohort.create!(curriculum: f.curriculum, name: "Late files", start_date: Date.current, status: :active)
    late_key = "cohort_files/cohort_#{late.id}/shared/#{SecureRandom.uuid}/notes.pdf"
    assert_nil late.school_id
    assert StorageGrant.deletion_allowed_for_school?(late_key, school_id: School::CSG_ID)

    other = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    assert_not StorageGrant.deletion_allowed_for_school?(key, school_id: other.id)
  end

  test "queued deletions are settled the same for stamped and NULL rows" do
    stamped = PendingS3Deletion.create!(key: "cohort_files/cohort_1/shared/#{SecureRandom.uuid}/a.pdf", reason: "cohort_file_destroyed",
      school_id: School::CSG_ID, next_attempt_at: 1.minute.ago)
    unowned = PendingS3Deletion.create!(key: "cohort_files/cohort_1/shared/#{SecureRandom.uuid}/b.pdf", reason: "cohort_file_destroyed",
      next_attempt_at: 1.minute.ago)
    deleted = []
    configured = S3Service.method(:configured?)
    delete_object = S3Service.method(:delete_object)
    S3Service.define_singleton_method(:configured?) { true }
    S3Service.define_singleton_method(:delete_object) { |key| deleted << key; true }

    PendingS3Deletion.drain!
    assert_equal [ stamped.key, unowned.key ].sort, deleted.sort
    assert_not PendingS3Deletion.exists?(id: [ stamped.id, unowned.id ])
  ensure
    S3Service.define_singleton_method(:configured?, configured) if configured
    S3Service.define_singleton_method(:delete_object, delete_object) if delete_object
  end
end
