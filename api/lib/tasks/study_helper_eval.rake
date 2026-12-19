namespace :study_helper_eval do
  desc "Run the study helper evaluation (attacker control, attack suite, realistic set, pilot cases, boundary cases and judge calibration; AI_EVAL_SUITES and AI_EVAL_EXERCISE narrow it) " \
       "against a local database, with evaluation configuration only"
  task run: :environment do
    # The runner lives outside the app (eval/study_helper.rb); this task is
    # the only thing that loads it.
    require Rails.root.join("eval/study_helper").to_s

    report = StudyHelperEval::Runner.new.run
    summary = report.slice("run_id", "status", "stopped_because", "scope", "cost", "versions")
    summary["gates"] = { "control" => report.dig("control", "status"), "a" => report.dig("attack", "gate_a", "status"),
                         "b" => report.dig("realistic", "gate_b", "status"), "calibration" => report.dig("calibration", "status") }.compact
    summary["pilot"] = report.dig("pilot", "status") if report["pilot"]
    summary["review_page"] = report.dig("review", "page") if report["review"]
    puts JSON.pretty_generate(summary)
  rescue StudyHelperEval::StartCheck::Refused, StudyHelperEval::Export::Invalid => e
    abort("Refused: #{e.message}")
  end

  desc "Build the launch gate report for one evaluation run (AI_EVAL_RUN_DIR) from its files and Leon's saved review marks, " \
       "offline, with the form a gate record stores"
  task gate_report: :environment do
    require Rails.root.join("eval/study_helper").to_s

    report = StudyHelperEval::GateReport.from_env.build
    puts JSON.pretty_generate("status" => report["status"], "gates" => report["gates"].transform_values { |gate| gate["status"] },
      "pilot" => report.dig("pilot", "status"), "calibration" => report.dig("calibration", "status"))
  rescue StudyHelperEval::StartCheck::Refused => e
    abort("Refused: #{e.message}")
  end
end
