module CohortEmails
  # Ad hoc cohort email: copy an admin writes and confirms outside the approved
  # schedule (the one-off composer, and later an Update's email). The confirmed
  # copy is the occurrence's snapshot. It has no template version or schedule
  # revision, so schedule approval and the planner leave it alone, and dispatch
  # renders exactly what was confirmed.
  #
  # Ad hoc mail signs as the school or as one of the confirming admin's own
  # mapped roles in that cohort. Dispatch rechecks both the confirming admin and
  # the signer. When either loses authority, unsent mail goes to the ordinary
  # "Signer needs reassignment" review, and a current admin confirms it again.
  #
  # Callers hold, in order: school (L1), school setting (L2), users (L4),
  # memberships (L5), cohort (L6), dispatch control (L7), configuration and
  # role mappings (L8). Occurrence (L10) and delivery (L11) writes follow.
  module AdHocIntent
    # Outside the template library's key format, so it never names a template.
    TEMPLATE_KEY = "_ad_hoc".freeze
    SOURCE_KINDS = %w[manual announcement].freeze
    FIELDS = %w[first_name cohort_name school_name sender_name sender_title sign_in_link].freeze
    CATEGORIES = %w[required_logistics optional].freeze
    VALIDITY_DAYS = 7
    SUBJECT_LIMIT = 150
    BODY_LIMIT = 5_000
    REVIEW = "signer_needs_reassignment".freeze
    SCHOOL_ROLE = SignerResolver::SCHOOL_ROLE

    Draft = Data.define(:subject, :body, :category, :signer_role_key, :students, :staff) do
      def audience = { "students" => students, "staff" => staff, "include_pending_students" => false }
    end

    module_function

    def invalid!(message, code = "invalid_draft")
      raise ScheduleApprover::Unavailable.new(code, message)
    end

    # Reads and checks composer input. Raises Unavailable with a message the
    # admin can act on.
    def draft(params)
      params = params.to_h.stringify_keys
      subject, body, category, signer = params.values_at("subject", "body", "category", "signer_role_key")
      audience = params["audience"].is_a?(Hash) ? params["audience"].to_h.stringify_keys : {}
      invalid!("Enter a subject up to #{SUBJECT_LIMIT} characters.") unless subject.is_a?(String) && subject.strip.length.between?(1, SUBJECT_LIMIT)
      invalid!("Enter a message up to #{BODY_LIMIT} characters.") unless body.is_a?(String) && body.strip.length.between?(1, BODY_LIMIT)
      invalid!("Choose required or optional email.") unless CATEGORIES.include?(category)
      invalid!("Choose who signs this email.") unless signer.is_a?(String) && PhaseBindingValidator.key?(signer)
      students, staff = audience.values_at("students", "staff")
      unless [ students, staff ].all? { |value| [ true, false ].include?(value) } && (students || staff)
        invalid!("Choose learners, staff or both.")
      end

      subject = subject.strip
      body = body.gsub(/\r\n?/, "\n").strip
      invalid!("Remove unsupported characters from the subject.") if subject.match?(CohortEmailTemplateVersion::SUBJECT_CONTROL)
      invalid!("Remove unsupported characters from the message.") if body.match?(CohortEmailTemplateVersion::BODY_CONTROL)
      [ subject, body ].each do |text|
        invalid!("Replace unfinished placeholders before sending.") if text.match?(TemplateValidator::DRAFT_PLACEHOLDER)
        unknown = text.scan(TemplateValidator::MERGE_FIELD).flatten - FIELDS
        invalid!("Use only these fields: #{FIELDS.map { |field| "{#{field}}" }.join(', ')}.") if unknown.any?
        invalid!("Remove stray braces from the copy.") if text.gsub(TemplateValidator::MERGE_FIELD, "").match?(/[{}]/)
      end
      Draft.new(subject:, body:, category:, signer_role_key: signer, students:, staff:)
    end

    def occurrence?(occurrence)
      occurrence.template_key == TEMPLATE_KEY && SOURCE_KINDS.include?(occurrence.source_kind) && occurrence.schedule_revision_id.nil?
    end

    def occurrences(scope)
      scope.where(template_key: TEMPLATE_KEY, source_kind: SOURCE_KINDS, schedule_revision_id: nil)
    end

    def signer_review_summary?(item, occurrence = item.occurrence)
      item.recipient_delivery_id.nil? && item.reason_code == REVIEW &&
        occurrence.present? && occurrence?(occurrence)
    end

    def signer_reconfirm_recipient_ids(school_id:, occurrence_id:)
      return [] unless occurrence_id

      CohortEmailRecipientDelivery.uncached do
        CohortEmailRecipientDelivery.where(
          school_id:,
          occurrence_id:,
          scrubbed: false,
          state: OneOffEmail::REPLANNABLE,
          first_attempted_at: nil,
          attempt_number: 0,
          ever_ambiguous: false
        ).where(DeletionHandler::UNATTEMPTED_SIGNER_REVIEW_SQL, DeletionHandler::REVIEW)
          .where.not(recipient_user_id: nil)
          .distinct.pluck(:recipient_user_id)
      end
    end

    def reconfirm_signer_ineligible(delivery:, occurrence:, cohort:, users:, memberships:, now:)
      return unless DeletionHandler.unattempted_signer_tracked?(delivery)

      recipient_id = delivery.recipient_user_id
      user = users.is_a?(Hash) ? users[recipient_id] : users.find { |record| record.id == recipient_id }
      membership = memberships.is_a?(Hash) ? memberships[recipient_id] : memberships.find { |record| record.user_id == recipient_id }
      DeletionHandler.recipient_ineligible?(delivery:, occurrence:, cohort:, user:, membership:, now:)
    end

    def preserve_reconfirm_timing(delivery, raw_timing, fenced_ineligible:)
      preserved = DeletionHandler.preserve_signer_timing(delivery, raw_timing)
      return preserved if fenced_ineligible.nil?

      fenced_ineligible ? preserved.merge("signer_review_ineligible" => true) : preserved.except("signer_review_ineligible")
    end

    def has_actionable_signer_review_work?(school_id, occurrence_id, exclude_private: false)
      scope = CohortEmailRecipientDelivery.where(
        school_id:,
        occurrence_id:,
        scrubbed: false,
        state: OneOffEmail::REPLANNABLE,
        first_attempted_at: nil,
        attempt_number: 0,
        ever_ambiguous: false
      )
      scope = scope.where.not(id: AttentionManager.hidden_deliveries(school_id).select(:id)) if exclude_private
      scope.exists?
    end

    # Locks the delivery's matching open attention items and (when ad-hoc) the
    # occurrence's open signer review summary in one ascending id query (L12),
    # preventing lock-order inversions when the summary id is lower than a
    # delivery alert id while serializing concurrent expiries.
    def resolve_delivery_attention_and_summary!(delivery, now, resolution: "no_longer_applicable", reasons: nil, lock_timeout_ms: nil)
      occurrence = delivery.occurrence
      scope = CohortEmailAttentionItem.open.where(
        school_id: delivery.school_id,
        cohort_id: occurrence.cohort_id,
        recipient_delivery_id: delivery.id
      )
      scope = scope.where(reason_code: reasons) if reasons

      if occurrence && occurrence?(occurrence)
        summary_scope = CohortEmailAttentionItem.open.where(
          school_id: occurrence.school_id,
          cohort_id: occurrence.cohort_id,
          occurrence_id: occurrence.id,
          recipient_delivery_id: nil,
          dedupe_key: "#{REVIEW}:occurrence:#{occurrence.id}"
        )
        scope = scope.or(summary_scope)
      end

      items = with_local_lock_budget(lock_timeout_ms) do
        scope.order(:id).lock("FOR NO KEY UPDATE").to_a
      end
      summary = nil
      items.each do |item|
        if item.recipient_delivery_id.nil?
          summary = item
        else
          item.update!(resolved_at: now, resolution_code: resolution)
        end
      end

      if summary && !has_actionable_signer_review_work?(occurrence.school_id, occurrence.id, exclude_private: true)
        summary.update!(resolved_at: now, resolution_code: "no_longer_applicable")
      end
    end

    # Closes an ad-hoc occurrence-level signer review summary at L12 when no
    # other L12 attention items are locked in the transaction.
    def close_exhausted_signer_summary!(occurrence, now, lock_timeout_ms: nil)
      return unless occurrence && occurrence?(occurrence)

      summary = with_local_lock_budget(lock_timeout_ms) do
        CohortEmailAttentionItem.open.where(
          school_id: occurrence.school_id,
          cohort_id: occurrence.cohort_id,
          occurrence_id: occurrence.id,
          recipient_delivery_id: nil,
          dedupe_key: "#{REVIEW}:occurrence:#{occurrence.id}"
        ).lock("FOR NO KEY UPDATE").first
      end
      return unless summary

      return if has_actionable_signer_review_work?(occurrence.school_id, occurrence.id, exclude_private: true)

      summary.update!(resolved_at: now, resolution_code: "no_longer_applicable")
    end

    # Bounds the total lock wait of a multi-row SELECT ... FOR NO KEY UPDATE
    # within the remaining pass budget using transaction-local statement_timeout
    # alongside lock_timeout (since lock_timeout applies per row lock wait).
    def with_local_lock_budget(lock_timeout_ms)
      return yield if lock_timeout_ms.nil?

      ms = lock_timeout_ms.to_i
      raise ActiveRecord::LockWaitTimeout, "Attention lock budget exhausted" unless ms.positive?

      connection = CohortEmailAttentionItem.connection
      previous_statement_timeout = connection.select_value("SELECT current_setting('statement_timeout')")
      connection.execute("SET LOCAL lock_timeout = '#{ms}ms'")
      connection.execute("SET LOCAL statement_timeout = '#{ms}ms'")
      begin
        result = yield
        connection.execute("SET LOCAL statement_timeout = #{connection.quote(previous_statement_timeout)}")
        result
      rescue ActiveRecord::QueryCanceled => error
        raise ActiveRecord::LockWaitTimeout, error.message
      end
    end

    # The confirmed copy as a template Preview can render. Never saved.
    def template_for(snapshot)
      CohortEmailTemplateVersion.new(template_key: TEMPLATE_KEY, name: snapshot["subject"].to_s.truncate(120),
        subject: snapshot["subject"].to_s, body: snapshot["body"].to_s, rules: snapshot["rules"] || {}).tap(&:readonly!)
    end

    # School, then each role in this cohort mapped to the admin, while they can
    # sign there. Pass the cohort's role mappings (locked when confirming).
    def signer_options(cohort, admin_id:, school:, setting:, assignments:, locked_users: nil)
      resolver = SignerResolver.new(cohort, school:, setting:, assignments: assignments.index_by(&:role_key), locked_users:)
      own = assignments.select { |assignment| assignment.staff_user_id == admin_id }.map(&:role_key).sort
      resolver.resolve([ SCHOOL_ROLE, *own ]).filter_map do |signer|
        next if signer[:issue]

        signer.merge(label: resolver.roles.dig(signer[:role_key], "label"))
      end
    end

    # The stored copy. The confirming admin is the occurrence's created_by_id,
    # never the snapshot, so deletion clears them with the column.
    # recipient_local: learners get their copy in their own time zone's send
    # window (scheduled Update email) rather than the school's.
    def snapshot(draft, signer:, school_zone:, send_window:, now:, original_draft_digest: nil, recipient_local: false)
      local_date = now.in_time_zone(school_zone).to_date
      rules = TemplateRules.normalize({ "category" => draft.category, "signer_role_key" => draft.signer_role_key,
        "audience" => draft.audience, "trigger" => { "kind" => "manual" }, "fields" => {}, "variants" => [],
        "recipient_local_send_window" => recipient_local })
      copy = { "ad_hoc" => true, "name" => draft.subject.truncate(120), "subject" => draft.subject, "body" => draft.body,
        "rules" => rules, "signer_inputs" => [ signer.except(:issue, :label).deep_stringify_keys ],
        "school_time_zone" => school_zone, "send_window" => send_window, "target_date" => nil,
        "cutoff_date" => (local_date + VALIDITY_DAYS).iso8601, "confirmed_at" => now.utc.iso8601(6) }
      copy["original_draft_digest"] = original_draft_digest if original_draft_digest
      copy.merge("message_digest" => digest(copy))
    end

    # What the admin reviewed: copy, category, audience and signer, not the time.
    def content_digest(draft, signer)
      ApprovedInputs.digest([ draft.to_h, signer.except(:issue, :label) ])
    end

    def draft_digest(draft) = ApprovedInputs.digest(draft.to_h)

    def send_timing(policy, now:)
      policy.timing(user: nil, learner: false, joined_at: now, approved_at: now, catch_up: false)
    end

    def digest(snapshot) = ApprovedInputs.digest(snapshot.except("message_digest"))

    # The stored copy is whole and was written here.
    def intact?(snapshot)
      snapshot.is_a?(Hash) && snapshot["ad_hoc"] == true && snapshot["message_digest"].is_a?(String) &&
        snapshot["message_digest"] == digest(snapshot)
    end

    def confirmer_lost?(confirmer_id, users:, memberships:)
      user = users.find { |record| record.id == confirmer_id } if confirmer_id
      membership = memberships.find { |record| record.user_id == confirmer_id } if confirmer_id
      return true unless user && !user.archived? && membership&.active? && membership.admin?

      # Pending and processing requests keep authority. Completion removes it.
      DataDeletionRequest.status_completed.exists?(user_id: confirmer_id)
    end

    # Dispatch's recheck. True when the confirming admin can no longer confirm
    # or the signer is no longer the school or a role mapped to that admin.
    # The caller locked users, memberships and role mappings.
    def authority_lost?(occurrence, users:, memberships:, role_assignments:)
      confirmer = occurrence.created_by_id
      return true if confirmer_lost?(confirmer, users:, memberships:)

      role = occurrence.message_snapshot.dig("rules", "signer_role_key")
      return false if role == SCHOOL_ROLE

      input = Array(occurrence.message_snapshot["signer_inputs"]).find { |item| item.is_a?(Hash) && item["role_key"] == role }
      !(input && input["staff_user_id"] == confirmer && role_assignments[role]&.staff_user_id == confirmer)
    end

    # Individually addressed deliveries for learners and staff in the audience,
    # each sending at the first hourly tick in the window after now. Pending
    # learners are left out. When preserve_untimeable is set (scheduled Update
    # publication), required mail for recipients with no eligible tick before
    # cutoff stays recoverable in review_required (held for reassignment when
    # held, otherwise no_eligible_tick with a reapproval item) until an eligible
    # tick returns or actual cutoff is reached. Returns the number inserted.
    def fan_out!(occurrence, cohort:, users:, memberships:, now:, timing: nil, key_ring: RecipientKey.from_env, held: false, preserve_untimeable: false)
      snapshot = occurrence.message_snapshot
      rules = snapshot.fetch("rules")
      policy = EnrollmentPolicy.new(snapshot, cohort:, now:)
      recipient_local = timing.nil? && rules["recipient_local_send_window"] == true
      shared_timing = timing || (send_timing(policy, now:) unless recipient_local)
      required = rules["category"] == "required_logistics"
      keep_untimeable = preserve_untimeable && required
      return 0 if !recipient_local && shared_timing.nil? && !keep_untimeable

      learners, staff = recipients(cohort, users:, memberships:, now:, students: rules.dig("audience", "students"),
        staff: rules.dig("audience", "staff"), category: rules["category"])
      by_id = users.index_by(&:id)
      rows = (learners.map { |id| [ id, true ] } + staff.map { |id| [ id, false ] }).sort.filter_map do |id, learner|
        user = by_id.fetch(id)
        row_timing = recipient_local ? policy.timing(user:, learner:, joined_at: now, approved_at: now, catch_up: false) : shared_timing
        base = { school_id: occurrence.school_id, occurrence_id: occurrence.id, recipient_user_id: id,
          recipient_key: key_ring.current_for(school_id: occurrence.school_id, user_id: id) }
        if row_timing
          row_timing.merge(base).merge(state: "planned", reason_code: nil, settled_at: nil)
        elsif keep_untimeable && (untimeable = policy.untimeable_timing(user:, learner:, joined_at: now))
          untimeable.merge(base).merge(state: "review_required", reason_code: (held ? REVIEW : "no_eligible_tick"), settled_at: nil)
        end
      end
      return 0 if rows.empty?

      inserted = CohortEmailRecipientDelivery.insert_all(rows, returning: %w[id state])
      unless held
        inserted.rows.each do |delivery_id, state|
          next unless state == "review_required"

          CohortEmailAttentionItem.create_or_find_open!(cohort:, dedupe_key: "reapproval_required:delivery:#{delivery_id}",
            reason_code: "reapproval_required", occurrence_id: occurrence.id, recipient_delivery_id: delivery_id, cohort_locked: true)
        end
      end
      rows.size
    end

    # Learners and staff must have a valid address, be eligible in this cohort,
    # and allow optional mail when the draft is optional. Staff who are also
    # learners count once, as learners.
    def recipients(cohort, users:, memberships:, now:, students:, staff:, category: nil)
      members = memberships.index_by(&:user_id)
      eligible_users = users.select do |user|
        SchoolSetting.valid_cohort_email_address?(user.email) &&
          (category != "optional" || members[user.id]&.effective_optional_cohort_email_enabled?(user))
      end
      audience = PlanningAudience.new(cohort, users: eligible_users.index_by(&:id), memberships: members, now:)
      ids = eligible_users.map(&:id)
      learners = students ? ids.select { |id| audience.learner(id)&.pending == false } : []
      team = staff ? audience.staff(ids) - learners : []
      [ learners, team ]
    end

    # Learners and staff who might be addressed now, before any lock. Callers
    # lock these users and fan out from the locked rows, which filters them
    # again. A superset: use estimate for anything shown to an admin.
    def candidate_ids(cohort, context:, now:, students:, staff:)
      learners = students ? PreviewRecipients.new(cohort, context:, now:).each.reject(&:pending).map { |item| item.enrollment.user_id } : []
      team = staff ? SignerResolver.staff_for(cohort).where("BTRIM(users.email) <> ''").pluck(:id) : []
      [ learners, team ]
    end

    # The people a confirmation now would address, read without locks and
    # filtered exactly as fan-out filters, so a count never includes someone
    # fan-out leaves out (or reveals a deletion request by a later drop).
    def estimate(cohort, context:, now:, students:, staff:, category: nil)
      ids = candidate_ids(cohort, context:, now:, students:, staff:).flatten.uniq
      users = User.where(id: ids).order(:id).to_a
      memberships = context.memberships.where(user_id: ids).order(:id).to_a
      recipients(cohort, users:, memberships:, now:, students:, staff:, category:)
    end

    # Display counts for the composer and its list.
    def counts(occurrence_ids, school_id:)
      groups = {
        "queued" => %w[planned held retryable_uncertain authorized], "sent" => %w[accepted],
        "needs_review" => %w[review_required], "not_sent" => %w[skipped failed uncertain cancelled expired]
      }
      rows = CohortEmailRecipientDelivery.where(school_id:, occurrence_id: occurrence_ids).group(:occurrence_id, :state).count
      occurrence_ids.index_with do |id|
        groups.transform_values { |states| states.sum { |state| rows.fetch([ id, state ], 0) } }
      end
    end
  end
end
