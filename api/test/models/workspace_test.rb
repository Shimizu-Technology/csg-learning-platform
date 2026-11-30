require "test_helper"

class WorkspaceTest < ActiveSupport::TestCase
  test "alumni cohorts receive an Alumni Chat workspace channel" do
    curriculum = Curriculum.create!(name: "Alumni Workspace Curriculum")
    cohort = Cohort.create!(
      curriculum: curriculum,
      name: "CSG Alumni",
      cohort_type: :alumni,
      start_date: Date.current,
      status: :active
    )

    workspace = cohort.reload.workspace

    assert_equal "CSG Alumni", workspace.name
    assert_equal [ "Alumni Chat" ], workspace.channels.pluck(:name)
    assert_equal "Ongoing discussion and support for Code School of Guam alumni.", workspace.channels.first.description
  end

  test "regular cohorts continue to receive Class Chat" do
    curriculum = Curriculum.create!(name: "Bootcamp Workspace Curriculum")
    cohort = Cohort.create!(
      curriculum: curriculum,
      name: "Cohort 9",
      cohort_type: :bootcamp,
      start_date: Date.current,
      status: :active
    )

    assert_equal [ "Class Chat" ], cohort.reload.workspace.channels.pluck(:name)
  end
  test "channel management follows admin community authority and assigned cohort teaching" do
    curriculum = Curriculum.create!(name: "Authority curriculum")
    cohort = Cohort.create!(curriculum: curriculum, name: "Authority cohort", start_date: Date.current, status: :active)
    teacher = User.create!(clerk_id: "workspace_teacher", email: "workspace-teacher@example.com", role: :instructor)
    admin = User.create!(clerk_id: "workspace_admin", email: "workspace-admin@example.com", role: :admin)
    community = Workspace.create!(name: "Staff-wide community", slug: "staff-wide-authority", workspace_type: :community)
    refute cohort.workspace.channels_manageable_by?(teacher)
    cohort.cohort_instructor_assignments.create!(user: teacher)
    assert cohort.workspace.channels_manageable_by?(teacher)
    assert cohort.workspace.channels_manageable_by?(admin)
    refute community.visible_to?(teacher)
    refute_includes Workspace.visible_for(teacher), community
    community.workspace_memberships.create!(user: teacher, role: :manager)
    assert community.visible_to?(teacher)
    assert_includes Workspace.visible_for(teacher), community
    refute community.channels_manageable_by?(teacher), "Membership manager does not grant global admin authority"
    assert community.channels_manageable_by?(admin)
    community.update!(status: :archived)
    refute community.channels_manageable_by?(admin)
    refute community.visible_to?(teacher)
  end

  test "directory and recipient admin inclusion uses active school roles under activation" do
    original_slugs = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    other = School.create!(slug: "workspace-other", name: "Other", time_zone: "UTC")
    actor = workspace_user("viewer", :admin)
    school_admin = workspace_user("school-admin", :student)
    foreign_admin = workspace_user("foreign-admin", :admin)
    paused_admin = workspace_user("paused-admin", :admin)
    membership_student = workspace_user("membership-student", :admin)
    legacy_admin = workspace_user("legacy-admin", :admin)
    support = workspace_user("support", :instructor)
    csg.school_memberships.create!(user: support, role: :instructor, state: :active)
    curriculum = Curriculum.create!(name: "Directory curriculum", school_id: csg.id)
    cohort = Cohort.create!(curriculum: curriculum, school_id: csg.id, name: "Cohort directory", start_date: Date.current, status: :active)
    community = Workspace.create!(name: "Community directory", slug: "community-directory", workspace_type: :community)
    peer_course = Cohort.create!(curriculum: curriculum, school_id: csg.id, name: "Peer directory", start_date: Date.current, status: :active,
      course_delivery: "self_paced", settings: { "features" => { "self_paced_peer_space" => true } })
    peer_course.cohort_instructor_assignments.create!(user: support, school_id: csg.id)
    peer_course.update!(support_instructor: support)
    csg_settings = SchoolSetting.current.tap { |settings| settings.update!(features: { "self_paced_peer_space" => true }) }

    [ cohort.workspace, community ].each do |workspace|
      assert_includes workspace.available_users_for(actor), foreign_admin
      assert_includes workspace.recipient_users, legacy_admin
      refute_includes workspace.recipient_users, school_admin
    end
    assert_includes peer_course.workspace.recipient_users, foreign_admin

    [ actor, school_admin ].each { |user| csg.school_memberships.create!(user: user, role: :admin, state: :active) }
    csg.school_memberships.create!(user: paused_admin, role: :admin, state: :paused)
    csg.school_memberships.create!(user: membership_student, role: :student, state: :active)
    other.school_memberships.create!(user: foreign_admin, role: :admin, state: :active)
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,workspace-other"
    context = SchoolContext.resolve(user: actor, selector: "csg")

    # The scoped settings column arrives in another slice. Supply the
    # selected school's opt-in independently of the legacy settings reader.
    original_settings_lookup = SchoolSetting.method(:for_context)
    SchoolSetting.define_singleton_method(:for_context) do |selected|
      csg_settings if selected&.school_id == csg.id
    end

    SchoolContext::Request.set(context: context) do
      [ cohort.workspace, community ].each do |workspace|
        assert_equal [ school_admin.id ], workspace.messageable_users_for(actor).reorder(nil).pluck(:id)
        assert_equal [ actor.id, school_admin.id ].sort, workspace.recipient_users.reorder(nil).pluck(:id).sort
      end
      assert Channel.self_paced_peer_space_enabled?(peer_course)
      assert_equal [ actor.id, school_admin.id, support.id ].sort, peer_course.workspace.recipient_users.reorder(nil).pluck(:id).sort
    end

    assert_empty community.recipient_users, "missing context cannot contribute global admins"
  ensure
    SchoolSetting.define_singleton_method(:for_context, original_settings_lookup) if original_settings_lookup
    ENV["ACTIVE_SCHOOL_SLUGS"] = original_slugs
  end

  private

  def workspace_user(name, role)
    User.create!(clerk_id: "workspace-#{name}", email: "workspace-#{name}@example.test", role: role)
  end
end
