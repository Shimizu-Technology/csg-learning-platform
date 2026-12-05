namespace :cohort_emails do
  namespace :recipient_keys do
    desc "Check whether cohort email history still references a recipient key generation"
    task :check_retirement, [ :generation ] => :environment do |_task, args|
      generation = args[:generation]
      unless generation && CohortEmails::RecipientKey::GENERATION.match?(generation)
        abort "Supply a recipient key generation (1–15 letters, digits, underscores or hyphens)."
      end

      tables_with_references = ApplicationRecord.transaction do
        connection = ApplicationRecord.connection
        connection.execute("SET LOCAL statement_timeout = '5s'")

        prefix = connection.quote("#{generation}:")
        matches = connection.select_one(<<~SQL)
          SELECT EXISTS (
            SELECT 1 FROM cohort_email_recipient_deliveries
            WHERE starts_with(recipient_key, #{prefix})
          ) AS deliveries,
          EXISTS (
            SELECT 1 FROM cohort_email_trigger_events
            WHERE starts_with(recipient_key, #{prefix}) OR starts_with(source_key, #{prefix})
          ) AS triggers
        SQL
        matches.values.count(true)
      end

      report = "Generation #{generation}, history tables with references: #{tables_with_references}."
      abort report if tables_with_references.positive?
      puts report
    rescue ActiveRecord::QueryCanceled
      abort "Generation #{generation}: retirement check timed out. Keep the generation configured."
    end
  end
end
