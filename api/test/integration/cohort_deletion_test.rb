require "test_helper"
require "minitest/mock"
require_relative "../support/cohort_deletion_history_fixtures"

class CohortDeletionTest < ActionDispatch::IntegrationTest
  include CohortDeletionHistoryFixtures

  setup do
    @original_activation = ENV["ACTIVE_SCHOOL_SLUGS"]
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "cohort-deletion", name: "Cohort Deletion School", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    @admin = User.create!(clerk_id: "cohort-deletion-admin", email: "cohort-deletion@example.test", role: :admin)
    @school.school_memberships.create!(user: @admin, role: :admin, state: :active)
    curriculum = Curriculum.create!(school_id: @school.id, name: "Draft curriculum")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: curriculum, name: "Draft cohort",
      start_date: Date.tomorrow, status: :upcoming)
    Workspace.find_or_create_for_cohort!(@cohort)
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @original_activation
  end

  {
    schedule_revision: -> { create_email_history(@cohort) },
    trigger_event: -> {
      CohortEmailTriggerEvent.create!(school_id: @school.id, cohort: @cohort, kind: "first_enrollment",
        recipient_key: "v1:#{"a" * 64}", source_key: "v1:#{"b" * 64}", occurred_at: Time.current, capture_seq: 1)
    },
    email_occurrence: -> {
      CohortEmailOccurrence.create!(school_id: @school.id, cohort: @cohort, template_key: "welcome",
        sequence_entry_key: "welcome", occurrence_key: "entry:welcome", source_kind: "fixed_schedule",
        source_key: "welcome", activation_version: 1, state: "planned")
    },
    skip_date: -> { create_skip_date(@cohort) },
    date_adjustment: -> {
      CohortLearningDateAdjustment.create!(school: @school, cohort: @cohort, schedule_item_key: "lesson:1",
        nominal_value: @cohort.start_date.iso8601, effective_value: (@cohort.start_date + 1.day).iso8601)
    }
  }.each do |kind, create_history|
    test "admin deletion preserves cohort history for #{kind.to_s.tr('_', ' ')}" do
      history = instance_exec(&create_history)
      workspace_id = @cohort.workspace.id

      delete_cohort

      assert_response :conflict
      assert_match(/archive the cohort/i, response.parsed_body.fetch("errors").first)
      assert_predicate @cohort.reload, :upcoming?
      assert Workspace.exists?(workspace_id)
      assert history.reload
    end
  end

  test "admin deletion preserves an occurrence referencing the cohort's email template" do
    template = create_scoped_template
    other_cohort = Cohort.create!(school_id: @school.id, curriculum_id: @cohort.curriculum_id,
      name: "Other cohort", start_date: Date.tomorrow)
    occurrence = CohortEmailOccurrence.create!(school_id: @school.id, cohort: other_cohort, template_version: template,
      template_key: template.template_key, occurrence_key: "manual:welcome", source_kind: "manual",
      source_key: "welcome", activation_version: 1, state: "planned")

    delete_cohort

    assert_response :conflict
    assert_match(/archive the cohort/i, response.parsed_body.fetch("errors").first)
    assert_equal template.id, occurrence.reload.template_version_id
    assert Cohort.exists?(@cohort.id)
  end

  test "admin deletion removes a draft with configuration and a school-wide skip date" do
    school_skip_date = LearningSkipDate.create!(school: @school, skip_on: @cohort.start_date)
    configuration = CohortEmailConfiguration.create!(school_id: @school.id, cohort: @cohort)
    template = create_scoped_template
    workspace_id = @cohort.workspace.id

    delete_cohort

    assert_response :no_content
    assert_not Cohort.exists?(@cohort.id)
    assert_not Workspace.exists?(workspace_id)
    assert_not CohortEmailConfiguration.exists?(configuration.id)
    assert_not CohortEmailTemplateVersion.exists?(template.id)
    assert school_skip_date.reload
  end

  private

  def create_scoped_template
    CohortEmailTemplateVersion.create!(school_id: @school.id, cohort: @cohort, template_key: "welcome", version: 1,
      name: "Welcome", subject: "Welcome", body: "Welcome to class")
  end

  def delete_cohort
    payload = { "sub" => @admin.clerk_id, "email" => @admin.email, "iss" => "https://test.clerk.invalid" }
    ClerkAuth.stub(:verify, payload) do
      delete "/api/v1/cohorts/#{@cohort.id}", headers: { "Authorization" => "Bearer synthetic-token", "X-School-Slug" => @school.slug }
    end
  end
end
