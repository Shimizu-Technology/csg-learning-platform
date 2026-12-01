namespace :notifications do
  desc "Run daily unlocks using scheduled:tick locking and checkpoints"
  task send_daily_unlocks: :environment do
    task = ScheduledTick::TASKS.find { |entry| entry.name == "daily_unlocks" }
    abort "Daily unlock task failed" unless ScheduledTick.new(tasks: [ task ], dry_run: ScheduledTick.dry_run).call
  end
end

namespace :schools do
  desc "Settle NULL-school pending pushes (dry run by default)"
  task settle_legacy_pushes: :environment do
    flags = %w[APPLY DRY_RUN].to_h do |name|
      value = ENV[name].to_s
      abort "#{name} must be empty, 0 or 1" unless [ "", "0", "1" ].include?(value)

      [ name, value == "1" ]
    end
    apply = flags["APPLY"] && !flags["DRY_RUN"]
    if apply && ENV["CONFIRM"] != "settle-legacy-pushes"
      abort "Set CONFIRM=settle-legacy-pushes to apply after reviewing the dry run"
    end

    counts = LegacyPushSettlement.run(apply:)
    puts JSON.generate(mode: apply ? "apply" : "dry_run", total: counts.values.sum, outcomes: counts.sort.to_h)
  end
end
