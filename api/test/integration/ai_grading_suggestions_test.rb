require "test_helper"
require "json"

class AiGradingSuggestionsTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  class StubClient
    attr_reader :call_count

    def initialize(&handler)
      @handler = handler
      @call_count = 0
    end

    def preflight_check(**kwargs)
      Ai::AnthropicClient::PreflightResult.new(
        ok: true,
        error_code: nil,
        response: nil,
        feature_key: kwargs[:feature_key],
        max_output_tokens: kwargs[:max_tokens] || 1_000,
        serialized_body: "{}",
        estimated_input_tokens: 100,
        serialized_bytesize: 2,
        api_key: "stub-key"
      )
    end

    def create_message(**kwargs)
      @call_count += 1
      @handler.call(kwargs)
    end
  end

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    @original_factory = Ai::Grading::SuggestionGenerator.client_factory
    Ai::ProcessSlot.reset!
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @school_b = School.create!(slug: "gsug-school-b", name: "GSug School B", time_zone: "America/Chicago")

    @owner = User.create!(clerk_id: "gsug_owner", email: "gsug-owner@example.test", role: :admin)
    @csg_admin = User.create!(clerk_id: "gsug_admin", email: "gsug-admin@example.test", role: :admin)
    @school_b_admin = User.create!(clerk_id: "gsug_b_admin", email: "gsug-b-admin@example.test", role: :admin)
    @instructor = User.create!(clerk_id: "gsug_inst", email: "gsug-inst@example.test", role: :instructor)
    @unassigned_instructor = User.create!(clerk_id: "gsug_unassigned", email: "gsug-unassigned@example.test", role: :instructor)
    @observer = User.create!(clerk_id: "gsug_observer", email: "gsug-observer@example.test", role: :student)
    @learner = User.create!(
      clerk_id: "gsug_learner",
      email: "juan.benavente@example.test",
      first_name: "Juan",
      last_name: "Benavente",
      role: :student
    )

    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@school_b.slug}"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    @csg.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @school_b.school_memberships.create!(user: @school_b_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @unassigned_instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @csg, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @csg.school_memberships.create!(user: @learner, role: :student, state: :active)

    @curriculum = Curriculum.create!(name: "CSG GSug Cur", school_id: @csg.id, status: :active, grading_scale: "letter_abc_redo")
    @cohort = Cohort.create!(
      name: "CSG GSug Pilot",
      curriculum: @curriculum,
      school_id: @csg.id,
      start_date: Date.current,
      status: :active,
      settings: { "features" => { "ai_grading_assistant" => true } }
    )
    CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @csg.id)
    @enrollment = Enrollment.create!(user: @learner, cohort: @cohort, school_id: @csg.id, curriculum_id: @curriculum.id)

    @mod = CurriculumModule.create!(curriculum: @curriculum, name: "Mod 1", position: 0)
    @lesson = Lesson.create!(curriculum_module: @mod, title: "Lesson 1", position: 0, release_day: 0)
    @rubric = Rubric.create!(
      curriculum: @curriculum,
      title: "GSug Rubric",
      rubric_criteria_attributes: [
        { title: "Correctness", description: "Accurately answers prompt", position: 0 },
        { title: "Clarity", description: "Clear explanation", position: 1 }
      ]
    )
    @crit_one, @crit_two = @rubric.rubric_criteria.ordered.to_a

    @text_block = ContentBlock.create!(
      lesson: @lesson,
      block_type: :exercise,
      submission_type: :text_submission,
      title: "Explain REST",
      body: "Explain GET vs POST. Explain it in your own words.",
      solution: "SUPER_SECRET_SOLUTION_TEXT",
      position: 0,
      rubric: @rubric
    )
    @repo_block = ContentBlock.create!(
      lesson: @lesson,
      block_type: :exercise,
      submission_type: :repo_url_submission,
      title: "REST API Project",
      body: "Build a REST API.",
      position: 1,
      rubric: @rubric
    )

    @approval = AiFeatureApproval.create!(
      school: @csg,
      feature_key: "grading",
      status: "active",
      approval_reference: "GSUG-APPROVAL-1",
      permitted_use: "Phase 1 grading pilot",
      policy_version: "v1",
      effective_on: Date.current,
      disclosure_summary: "Disclosure"
    )
    @budget = AiFeatureBudget.create!(
      school: @csg,
      feature_key: "grading",
      monthly_limit_microdollars: 25_000_000,
      warning_threshold_bps: 8_000,
      dispatch_paused: false
    )
    @setting = SchoolSetting.find_or_create_for_context!(SchoolContext.for_school(@owner, @csg.id))
    @setting.update!(features: @setting.features.to_h.merge("ai_grading_assistant" => true))

    @config = AiGradingExerciseConfig.create!(
      school: @csg,
      pilot_cohort: @cohort,
      approved_exercise_ids: [ @text_block.id, @repo_block.id ],
      criterion_overrides: { @crit_two.id.to_s => "reflection" },
      config_version: 1,
      gate_decision_ref: "GATE-GSUG-1",
      updated_by_user: @owner
    )

    @submission = Submission.create!(
      user: @learner,
      enrollment: @enrollment,
      content_block: @text_block,
      submission_type: :text_submission,
      text: "Juan Benavente (juan.benavente@example.test): GET reads resources safely. POST creates a resource."
    )

    @stub_client = StubClient.new { valid_provider_response }
    Ai::Grading::SuggestionGenerator.client_factory = -> { @stub_client }
  end

  teardown do
    Ai::Grading::SuggestionGenerator.client_factory = @original_factory
    Ai::ProcessSlot.reset!
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  def valid_provider_response
    body = JSON.generate(
      criterion_ratings: [
        {
          criterion_id: @crit_one.id,
          rating: "exceeds",
          rationale: "Explains GET accurately.",
          claims: [
            {
              claim: "Explains GET reads resources safely.",
              quotes: [ { segment_id: "written_answer", quote: "GET reads resources safely." } ]
            }
          ]
        },
        {
          criterion_id: @crit_two.id,
          rating: "meets",
          rationale: "Explains POST clearly.",
          claims: [
            {
              claim: "Explains POST creates a resource.",
              quotes: [ { segment_id: "written_answer", quote: "POST creates a resource." } ]
            }
          ]
        }
      ],
      draft_feedback_sentences: [
        {
          sentence: "Strong explanation of GET and POST.",
          criterion_id: @crit_one.id,
          quotes: [ { segment_id: "written_answer", quote: "GET reads resources safely." } ]
        }
      ]
    )

    Ai::AnthropicClient::Response.new(
      status: :ok,
      error_code: nil,
      http_status: 200,
      provider_request_id: "req_int_777",
      model_id: Ai::AnthropicClient::MODEL_ID,
      content_text: body,
      usage: { input_tokens: 450, output_tokens: 110, cache_write_tokens: 0, cache_read_tokens: 0 },
      ambiguous: false,
      estimated_input_tokens: 500,
      serialized_bytesize: 1500,
      prompt_version: Ai::Grading::PromptBuilder::PROMPT_VERSION,
      teaching_guide_version: Ai::Grading::PromptBuilder::CSG_TEACHING_GUIDE_VERSION
    )
  end

  test "preview screens evidence with 0 provider calls, redacts PII, and enforces authorization" do
    as_user(@learner, school: @csg) do
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion/preview", headers: @headers, as: :json
      assert_response :forbidden
    end

    as_user(@observer, school: @csg) do
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion/preview", headers: @headers, as: :json
      assert_response :forbidden
    end

    as_user(@unassigned_instructor, school: @csg) do
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion/preview", headers: @headers, as: :json
      assert_response :forbidden
    end

    as_user(@instructor, school: @csg) do
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion/preview", headers: @headers, as: :json
      assert_response :ok
      data = response.parsed_body
      assert_equal "ok", data["status"]
      assert_equal true, data["eligible_for_provider"]
      assert_equal 0, @stub_client.call_count

      seg = data.dig("preview", "segments").first
      assert_equal "written_answer", seg["id"]
      assert_includes seg["screened_text"], "[REDACTED_NAME]"
      assert_includes seg["screened_text"], "[REDACTED_EMAIL]"
      assert_not_includes seg["screened_text"], "Juan Benavente"
      assert_not_includes seg["screened_text"], "juan.benavente@example.test"
      assert_not_includes response.body, "SUPER_SECRET_SOLUTION_TEXT"

      digest = data["screened_payload_digest"]
      assert_match(/\A[0-9a-f]{64}\z/, digest)
      assert_equal digest, data.dig("preview", "screened_payload_digest")

      # Repeat preview is deterministic.
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion/preview", headers: @headers, as: :json
      assert_response :ok
      assert_equal digest, response.parsed_body["screened_payload_digest"]
    end
  end

  test "S8 create rejects missing or mismatched screened_payload_digest with 422 and 0 provider calls" do
    as_user(@instructor, school: @csg) do
      # Missing review & digest -> 422 screened_payload_review_required
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion", headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert_equal "screened_payload_review_required", response.parsed_body["code"]
      assert_equal 0, @stub_client.call_count

      # Reviewed true but missing digest -> 422 screened_payload_review_required
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion",
        headers: @headers,
        params: { screened_payload_reviewed: true },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "screened_payload_review_required", response.parsed_body["code"]
      assert_equal 0, @stub_client.call_count

      # Stale/mismatched digest -> 422 screened_payload_changed
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion",
        headers: @headers,
        params: { screened_payload_reviewed: true, screened_payload_digest: "f" * 64 },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "screened_payload_changed", response.parsed_body["code"]
      assert_equal 0, @stub_client.call_count
    end
  end

  test "create generates suggestion with zero notifications, show reloads with 0 calls, detects staleness, and hides expired/suppressed/excluded" do
    as_user(@instructor, school: @csg) do
      digest = fetch_preview_digest(@submission)

      assert_no_difference -> { SubmissionGradeNotificationIntent.count } do
        assert_no_enqueued_jobs(only: SubmissionNotificationJob) do
          post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion",
            headers: @headers,
            params: { screened_payload_reviewed: true, screened_payload_digest: digest },
            as: :json
        end
      end
      assert_response :ok
      created = response.parsed_body
      assert_equal "ready", created["status"]
      assert_equal "B", created.dig("suggestion", "recommended_grade")
      assert_equal "Strong explanation of GET and POST.", created.dig("suggestion", "draft_feedback")
      created.dig("suggestion", "criterion_ratings").each do |rating|
        assert_not rating.key?("rationale"), "API criterion_ratings must not expose unverified rationale"
      end
      assert_equal 1, @stub_client.call_count
      assert_nil @submission.reload.grade

      # Reload via GET show -> 0 additional provider calls, fresh (stale: false).
      get "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion", headers: @headers
      assert_response :ok
      shown = response.parsed_body["suggestion"]
      assert_equal created.dig("suggestion", "id"), shown["id"]
      assert_equal false, shown["stale"]
      shown["criterion_ratings"].each do |rating|
        assert_not rating.key?("rationale")
      end
      assert_equal 1, @stub_client.call_count

      # Changing grading scale surfaces stale: true on GET show (0 provider calls).
      @curriculum.update!(grading_scale: "pass_redo")
      get "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion", headers: @headers
      assert_response :ok
      assert_equal true, response.parsed_body.dig("suggestion", "stale")
      assert_equal 1, @stub_client.call_count
      @curriculum.update!(grading_scale: "letter_abc_redo")

      # Bumping config version surfaces stale: true on GET show.
      @config.update!(config_version: 2)
      get "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion", headers: @headers
      assert_response :ok
      assert_equal true, response.parsed_body.dig("suggestion", "stale")
      @config.update!(config_version: 1)

      # Expiry hides suggestion content completely.
      suggestion = AiGradingSuggestion.find(shown["id"])
      suggestion.update!(content_expires_at: 1.minute.ago)
      get "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion", headers: @headers
      assert_response :ok
      assert_nil response.parsed_body["suggestion"]
      assert_equal "expired", response.parsed_body["hidden_reason"]
      suggestion.update!(content_expires_at: 90.days.from_now)

      # Suppression hides suggestion content completely.
      suggestion.update!(suppressed_at: Time.current, status: "suppressed")
      get "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion", headers: @headers
      assert_response :ok
      assert_nil response.parsed_body["suggestion"]
      assert_equal "suppressed", response.parsed_body["hidden_reason"]
      suggestion.update!(suppressed_at: nil, status: "ready")

      # Learner exclusion hides suggestion completely with 403.
      exclusion = AiLearnerExclusion.create!(school: @csg, user: @learner, feature_key: "grading", set_by_user: @owner, set_at: Time.current)
      get "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion", headers: @headers
      assert_response :forbidden
      assert_nil response.parsed_body["suggestion"]
      exclusion.destroy!
    end
  end

  test "dismiss marks suggestion dismissed, is idempotent on repeat, and rejects pending/failed suggestions" do
    as_user(@instructor, school: @csg) do
      digest = fetch_preview_digest(@submission)
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion",
        headers: @headers,
        params: { screened_payload_reviewed: true, screened_payload_digest: digest },
        as: :json
      assert_response :ok
      suggestion_id = response.parsed_body.dig("suggestion", "id")

      # Pending suggestion -> 409 Conflict, 0 events created.
      suggestion = AiGradingSuggestion.find(suggestion_id)
      suggestion.update!(status: "pending")
      assert_no_difference -> { AiGradingDecisionEvent.count } do
        post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion/dismiss",
          headers: @headers,
          params: { suggestion_id: suggestion_id },
          as: :json
      end
      assert_response :conflict
      assert_equal "suggestion_pending", response.parsed_body["code"]

      # Failed suggestion -> 422 Unprocessable Entity, 0 events created.
      suggestion.update!(status: "failed")
      assert_no_difference -> { AiGradingDecisionEvent.count } do
        post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion/dismiss",
          headers: @headers,
          params: { suggestion_id: suggestion_id },
          as: :json
      end
      assert_response :unprocessable_entity

      # Ready suggestion -> 200 OK, 1 decision event created.
      suggestion.update!(status: "ready")
      assert_difference -> { AiGradingDecisionEvent.count }, 1 do
        post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion/dismiss",
          headers: @headers,
          params: { suggestion_id: suggestion_id },
          as: :json
      end
      assert_response :ok
      assert_equal "dismissed", response.parsed_body.dig("suggestion", "status")
      first_event_id = response.parsed_body.dig("decision_event", "id")

      event = AiGradingDecisionEvent.order(:id).last
      assert_equal "dismissed", event.grade_disposition
      assert_equal "dismissed", event.feedback_disposition
      assert_equal suggestion_id, event.ai_grading_suggestion_id
      assert_not_includes event.metadata.to_json, "Juan Benavente"
      assert_not_includes event.metadata.to_json, "GET reads resources"

      # Repeat dismiss on already-dismissed suggestion -> idempotent 200 with existing event, 0 duplicates!
      assert_no_difference -> { AiGradingDecisionEvent.count } do
        post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion/dismiss",
          headers: @headers,
          params: { suggestion_id: suggestion_id },
          as: :json
      end
      assert_response :ok
      assert_equal "dismissed", response.parsed_body.dig("suggestion", "status")
      assert_equal first_event_id, response.parsed_body.dig("decision_event", "id")
    end
  end

  test "SubmissionsController#grade keeps non-attributed grading intact, records separate grade/feedback attribution atomically, and rejects stale/expired/blocked adoption without dropping manual grades" do
    as_user(@instructor, school: @csg) do
      digest = fetch_preview_digest(@submission)
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion",
        headers: @headers,
        params: { screened_payload_reviewed: true, screened_payload_digest: digest },
        as: :json
      assert_response :ok
      suggestion = AiGradingSuggestion.find(response.parsed_body.dig("suggestion", "id"))

      # 1. Invalid attribution disposition -> 422, grade NOT saved.
      patch "/api/v1/submissions/#{@submission.id}/grade",
        headers: @headers,
        params: {
          grade: "B",
          feedback: "Nice work.",
          base_submission_updated_at: @submission.reload.updated_at.iso8601(6),
          criterion_results: [
            { rubric_criterion_id: @crit_one.id, rating: "exceeds", feedback: "Good" },
            { rubric_criterion_id: @crit_two.id, rating: "meets", feedback: "Clear" }
          ],
          ai_grading_attribution: {
            suggestion_id: suggestion.id,
            grade_disposition: "bogus",
            feedback_disposition: "edited"
          }
        },
        as: :json
      assert_response :unprocessable_entity
      assert_nil @submission.reload.grade

      # 2. Fresh suggestion: separate grade_disposition (adopted) & feedback_disposition (edited)
      #    persisted atomically inside grade save + ordinary grade notification intent recorded!
      assert_difference -> { AiGradingDecisionEvent.count }, 1 do
        assert_difference -> { SubmissionGradeNotificationIntent.count }, 1 do
          patch "/api/v1/submissions/#{@submission.id}/grade",
            headers: @headers,
            params: {
              grade: "B",
              feedback: "Edited version of the feedback.",
              base_submission_updated_at: @submission.reload.updated_at.iso8601(6),
              criterion_results: [
                { rubric_criterion_id: @crit_one.id, rating: "exceeds", feedback: "Good" },
                { rubric_criterion_id: @crit_two.id, rating: "meets", feedback: "Clear" }
              ],
              ai_grading_attribution: {
                suggestion_id: suggestion.id,
                grade_disposition: "adopted",
                feedback_disposition: "edited"
              }
            },
            as: :json
        end
      end
      assert_response :ok
      assert_equal "B", @submission.reload.grade
      assert_equal "recorded", response.headers["X-AI-Grading-Attribution"]
      recorded_event = AiGradingDecisionEvent.order(:id).last
      assert_equal "adopted", recorded_event.grade_disposition
      assert_equal "edited", recorded_event.feedback_disposition
      assert_equal suggestion.id, recorded_event.ai_grading_suggestion_id

      # 3. Stale suggestion WITHOUT stale_confirmed: attribution rejected, manual grade STILL saved!
      @config.update!(config_version: 2)
      assert_no_difference -> { AiGradingDecisionEvent.count } do
        patch "/api/v1/submissions/#{@submission.id}/grade",
          headers: @headers,
          params: {
            grade: "A",
            feedback: "Manual override after config change.",
            base_submission_updated_at: @submission.reload.updated_at.iso8601(6),
            criterion_results: [
              { rubric_criterion_id: @crit_one.id, rating: "exceeds", feedback: "Great" },
              { rubric_criterion_id: @crit_two.id, rating: "exceeds", feedback: "Great" }
            ],
            ai_grading_attribution: {
              suggestion_id: suggestion.id,
              grade_disposition: "adopted",
              feedback_disposition: "adopted"
            }
          },
          as: :json
      end
      assert_response :ok
      assert_equal "A", @submission.reload.grade
      assert_equal "rejected", response.headers["X-AI-Grading-Attribution"]
      assert_equal "stale_confirmation_required", response.headers["X-AI-Grading-Attribution-Reason"]

      # 4. Stale suggestion WITH stale_confirmed: true records manual review WITHOUT crediting adopted/edited!
      assert_difference -> { AiGradingDecisionEvent.count }, 1 do
        patch "/api/v1/submissions/#{@submission.id}/grade",
          headers: @headers,
          params: {
            grade: "C",
            feedback: "Manual review confirmed despite stale suggestion.",
            base_submission_updated_at: @submission.reload.updated_at.iso8601(6),
            criterion_results: [
              { rubric_criterion_id: @crit_one.id, rating: "meets", feedback: "OK" },
              { rubric_criterion_id: @crit_two.id, rating: "developing", feedback: "Needs detail" }
            ],
            ai_grading_attribution: {
              suggestion_id: suggestion.id,
              grade_disposition: "adopted",
              feedback_disposition: "edited",
              stale_confirmed: true
            }
          },
          as: :json
      end
      assert_response :ok
      assert_equal "recorded_stale_manual_review", response.headers["X-AI-Grading-Attribution"]
      stale_event = AiGradingDecisionEvent.order(:id).last
      assert_equal "unused", stale_event.grade_disposition
      assert_equal "unused", stale_event.feedback_disposition
      assert_equal true, stale_event.metadata["stale"]
      assert_equal true, stale_event.metadata["stale_confirmed"]
      assert_equal false, stale_event.metadata["fresh_adoption_credited"]

      # 5. Expired suggestion: attribution rejected cleanly, manual grade STILL saved!
      @config.update!(config_version: 1)
      suggestion.update!(content_expires_at: 1.minute.ago)
      assert_no_difference -> { AiGradingDecisionEvent.count } do
        patch "/api/v1/submissions/#{@submission.id}/grade",
          headers: @headers,
          params: {
            grade: "B",
            feedback: "Graded manually after suggestion expired.",
            base_submission_updated_at: @submission.reload.updated_at.iso8601(6),
            criterion_results: [
              { rubric_criterion_id: @crit_one.id, rating: "meets", feedback: "Good" },
              { rubric_criterion_id: @crit_two.id, rating: "meets", feedback: "Good" }
            ],
            ai_grading_attribution: {
              suggestion_id: suggestion.id,
              grade_disposition: "adopted",
              feedback_disposition: "adopted"
            }
          },
          as: :json
      end
      assert_response :ok
      assert_equal "B", @submission.reload.grade
      assert_equal "rejected", response.headers["X-AI-Grading-Attribution"]
      assert_equal "suggestion_expired", response.headers["X-AI-Grading-Attribution-Reason"]

      # 6. Access-blocked (suppressed) suggestion: attribution rejected cleanly, manual grade STILL saved!
      suggestion.update!(content_expires_at: 90.days.from_now, suppressed_at: Time.current, status: "suppressed")
      assert_no_difference -> { AiGradingDecisionEvent.count } do
        patch "/api/v1/submissions/#{@submission.id}/grade",
          headers: @headers,
          params: {
            grade: "B",
            feedback: "Graded manually after suggestion suppressed.",
            base_submission_updated_at: @submission.reload.updated_at.iso8601(6),
            criterion_results: [
              { rubric_criterion_id: @crit_one.id, rating: "meets", feedback: "Good" },
              { rubric_criterion_id: @crit_two.id, rating: "meets", feedback: "Good" }
            ],
            ai_grading_attribution: {
              suggestion_id: suggestion.id,
              grade_disposition: "adopted",
              feedback_disposition: "adopted"
            }
          },
          as: :json
      end
      assert_response :ok
      assert_equal "rejected", response.headers["X-AI-Grading-Attribution"]
      assert_equal "suggestion_suppressed", response.headers["X-AI-Grading-Attribution-Reason"]

      # 7. Caller WITHOUT ai_grading_attribution gets exact existing response shape.
      patch "/api/v1/submissions/#{@submission.id}/grade",
        headers: @headers,
        params: {
          grade: "A",
          feedback: "Ordinary grade save.",
          base_submission_updated_at: @submission.reload.updated_at.iso8601(6),
          criterion_results: [
            { rubric_criterion_id: @crit_one.id, rating: "exceeds", feedback: "Great" },
            { rubric_criterion_id: @crit_two.id, rating: "exceeds", feedback: "Great" }
          ]
        },
        as: :json
      assert_response :ok
      assert_nil response.headers["X-AI-Grading-Attribution"]
      assert_equal "A", @submission.reload.grade
    end
  end

  test "minimized staff grading audit endpoint returns non-PII metadata only and enforces school boundary and admin auth" do
    as_user(@instructor, school: @csg) do
      digest = fetch_preview_digest(@submission)
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion",
        headers: @headers,
        params: { screened_payload_reviewed: true, screened_payload_digest: digest },
        as: :json
      assert_response :ok
      suggestion_id = response.parsed_body.dig("suggestion", "id")

      patch "/api/v1/submissions/#{@submission.id}/grade",
        headers: @headers,
        params: {
          grade: "B",
          feedback: "Great work on GET/POST.",
          base_submission_updated_at: @submission.reload.updated_at.iso8601(6),
          criterion_results: [
            { rubric_criterion_id: @crit_one.id, rating: "exceeds", feedback: "Good" },
            { rubric_criterion_id: @crit_two.id, rating: "meets", feedback: "Clear" }
          ],
          ai_grading_attribution: {
            suggestion_id: suggestion_id,
            grade_disposition: "adopted",
            feedback_disposition: "overridden"
          }
        },
        as: :json
      assert_response :ok
    end

    # Non-admin instructor, observer, learner cannot read audit events.
    [ @instructor, @observer, @learner ].each do |user|
      as_user(user, school: @csg) do
        get "/api/v1/ai_foundation/grading_audit_events", headers: @headers
        assert_response :forbidden
      end
    end

    # Cross-school admin sees zero CSG rows.
    as_user(@school_b_admin, school: @school_b) do
      get "/api/v1/ai_foundation/grading_audit_events", headers: @headers
      assert_response :ok
      assert_empty response.parsed_body["decision_events"]
      assert_empty response.parsed_body["suggestions"]
    end

    # CSG admin receives minimized decision events + suggestion/claim usage with ZERO PII, quotes, excerpts, or feedback!
    as_user(@csg_admin, school: @csg) do
      get "/api/v1/ai_foundation/grading_audit_events", headers: @headers
      assert_response :ok

      body = response.parsed_body
      assert_equal 1, body["decision_events"].size
      assert_equal 1, body["suggestions"].size

      event_json = body["decision_events"].first
      assert_equal "adopted", event_json["grade_disposition"]
      assert_equal "overridden", event_json["feedback_disposition"]

      sug_json = body["suggestions"].first
      assert_equal "ready", sug_json["status"]
      assert_equal "B", sug_json["recommended_grade"]
      assert_equal 450, sug_json.dig("claim_usage", "input_tokens")
      assert_equal 110, sug_json.dig("claim_usage", "output_tokens")
      assert_not sug_json.key?("evidence_segments")
      assert_not sug_json.key?("validated_claims")
      assert_not sug_json.key?("criterion_ratings")
      assert_not sug_json.key?("draft_feedback")
      assert_not sug_json.key?("attested_excerpt")
      assert_not sug_json["claim_usage"].key?("claim_token")

      raw = response.body
      assert_not_includes raw, "Juan Benavente"
      assert_not_includes raw, "juan.benavente@example.test"
      assert_not_includes raw, "GET reads resources safely"
      assert_not_includes raw, "Strong explanation of GET and POST"
      assert_not_includes raw, "SUPER_SECRET_SOLUTION_TEXT"
    end
  end

  test "link submission enforces excerpt attestation on create and requires attested_excerpt evidence for external_artifact criteria" do
    repo_submission = Submission.create!(
      user: @learner,
      enrollment: @enrollment,
      content_block: @repo_block,
      submission_type: :repo_url_submission,
      repo_url: "https://github.com/example/rest-api",
      notes: "I built the items controller and explained my REST choices."
    )
    excerpt = "def index\n  render json: Item.active\nend"

    repo_stub = StubClient.new do
      body = JSON.generate(
        criterion_ratings: [
          {
            criterion_id: @crit_one.id,
            rating: "meets",
            claims: [ { claim: "Renders active items", quotes: [ { segment_id: "attested_excerpt", quote: "render json: Item.active" } ] } ]
          },
          {
            criterion_id: @crit_two.id,
            rating: "meets",
            claims: [ { claim: "Explains REST choices", quotes: [ { segment_id: "reflection_notes", quote: "explained my REST choices." } ] } ]
          }
        ],
        draft_feedback_sentences: [
          {
            sentence: "Solid controller implementation.",
            criterion_id: @crit_one.id,
            quotes: [ { segment_id: "attested_excerpt", quote: "render json: Item.active" } ]
          }
        ]
      )
      Ai::AnthropicClient::Response.new(
        status: :ok,
        error_code: nil,
        http_status: 200,
        provider_request_id: "req_repo_1",
        model_id: Ai::AnthropicClient::MODEL_ID,
        content_text: body,
        usage: { input_tokens: 400, output_tokens: 90, cache_write_tokens: 0, cache_read_tokens: 0 },
        ambiguous: false,
        estimated_input_tokens: 450,
        serialized_bytesize: 1300,
        prompt_version: Ai::Grading::PromptBuilder::PROMPT_VERSION,
        teaching_guide_version: Ai::Grading::PromptBuilder::CSG_TEACHING_GUIDE_VERSION
      )
    end
    Ai::Grading::SuggestionGenerator.client_factory = -> { repo_stub }

    as_user(@instructor, school: @csg) do
      preview_digest = fetch_preview_digest(repo_submission, attested_excerpt: excerpt)

      # Unconfirmed excerpt -> 422, 0 calls.
      post "/api/v1/submissions/#{repo_submission.id}/ai_grading_suggestion",
        headers: @headers,
        params: {
          attested_excerpt: excerpt,
          attested_excerpt_confirmed: false,
          screened_payload_reviewed: true,
          screened_payload_digest: preview_digest
        },
        as: :json
      assert_response :unprocessable_entity
      assert_equal "excerpt_attestation_required", response.parsed_body["code"]
      assert_equal 0, repo_stub.call_count

      # Confirmed excerpt + matching digest -> 200 ready with grade B, 1 call.
      post "/api/v1/submissions/#{repo_submission.id}/ai_grading_suggestion",
        headers: @headers,
        params: {
          attested_excerpt: excerpt,
          attested_excerpt_confirmed: true,
          screened_payload_reviewed: true,
          screened_payload_digest: preview_digest
        },
        as: :json
      assert_response :ok
      assert_equal "ready", response.parsed_body["status"]
      assert_equal "B", response.parsed_body.dig("suggestion", "recommended_grade")
      assert_equal 1, repo_stub.call_count
    end
  end

  test "B2 filter_parameters includes attested_excerpt and ai_grading_attribution and filters their values" do
    filter_params = Rails.application.config.filter_parameters
    assert filter_params.any? { |entry| entry == :attested_excerpt || (entry.is_a?(Regexp) && entry.match?("attested_excerpt")) },
      "Expected Rails.application.config.filter_parameters to include :attested_excerpt"
    assert filter_params.any? { |entry| entry == :ai_grading_attribution || (entry.is_a?(Regexp) && entry.match?("ai_grading_attribution")) },
      "Expected Rails.application.config.filter_parameters to include :ai_grading_attribution"

    parameter_filter = ActiveSupport::ParameterFilter.new(filter_params)
    filtered = parameter_filter.filter(
      "attested_excerpt" => "def secret_student_code; end",
      "ai_grading_attribution" => { "suggestion_id" => 42, "grade_disposition" => "adopted" },
      "screened_payload_reviewed" => true
    )
    assert_equal "[FILTERED]", filtered["attested_excerpt"]
    assert_equal "[FILTERED]", filtered["ai_grading_attribution"]
    assert_equal true, filtered["screened_payload_reviewed"]
  end

  test "S4 DecisionAttributor server-verifies grade_disposition, feedback_disposition, and creditable statuses without dropping manual grades" do
    as_user(@instructor, school: @csg) do
      digest = fetch_preview_digest(@submission)
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion",
        headers: @headers,
        params: { screened_payload_reviewed: true, screened_payload_digest: digest },
        as: :json
      assert_response :ok
      suggestion = AiGradingSuggestion.find(response.parsed_body.dig("suggestion", "id"))
      assert_equal "B", suggestion.recommended_grade

      # 1. grade_disposition: "adopted" when saved_grade != recommended_grade -> rejected!
      assert_no_difference -> { AiGradingDecisionEvent.count } do
        patch "/api/v1/submissions/#{@submission.id}/grade",
          headers: @headers,
          params: grade_payload(grade: "A", suggestion_id: suggestion.id, grade_disposition: "adopted", feedback_disposition: "unused"),
          as: :json
      end
      assert_response :ok
      assert_equal "A", @submission.reload.grade
      assert_equal "rejected", response.headers["X-AI-Grading-Attribution"]
      assert_equal "grade_disposition_mismatch", response.headers["X-AI-Grading-Attribution-Reason"]

      # 2. grade_disposition: "overridden" when saved_grade == recommended_grade -> rejected!
      assert_no_difference -> { AiGradingDecisionEvent.count } do
        patch "/api/v1/submissions/#{@submission.id}/grade",
          headers: @headers,
          params: grade_payload(grade: "B", suggestion_id: suggestion.id, grade_disposition: "overridden", feedback_disposition: "unused"),
          as: :json
      end
      assert_response :ok
      assert_equal "rejected", response.headers["X-AI-Grading-Attribution"]
      assert_equal "grade_disposition_mismatch", response.headers["X-AI-Grading-Attribution-Reason"]

      # 3. Valid grade_disposition: "overridden" when saved_grade != recommended_grade -> recorded!
      assert_difference -> { AiGradingDecisionEvent.count }, 1 do
        patch "/api/v1/submissions/#{@submission.id}/grade",
          headers: @headers,
          params: grade_payload(grade: "A", suggestion_id: suggestion.id, grade_disposition: "overridden", feedback_disposition: "unused"),
          as: :json
      end
      assert_response :ok
      assert_equal "recorded", response.headers["X-AI-Grading-Attribution"]

      # 4. feedback_disposition in %w[adopted edited] when draft_feedback is blank -> rejected!
      suggestion.update!(draft_feedback: nil)
      %w[adopted edited].each do |disp|
        assert_no_difference -> { AiGradingDecisionEvent.count } do
          patch "/api/v1/submissions/#{@submission.id}/grade",
            headers: @headers,
            params: grade_payload(grade: "B", suggestion_id: suggestion.id, grade_disposition: "adopted", feedback_disposition: disp),
            as: :json
        end
        assert_response :ok
        assert_equal "rejected", response.headers["X-AI-Grading-Attribution"]
        assert_equal "no_draft_feedback", response.headers["X-AI-Grading-Attribution-Reason"]
      end
      suggestion.update!(draft_feedback: "Strong explanation of GET and POST.")

      # 5. grade_disposition: "overridden" when recommended_grade is blank (insufficient_evidence) -> rejected!
      suggestion.update!(status: "insufficient_evidence", recommended_grade: nil)
      assert_no_difference -> { AiGradingDecisionEvent.count } do
        patch "/api/v1/submissions/#{@submission.id}/grade",
          headers: @headers,
          params: grade_payload(grade: "B", suggestion_id: suggestion.id, grade_disposition: "overridden", feedback_disposition: "unused"),
          as: :json
      end
      assert_response :ok
      assert_equal "rejected", response.headers["X-AI-Grading-Attribution"]
      assert_equal "no_recommended_grade", response.headers["X-AI-Grading-Attribution-Reason"]

      # 5b. insufficient_evidence WITH draft_feedback present + grade_disposition: "unused" + feedback_disposition: "edited" -> recorded!
      assert_difference -> { AiGradingDecisionEvent.count }, 1 do
        patch "/api/v1/submissions/#{@submission.id}/grade",
          headers: @headers,
          params: grade_payload(grade: "B", suggestion_id: suggestion.id, grade_disposition: "unused", feedback_disposition: "edited"),
          as: :json
      end
      assert_response :ok
      assert_equal "recorded", response.headers["X-AI-Grading-Attribution"]

      # 6. Crediting adopted/edited on non-creditable statuses (failed, interrupted, pending, dismissed) -> rejected!
      suggestion.update!(recommended_grade: "B", draft_feedback: "Strong explanation of GET and POST.")
      %w[failed interrupted pending dismissed].each do |non_creditable_status|
        suggestion.update!(status: non_creditable_status)
        assert_no_difference -> { AiGradingDecisionEvent.count } do
          patch "/api/v1/submissions/#{@submission.id}/grade",
            headers: @headers,
            params: grade_payload(grade: "B", suggestion_id: suggestion.id, grade_disposition: "adopted", feedback_disposition: "edited"),
            as: :json
        end
        assert_response :ok
        assert_equal "rejected", response.headers["X-AI-Grading-Attribution"], "Expected rejected for status #{non_creditable_status}"
        assert_equal "suggestion_not_creditable", response.headers["X-AI-Grading-Attribution-Reason"]
      end
    end
  end

  test "S5 429 JSON response includes code, school-local resets_at, and throttle_scope and CORS exposes AI grading headers" do
    as_user(@instructor, school: @csg) do
      digest = fetch_preview_digest(@submission)

      # Budget exceeded -> 429 JSON body includes code and school-local resets_at.
      @budget.update!(monthly_limit_microdollars: 1_000)
      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion",
        headers: @headers.merge("Origin" => "http://localhost:5173"),
        params: { screened_payload_reviewed: true, screened_payload_digest: digest },
        as: :json
      assert_response :too_many_requests
      body = response.parsed_body
      assert_equal "budget_exceeded", body["code"]
      assert body["resets_at"].present?
      assert_equal response.headers["X-AI-Grading-Reset-At"], body["resets_at"]
      assert_equal "budget_exceeded", response.headers["X-AI-Grading-Reason"]
      assert body["retry_after"].to_i >= 1

      exposed = response.headers["Access-Control-Expose-Headers"].to_s
      %w[
        X-AI-Grading-Reason
        X-AI-Grading-Reset-At
        X-AI-Grading-Throttle-Scope
        X-AI-Grading-Attribution
        X-AI-Grading-Attribution-Reason
      ].each do |header_name|
        assert_includes exposed, header_name
      end

      # Rate limited (attempt_dispatch) -> 429 JSON body includes code, resets_at, and throttle_scope.
      @budget.update!(monthly_limit_microdollars: 25_000_000)
      timeout_stub = StubClient.new do
        Ai::AnthropicClient::Response.new(
          status: :error,
          error_code: :timeout,
          http_status: nil,
          provider_request_id: nil,
          model_id: Ai::AnthropicClient::MODEL_ID,
          content_text: nil,
          usage: nil,
          ambiguous: true,
          estimated_input_tokens: 400,
          serialized_bytesize: 1200,
          prompt_version: Ai::Grading::PromptBuilder::PROMPT_VERSION,
          teaching_guide_version: Ai::Grading::PromptBuilder::CSG_TEACHING_GUIDE_VERSION
        )
      end
      Ai::Grading::SuggestionGenerator.client_factory = -> { timeout_stub }

      3.times do
        post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion",
          headers: @headers,
          params: { screened_payload_reviewed: true, screened_payload_digest: digest },
          as: :json
        assert_response :service_unavailable
      end

      post "/api/v1/submissions/#{@submission.id}/ai_grading_suggestion",
        headers: @headers,
        params: { screened_payload_reviewed: true, screened_payload_digest: digest },
        as: :json
      assert_response :too_many_requests
      rl_body = response.parsed_body
      assert_equal "rate_limited", rl_body["code"]
      assert_equal "attempt_dispatch", rl_body["throttle_scope"]
      assert rl_body["resets_at"].present?
      assert_equal "attempt_dispatch", response.headers["X-AI-Grading-Throttle-Scope"]
    end
  end

  private

  def fetch_preview_digest(submission, attested_excerpt: nil)
    payload = attested_excerpt ? { attested_excerpt: attested_excerpt } : {}
    post "/api/v1/submissions/#{submission.id}/ai_grading_suggestion/preview",
      headers: @headers,
      params: payload,
      as: :json
    assert_response :ok
    response.parsed_body.fetch("screened_payload_digest")
  end

  def grade_payload(grade:, suggestion_id:, grade_disposition:, feedback_disposition:)
    ratings = case grade
    when "A" then [ "exceeds", "exceeds" ]
    when "B" then [ "exceeds", "meets" ]
    else [ "meets", "developing" ]
    end
    {
      grade: grade,
      feedback: "Instructor feedback for grade #{grade}.",
      base_submission_updated_at: @submission.reload.updated_at.iso8601(6),
      criterion_results: [
        { rubric_criterion_id: @crit_one.id, rating: ratings[0], feedback: "Note 1" },
        { rubric_criterion_id: @crit_two.id, rating: ratings[1], feedback: "Note 2" }
      ],
      ai_grading_attribution: {
        suggestion_id: suggestion_id,
        grade_disposition: grade_disposition,
        feedback_disposition: feedback_disposition
      }
    }
  end

  def as_user(user, school:, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
