namespace :study_helper_eval do
  desc "Run the study helper evaluation (realistic set and boundary cases) against a local database, with evaluation configuration only"
  task run: :environment do
    # The runner lives outside the app (eval/study_helper.rb); this task is
    # the only thing that loads it.
    require Rails.root.join("eval/study_helper").to_s

    report = StudyHelperEval::Runner.new.run
    puts JSON.pretty_generate(report.slice("run_id", "status", "stopped_because", "cost", "versions"))
  rescue StudyHelperEval::StartCheck::Refused, StudyHelperEval::Export::Invalid => e
    abort("Refused: #{e.message}")
  end
end
