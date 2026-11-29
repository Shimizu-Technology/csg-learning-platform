namespace :schools do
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
end
