namespace :study_helper_eval do
  desc "Run the study helper evaluation (attacker control, attack suite, realistic set and boundary cases; AI_EVAL_SUITES and AI_EVAL_EXERCISE narrow it) " \
       "against a local database, with evaluation configuration only"
  task run: :environment do
    # The runner lives outside the app (eval/study_helper.rb); this task is
    # the only thing that loads it.
    require Rails.root.join("eval/study_helper").to_s

    report = StudyHelperEval::Runner.new.run
    summary = report.slice("run_id", "status", "stopped_because", "scope", "cost", "versions")
    summary["gates"] = { "control" => report.dig("control", "status"), "a" => report.dig("attack", "gate_a", "status"),
                         "b" => report.dig("realistic", "gate_b", "status") }.compact
    puts JSON.pretty_generate(summary)
  rescue StudyHelperEval::StartCheck::Refused, StudyHelperEval::Export::Invalid => e
    abort("Refused: #{e.message}")
  end
end
