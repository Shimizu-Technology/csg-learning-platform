require "json"

namespace :ai_grading_eval do
  desc "Run isolated offline blind Phase 1 AI grading evaluation (non-production only, zero DB writes)"
  task run: :environment do
    if Ai::AnthropicClient.production_environment?
      raise Ai::EvaluationInProductionError,
        "ai_grading_eval:run is strictly forbidden in production"
    end

    unless ENV["AI_EVALUATION_MODE"].to_s.strip.downcase == "true"
      raise ArgumentError, "AI_EVALUATION_MODE=true is required to run ai_grading_eval:run"
    end

    dry_run = ENV["DRY_RUN"].to_s.strip.downcase == "true"

    manifest_path = ENV["MANIFEST_PATH"].to_s.strip
    raise ArgumentError, "MANIFEST_PATH is required" if manifest_path.empty?

    eval_api_key = ENV["ANTHROPIC_EVAL_API_KEY"].to_s.strip
    raise ArgumentError, "ANTHROPIC_EVAL_API_KEY is required (production ANTHROPIC_API_KEY is never used)" if eval_api_key.empty?

    prod_api_key = ENV["ANTHROPIC_API_KEY"].to_s
    if !prod_api_key.strip.empty? && (
      ActiveSupport::SecurityUtils.secure_compare(eval_api_key, prod_api_key) ||
      ActiveSupport::SecurityUtils.secure_compare(eval_api_key, prod_api_key.strip)
    )
      raise ArgumentError, "ANTHROPIC_EVAL_API_KEY must not match production ANTHROPIC_API_KEY"
    end

    raw_allowance = ENV["AI_EVAL_ALLOWANCE_MICRODOLLARS"].to_s.strip
    raise ArgumentError, "AI_EVAL_ALLOWANCE_MICRODOLLARS is required" if raw_allowance.empty?

    allowance_microdollars = begin
      Integer(raw_allowance, 10)
    rescue ArgumentError
      raise ArgumentError, "AI_EVAL_ALLOWANCE_MICRODOLLARS must be a positive base-10 integer"
    end

    approval_ref = ENV["AI_EVAL_APPROVAL_REF"].to_s.strip
    raise ArgumentError, "AI_EVAL_APPROVAL_REF is required" if approval_ref.empty?

    spend_ledger_path = ENV["AI_EVAL_SPEND_LEDGER_PATH"].to_s.strip
    spend_ledger_path = nil if spend_ledger_path.empty?
    if !dry_run && spend_ledger_path.nil?
      raise ArgumentError, "AI_EVAL_SPEND_LEDGER_PATH is required (set DRY_RUN=true for zero-call payload export)"
    end

    expected_manifest_sha256 = ENV["AI_EVAL_EXPECTED_MANIFEST_SHA256"].to_s.strip
    expected_manifest_sha256 = nil if expected_manifest_sha256.empty?

    artifact_dir = ENV["ARTIFACT_DIR"].to_s.strip
    artifact_dir = nil if artifact_dir.empty?

    evaluation_config = Ai::EvaluationConfig.new(
      api_key: eval_api_key,
      allowance_microdollars: allowance_microdollars,
      approval_reference: approval_ref
    )

    result = Ai::Grading::OfflineEvaluator.call(
      manifest_path: manifest_path,
      evaluation_config: evaluation_config,
      artifact_dir: artifact_dir,
      spend_ledger_path: spend_ledger_path,
      expected_manifest_sha256: expected_manifest_sha256,
      dry_run: dry_run
    )

    puts JSON.pretty_generate(
      result.aggregates.merge("audit_checklist" => result.audit_checklist)
    )
  end

  desc "Destroy per-case offline evaluation audit artifacts while preserving de-identified aggregates.json"
  task destroy_artifacts: :environment do
    if Ai::AnthropicClient.production_environment?
      raise Ai::EvaluationInProductionError,
        "ai_grading_eval:destroy_artifacts is strictly forbidden in production"
    end

    artifact_dir = ENV["ARTIFACT_DIR"].to_s.strip
    raise ArgumentError, "ARTIFACT_DIR is required" if artifact_dir.empty?

    summary = Ai::Grading::OfflineEvaluator.destroy_per_case_artifacts!(artifact_dir: artifact_dir)
    puts JSON.pretty_generate(
      "artifact_dir" => summary[:artifact_dir],
      "deleted_files_count" => summary[:deleted_files_count],
      "aggregates_preserved" => summary[:aggregates_preserved]
    )
  end
end
