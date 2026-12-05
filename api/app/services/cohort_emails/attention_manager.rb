module CohortEmails
  class AttentionManager
    INITIAL = %w[reapproval_required signer_needs_reassignment required_mail_held required_mail_failed required_mail_suppressed required_mail_uncertain].freeze
    TITLES = {
      initial_notified_at: "Cohort email needs attention",
      pre_cutoff_notified_at: "Cohort email is approaching its cutoff",
      at_cutoff_notified_at: "Cohort email reached its cutoff"
    }.freeze

    def initialize(school, clock: -> { Time.current })
      @school, @clock = school, clock
    end

    def call(max_items: 100, max_duration: 5.seconds)
      return 0 unless DeliveryAlerts.notify_admins?(@school)

      stop = Process.clock_gettime(Process::CLOCK_MONOTONIC) + max_duration
      now = @clock.call
      cutoff = "COALESCE(cohort_email_recipient_deliveries.resolved_cutoff_at, cohort_email_occurrences.expires_at)"
      start = <<~SQL.squish
        COALESCE((cohort_email_recipient_deliveries.dispatch_timing->>'first_eligible_utc_at')::timestamptz AT TIME ZONE 'UTC',
          cohort_email_occurrences.scheduled_at, cohort_email_attention_items.created_at)
      SQL
      early_cutoff = <<~SQL.squish
        cohort_email_attention_items.reason_code = 'required_mail_at_cutoff' AND
          COALESCE(cohort_email_recipient_deliveries.state = 'expired' AND
            cohort_email_recipient_deliveries.reason_code = 'no_eligible_tick', FALSE)
      SQL
      source = CohortEmailAttentionItem.open.where(school_id: @school.id).left_joins(:recipient_delivery, :occurrence)
        .select("cohort_email_attention_items.*, #{cutoff} AS cutoff, #{cutoff} - #{start} AS validity, (#{early_cutoff}) AS early_cutoff")
      candidates = CohortEmailAttentionItem.from(source, :cohort_email_attention_items).where(<<~SQL.squish, initial: INITIAL, now:)
        (initial_notified_at IS NULL AND reason_code IN (:initial))
        OR (pre_cutoff_notified_at IS NULL AND NOT early_cutoff AND cutoff > :now AND cutoff <= CAST(:now AS timestamp) + CASE
          WHEN validity < INTERVAL '24 hours'
          THEN LEAST(INTERVAL '6 hours', GREATEST(INTERVAL '0 hours', validity / 2))
          ELSE INTERVAL '24 hours' END)
        OR (at_cutoff_notified_at IS NULL AND (early_cutoff OR cutoff <= :now))
      SQL
      admin_ids = admins.pluck(:user_id)
      return 0 if admin_ids.empty?

      notified = 0
      candidates.order(Arel.sql("cutoff ASC NULLS LAST"), :id).limit(max_items).includes(:recipient_delivery).each do |item|
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= stop

        notified += notify(item, admin_ids)
      end
      notified
    end

    def self.private_skip?(delivery)
      delivery && (delivery.scrubbed? || delivery.recipient_user_id.nil? || delivery.state == "skipped" ||
        delivery.reason_code == "not_eligible_for_email" ||
        DataDeletionRequest.excluding_from_grade_exports.exists?(user_id: delivery.recipient_user_id))
    end

    def self.visible_scope(cohort)
      visible_in_school(cohort.school_id).where(cohort_id: cohort.id)
    end

    def self.visible_in_school(school_id)
      scope = CohortEmailAttentionItem.where(school_id:)
      hidden_deliveries = private_deliveries(school_id).select(:id)
      hidden_occurrences = private_only_occurrences(school_id).select(:id)
      visible = scope.where(recipient_delivery_id: nil).or(scope.where.not(recipient_delivery_id: hidden_deliveries))
      visible.where(occurrence_id: nil).or(visible.where.not(occurrence_id: hidden_occurrences))
    end

    def self.private_deliveries(school_id)
      deliveries = CohortEmailRecipientDelivery.where(school_id:)
      deliveries.where(scrubbed: true).or(deliveries.where(recipient_user_id: nil))
        .or(deliveries.where(state: "skipped")).or(deliveries.where(reason_code: "not_eligible_for_email"))
        .or(deliveries.where(recipient_user_id: DataDeletionRequest.excluding_from_grade_exports.select(:user_id)))
    end

    def self.private_only_occurrences(school_id)
      deliveries = CohortEmailRecipientDelivery.where(school_id:)
      public_deliveries = deliveries.where.not(id: private_deliveries(school_id).select(:id))
      CohortEmailOccurrence.where(school_id:, id: deliveries.select(:occurrence_id))
        .where.not(id: public_deliveries.select(:occurrence_id))
    end

    private

    def admins
      SchoolMembership.active.where(school_id: @school.id, role: "admin", user_id: User.not_archived.select(:id))
    end

    def notify(candidate, admin_ids)
      CohortEmailAttentionItem.transaction do
        recipient_id = candidate.recipient_delivery&.recipient_user_id
        ids = User.not_archived.where(id: [ *admin_ids, recipient_id ]).order(:id).lock("FOR SHARE").pluck(:id)
        eligible = admins.where(user_id: ids & admin_ids).order(:id).lock("FOR SHARE").pluck(:user_id)
        cohort = Cohort.where(school_id: @school.id).lock("FOR SHARE").find_by(id: candidate.cohort_id)
        next 0 unless cohort

        item = CohortEmailAttentionItem.open.where(school_id: @school.id, cohort_id: cohort.id)
          .lock("FOR NO KEY UPDATE SKIP LOCKED").find_by(id: candidate.id)
        next 0 unless item

        delivery = item.recipient_delivery
        next 0 if delivery && delivery.recipient_user_id != recipient_id

        now = @clock.call
        if self.class.private_skip?(delivery) ||
            (!delivery && item.occurrence_id && self.class.private_only_occurrences(item.school_id).exists?(item.occurrence_id))
          item.update!(resolved_at: now, resolution_code: "no_longer_applicable")
          next 0
        end
        next 0 if eligible.empty?

        due = due_stages(item, delivery, now)
        next 0 if due.empty?

        rows = eligible.map do |user_id|
          { school_id: @school.id, user_id:, notifiable_type: item.class.name, notifiable_id: item.id,
            notification_type: Notification.notification_types.fetch("system"), title: TITLES.fetch(due.last),
            path: "/admin/cohorts/#{cohort.id}?tab=communication#email-attention", read_at: nil, created_at: now, updated_at: now }
        end
        Notification.upsert_all(rows, unique_by: :index_notifications_unique_source_per_user,
          update_only: %i[title read_at created_at updated_at], record_timestamps: false)
        item.update!(due.index_with(now))
        due.length
      end
    end

    def due_stages(item, delivery, now)
      start = delivery&.dispatch_timing&.fetch("first_eligible_utc_at", nil)
      start = Time.iso8601(start) if start
      occurrence = item.occurrence
      cutoff = delivery&.resolved_cutoff_at || occurrence&.expires_at
      validity = cutoff - (start || occurrence&.scheduled_at || item.created_at) if cutoff
      lead = validity && validity < 24.hours ? [ 6.hours, [ validity / 2, 0 ].max ].min : 24.hours

      early_cutoff = item.reason_code == "required_mail_at_cutoff" && delivery&.state == "expired" &&
        delivery.reason_code == "no_eligible_tick"
      due = []
      due << :initial_notified_at if INITIAL.include?(item.reason_code)
      due << :pre_cutoff_notified_at if !early_cutoff && cutoff && now < cutoff && now >= cutoff - lead
      due << :at_cutoff_notified_at if early_cutoff || (cutoff && now >= cutoff)
      due.reject { |stage| item.public_send(stage) }
    end
  end
end
