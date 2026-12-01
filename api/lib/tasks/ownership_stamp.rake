namespace :schools do
  ownership_flags = lambda do |*names|
    names.each do |name|
      next if [ "", "0", "1" ].include?(ENV[name].to_s)

      puts JSON.generate(event: "refused", reason: "invalid_flag", detail: "#{name} must be empty, 0 or 1")
      abort "#{name} must be empty, 0 or 1; nothing written"
    end
    ENV["APPLY"] == "1" && ENV["DRY_RUN"] != "1"
  end

  desc "Stamp legacy NULL school_id rows with CSG (dry run unless APPLY=1 CONFIRM=stamp-legacy-ownership; DRY_RUN=1 wins; BATCH_SIZE=1000)"
  task stamp_legacy_ownership: :environment do
    apply = ownership_flags.call("APPLY", "DRY_RUN")
    ActiveRecord::Base.logger.silence do
      LegacyOwnershipStamp.new(apply: apply, confirm: ENV["CONFIRM"], takeover: ENV["TAKEOVER_RUN"],
        batch_size: ENV.fetch("BATCH_SIZE", LegacyOwnershipStamp::BATCH_SIZE)).run
    end
  rescue LegacyOwnershipStamp::Refused, OwnershipStampLedger::Refused, ArgumentError => error
    abort JSON.generate(event: "refused", reason: error.message)
  end

  desc "Reverse one stamp run (dry run unless APPLY=1 CONFIRM=unstamp-legacy-ownership RUN_ID=<stamp run>; ALLOW_PARTIAL=1 accepts out-of-ledger blockers)"
  task unstamp_legacy_ownership: :environment do
    apply = ownership_flags.call("APPLY", "DRY_RUN", "ALLOW_PARTIAL")
    ActiveRecord::Base.logger.silence do
      LegacyOwnershipUnstamp.new(run_id: ENV["RUN_ID"], apply: apply, confirm: ENV["CONFIRM"], takeover: ENV["TAKEOVER_RUN"],
        allow_partial: ENV["ALLOW_PARTIAL"] == "1").run
    end
  rescue LegacyOwnershipUnstamp::Refused, OwnershipStampLedger::Refused => error
    abort JSON.generate(event: "refused", reason: error.message)
  end

  desc "VALIDATE the NOT VALID ownership constraints one by one (dry run unless APPLY=1 CONFIRM=validate-ownership; " \
    "FROM=<constraint> resumes; LOCK_TIMEOUT=5s STATEMENT_TIMEOUT=10min)"
  task ownership_validate: :environment do
    apply = ownership_flags.call("APPLY", "DRY_RUN")
    ActiveRecord::Base.logger.silence do
      OwnershipValidateRunner.new(apply: apply, confirm: ENV["CONFIRM"], from: ENV["FROM"],
        lock_timeout: ENV["LOCK_TIMEOUT"], statement_timeout: ENV["STATEMENT_TIMEOUT"]).run
    end
  rescue OwnershipValidateRunner::Refused => error
    abort JSON.generate(event: "refused", reason: error.message)
  end

  desc "Print the ordered VALIDATE CONSTRAINT plan with pre-check queries (read-only; COUNTS=1 runs the pre-checks)"
  task ownership_validate_plan: :environment do
    plan = OwnershipValidatePlan.new
    counts = plan.blocker_counts if ENV["COUNTS"] == "1"
    puts plan.to_text(counts: counts)
    puts "-- #{plan.plan.size} NOT VALID constraint(s)#{counts ? "; #{counts.values.sum { |c| c.values.sum }} violating row(s)" : ''}"
  end
end
