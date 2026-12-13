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
      items = candidate_scope(now).order(Arel.sql("cutoff ASC NULLS LAST"), :id).limit(max_items).to_a
      return 0 if items.empty?

      admin_ids = admins.pluck(:user_id)
      return 0 if admin_ids.empty?

      notified = 0
      items.each do |item|
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= stop

        notified += notify(item, admin_ids)
      end
      notified
    end

    def preview_count(max_items: 100)
      return 0 unless DeliveryAlerts.notify_admins?(@school)

      candidate_scope(@clock.call).limit(max_items).count
    end

    def self.signer_review_ineligible_hidden?(delivery)
      delivery.dispatch_timing.is_a?(Hash) && delivery.dispatch_timing["signer_review_ineligible"] == true
    end

    def self.private_skip?(delivery)
      delivery && (delivery.scrubbed? || delivery.recipient_user_id.nil? || delivery.state == "skipped" ||
        delivery.reason_code == "not_eligible_for_email" ||
        signer_review_ineligible_hidden?(delivery) ||
        DataDeletionRequest.excluding_from_grade_exports.exists?(user_id: delivery.recipient_user_id))
    end

    def self.visible_scope(cohort)
      visible_in_school(cohort.school_id).where(cohort_id: cohort.id)
    end

    def self.visible_in_school(school_id)
      scope = CohortEmailAttentionItem.where(school_id:)
      hidden_delivery_ids = hidden_deliveries(school_id).select(:id)
      hidden_occurrences = private_only_occurrences(school_id).select(:id)
      visible = scope.where(recipient_delivery_id: nil).or(scope.where.not(recipient_delivery_id: hidden_delivery_ids))
      visible.where(occurrence_id: nil).or(visible.where.not(occurrence_id: hidden_occurrences))
    end

    # Deliveries whose named attention items (open or resolved history) must be
    # hidden from admins, including recoverable nonterminal signer-review rows
    # whose recipient is currently ineligible.
    def self.hidden_deliveries(school_id)
      private_deliveries(school_id).or(
        CohortEmailRecipientDelivery.where(school_id:)
          .where("cohort_email_recipient_deliveries.dispatch_timing ->> 'signer_review_ineligible' = 'true'")
      )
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

    def candidate_scope(now)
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
        .select(
          "cohort_email_attention_items.*",
          "cohort_email_recipient_deliveries.recipient_user_id AS candidate_recipient_user_id",
          "#{cutoff} AS cutoff",
          "#{cutoff} - #{start} AS validity",
          "(#{early_cutoff}) AS early_cutoff"
        )
      CohortEmailAttentionItem.from(source, :cohort_email_attention_items).where(<<~SQL.squish, initial: INITIAL, now:)
        (initial_notified_at IS NULL AND reason_code IN (:initial))
        OR (pre_cutoff_notified_at IS NULL AND NOT early_cutoff AND cutoff > :now AND cutoff <= CAST(:now AS timestamp) + CASE
          WHEN validity < INTERVAL '24 hours'
          THEN LEAST(INTERVAL '6 hours', GREATEST(INTERVAL '0 hours', validity / 2))
          ELSE INTERVAL '24 hours' END)
        OR (at_cutoff_notified_at IS NULL AND (early_cutoff OR cutoff <= :now))
      SQL
    end

    def admins
      SchoolMembership.active.where(school_id: @school.id, role: "admin", user_id: User.not_archived.select(:id))
    end

    def notify(candidate, admin_ids)
      CohortEmailAttentionItem.transaction do
        recipient_id = candidate.has_attribute?(:candidate_recipient_user_id) ? candidate[:candidate_recipient_user_id] : candidate.recipient_delivery&.recipient_user_id
        # Lock L4 (users) -> L5 (admin memberships) -> L6 (cohort) in strict order in one query.
        user_ids = [ *admin_ids, recipient_id ].compact.uniq.sort
        lock_binds = { user_ids:, admin_ids:, school_id: @school.id, cohort_id: candidate.cohort_id }
        lock_sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, lock_binds ])
          WITH locked_users AS MATERIALIZED (
            SELECT id FROM users
            WHERE id IN (:user_ids) AND archived_at IS NULL
            ORDER BY id ASC
            FOR SHARE
          ),
          locked_admins AS MATERIALIZED (
            SELECT sm.user_id FROM school_memberships sm
            WHERE sm.school_id = :school_id
              AND sm.state = 'active'
              AND sm.role = 'admin'
              AND sm.user_id IN (:admin_ids)
              AND sm.user_id IN (SELECT id FROM locked_users)
            ORDER BY sm.id ASC
            FOR SHARE OF sm
          ),
          locked_cohort AS MATERIALIZED (
            SELECT id FROM cohorts
            WHERE school_id = :school_id AND id = :cohort_id
              AND (SELECT COUNT(*) FROM locked_admins) >= 0
            FOR SHARE
          )
          SELECT lc.id AS cohort_id, la.user_id AS admin_user_id
          FROM locked_cohort lc
          LEFT JOIN locked_admins la ON TRUE
        SQL
        lock_rows = CohortEmailAttentionItem.connection.select_rows(lock_sql, "CohortEmailAttention Lock")
        next 0 if lock_rows.empty?

        eligible = lock_rows.filter_map(&:last)

        excluded_statuses = DataDeletionRequest.statuses.values_at("pending", "processing", "completed")
        item_binds = { school_id: @school.id, cohort_id: candidate.cohort_id, id: candidate.id, excluded_statuses: }
        item_sql = ApplicationRecord.sanitize_sql_array([ <<~SQL.squish, item_binds ])
          SELECT cohort_email_attention_items.*,
            d.id AS delivery_id,
            d.scrubbed AS delivery_scrubbed,
            d.recipient_user_id AS delivery_recipient_user_id,
            d.state AS delivery_state,
            d.reason_code AS delivery_reason_code,
            d.resolved_cutoff_at AS delivery_resolved_cutoff_at,
            d.dispatch_timing AS delivery_dispatch_timing,
            o.expires_at AS occurrence_expires_at,
            o.scheduled_at AS occurrence_scheduled_at,
            o.template_key AS occurrence_template_key,
            o.source_kind AS occurrence_source_kind,
            o.schedule_revision_id AS occurrence_schedule_revision_id,
            CASE WHEN d.recipient_user_id IS NOT NULL THEN EXISTS (
              SELECT 1 FROM data_deletion_requests ddr
              WHERE ddr.status IN (:excluded_statuses) AND ddr.user_id = d.recipient_user_id
            ) ELSE FALSE END AS delivery_recipient_excluded
          FROM cohort_email_attention_items
          LEFT JOIN cohort_email_recipient_deliveries d ON d.id = cohort_email_attention_items.recipient_delivery_id
          LEFT JOIN cohort_email_occurrences o ON o.id = cohort_email_attention_items.occurrence_id
          WHERE cohort_email_attention_items.resolved_at IS NULL
            AND cohort_email_attention_items.school_id = :school_id
            AND cohort_email_attention_items.cohort_id = :cohort_id
            AND cohort_email_attention_items.id = :id
          FOR NO KEY UPDATE OF cohort_email_attention_items SKIP LOCKED
        SQL
        item = CohortEmailAttentionItem.find_by_sql(item_sql).first
        next 0 unless item

        has_delivery = item[:delivery_id].present?
        next 0 if has_delivery && item[:delivery_recipient_user_id] != recipient_id

        now = @clock.call
        if private_delivery_row?(item) ||
            (!has_delivery && item.occurrence_id && (
              self.class.private_only_occurrences(item.school_id).exists?(item.occurrence_id) ||
              exhausted_ad_hoc_signer_summary?(item)
            ))
          item.update!(resolved_at: now, resolution_code: "no_longer_applicable")
          next 0
        end
        next 0 if eligible.empty?

        due = due_stages_from_row(item, now)
        next 0 if due.empty?

        rows = eligible.map do |user_id|
          { school_id: @school.id, user_id:, notifiable_type: item.class.name, notifiable_id: item.id,
            notification_type: Notification.notification_types.fetch("system"), title: TITLES.fetch(due.last),
            path: "/admin/cohorts/#{candidate.cohort_id}?tab=communication#email-attention", read_at: nil, created_at: now, updated_at: now }
        end
        Notification.upsert_all(rows, unique_by: :index_notifications_unique_source_per_user,
          update_only: %i[title read_at created_at updated_at], record_timestamps: false)
        item.update!(due.index_with(now))
        due.length
      end
    end

    def private_delivery_row?(item)
      return false unless item[:delivery_id].present?

      cast = ActiveModel::Type::Boolean.new
      timing = item[:delivery_dispatch_timing]
      timing = JSON.parse(timing) if timing.is_a?(String)
      cast.cast(item[:delivery_scrubbed]) ||
        item[:delivery_recipient_user_id].nil? ||
        item[:delivery_state] == "skipped" ||
        item[:delivery_reason_code] == "not_eligible_for_email" ||
        (timing.is_a?(Hash) && timing["signer_review_ineligible"] == true) ||
        cast.cast(item[:delivery_recipient_excluded])
    end

    def exhausted_ad_hoc_signer_summary?(item)
      return false unless item.reason_code == AdHocIntent::REVIEW &&
        item[:occurrence_template_key] == AdHocIntent::TEMPLATE_KEY &&
        AdHocIntent::SOURCE_KINDS.include?(item[:occurrence_source_kind]) &&
        item[:occurrence_schedule_revision_id].nil?

      !AdHocIntent.has_actionable_signer_review_work?(item.school_id, item.occurrence_id, exclude_private: true)
    end

    def due_stages_from_row(item, now)
      timing = item[:delivery_dispatch_timing]
      timing = JSON.parse(timing) if timing.is_a?(String)
      start = timing&.fetch("first_eligible_utc_at", nil)
      start = Time.iso8601(start) if start
      cutoff = item[:delivery_resolved_cutoff_at] || item[:occurrence_expires_at]
      validity = cutoff - (start || item[:occurrence_scheduled_at] || item.created_at) if cutoff
      lead = validity && validity < 24.hours ? [ 6.hours, [ validity / 2, 0 ].max ].min : 24.hours

      early_cutoff = item.reason_code == "required_mail_at_cutoff" && item[:delivery_state] == "expired" &&
        item[:delivery_reason_code] == "no_eligible_tick"
      due = []
      due << :initial_notified_at if INITIAL.include?(item.reason_code)
      due << :pre_cutoff_notified_at if !early_cutoff && cutoff && now < cutoff && now >= cutoff - lead
      due << :at_cutoff_notified_at if early_cutoff || (cutoff && now >= cutoff)
      due.reject { |stage| item.public_send(stage) }
    end
  end
end
