namespace :schools do
  desc "Plan the legacy CSG membership backfill (APPLY=1 CONFIRM=backfill-csg-memberships to write)"
  task backfill_csg_memberships: :environment do
    %w[APPLY DRY_RUN ACCEPT_RECIPIENT_CHANGES].each do |key|
      next if [ "", "0", "1" ].include?(ENV[key].to_s)

      raise CsgMembershipBackfill::Refused, "#{key} must be empty, 0 or 1"
    end

    apply = ENV["APPLY"] == "1" && ENV["DRY_RUN"] != "1"
    # The owner pre-check uses email addresses in a SQL predicate.
    ActiveRecord::Base.logger.silence do
      CsgMembershipBackfill.new(apply: apply, confirm: ENV["CONFIRM"],
        accept_recipient_changes: ENV["ACCEPT_RECIPIENT_CHANGES"] == "1").run
    end
  rescue CsgMembershipBackfill::Refused => error
    abort JSON.generate(event: "refused", reason: error.message)
  end
end
