namespace :app_review_sandbox do
  guard = lambda do |confirmation|
    unless %w[APPLY DRY_RUN].all? { |flag| [ "", "0", "1" ].include?(ENV[flag].to_s) }
      abort "APPLY and DRY_RUN must be empty, 0 or 1"
    end
    next false if ENV["DRY_RUN"] == "1" || ENV["APPLY"] != "1"

    abort "Applying requires CONFIRM=#{confirmation}" unless ENV["CONFIRM"] == confirmation
    true
  end

  clerk_step = "Set REVIEWER_PASSWORD securely, then run APPLY=1 CONFIRM=app-review-sandbox bin/rails app_review_sandbox:clerk_user"
  run = lambda do |&action|
    action.call(AppReviewSandbox.new)
  rescue AppReviewSandbox::Refused => error
    abort "App review sandbox refused. #{error.message}"
  rescue ActiveRecord::ActiveRecordError => error
    abort "App review sandbox database operation failed (#{error.class})"
  end
  show_plan = lambda do |sandbox|
    puts JSON.pretty_generate(sandbox.plan.merge(clerk_step: clerk_step))
  end

  desc "Print planned sandbox writes and existing rows (read-only)"
  task plan: :environment do
    run.call { |sandbox| show_plan.call(sandbox) }
  end

  desc "Create the review sandbox with APPLY=1 CONFIRM=app-review-sandbox (otherwise plan)"
  task apply: :environment do
    run.call do |sandbox|
      if guard.call("app-review-sandbox")
        puts JSON.pretty_generate(sandbox.apply.merge(clerk_step: clerk_step))
      else
        show_plan.call(sandbox)
      end
    end
  end

  desc "Check the review sandbox and learner isolation (read-only)"
  task verify: :environment do
    run.call do |sandbox|
      checks = sandbox.verify
      checks.each { |label, passed| puts "#{passed ? 'PASS' : 'FAIL'} #{label}" }
      puts "STAFF VISIBILITY Admin Cohorts, curriculum library, Users, and the active-cohort instructor dashboard in admin scope."
      puts "STAFF COUNTS Sandbox roster and unfiltered CSG enrollment, user and cohort totals can include it. Other cohort rosters do not."
      abort "App review sandbox verification failed" unless checks.values.all?
    end
  end

  desc "Create and attach the reviewer's Clerk password account (separate opt-in)"
  task clerk_user: :environment do
    run.call do |sandbox|
      if guard.call("app-review-sandbox")
        puts "Clerk reviewer identity #{sandbox.provision_clerk(password: ENV['REVIEWER_PASSWORD'])}"
      else
        puts clerk_step
      end
    end
  end

  desc "Remove sandbox data and archive the reviewer with APPLY=1 CONFIRM=remove-app-review-sandbox"
  task remove: :environment do
    run.call do |sandbox|
      if guard.call("remove-app-review-sandbox")
        puts JSON.pretty_generate(sandbox.remove)
      else
        puts "No rows removed. Set APPLY=1 CONFIRM=remove-app-review-sandbox to remove the sandbox."
      end
    end
  end

  desc "Reserved for a later move to an activated non-CSG demo school"
  task :move_to_school, [ :slug ] => :environment do |_task, args|
    slug = args[:slug]
    unless slug.present? && slug != School::CSG_SLUG && SchoolContext.active_slugs.include?(slug) && School.exists?(slug: slug)
      abort "Move requires an activated non-CSG demo school"
    end

    abort "Move is a placeholder. A reviewed cross-school move is required before any rows can change."
  end
end

desc "Print the Apple App Review sandbox plan"
task app_review_sandbox: "app_review_sandbox:plan"
