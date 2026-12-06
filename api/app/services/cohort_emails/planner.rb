module CohortEmails
  class Planner
    COHORTS = 25
    ENTRIES = 20
    ENROLLMENTS = 100
    ENROLLMENT_PAGES = 2
    TRIGGERS = 50
    TRIGGER_PAGES = 4
    MAX_SECONDS = 10

    def initialize(clock: -> { Time.current }, monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, key_ring: nil)
      @clock, @monotonic, @key_ring = clock, monotonic, key_ring
    end

    def call(school_id:, continuation: nil, remaining: nil)
      raise ArgumentError, "Planning requires committed source rows" if School.with_connection(&:transaction_open?)

      School.uncached do
        Pass.new(school_id:, now: @clock.call, monotonic: @monotonic, key_ring: @key_ring, remaining:).call(continuation)
      end
    end

    class Pass
      class RetryPlanning < StandardError; end
      private_constant :RetryPlanning

      def initialize(school_id:, now:, monotonic:, key_ring:, remaining:)
        @school_id, @now, @monotonic, @key_ring, @remaining = school_id, now, monotonic, key_ring, remaining
        @started = @monotonic.call
      end

      def call(continuation)
        school = School.find_by(id: @school_id)
        setting = SchoolSetting.find_by(school_id: @school_id)
        return { backlog_remaining: false, continuation: nil } unless school && Gate.new(school, setting).enabled?

        @activation = setting.cohort_email_activation_version
        cursor = continuation.to_h.with_indifferent_access
        cursor = {} unless cursor[:activation_version] == @activation
        fixed = cursor[:fixed].to_h.with_indifferent_access
        triggers = cursor[:triggers].to_h.with_indifferent_access
        fixed = initial_pass(fixed) unless fixed[:done]
        triggers = trigger_pass(triggers) unless triggers[:done]

        # Finish one sweep of both scans before restarting either. A retry
        # can request a fresh sweep without reopening the completed scan here.
        complete = fixed[:done] && triggers[:done]
        next_cursor = { activation_version: @activation, fixed:, triggers: } unless complete
        { backlog_remaining: !complete || fixed[:revisit] || triggers[:revisit], continuation: next_cursor }
      end

      private

      def initial_pass(continuation)
        cursor = continuation[:cohort_id].to_i
        revisit = continuation[:revisit] == true
        candidates = revisions.where(cohort_id: (cursor + 1)..).order(:cohort_id)
        candidates.limit(COHORTS).pluck(:cohort_id, :id).each do |cohort_id, revision_id|
          break if exhausted?(MAX_SECONDS / 2.0)

          revisit = true if work_remains? { plan_fixed(cohort_id, revision_id) }
          cursor = cohort_id
        end
        done = !candidates.where(cohort_id: (cursor + 1)..).exists?
        { cohort_id: cursor, done:, revisit: }
      end

      def plan_fixed(cohort_id, revision_id)
        occurrence_ids, revisit = locked(cohort_id, revision_id:) do |cohort, revision|
          entries = PlanningEntries.new(cohort, revision, now: @now)
          work = entries.fixed_work
          page = work.first(ENTRIES)
          existing = entries.lock_existing(page, mode: "FOR SHARE")
          ids = page.filter_map { |entry| entries.occurrence_for(entry, existing)&.id }
          [ ids, work.size > ENTRIES ]
        end
        if occurrence_ids.present?
          ENROLLMENT_PAGES.times do
            return true if exhausted?(MAX_SECONDS / 2.0)

            break unless fanout_learners(cohort_id, revision_id, occurrence_ids)
          end
          revisit ||= student_work(occurrences(cohort_id, occurrence_ids)).exists?
          staff_work(occurrences(cohort_id, occurrence_ids)).order(:id).each do |row|
            return true if exhausted?(MAX_SECONDS / 2.0)

            revisit = true if fanout_staff(row, revision_id)
          end
        end
        revisit ||= revisit_fixed_learners(cohort_id, revision_id)
        revisit
      end

      def revisit_fixed_learners(cohort_id, revision_id)
        completed = CohortEmailOccurrence.where(school_id: @school_id, cohort_id:, schedule_revision_id: revision_id,
          source_kind: "fixed_schedule", state: PlanningEntries::LIVE)
          .where.not(initial_fanout_completed_at: nil)
          .where("expires_at IS NULL OR expires_at > ?", @now)
          .where("message_snapshot #>> '{rules,audience,students}' = 'true'")
          .order(:id).limit(ENTRIES).to_a
        return false if completed.empty?

        revisit = false
        completed.each do |candidate|
          return true if exhausted?(MAX_SECONDS / 2.0)
          next if candidate.resolved_separately? || candidate.initial_fanout_last_enrollment_id.zero?

          pending_allowed = candidate.message_snapshot.dig("rules", "audience", "include_pending_students") == true &&
            candidate.message_snapshot.dig("rules", "category") == "required_logistics"
          after_id = 0
          more = false
          ENROLLMENT_PAGES.times do
            return true if exhausted?(MAX_SECONDS / 2.0)

            page = newly_eligible_enrollments(candidate, after_id:, pending_allowed:)
            if page.empty?
              more = false
              break
            end

            inserted = locked(cohort_id, revision_id:, user_ids: page.map(&:last)) do |cohort, revision, audience, users|
              row = occurrences(cohort.id, [ candidate.id ]).where.not(initial_fanout_completed_at: nil)
                .lock("FOR NO KEY UPDATE").first
              next 0 unless row && row.schedule_revision_id == revision.id && !row.resolved_separately?

              approved_at = approval_times(revision, [ row.message_snapshot ])[approval_sequence(revision, row.message_snapshot)]
              next 0 unless approved_at

              learners = page.filter_map do |enrollment_id, user_id|
                recipient = audience.learner(user_id)
                recipient if recipient&.enrollment&.id == enrollment_id
              end
              next 0 if learners.empty?

              captures = CohortEmailTriggerEvent.where(school_id: @school_id, cohort_id:, kind: "first_enrollment",
                recipient_user_id: learners.map { |recipient| recipient.enrollment.user_id }).pluck(:recipient_user_id, :occurred_at).to_h
              plan_learners(row, cohort, audience, users, learners, approved_at, captures:)
            end.to_i
            if page.size < ENROLLMENTS || inserted.zero?
              more = false
              break
            end

            after_id = page.last.first
            more = true
          end
          revisit ||= more
        end
        revisit
      end

      def newly_eligible_enrollments(occurrence, after_id:, pending_allowed:)
        planned = CohortEmailRecipientDelivery.where(school_id: @school_id, occurrence_id: occurrence.id)
          .where.not(recipient_user_id: nil)
        scope = Enrollment.active(at: @now)
          .where(school_id: @school_id, cohort_id: occurrence.cohort_id, id: (after_id + 1)..occurrence.initial_fanout_last_enrollment_id)
          .joins(<<~SQL.squish)
            INNER JOIN school_memberships ON school_memberships.user_id = enrollments.user_id
              AND school_memberships.school_id = enrollments.school_id
            INNER JOIN users ON users.id = enrollments.user_id
          SQL
          .merge(SchoolMembership.student)
          .merge(User.not_archived)
          .where("BTRIM(users.email) <> ''")
          .where.not(user_id: planned.select(:recipient_user_id))
          .where.not(user_id: DataDeletionRequest.excluding_from_grade_exports.select(:user_id))
        scope = if pending_allowed
          scope.where(<<~SQL.squish, @now - User::INVITE_LINK_LIFETIME)
            school_memberships.state = 'active' OR (
              school_memberships.state = 'pending'
              AND school_memberships.invitation_sent_at >= school_memberships.updated_at
              AND school_memberships.invitation_sent_at > ?
            )
          SQL
        else
          scope.where(school_memberships: { state: "active" })
        end
        scope.order(:id).limit(ENROLLMENTS).pluck(:id, :user_id)
      end

      def fanout_learners(cohort_id, revision_id, occurrence_ids)
        batch = student_work(occurrences(cohort_id, occurrence_ids))
        cursor = batch.minimum(:initial_fanout_last_enrollment_id)
        return false unless cursor

        page = Enrollment.where(school_id: @school_id, cohort_id:, id: (cursor + 1)..)
          .order(:id).limit(ENROLLMENTS).pluck(:id, :user_id)
        complete = page.size < ENROLLMENTS
        locked(cohort_id, revision_id:, user_ids: page.map(&:last)) do |cohort, revision, audience, users|
          rows = batch.order(:id).lock("FOR NO KEY UPDATE").to_a
          approvals = approval_times(revision, rows.map(&:message_snapshot))
          learners = page.filter_map do |enrollment_id, user_id|
            recipient = audience.learner(user_id)
            recipient if recipient&.enrollment&.id == enrollment_id
          end
          captures = CohortEmailTriggerEvent.where(school_id: @school_id, cohort_id:, kind: "first_enrollment",
            recipient_user_id: learners.map { |recipient| recipient.enrollment.user_id }).pluck(:recipient_user_id, :occurred_at).to_h
          rows.each do |row|
            next if row.schedule_revision_id != revision.id || row.resolved_separately?

            eligible = learners.select { |recipient| recipient.enrollment.id > row.initial_fanout_last_enrollment_id }
            approved_at = approvals[approval_sequence(revision, row.message_snapshot)]
            plan_learners(row, cohort, audience, users, eligible, approved_at, captures:) if approved_at
            row.update!(initial_fanout_last_enrollment_id: [ row.initial_fanout_last_enrollment_id, page.last&.first ].compact.max,
              initial_fanout_completed_at: complete ? @now : nil)
          end
        end
        !complete
      end

      def fanout_staff(candidate, revision_id)
        planned = CohortEmailRecipientDelivery.where(school_id: @school_id, occurrence_id: candidate.id).where.not(recipient_user_id: nil)
        staff = SignerResolver.staff_for(candidate.cohort).where.not(id: planned.select(:recipient_user_id))
          .where.not(id: DataDeletionRequest.excluding_from_grade_exports.select(:user_id)).where("BTRIM(users.email) <> ''")
        ids = staff.order(:id).limit(ENROLLMENTS).pluck(:id)
        locked(candidate.cohort_id, revision_id:, user_ids: ids) do |cohort, revision, audience, users|
          row = staff_work(occurrences(cohort.id, [ candidate.id ])).lock("FOR NO KEY UPDATE").first
          next unless row && row.schedule_revision_id == revision.id && !row.resolved_separately?

          policy = EnrollmentPolicy.new(row.message_snapshot, cohort:, now: @now)
          approved_at = approval_times(revision, [ row.message_snapshot ])[approval_sequence(revision, row.message_snapshot)]
          timing = policy.timing(user: nil, learner: false, joined_at: nil, approved_at:, catch_up: false) if approved_at
          insert_deliveries(row, audience.staff(ids).map { |id| [ users.fetch(id), timing ] }) if timing
          next true if timing && ids.size == ENROLLMENTS

          row.update!(staff_fanout_completed_at: @now)
          false
        end
      end

      def trigger_pass(cursor)
        after = cursor.values_at(:capture_seq, :id)
        revisit = cursor[:revisit] == true
        TRIGGER_PAGES.times do
          break if exhausted?

          page = triggers_after(after).order(:capture_seq, :id).limit(TRIGGERS).to_a
          page.each do |trigger|
            break if exhausted?

            revisit = true if work_remains? { plan_trigger(trigger) }
            after = [ trigger.capture_seq, trigger.id ]
          end
          break if page.size < TRIGGERS
        end

        { capture_seq: after.first, id: after.last, done: !triggers_after(after).exists?, revisit: }
      end

      def work_remains?
        yield
      rescue RetryPlanning, PlanningEntries::ConcurrentMaterialization
        true
      end

      def triggers_after(after)
        return pending unless after.all?

        pending.where("(capture_seq, id) > (?, ?)", *after)
      end

      def plan_trigger(candidate)
        locked(candidate.cohort_id, user_ids: [ candidate.recipient_user_id ].compact) do |cohort, revision, audience, users|
          scope = CohortEmailTriggerEvent.pending.where(school_id: @school_id, cohort_id: cohort.id)
          trigger = scope.find_by(id: candidate.id)
          next unless trigger && trigger.capture_seq >= revision.epoch_first_approval_seq

          learner = audience.learner(trigger.recipient_user_id)
          next if !learner && audience.awaiting_invitation?(trigger.recipient_user_id)

          user = users[trigger.recipient_user_id]
          entries = PlanningEntries.new(cohort, revision, now: @now)
          applicable = learner ? entries.for_trigger(trigger) : []
          if learner&.pending
            # A sent invitation can qualify for dated mail now and for a welcome
            # after acceptance. Existing deliveries are the pending pass's progress.
            effects = pending_effects(applicable, entries, trigger, cohort, revision, audience, learner, user)
            write_trigger_page(scope, trigger, entries, effects.first(ENTRIES), user) if effects.any?
            next effects.size > ENTRIES
          end

          cursor = trigger.planned_through_entry_key if trigger.planned_revision == revision.revision
          applicable = applicable.drop_while { |entry| entry.fetch("sequence_entry_key") <= cursor } if cursor
          page = applicable.first(ENTRIES)
          effects = trigger_effects(page, trigger, cohort, revision, audience, learner, user)
          more = applicable.size > ENTRIES
          write_trigger_page(scope, trigger, entries, effects, user) do |locked_trigger|
            locked_trigger.update!(planned: !more, planned_revision: revision.revision,
              planned_through_entry_key: more ? page.last.fetch("sequence_entry_key") : nil)
          end
          more
        end
      end

      def pending_effects(applicable, entries, trigger, cohort, revision, audience, learner, user)
        fixed = applicable.select { |entry| entry["target_date"] }
        return [] if fixed.empty?

        missing = entries.without_delivery(fixed, user.id, recipient_keys(user))
        trigger_effects(missing, trigger, cohort, revision, audience, learner, user, limit: ENTRIES + 1)
      end

      def trigger_effects(entries, trigger, cohort, revision, audience, learner, user, limit: ENTRIES)
        return [] unless learner

        approvals = approval_times(revision, entries)
        versions = templates(entries)
        welcome_at = welcome_eligible_at(trigger, audience.membership(user.id)) if trigger.kind == "first_enrollment" && !learner.pending
        entries.lazy.filter_map do |entry|
          next unless audience.for_entry(entry, [ learner ], template: versions[entry.fetch("template_version_id")]).any?

          sequence = approval_sequence(revision, entry)
          approved_at = approvals[sequence]
          next unless approved_at

          joined_at = entry["target_date"] ? trigger.occurred_at : (welcome_at || trigger.occurred_at)
          timing = EnrollmentPolicy.new(entry, cohort:, now: @now).timing(user:, learner: true, joined_at:,
            approved_at:, catch_up: trigger.capture_seq >= sequence, pending: learner.pending)
          [ entry, timing ] if timing
        end.first(limit)
      end

      def welcome_eligible_at(trigger, membership)
        return trigger.occurred_at unless membership&.active?

        activated_at = SchoolAuditEvent.where(
          school_id: @school_id,
          subject_type: "SchoolMembership",
          subject_id: membership.id,
          action: %w[invite.redeemed membership.state_changed]
        ).where("changeset -> 'state' = ?::jsonb", '["pending","active"]')
          .where("created_at >= ?", trigger.occurred_at)
          .order(:created_at, :id)
          .pick(:created_at)
        [ trigger.occurred_at, activated_at ].compact.max
      end

      def write_trigger_page(scope, trigger, entries, effects, user)
        page = effects.map(&:first)
        existing = entries.lock_existing(page, trigger:, mode: "FOR SHARE")
        deliveries = effects.filter_map do |entry, timing|
          row = entries.occurrence_for(entry, existing, trigger:)
          [ row, timing ] if entries.live?(row)
        end

        locked = scope.lock("FOR NO KEY UPDATE").find_by(id: trigger.id)
        raise ActiveRecord::Rollback unless locked

        progress = %w[planned_revision planned_through_entry_key]
        raise RetryPlanning unless locked.attributes.slice(*progress) == trigger.attributes.slice(*progress)

        deliveries.each { |row, timing| insert_deliveries(row, [ [ user, timing ] ]) }
        yield locked if block_given?
      end

      def plan_learners(row, cohort, audience, users, learners, approved_at, captures:)
        entry = row.message_snapshot
        selected = audience.for_entry(entry, learners, template: templates([ entry ]).fetch(row.template_version_id))
        policy = EnrollmentPolicy.new(entry, cohort:, now: @now)
        deliveries = selected.filter_map do |recipient|
          enrollment = recipient.enrollment
          user = users.fetch(enrollment.user_id)
          joined = captures[user.id] || enrollment.enrolled_at
          timing = policy.timing(user:, learner: true, joined_at: joined, approved_at:,
            catch_up: false, pending: recipient.pending)
          [ user, timing ] if timing
        end
        insert_deliveries(row, deliveries)
      end

      def recipient_keys(user)
        @key_ring ||= RecipientKey.from_env
        @key_ring.all_for(school_id: @school_id, user_id: user.id)
      end

      def insert_deliveries(occurrence, deliveries)
        return 0 if deliveries.empty?

        identity = { school_id: @school_id, occurrence_id: occurrence.id }
        keys = deliveries.to_h { |user, _| [ user.id, recipient_keys(user) ] }
        scope = CohortEmailRecipientDelivery.where(identity)
        existing = scope.where(recipient_key: keys.values.flatten).or(scope.where(recipient_user_id: keys.keys))
          .pluck(:recipient_key, :recipient_user_id)
        stored_keys, stored_users = existing.transpose.map(&:to_set)
        rows = deliveries.filter_map do |user, timing|
          next if stored_users&.include?(user.id) || keys.fetch(user.id).any? { |key| stored_keys&.include?(key) }

          identity.merge(timing, recipient_user_id: user.id, recipient_key: @key_ring.current_for(school_id: @school_id, user_id: user.id),
            state: "planned")
        end
        CohortEmailRecipientDelivery.insert_all(rows, returning: false) if rows.any?
        rows.size
      end

      def locked(cohort_id, revision_id: nil, user_ids: [])
        School.transaction do
          school = School.lock("FOR SHARE").find_by(id: @school_id)
          setting = SchoolSetting.lock("FOR SHARE").find_by(school_id: @school_id)
          next unless school && Gate.new(school, setting).enabled? && setting.cohort_email_activation_version == @activation

          users = User.where(id: user_ids).order(:id).lock("FOR SHARE").index_by(&:id)
          members = SchoolMembership.where(school_id: @school_id, user_id: users.keys).order(:id).lock("FOR SHARE")
            .includes(:school).index_by(&:user_id)
          cohort = cohorts.lock("FOR SHARE").find_by(id: cohort_id)
          next unless cohort

          scope = revisions.where(cohort_id: cohort_id)
          scope = scope.where(id: revision_id) if revision_id
          revision = scope.lock("FOR SHARE").first
          raise RetryPlanning unless revision

          audience = PlanningAudience.new(cohort, users:, memberships: members, now: @now)
          yield cohort, revision, audience, users
        end
      end

      def templates(entries)
        @templates ||= {}
        missing = entries.pluck("template_version_id").uniq - @templates.keys
        @templates.merge!(CohortEmailTemplateVersion.where(school_id: @school_id, id: missing).index_by(&:id)) if missing.any?
        @templates
      end

      def approval_sequence(revision, entry)
        entry.fetch("first_approved_seq") { revision.epoch_first_approval_seq }
      end

      def approval_times(revision, entries)
        sequences = entries.map { |entry| approval_sequence(revision, entry) }.uniq - [ revision.approval_seq ]
        times = if sequences.empty?
          {}
        else
          CohortEmailScheduleRevision.where(school_id: @school_id, cohort_id: revision.cohort_id,
            activation_version: @activation, approval_seq: sequences).pluck(:approval_seq, :approved_at).to_h
        end
        times.merge(revision.approval_seq => revision.approved_at)
      end

      def exhausted?(seconds = MAX_SECONDS) = @monotonic.call - @started >= seconds || (@remaining && @remaining.call <= 0)

      def cohorts = Cohort.where(school_id: @school_id, status: %i[upcoming active completed])

      def revisions
        CohortEmailScheduleRevision.active.where(school_id: @school_id, activation_version: @activation, cohort_id: cohorts.select(:id))
      end

      def pending
        waiting = SchoolMembership.student.pending.where(
          "school_memberships.school_id = cohort_email_trigger_events.school_id AND " \
            "school_memberships.user_id = cohort_email_trigger_events.recipient_user_id"
        ).where("invitation_sent_at IS NULL OR invitation_sent_at < updated_at OR invitation_sent_at <= ?", @now - User::INVITE_LINK_LIFETIME)
        CohortEmailTriggerEvent.pending.where(school_id: @school_id, kind: "first_enrollment")
          .where("NOT EXISTS (?)", waiting.select(1))
          .where("EXISTS (?)", revisions.where("cohort_email_schedule_revisions.cohort_id = cohort_email_trigger_events.cohort_id")
            .where("cohort_email_trigger_events.capture_seq >= cohort_email_schedule_revisions.epoch_first_approval_seq").select(1))
      end

      def occurrences(cohort_id, ids)
        CohortEmailOccurrence.where(school_id: @school_id, cohort_id:, id: ids, state: PlanningEntries::LIVE)
      end

      def student_work(scope)
        scope.where(initial_fanout_completed_at: nil).where("message_snapshot #>> '{rules,audience,students}' = 'true'")
      end

      def staff_work(scope)
        scope.where(staff_fanout_completed_at: nil).where("message_snapshot #>> '{rules,audience,staff}' = 'true'")
      end
    end
    private_constant :Pass
  end
end
