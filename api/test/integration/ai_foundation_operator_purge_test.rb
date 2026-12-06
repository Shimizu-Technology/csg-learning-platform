require "test_helper"

class AiFoundationOperatorPurgeTest < ActionDispatch::IntegrationTest
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @csg = School.csg
    @school_b = School.create!(slug: "school-two-op-purge", name: "School Two Op Purge", time_zone: "America/Chicago")

    @owner = User.create!(clerk_id: "op_owner", email: "op-owner@example.test", role: :admin)
    @csg_admin = User.create!(clerk_id: "op_csg_admin", email: "op-csg-admin@example.test", role: :admin)
    @instructor = User.create!(clerk_id: "op_instructor", email: "op-instructor@example.test", role: :instructor)
    @observer = User.create!(clerk_id: "op_observer", email: "op-observer@example.test", role: :student)
    @student = User.create!(clerk_id: "op_student", email: "op-student@example.test", role: :student)
    @other_student = User.create!(clerk_id: "op_other_student", email: "op-other@example.test", role: :student)

    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@csg.slug},#{@school_b.slug}"
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    @csg.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @school_b.school_memberships.create!(user: @owner, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @csg_admin, role: :admin, state: :active)
    @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
    @csg.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @csg, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @csg.school_memberships.create!(user: @student, role: :student, state: :active)
    @school_b.school_memberships.create!(user: @student, role: :student, state: :active)
    @csg.school_memberships.create!(user: @other_student, role: :student, state: :active)

    @csg_curriculum = Curriculum.create!(name: "CSG Purge Cur", school_id: @csg.id)
    @csg_cohort = Cohort.create!(name: "CSG Purge Cohort", curriculum: @csg_curriculum, school_id: @csg.id, start_date: Date.current, status: :active)

    @b_curriculum = Curriculum.create!(name: "School B Purge Cur", school_id: @school_b.id)
    @b_cohort = Cohort.create!(name: "School B Purge Cohort", curriculum: @b_curriculum, school_id: @school_b.id, start_date: Date.current, status: :active)

    [ @csg, @school_b ].each do |school|
      AiFeatureApproval.create!(
        school: school,
        feature_key: "grading",
        status: "active",
        approval_reference: "OP-#{school.slug}",
        permitted_use: "Draft grading",
        policy_version: "v1.0",
        effective_on: Date.new(2026, 12, 1),
        disclosure_summary: "Approved disclosure."
      )
      AiFeatureBudget.create!(
        school: school,
        feature_key: "grading",
        monthly_limit_microdollars: 25_000_000
      )
    end

    Ai::OperatorPurger.reset_user_content_purgers!
  end

  teardown do
    Ai::OperatorPurger.reset_user_content_purgers!
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  test "school admin, instructor, observer, and student receive 403 on operator_purges" do
    [ @csg_admin, @instructor, @observer, @student ].each do |actor|
      as_user(actor, school: @csg) do
        post "/api/v1/ai_foundation/operator_purges", headers: @headers, params: { user_id: @student.id }, as: :json
        assert_response :forbidden, "Expected 403 for #{actor.email}"
      end
    end
  end

  test "platform owner purges target school records, preserves other school, keeps unsettled held_microdollars, and logs minimized audit" do
    now = Time.utc(2026, 12, 6, 12, 0, 0)
    purger_calls = []

    Ai::OperatorPurger.register_user_content_purger("grading") do |school_id:, user_id:, feature_key:|
      purger_calls << [ school_id, user_id, feature_key ]
      4
    end

    # Learner exclusions at CSG (both features) and at School B.
    csg_excl_grading = AiLearnerExclusion.create!(school: @csg, feature_key: "grading", user: @student, active: true, set_by_user: @instructor, set_at: now)
    csg_excl_helper = AiLearnerExclusion.create!(school: @csg, feature_key: "study_helper", user: @student, active: true, set_by_user: @instructor, set_at: now)
    school_b_excl = AiLearnerExclusion.create!(school: @school_b, feature_key: "grading", user: @student, active: true, set_by_user: @owner, set_at: now)
    other_student_excl = AiLearnerExclusion.create!(school: @csg, feature_key: "grading", user: @other_student, active: true, set_by_user: @student, cleared_by_user: @student, set_at: now)

    # Unsettled ambiguous_hold claim at CSG referencing @student -> MUST survive with held_microdollars intact and personal fields nulled!
    unsettled_res = Ai::SpendLedger.reserve_single!(
      school: @csg,
      feature_key: "grading",
      reserved_microdollars: 45_000,
      prompt_version: "v1",
      requester_user: @instructor,
      subject_user: @student,
      cohort: @csg_cohort,
      dedupe_key: "unsettled-student-key",
      fingerprint: "fp-unsettled-student",
      now: now
    )
    assert Ai::SpendLedger.authorize_transport!(claim: unsettled_res.claim, school: @csg, check_exclusion: false, now: now + 1).ok?
    assert Ai::SpendLedger.mark_ambiguous_hold!(claim: unsettled_res.claim, provider_request_id: "req_op_hold", now: now + 2).ok?

    # Finalized settled claim at CSG referencing @student -> scrubbed.
    settled_res = Ai::SpendLedger.reserve_single!(
      school: @csg,
      feature_key: "grading",
      reserved_microdollars: 25_000,
      prompt_version: "v1",
      requester_user: @instructor,
      subject_user: @student,
      cohort: @csg_cohort,
      dedupe_key: "settled-student-key",
      fingerprint: "fp-settled-student",
      now: now
    )
    assert Ai::SpendLedger.authorize_transport!(claim: settled_res.claim, school: @csg, check_exclusion: false, now: now + 1).ok?
    assert Ai::SpendLedger.settle!(claim: settled_res.claim, usage: { input_tokens: 500, output_tokens: 100 }, now: now + 2).ok?

    # Unsettled claim at School B referencing @student -> MUST remain untouched!
    school_b_res = Ai::SpendLedger.reserve_single!(
      school: @school_b,
      feature_key: "grading",
      reserved_microdollars: 20_000,
      prompt_version: "v1",
      requester_user: @owner,
      subject_user: @student,
      cohort: @b_cohort,
      dedupe_key: "school-b-key",
      fingerprint: "fp-school-b",
      now: now
    )
    assert school_b_res.ok?

    # Audit events at CSG and School B referencing @student.
    csg_audit = AiAuditEvent.create!(
      school: @csg,
      feature_key: "grading",
      event_type: "exclusion_set",
      actor_user: @instructor,
      subject_user: @student,
      cohort: @csg_cohort,
      payload_meta: {
        "exclusion_id" => csg_excl_grading.id,
        "action" => "set",
        "email" => @student.email,
        "learner_id" => @student.id,
        "nested" => { "full_name" => "Test Learner", "safe_flag" => true }
      },
      expires_at: now + 12.months,
      created_at: now
    )
    school_b_audit = AiAuditEvent.create!(
      school: @school_b,
      feature_key: "grading",
      event_type: "exclusion_set",
      actor_user: @owner,
      subject_user: @student,
      cohort: @b_cohort,
      payload_meta: { "exclusion_id" => school_b_excl.id },
      expires_at: now + 12.months,
      created_at: now
    )

    csg_ledger = AiSpendLedger.find_by!(school_id: @csg.id, feature_key: "grading", billing_month: unsettled_res.claim.billing_month)
    assert_equal 45_000, csg_ledger.held_microdollars

    as_user(@owner, school: @csg) do
      post "/api/v1/ai_foundation/operator_purges", headers: @headers, params: { user_id: @student.id }, as: :json
      assert_response :success

      body = response.parsed_body.fetch("purge")
      assert_equal @csg.id, body["school_id"]
      assert_equal Ai::Features::KEYS, body["feature_keys"]
      counts = body["counts"]
      assert_equal 4, counts["user_content_purged"]
      assert_equal 2, counts["exclusions_deleted"]
      assert_equal 1, counts["exclusion_staff_refs_cleared"]
      assert_equal 1, counts["unsettled_claims_scrubbed"]
      assert_equal 1, counts["finalized_claims_scrubbed"]
      assert_equal 1, counts["audit_events_scrubbed"]

      # Registered user-content purger was called scoped to CSG + @student.
      assert_equal [ [ @csg.id, @student.id, "grading" ] ], purger_calls

      # CSG exclusions deleted; School B exclusion preserved; other student's exclusion preserved with staff refs cleared.
      assert_not AiLearnerExclusion.exists?(csg_excl_grading.id)
      assert_not AiLearnerExclusion.exists?(csg_excl_helper.id)
      assert AiLearnerExclusion.exists?(school_b_excl.id)
      other_student_excl.reload
      assert other_student_excl.active?
      assert_nil other_student_excl.set_by_user_id
      assert_nil other_student_excl.cleared_by_user_id

      # Unsettled claim survived with financial hold intact, personal fields nulled.
      unsettled_claim = unsettled_res.claim.reload
      assert_equal "ambiguous_hold", unsettled_claim.status
      assert_equal 45_000, unsettled_claim.reserved_microdollars
      assert_equal "req_op_hold", unsettled_claim.provider_request_id
      assert_nil unsettled_claim.requester_user_id
      assert_nil unsettled_claim.subject_user_id
      assert_nil unsettled_claim.cohort_id
      assert_nil unsettled_claim.dedupe_key
      assert_nil unsettled_claim.fingerprint
      assert_equal 45_000, csg_ledger.reload.held_microdollars

      # Finalized claim scrubbed.
      settled_claim = settled_res.claim.reload
      assert_nil settled_claim.requester_user_id
      assert_nil settled_claim.subject_user_id
      assert_nil settled_claim.cohort_id
      assert_nil settled_claim.dedupe_key
      assert_nil settled_claim.fingerprint

      # School B claim untouched.
      b_claim = school_b_res.claim.reload
      assert_equal @student.id, b_claim.subject_user_id
      assert_equal "fp-school-b", b_claim.fingerprint

      # CSG audit event scrubbed; School B audit event untouched.
      csg_audit.reload
      assert_nil csg_audit.actor_user_id
      assert_nil csg_audit.subject_user_id
      assert_nil csg_audit.cohort_id
      assert_equal({ "exclusion_id" => csg_excl_grading.id, "action" => "set", "nested" => { "safe_flag" => true } }, csg_audit.payload_meta)

      school_b_audit.reload
      assert_equal @student.id, school_b_audit.subject_user_id

      # Minimized operator_purge audit event written with zero target user PII.
      purge_audit = AiAuditEvent.find(body["audit_event_id"])
      assert_equal "operator_purge", purge_audit.event_type
      assert_equal @csg.id, purge_audit.school_id
      assert_equal @owner.id, purge_audit.actor_user_id
      assert_nil purge_audit.subject_user_id
      assert_nil purge_audit.cohort_id
      assert_not purge_audit.payload_meta.to_json.include?(@student.email)
      assert_equal 2, purge_audit.payload_meta["exclusions_deleted"]
    end
  end

  test "rejects malformed, blank, non-scalar, and unknown feature_key with 422 without deleting or scrubbing any rows" do
    now = Time.utc(2026, 12, 6, 12, 0, 0)
    purger_called = false

    Ai::OperatorPurger.register_user_content_purger("grading") do |**|
      purger_called = true
      1
    end
    Ai::OperatorPurger.register_user_content_purger("study_helper") do |**|
      purger_called = true
      1
    end

    grading_excl = AiLearnerExclusion.create!(school: @csg, feature_key: "grading", user: @student, active: true, set_by_user: @instructor, set_at: now)
    helper_excl = AiLearnerExclusion.create!(school: @csg, feature_key: "study_helper", user: @student, active: true, set_by_user: @instructor, set_at: now)
    claim_res = Ai::SpendLedger.reserve_single!(
      school: @csg,
      feature_key: "grading",
      reserved_microdollars: 25_000,
      prompt_version: "v1",
      requester_user: @instructor,
      subject_user: @student,
      cohort: @csg_cohort,
      dedupe_key: "malformed-fk-claim",
      fingerprint: "fp-malformed-fk",
      now: now
    )
    assert claim_res.ok?
    audit = AiAuditEvent.create!(
      school: @csg,
      feature_key: "study_helper",
      event_type: "exclusion_set",
      actor_user: @instructor,
      subject_user: @student,
      cohort: @csg_cohort,
      payload_meta: { "email" => @student.email },
      expires_at: now + 12.months,
      created_at: now
    )

    as_user(@owner, school: @csg) do
      post "/api/v1/ai_foundation/operator_purges", headers: @headers, params: { user_id: "bad" }, as: :json
      assert_response :unprocessable_entity

      [
        [ "grading" ],
        { key: "grading" },
        "",
        "   ",
        "unknown"
      ].each do |bad_feature_key|
        assert_no_difference "AiAuditEvent.count" do
          post "/api/v1/ai_foundation/operator_purges",
            headers: @headers,
            params: { user_id: @student.id, feature_key: bad_feature_key },
            as: :json
          assert_response :unprocessable_entity, "Expected 422 for feature_key=#{bad_feature_key.inspect}"
          assert_equal({ "error" => "Invalid feature_key." }, response.parsed_body)
        end
      end
    end

    assert_not purger_called
    assert AiLearnerExclusion.exists?(grading_excl.id)
    assert AiLearnerExclusion.exists?(helper_excl.id)
    claim = claim_res.claim.reload
    assert_equal @student.id, claim.subject_user_id
    assert_equal "malformed-fk-claim", claim.dedupe_key
    assert_equal "fp-malformed-fk", claim.fingerprint
    audit.reload
    assert_equal @student.id, audit.subject_user_id
    assert_equal({ "email" => @student.email }, audit.payload_meta)
  end

  test "rejects numeric and boolean feature_key in JSON body with 422 without invoking Ai::OperatorPurger" do
    invoked = false
    original_new = Ai::OperatorPurger.method(:new)
    Ai::OperatorPurger.define_singleton_method(:new) do |*args, **kwargs, &block|
      invoked = true
      original_new.call(*args, **kwargs, &block)
    end

    as_user(@owner, school: @csg) do
      [ 123, true ].each do |non_string_feature_key|
        assert_no_difference "AiAuditEvent.count" do
          post "/api/v1/ai_foundation/operator_purges",
            headers: @headers,
            params: { user_id: @student.id, feature_key: non_string_feature_key },
            as: :json
          assert_response :unprocessable_entity, "Expected 422 for feature_key=#{non_string_feature_key.inspect}"
          assert_equal({ "error" => "Invalid feature_key." }, response.parsed_body)
        end
      end
    end

    assert_not invoked, "Ai::OperatorPurger should not be invoked for non-string feature_key"
  ensure
    Ai::OperatorPurger.define_singleton_method(:new, original_new) if original_new
  end

  test "clears reconciliation_note on scrubbed claims while preserving accounting amounts and timestamps" do
    now = Time.utc(2026, 12, 6, 12, 0, 0)
    reconciled_at = now + 5

    # Finalized reconciled claim with PII-bearing reconciliation_note.
    rec_res = Ai::SpendLedger.reserve_single!(
      school: @csg,
      feature_key: "grading",
      reserved_microdollars: 30_000,
      prompt_version: "v1",
      requester_user: @instructor,
      subject_user: @student,
      cohort: @csg_cohort,
      dedupe_key: "reconciled-note-key",
      fingerprint: "fp-reconciled-note",
      now: now
    )
    assert Ai::SpendLedger.authorize_transport!(claim: rec_res.claim, school: @csg, check_exclusion: false, now: now + 1).ok?
    assert Ai::SpendLedger.mark_ambiguous_hold!(claim: rec_res.claim, provider_request_id: "req_rec_note_1", now: now + 2).ok?
    rec = Ai::SpendLedger.reconcile!(
      claim: rec_res.claim,
      actor: @owner,
      actual_microdollars: 12_500,
      note: "Verified Anthropic Console bill for #{@student.email}",
      provider_request_id: "req_rec_note_1",
      now: reconciled_at
    )
    assert rec.ok?

    # Unsettled claim with a reconciliation_note populated.
    unsettled_res = Ai::SpendLedger.reserve_single!(
      school: @csg,
      feature_key: "grading",
      reserved_microdollars: 40_000,
      prompt_version: "v1",
      requester_user: @instructor,
      subject_user: @student,
      cohort: @csg_cohort,
      dedupe_key: "unsettled-note-key",
      fingerprint: "fp-unsettled-note",
      now: now
    )
    assert Ai::SpendLedger.authorize_transport!(claim: unsettled_res.claim, school: @csg, check_exclusion: false, now: now + 1).ok?
    assert Ai::SpendLedger.mark_ambiguous_hold!(claim: unsettled_res.claim, provider_request_id: "req_unsettled_note_1", now: now + 2).ok?
    unsettled_res.claim.update_columns(reconciliation_note: "Pending review for #{@student.email}")

    as_user(@owner, school: @csg) do
      post "/api/v1/ai_foundation/operator_purges",
        headers: @headers,
        params: { user_id: @student.id, feature_key: "grading" },
        as: :json
      assert_response :success
    end

    reconciled_claim = rec_res.claim.reload
    assert_nil reconciled_claim.reconciliation_note
    assert_nil reconciled_claim.requester_user_id
    assert_nil reconciled_claim.subject_user_id
    assert_nil reconciled_claim.cohort_id
    assert_nil reconciled_claim.dedupe_key
    assert_nil reconciled_claim.fingerprint
    assert_equal reconciled_at, reconciled_claim.reconciled_at
    assert_equal 12_500, reconciled_claim.settled_microdollars
    assert_equal 30_000, reconciled_claim.reserved_microdollars
    assert_equal "req_rec_note_1", reconciled_claim.provider_request_id

    unsettled_claim = unsettled_res.claim.reload
    assert_nil unsettled_claim.reconciliation_note
    assert_nil unsettled_claim.requester_user_id
    assert_nil unsettled_claim.subject_user_id
    assert_equal 40_000, unsettled_claim.reserved_microdollars
    assert_equal "req_unsettled_note_1", unsettled_claim.provider_request_id
  end

  private

  def as_user(user, school:, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
