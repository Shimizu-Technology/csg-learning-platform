namespace :school_mail do
  desc "Audit and reverse existing suppressions for one school and address"
  task unsuppress: :environment do
    school = School.find_by!(slug: ENV.fetch("MAIL_SCHOOL_SLUG"))
    count = SchoolMailSuppressionReversal.unsuppress!(
      school: school,
      address: ENV.fetch("MAIL_ADDRESS"),
      operator: ENV.fetch("MAIL_OPERATOR"),
      reason: ENV.fetch("MAIL_REASON")
    )
    puts "Reversed #{count} suppression event(s) for school #{school.slug}."
  end
end
