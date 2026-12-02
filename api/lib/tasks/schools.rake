namespace :schools do
  desc "List missing school cohort workspaces (APPLY=1 creates them)"
  task backfill_cohort_workspaces: :environment do
    apply = ENV["APPLY"] == "1"
    count = 0
    Cohort.where.not(school_id: nil).where.missing(:workspace).find_each do |cohort|
      next if AppReviewIsolation.cohort?(cohort)

      Workspace.find_or_create_for_cohort!(cohort, context: cohort.school_id) if apply
      puts "#{apply ? 'Ensured' : 'Missing'} workspace for cohort #{cohort.id} (school #{cohort.school_id})"
      count += 1
    end
    puts "#{count} cohort workspace(s) #{apply ? 'processed' : 'missing (dry run)'}"
  end

  desc "Create the CSG school as school 1 (dry run unless APPLY=1 CONFIRM=csg-school-1; DRY_RUN=1 wins)"
  task bootstrap_csg: :environment do
    flags = %w[APPLY DRY_RUN].to_h do |name|
      value = ENV[name].to_s
      unless [ "", "0", "1" ].include?(value)
        puts JSON.generate(status: "refused", reason: "invalid_flag", detail: "#{name} must be empty, 0 or 1")
        abort "#{name} must be empty, 0 or 1; nothing written"
      end
      [ name, value == "1" ]
    end
    apply = flags["APPLY"] && !flags["DRY_RUN"]

    # Required on every apply, whatever RAILS_ENV says: a development shell can
    # still point DATABASE_URL at production.
    if apply && ENV["CONFIRM"] != CsgSchoolBootstrap::CONFIRMATION
      puts JSON.generate(status: "refused", reason: "confirmation_missing")
      abort "Applying needs Leon's approval and CONFIRM=#{CsgSchoolBootstrap::CONFIRMATION}; nothing written"
    end

    puts JSON.pretty_generate(CsgSchoolBootstrap.new(apply: apply).run)
  rescue CsgSchoolBootstrap::Refused => error
    puts JSON.generate(status: "refused", reason: error.reason, detail: error.message)
    abort "CSG school bootstrap refused; nothing written"
  end

  desc "Create the synthetic Actualize demo school on a local QA database (dry run unless APPLY=1 CONFIRM=synthetic-actualize-demo)"
  task seed_actualize_demo: :environment do
    apply = ENV["APPLY"] == "1" && ENV.fetch("DRY_RUN", "0") == "0"
    puts JSON.pretty_generate(DemoSchoolSeed.new(apply: apply, confirm: ENV["CONFIRM"]).run)
  rescue DemoSchoolSeed::Refused => error
    puts JSON.generate(status: "refused", reason: error.reason, detail: error.message)
    abort "Demo school seed refused; nothing written"
  end

  desc "Provision an inactive school (dry run unless APPLY=1 CONFIRM=provision-<slug>; DRY_RUN=1 wins)"
  task provision: :environment do
    puts JSON.pretty_generate(SchoolProvisioning.new(ENV).run)
  rescue SchoolProvisioning::Conflict => error
    puts JSON.generate(status: "refused", conflicts: [ error.message ])
    abort "School provisioning refused; nothing written"
  rescue SchoolProvisioning::Refused, ActiveRecord::RecordInvalid => error
    puts JSON.generate(status: "refused", detail: error.message)
    abort "School provisioning refused; nothing written"
  end

  desc "Report school activation readiness without making changes"
  task :readiness, [ :slug ] => :environment do |_, args|
    puts JSON.pretty_generate(slug: args[:slug], readiness: SchoolProvisioning.readiness(args[:slug]))
  rescue ActiveRecord::RecordNotFound
    abort "School not found"
  end

  desc "Configure CSG readiness brand fields and policy (dry run unless APPLY=1 DRY_RUN=0 CONFIRM=csg-readiness-write; ROLLBACK=1 CONFIRM=csg-readiness-rollback reverses)"
  task configure_csg_readiness: :environment do
    puts JSON.pretty_generate(CsgReadinessConfiguration.new(ENV).run)
  rescue CsgReadinessConfiguration::Refused => error
    payload = { status: "refused", reason: error.reason, detail: error.message }
    payload[:conflicts] = error.conflicts if error.conflicts&.any?
    puts JSON.generate(payload)
    abort "CSG readiness configuration refused; nothing written"
  rescue ActiveRecord::RecordInvalid => error
    puts JSON.generate(status: "refused", reason: "invalid_record", detail: error.message)
    abort "CSG readiness configuration refused; nothing written"
  end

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
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled => error
    abort "Settlement timed out (#{error.class}). The current batch rolled back. Rerun to continue."
  end
end
