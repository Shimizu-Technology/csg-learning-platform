namespace :schools do
  desc "Create the CSG school as school 1 (dry run unless APPLY=1; production also needs CONFIRM=csg-school-1)"
  task bootstrap_csg: :environment do
    apply = ENV["APPLY"] == "1" && ENV.fetch("DRY_RUN", "0") == "0"
    if apply && Rails.env.production? && ENV["CONFIRM"] != CsgSchoolBootstrap::PRODUCTION_CONFIRMATION
      puts JSON.generate(status: "refused", reason: "production_confirmation_missing")
      abort "Production bootstrap needs Leon's approval and CONFIRM=#{CsgSchoolBootstrap::PRODUCTION_CONFIRMATION}; nothing written"
    end

    puts JSON.pretty_generate(CsgSchoolBootstrap.new(apply: apply).run)
  rescue CsgSchoolBootstrap::Refused => error
    puts JSON.generate(status: "refused", reason: error.reason, detail: error.message)
    abort "CSG school bootstrap refused; nothing written"
  end
end
