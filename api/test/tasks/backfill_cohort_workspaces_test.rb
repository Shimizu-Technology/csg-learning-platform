require "test_helper"
require "rake"

class BackfillCohortWorkspacesTest < ActiveSupport::TestCase
  setup do
    @activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    @apply = ENV.delete("APPLY")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize"
    Rails.application.load_tasks unless Rake::Task.task_defined?("schools:backfill_cohort_workspaces")
    @task = Rake::Task["schools:backfill_cohort_workspaces"]
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ENV["APPLY"] = @apply
  end

  test "F6 backfill previews and creates each missing school workspace once" do
    csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: School::CSG_TIME_ZONE)
    actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    cohorts = [ csg, actualize ].map { |school| create_cohort(school, school.name) }
    existing = create_cohort(csg, "Existing")
    workspace = Workspace.find_or_create_for_cohort!(existing)

    output = nil
    assert_no_difference [ "Workspace.count", "Channel.count" ] do
      output = run_backfill
    end
    cohorts.each { |cohort| assert_includes output, "Missing workspace for cohort #{cohort.id} (school #{cohort.school_id})" }

    ENV["APPLY"] = "1"
    assert_difference [ "Workspace.count", "Channel.count" ], 2 do
      run_backfill
    end
    cohorts.each do |cohort|
      scoped_workspace = cohort.reload.workspace
      assert_equal cohort.school_id, scoped_workspace.school_id
      assert_equal cohort.school_id, scoped_workspace.channels.sole.school_id
    end
    assert_equal workspace.id, existing.reload.workspace.id
    assert_no_difference [ "Workspace.count", "Channel.count" ] do
      assert_match(/0 cohort workspace\(s\) processed/, run_backfill)
    end
  end

  private

  def create_cohort(school, name)
    curriculum = Curriculum.create!(name: name, school_id: school.id)
    Cohort.create!(name: name, curriculum: curriculum, school_id: school.id, start_date: Date.current)
  end

  def run_backfill
    @task.reenable
    capture_io { @task.invoke }.first
  end
end
