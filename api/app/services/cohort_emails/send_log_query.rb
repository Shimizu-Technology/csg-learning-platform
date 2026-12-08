module CohortEmails
  class SendLogQuery
    DEFAULT_LIMIT = 25
    MAX_LIMIT = 50
    FEEDBACK_LABELS = { 1 => "bounced", 2 => "complained" }.freeze
    CURSOR_PURPOSE = "cohort-email-history".freeze
    # The editor's names for a variant's progress condition.
    VARIANT_LABELS = { "started" => "Already started", "not_started" => "Hasn’t started" }.freeze

    class InvalidPage < StandardError; end

    OUTCOME_REASONS = {
      "planned" => "Waiting for the planned send window.",
      "held" => "Sending is temporarily on hold.",
      "review_required" => "The schedule needs review before this email can go out.",
      "authorized" => "The send attempt is in progress.",
      "retryable_uncertain" => "Acceptance is unconfirmed. A retry may still be possible.",
      "accepted" => "The email provider accepted the message for delivery.",
      "skipped" => "This email was skipped.",
      "failed" => "The send attempt did not receive provider acceptance.",
      "uncertain" => "Acceptance could not be confirmed. Automatic retries have stopped.",
      "cancelled" => "This email was cancelled.",
      "expired" => "The send deadline passed."
    }.freeze

    REASONS = {
      "not_eligible_for_email" => "Not eligible for email",
      "school_disabled" => "The school turned off cohort email.",
      "cohort_archived" => "The cohort was archived.",
      "resolved_separately" => "An admin handled this email separately.",
      "optional_opt_out" => "The recipient opted out of optional cohort email.",
      "suppressed" => "The address is blocked by email delivery protections.",
      "budget_exceeded" => "The school reached its email sending limit.",
      "missing_required_field" => "Information needed to prepare this email was missing.",
      "progress_unavailable" => "Learner progress could not be read for this email.",
      "signer_needs_reassignment" => "Signer needs reassignment",
      "reapproval_required" => "The schedule needs approval again.",
      "no_eligible_tick" => "No eligible send window was available before the deadline.",
      "cutoff_expired" => "The send deadline passed.",
      "cutoff_expired_after_attempt" => "The send deadline passed after an attempt.",
      "replay_deadline_expired" => "The retry deadline passed.",
      "provider_rejected" => "The email provider rejected the send.",
      "idempotency_payload_mismatch" => "The provider reported a request conflict. Acceptance is unconfirmed and retries have stopped.",
      "timeout_quarantined" => "Acceptance is unconfirmed and retries have stopped.",
      "reapproval_after_ambiguous_attempt" => "The schedule changed before acceptance could be confirmed. Retries have stopped.",
      "schedule_entry_removed" => "The schedule entry was removed.",
      "schedule_entry_invalid" => "The schedule entry needs review.",
      "update_archived" => "The Update was archived or its email was turned off."
    }.merge(SchoolSendHold::REASON_LABELS.transform_values { |label| "#{label.capitalize}." }).freeze

    def initialize(cohort, limit: nil, cursor: nil)
      @cohort = cohort
      @limit = limit.nil? ? DEFAULT_LIMIT : [ positive_integer(limit), MAX_LIMIT ].min
      @cursor = cursor
    end

    def call
      scope = CohortEmailRecipientDelivery
        .joins(:occurrence)
        .where(school_id: @cohort.school_id, occurrence: { school_id: @cohort.school_id, cohort_id: @cohort.id })
        .joins(<<~SQL.squish)
          LEFT JOIN users AS history_recipients
            ON history_recipients.id = cohort_email_recipient_deliveries.recipient_user_id
            AND NOT cohort_email_recipient_deliveries.scrubbed
        SQL
        .select(<<~SQL.squish)
          cohort_email_recipient_deliveries.id, cohort_email_recipient_deliveries.state,
          cohort_email_recipient_deliveries.provider_id, cohort_email_recipient_deliveries.scrubbed, cohort_email_recipient_deliveries.variant_key,
          cohort_email_recipient_deliveries.dispatch_timing, cohort_email_recipient_deliveries.first_attempted_at,
          cohort_email_recipient_deliveries.settled_at, cohort_email_recipient_deliveries.reason_code,
          CASE WHEN NOT cohort_email_recipient_deliveries.scrubbed THEN occurrence.template_key END AS history_template_key,
          CASE WHEN NOT cohort_email_recipient_deliveries.scrubbed THEN occurrence.occurrence_key END AS history_occurrence_key,
          CASE WHEN NOT cohort_email_recipient_deliveries.scrubbed THEN occurrence.source_kind END AS history_source_kind,
          CASE WHEN NOT cohort_email_recipient_deliveries.scrubbed THEN occurrence.message_snapshot ->> 'name' END AS history_email_name,
          CASE WHEN NOT cohort_email_recipient_deliveries.scrubbed AND cohort_email_recipient_deliveries.variant_key IS NOT NULL
            THEN occurrence.message_snapshot #> '{rules,variants}' END AS history_variants,
          history_recipients.first_name AS history_first_name, history_recipients.last_name AS history_last_name,
          history_recipients.email AS history_email
        SQL
      scope = scope.where(CohortEmailRecipientDelivery.arel_table[:id].lt(cursor_id)) if @cursor
      rows = scope.order(id: :desc).limit(@limit + 1).to_a
      has_more = rows.size > @limit
      rows.pop if has_more
      feedback = provider_feedback(rows)
      { deliveries: rows.map { |row| project(row, feedback) }, next_cursor: (encode_cursor(rows.last.id) if has_more) }
    end

    private

    def provider_feedback(rows)
      ids = rows.filter_map { |row| row.provider_id if !row.scrubbed? && row.state == "accepted" }.uniq
      return {} if ids.empty?

      events = ResendMailEvent.arel_table
      attributed = [ SchoolMailDelivery, PendingSchoolMailAcceptance ].map do |model|
        mails = model.arel_table
        model.where(school_id: @cohort.school_id)
          .where(mails[:provider_id].eq(events[:provider_id]).and(mails[:recipient_digest].eq(events[:recipient_digest])))
          .arel.exists
      end
      ResendMailEvent.where(provider_id: ids, kind: %w[email.bounced email.complained])
        .where(attributed.reduce(:or)).group(:provider_id)
        .pluck(:provider_id, Arel.sql("MAX(CASE WHEN kind = 'email.complained' THEN 2 ELSE 1 END)")).to_h
    end

    def project(row, feedback)
      # Anonymous history carries no recipient details or occurrence metadata.
      return { scrubbed: true, state: row.state } if row.scrubbed?

      {
        scrubbed: false, state: row.state,
        recipient: ({ name: [ row.history_first_name, row.history_last_name ].compact_blank.join(" "),
          email: row.history_email } if row.history_email),
        template_key: row.history_template_key, occurrence_key: row.history_occurrence_key,
        email_name: row.history_email_name.presence, source_kind: row.history_source_kind,
        variant_key: row.variant_key, variant_label: variant_label(row), scheduled_at: row.dispatch_timing["first_eligible_utc_at"],
        attempted_at: row.first_attempted_at, settled_at: row.settled_at,
        accepted_at: (row.settled_at if row.state == "accepted"),
        provider_feedback: FEEDBACK_LABELS[feedback[row.provider_id]],
        reason_label: reason_label(row)
      }
    end

    # The approved copy's variants name the progress condition each key stands for.
    def variant_label(row)
      return unless row.variant_key

      variants = row.history_variants
      variants = JSON.parse(variants) if variants.is_a?(String)
      variant = Array(variants).find { |item| item.is_a?(Hash) && item["key"] == row.variant_key }
      VARIANT_LABELS[variant&.fetch("progress_filter", nil)]
    end

    def reason_label(row)
      if row.reason_code == "reapproval_required" && row.state.in?(%w[failed uncertain])
        return "The schedule changed and automatic retries stopped."
      end

      REASONS.fetch(row.reason_code) { OUTCOME_REASONS.fetch(row.state) }
    end

    def positive_integer(value)
      return value.to_i if value.is_a?(String) && value.match?(/\A[1-9][0-9]{0,9}\z/)

      raise InvalidPage, "Choose a positive page size."
    end

    def cursor_id
      raise InvalidPage, "Invalid history cursor." unless @cursor.is_a?(String) && @cursor.bytesize <= 512

      id = encryptor.decrypt_and_verify(@cursor, purpose: cursor_scope)
      return id if id.is_a?(Integer) && id.positive?

      raise InvalidPage, "Invalid history cursor."
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      raise InvalidPage, "Invalid history cursor."
    end

    def encode_cursor(id)
      encryptor.encrypt_and_sign(id, purpose: cursor_scope)
    end

    def cursor_scope
      "#{CURSOR_PURPOSE}:#{@cohort.school_id}:#{@cohort.id}"
    end

    def encryptor
      @encryptor ||= begin
        cipher = "aes-256-gcm"
        key = Rails.application.key_generator.generate_key(CURSOR_PURPOSE, ActiveSupport::MessageEncryptor.key_len(cipher))
        ActiveSupport::MessageEncryptor.new(key, cipher:, serializer: :json)
      end
    end
  end
end
