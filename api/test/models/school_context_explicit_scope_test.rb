require "test_helper"
require "minitest/mock"

# Activation blockers #4 and #15: school-scoped helpers refuse to guess a
# school outside a request, and the flag-off legacy path stays on CSG data.
class SchoolContextExplicitScopeTest < ActiveSupport::TestCase
  setup do
    @original_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    ENV["ACTIVE_SCHOOL_SLUGS"] = ""
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    @admin = person("admin", :admin)
    @instructor = person("instructor", :instructor)
    @student = person("student", :student)
    [ @csg, @actualize ].each do |school|
      school.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
      school.school_memberships.create!(user: @student, role: :student, state: :active)
    end

    @legacy_cohort = cohort_for(nil, "Legacy")
    @csg_cohort = cohort_for(@csg, "CSG")
    @other_cohort = cohort_for(@actualize, "Actualize")
    [ @legacy_cohort, @csg_cohort, @other_cohort ].each do |cohort|
      cohort.cohort_instructor_assignments.create!(user: @instructor, school_id: cohort.school_id)
      Enrollment.create!(user: @student, cohort: cohort, school_id: cohort.school_id, curriculum_id: cohort.school_id && cohort.curriculum_id)
    end
    @legacy_community = Workspace.create!(name: "Legacy community", slug: "explicit-legacy-community", workspace_type: :community)
    @other_community = Workspace.create!(name: "Actualize community", slug: "explicit-actualize-community",
      workspace_type: :community, school_id: @actualize.id)
    [ @legacy_community, @other_community ].each do |workspace|
      [ @instructor, @student ].each { |user| workspace.workspace_memberships.create!(user: user, role: :member, school_id: workspace.school_id) }
    end
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @original_slugs
  end

  test "a non-CSG cohort provisioned with the flag off gets a workspace owned by its school" do
    assert_equal @actualize.id, @other_cohort.workspace.school_id
    assert_equal [ @actualize.id ], @other_cohort.workspace.channels.distinct.pluck(:school_id)
    assert_nil @legacy_cohort.workspace.school_id
    assert_nil @csg_cohort.workspace.school_id, "CSG workspaces keep the flag-off shape"
  end

  test "flag-off legacy users reach only CSG and unowned cohorts" do
    expected = [ @legacy_cohort.id, @csg_cohort.id ].sort
    [ @admin, @instructor, @student ].each do |user|
      assert_equal expected, user.accessible_cohorts.pluck(:id).sort, user.role
      assert user.can_access_cohort?(@csg_cohort), user.role
      assert user.can_access_cohort?(@legacy_cohort), user.role
      refute user.can_access_cohort?(@other_cohort), user.role
    end
    refute @admin.can_teach_cohort?(@other_cohort)
    refute @instructor.can_teach_cohort?(@other_cohort)

    User.preload_assigned_cohort_ids([ @instructor ])
    refute @instructor.can_access_cohort?(@other_cohort), "preloaded assignments keep the legacy boundary"
  end

  test "flag-off legacy users see and manage only CSG and unowned workspaces" do
    legacy_ids = [ @legacy_cohort.workspace.id, @csg_cohort.workspace.id, @legacy_community.id ].sort
    foreign = [ @other_cohort.workspace, @other_community ]

    [ @admin, @instructor, @student ].each do |user|
      assert_equal legacy_ids, Workspace.visible_for(user).pluck(:id).sort, user.role
      foreign.each do |workspace|
        refute workspace.visible_to?(user), "#{user.role} sees #{workspace.name}"
        refute workspace.channels_manageable_by?(user), "#{user.role} manages #{workspace.name}"
      end
    end
    assert @legacy_community.visible_to?(@admin)
    assert @legacy_community.channels_manageable_by?(@admin)
    assert @csg_cohort.workspace.channels_manageable_by?(@instructor)
    assert_equal legacy_ids, Workspace.legacy_csg.where(id: Workspace.select(:id)).pluck(:id).sort
  end

  test "before the ownership columns deploy, the legacy scope is everything and stamps nothing" do
    without_school_column(Cohort, Workspace) do
      assert_equal Cohort.all.to_sql, Cohort.legacy_csg.to_sql
      assert @other_cohort.legacy_csg?
      assert @other_community.legacy_csg?
      cohort = Cohort.new(curriculum: @legacy_cohort.curriculum, name: "Pre-deploy", start_date: Date.current)
      workspace = Workspace.new(cohort: cohort, name: "Pre-deploy", slug: "pre-deploy", workspace_type: :cohort)
      workspace.define_singleton_method(:school_id) { raise NameError, "undefined local variable or method `school_id'" }
      assert workspace.legacy_csg?
    end
  end

  test "a helper with no school outside a request raises under activation" do
    activate!
    helpers = {
      "User#accessible_cohorts" => -> { @admin.accessible_cohorts.to_a },
      "User#can_access_cohort?" => -> { @admin.can_access_cohort?(@csg_cohort) },
      "User#can_teach_cohort?" => -> { @admin.can_teach_cohort?(@csg_cohort) },
      "Notification.visible_to" => -> { Notification.visible_to(@admin).to_a }
    }
    helpers.each do |name, call|
      error = assert_raises(SchoolContext::MissingContext) { call.call }
      assert_includes error.message, name
    end
  end

  test "a request that resolved no school still fails closed without raising" do
    activate!
    SchoolContext::Request.set(context: nil, resolved: true) do
      assert_empty @admin.accessible_cohorts
      refute @admin.can_access_cohort?(@csg_cohort)
      refute @admin.can_teach_cohort?(@csg_cohort)
      assert_empty Notification.visible_to(@admin)
    end
  end

  test "an explicit context is used outside a request" do
    activate!
    @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @actualize.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @csg_cohort.curriculum.then { |curriculum| assert_equal @csg.id, curriculum.school_id }

    csg_context = SchoolContext.for_school(@admin, @csg.id)
    actualize_context = SchoolContext.for_school(@admin, @actualize.id)
    assert_equal [ @csg_cohort.id ], @admin.accessible_cohorts(context: csg_context).pluck(:id)
    assert_equal [ @other_cohort.id ], @admin.accessible_cohorts(context: actualize_context).pluck(:id)
    assert @admin.can_teach_cohort?(@other_cohort, context: actualize_context)
    refute @admin.can_teach_cohort?(@other_cohort, context: csg_context)
    SchoolContext::Request.set(context: actualize_context) do
      assert_equal [ @other_cohort.id ], @admin.accessible_cohorts.pluck(:id)
    end
    assert_nil SchoolContext.for_school(person("outsider", :admin), @actualize.id)
  end

  test "production reports a contextless helper call and fails closed" do
    activate!
    reports = []
    Rails.error.stub(:report, ->(error, **options) { reports << [ error, options ] }) do
      Rails.env.stub(:local?, false) do
        assert_empty @admin.accessible_cohorts
        refute @admin.can_access_cohort?(@csg_cohort)
        assert_empty Notification.visible_to(@admin)
      end
    end
    assert_equal 3, reports.size
    assert reports.all? { |error, options| error.is_a?(SchoolContext::MissingContext) && options[:handled] }
  end

  private

  def activate!
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
  end

  def without_school_column(*models)
    originals = models.to_h { |model| [ model, model.method(:column_names) ] }
    models.each do |model|
      columns = model.column_names - [ "school_id" ]
      model.define_singleton_method(:column_names) { columns }
    end
    yield
  ensure
    originals.each { |model, original| model.define_singleton_method(:column_names, original) }
  end

  def person(name, role)
    User.create!(clerk_id: "explicit-#{name}", email: "explicit-#{name}@example.test", first_name: name, last_name: "Person", role: role)
  end

  def cohort_for(school, name)
    curriculum = Curriculum.create!(name: "#{name} explicit curriculum", school_id: school&.id)
    Cohort.create!(curriculum: curriculum, school_id: school&.id, name: "#{name} explicit cohort", start_date: Date.current, status: :active)
  end
end
