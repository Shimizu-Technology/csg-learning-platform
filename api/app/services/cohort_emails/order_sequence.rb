module CohortEmails
  module OrderSequence
    # The caller acquires its cohort row lock before requesting a value.
    def self.next_value
      Cohort.with_connection do |connection|
        raise ArgumentError, "Ordering values require a cohort transaction" unless connection.transaction_open?

        # nextval changes the sequence even though the SQL is a SELECT.
        connection.uncached do
          connection.select_value("SELECT nextval(pg_get_serial_sequence('cohort_email_order_sequences', 'id'))")
        end
      end
    end
  end
end
