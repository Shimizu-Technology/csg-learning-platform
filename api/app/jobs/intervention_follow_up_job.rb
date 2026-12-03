class InterventionFollowUpJob < ApplicationJob
  queue_as :default

  FOLLOW_UP_COLUMNS = %i[actor_id notification_type title body path read_at updated_at].freeze
  SCOPED_FOLLOW_UP_UPDATES = <<~SQL.freeze
    actor_id = EXCLUDED.actor_id,
    notification_type = EXCLUDED.notification_type,
    title = EXCLUDED.title,
    body = EXCLUDED.body,
    path = EXCLUDED.path,
    read_at = EXCLUDED.read_at,
    updated_at = EXCLUDED.updated_at,
    school_id = EXCLUDED.school_id
    WHERE notifications.school_id IS NULL OR notifications.school_id = EXCLUDED.school_id
  SQL

  def self.pending(now)
    Intervention.due(now).where("follow_up_notified_at IS NULL OR follow_up_notified_at < next_follow_up_at")
  end

  def self.eligible(now, lock: false, school_id: nil)
    scope = pending(now).order(:id)
    scope = scope.where(school_id: school_id) if school_id
    scope = scope.lock if lock
    interventions = scope.includes(:owner, enrollment: [ :user, :cohort ]).to_a
    User.preload_assigned_cohort_ids(interventions.map(&:owner))
    interventions.select(&:owner_valid?)
  end

  def self.preview(now, school_id: nil)
    interventions = eligible(now, school_id: school_id)
    { follow_ups_due: interventions.size, older_than_7_days: interventions.count { |item| item.next_follow_up_at < now - 7.days }, would_claim: interventions.size }
  end

  def perform(now = Time.current, metrics: {}, school_id: nil)
    metrics.merge!(claimed: 0, sent: 0, failed: 0)
    activated = SchoolContext.enabled?
    notifications = Intervention.transaction(requires_new: activated) do
      # Lock and re-evaluate all due records together; row locks also serialize
      # staff date/owner edits and any intentionally restored queue runner.
      interventions = self.class.eligible(now, lock: true, school_id: school_id)
      next [] if interventions.empty?

      reopen_retired_pushes(interventions) if activated
      rows = interventions.map do |intervention|
        { **(school_id ? { school_id: school_id } : {}), notifiable_type: "Intervention", notifiable_id: intervention.id, user_id: intervention.owner_id,
          actor_id: nil, notification_type: Notification.notification_types.fetch("intervention"),
          title: "Follow-up due for #{intervention.enrollment.user.full_name}", body: intervention.trigger_type.humanize,
          path: "/admin/interventions/#{intervention.id}", read_at: nil,
          email_application: ProviderEmailProvenance.marker, created_at: now, updated_at: now }
      end
      updates = activated && school_id ? scoped_follow_up_updates : { update_only: FOLLOW_UP_COLUMNS }
      ids = Notification.upsert_all(rows, unique_by: :index_notifications_unique_source_per_user, record_timestamps: false,
        **updates, returning: %w[id]).rows.flatten
      pending = Notification.where(id: ids)
      LegacyPushSettlement.run(pending, apply: true) if activated
      # This mark is an at-most-once provider claim. Commit it and the in-app
      # notices BEFORE external sends: rolling back a mark after an accepted
      # push would duplicate it on recovery.
      Intervention.where(id: interventions.map(&:id)).update_all(follow_up_notified_at: now, updated_at: now)
      pending.to_a
    end
    metrics[:claimed] = notifications.size
    return if notifications.empty?

    if activated
      ActiveRecord.after_all_transactions_commit do
        pending = Notification.where(id: notifications.map(&:id))
        eligible = LegacyPushSettlement.delivery_scope(pending).to_a
        deliver_follow_ups(eligible, metrics) if eligible.any?
      end
    else
      deliver_follow_ups(notifications, metrics)
    end
  end

  private

  def deliver_follow_ups(notifications, metrics)
    attendance_ids = Intervention.trigger_type_attendance.where(id: notifications.map(&:notifiable_id)).pluck(:id).to_set
    NotificationDeliveryService.redact_attendance_push_copy(notifications.select { |notice| attendance_ids.include?(notice.notifiable_id) })
    failure = nil
    sent = false
    [ WebPushNotificationService, ExpoPushNotificationService ].each do |provider|
      sent = !!provider.intervention_follow_ups(notifications) || sent
    rescue StandardError => error
      failure ||= error
    end
    metrics[:sent] = notifications.size if sent
    metrics[:failed] = notifications.size if failure
    raise failure if failure
  end

  def scoped_follow_up_updates
    # The locked intervention already matched the tick's school. Fill NULL
    # ownership and leave any conflicting row untouched.
    { on_duplicate: Arel.sql(SCOPED_FOLLOW_UP_UPDATES) }
  end

  def reopen_retired_pushes(interventions)
    # A due date after the retired notice identifies a newer occurrence.
    # Unrelated intervention edits do not change the occurrence.
    Notification.with_connection do |connection|
      ids = interventions.map(&:id)
      sql = Notification.sanitize_sql_array([ <<~SQL, ids ])
        UPDATE notifications
        SET school_id = interventions.school_id,
          legacy_push_retirement_audit = jsonb_build_object(
            'reason', notifications.legacy_push_retirement_reason, 'reopened_at', statement_timestamp()
          ),
          legacy_push_retirement_reason = NULL
        FROM interventions
        JOIN enrollments ON enrollments.id = interventions.enrollment_id AND enrollments.school_id = interventions.school_id
        JOIN cohorts ON cohorts.id = enrollments.cohort_id AND cohorts.school_id = interventions.school_id
        WHERE notifications.notifiable_type = 'Intervention'
          AND notifications.notifiable_id = interventions.id AND interventions.id IN (?)
          AND notifications.legacy_push_retirement_reason IS NOT NULL
          AND notifications.user_id = interventions.owner_id
          AND interventions.school_id IS NOT NULL
          AND (notifications.school_id IS NULL OR notifications.school_id = interventions.school_id)
          AND interventions.next_follow_up_at > notifications.updated_at
      SQL
      connection.update(sql)
    end
  end
end
