module CohortEmails
  class Planner
    COHORTS = 25
    ENTRIES = 20
    ENROLLMENTS = 100
    ENROLLMENT_PAGES = 2
    TRIGGERS = 50
    TRIGGER_PAGES = 4
    MAX_SECONDS = 10
    LOCK_TIMEOUT = "100ms"

    def initialize(clock: -> { Time.current }, monotonic: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, key_ring: nil)
      @clock, @monotonic, @key_ring = clock, monotonic, key_ring
    end

    def call(school_id:, continuation: nil, remaining: nil, school: nil, setting: nil)
      raise ArgumentError, "Planning requires committed source rows" if School.with_connection(&:transaction_open?)

      School.uncached do
        Pass.new(school_id:, now: @clock.call, monotonic: @monotonic, key_ring: @key_ring, remaining:, school:, setting:).call(continuation)
      end
    end

    def preview_count(school_id:, school: nil, setting: nil)
      Pass.new(school_id:, now: @clock.call, monotonic: @monotonic, key_ring: @key_ring, remaining: nil, school:, setting:).preview_count
    end

    class Pass
      class RetryPlanning < StandardError; end
      private_constant :RetryPlanning

      FIXED_BUDGET = MAX_SECONDS / 3.0
      REVISIT_BUDGET = (MAX_SECONDS * 2) / 3.0
      AUDIT_LOOKBACK = 1.hour
      ACTIVATED_MEMBERSHIP_SQL = <<~SQL.squish.freeze
        EXISTS (
          SELECT 1 FROM school_audit_events
          WHERE school_audit_events.school_id = :audit_school_id
            AND school_audit_events.created_at >= :audit_since
            AND school_audit_events.subject_type = 'SchoolMembership'
            AND school_audit_events.subject_id = school_memberships.id
            AND school_audit_events.action IN ('invite.redeemed', 'membership.state_changed')
            AND school_audit_events.changeset -> 'state' ->> 1 = 'active'
        )
      SQL
      # A restore can happen after its enrollment ID was scanned but before fan-out finishes.
      # Creation is a lower bound even when reapproval carries the occurrence forward.
      ACTIVE_REVISIT_SQL = "school_memberships.state = 'active' AND (enrollments.updated_at >= :occurrence_created_at OR #{ACTIVATED_MEMBERSHIP_SQL})".freeze
      OCCURRENCE_ACTIVE_REVISIT_SQL = "school_memberships.state = 'active' AND (enrollments.updated_at >= cohort_email_occurrences.created_at OR #{ACTIVATED_MEMBERSHIP_SQL})".freeze
      PENDING_REVISIT_SQL = <<~SQL.squish.freeze
        school_memberships.state = 'pending'
        AND school_memberships.invitation_sent_at >= school_memberships.updated_at
        AND school_memberships.invitation_sent_at > :invite_cutoff
      SQL
      OCCURRENCE_PENDING_REVISIT_SQL = <<~SQL.squish.freeze
        cohort_email_occurrences.message_snapshot #>> '{rules,audience,include_pending_students}' = 'true'
        AND cohort_email_occurrences.message_snapshot #>> '{rules,category}' = 'required_logistics'
        AND #{PENDING_REVISIT_SQL}
      SQL
      PLANNER_TRIGGER_KINDS = %w[first_enrollment purchase_fulfilled first_course_open].freeze
      private_constant :FIXED_BUDGET, :REVISIT_BUDGET, :AUDIT_LOOKBACK, :ACTIVATED_MEMBERSHIP_SQL,
        :ACTIVE_REVISIT_SQL, :OCCURRENCE_ACTIVE_REVISIT_SQL, :PENDING_REVISIT_SQL, :OCCURRENCE_PENDING_REVISIT_SQL,
        :PLANNER_TRIGGER_KINDS

      def initialize(school_id:, now:, monotonic:, key_ring:, remaining:, school: nil, setting: nil)
        @school_id, @now, @monotonic, @key_ring, @remaining = school_id, now, monotonic, key_ring, remaining
        @school, @setting = school, setting
        @started = @monotonic.call
        @planned = 0
      end

      def call(continuation)
        school = @school || School.find_by(id: @school_id)
        setting = @setting || SchoolSetting.find_by(school_id: @school_id)
        return { backlog_remaining: false, continuation: nil, planned: 0 } unless school && Gate.new(school, setting).enabled?

        @activation = setting.cohort_email_activation_version
        cursor = continuation.to_h.with_indifferent_access
        cursor = {} unless cursor[:activation_version] == @activation
        fixed = cursor[:fixed].to_h.with_indifferent_access
        revisit = cursor[:revisit].to_h.with_indifferent_access
        triggers = cursor[:triggers].to_h.with_indifferent_access
        fixed = initial_pass(fixed) unless fixed[:done]
        revisit = revisit_pass(revisit) unless revisit[:done]
        triggers = trigger_pass(triggers) unless triggers[:done]

        # Finish one sweep of all scans before restarting any. A retry
        # can request a fresh sweep without reopening a completed scan here.
        complete = fixed[:done] && revisit[:done] && triggers[:done]
        next_cursor = { activation_version: @activation, fixed:, revisit:, triggers: } unless complete
        {
          backlog_remaining: !complete || fixed[:revisit] || revisit[:revisit] || triggers[:revisit],
          continuation: next_cursor,
          planned: @planned
        }
      end

      def preview_count
        school = @school || School.find_by(id: @school_id)
        setting = @setting || SchoolSetting.find_by(school_id: @school_id)
        return 0 unless school && Gate.new(school, setting).enabled?

        @activation = setting.cohort_email_activation_version
        fixed_count = revisions.includes(:cohort).order(:cohort_id).limit(COHORTS).sum do |revision|
          entries = PlanningEntries.new(revision.cohort, revision, now: @now)
          entries.fixed_work.first(ENTRIES).size + entries.manual_work.limit(ENTRIES).count
        end
        min_created_at = base_completed_fixed_occurrences.minimum(:created_at)
        revisit_count = if min_created_at
          @revisit_audit_since = min_created_at - AUDIT_LOOKBACK
          completed_fixed_occurrences.limit(ENTRIES).count
        else
          0
        end
        trigger_count = pending.limit(TRIGGERS * TRIGGER_PAGES).count
        fixed_count + revisit_count + trigger_count
      end

      private

      def initial_pass(continuation)
        cursor = continuation[:cohort_id].to_i
        revisit = continuation[:revisit] == true
        candidates = revisions.where(cohort_id: (cursor + 1)..).order(:cohort_id)
        batch = candidates.limit(COHORTS + 1).pluck(:cohort_id, :id)
        more_cohorts = batch.size > COHORTS
        stopped = false
        batch.first(COHORTS).each do |cohort_id, revision_id|
          if exhausted?(FIXED_BUDGET)
            stopped = true
            break
          end

          revisit = true if work_remains? { plan_fixed(cohort_id, revision_id) }
          cursor = cohort_id
        end
        done = !stopped && !more_cohorts && !exhausted?(FIXED_BUDGET)
        { cohort_id: cursor, done:, revisit: }
      end

      def plan_fixed(cohort_id, revision_id)
        occurrence_ids, revisit = locked(cohort_id, revision_id:) do |cohort, revision|
          entries = PlanningEntries.new(cohort, revision, now: @now)
          work = entries.fixed_work
          page = work.first(ENTRIES)
          existing = entries.lock_existing(page, mode: "FOR SHARE")
          ids = page.filter_map { |entry| entries.occurrence_for(entry, existing)&.id }
          manual = entries.manual_work.order(:id).limit(ENTRIES + 1).ids
          [ ids + manual.first(ENTRIES), work.size > ENTRIES || manual.size > ENTRIES ]
        end
        return revisit if occurrence_ids.blank?

        ENROLLMENT_PAGES.times do
          return true if exhausted?(FIXED_BUDGET)

          break unless fanout_learners(cohort_id, revision_id, occurrence_ids)
        end
        revisit ||= student_work(occurrences(cohort_id, occurrence_ids)).exists?
        staff_work(occurrences(cohort_id, occurrence_ids)).order(:id).each do |row|
          return true if exhausted?(FIXED_BUDGET)

          revisit = true if fanout_staff(row, revision_id)
        end
        revisit
      end

      def revisit_pass(continuation)
        occurrence_id = continuation[:occurrence_id].to_i
        enrollment_id = continuation[:enrollment_id].to_i
        revisit = continuation[:revisit] == true
        return { occurrence_id:, enrollment_id:, done: false, revisit: } if exhausted?(REVISIT_BUDGET)

        min_created_at = base_completed_fixed_occurrences.minimum(:created_at)
        return { occurrence_id:, enrollment_id: 0, done: true, revisit: } unless min_created_at

        @revisit_audit_since = min_created_at - AUDIT_LOOKBACK
        row_budget = ENROLLMENT_PAGES * ENROLLMENTS
        rows_scanned = 0
        checked = 0

        if occurrence_id.positive? && enrollment_id.positive?
          candidate = completed_fixed_occurrences.includes(:cohort).find_by(id: occurrence_id)
          if candidate.nil? || candidate.resolved_separately? || enrollment_id >= candidate.initial_fanout_last_enrollment_id
            enrollment_id = 0
          else
            checked += 1
            status, enrollment_id, rows_scanned = revisit_occurrence(candidate, after_id: enrollment_id, rows_scanned:, row_budget:)
            revisit = true if status == :retry
            return { occurrence_id:, enrollment_id:, done: false, revisit: } if status == :paused

            enrollment_id = 0
          end
        end

        remaining_slots = ENTRIES - checked
        more_occurrences = false
        stopped = false
        if remaining_slots.positive? && rows_scanned < row_budget && !exhausted?(REVISIT_BUDGET)
          batch = completed_fixed_occurrences.includes(:cohort).where(id: (occurrence_id + 1)..).order(:id).limit(remaining_slots + 1).to_a
          more_occurrences = batch.size > remaining_slots
          batch.first(remaining_slots).each do |candidate|
            if rows_scanned >= row_budget || exhausted?(REVISIT_BUDGET)
              stopped = true
              break
            end

            if candidate.resolved_separately?
              occurrence_id = candidate.id
              next
            end

            status, next_enrollment_id, rows_scanned = revisit_occurrence(candidate, after_id: 0, rows_scanned:, row_budget:)
            revisit = true if status == :retry
            if status == :paused
              return {
                occurrence_id: next_enrollment_id.positive? ? candidate.id : occurrence_id,
                enrollment_id: next_enrollment_id,
                done: false,
                revisit:
              }
            end

            occurrence_id = candidate.id
            enrollment_id = 0
          end
        else
          more_occurrences = completed_fixed_occurrences.where(id: (occurrence_id + 1)..).exists?
        end

        done = enrollment_id.zero? && !stopped && !more_occurrences && !exhausted?(REVISIT_BUDGET)
        { occurrence_id:, enrollment_id:, done:, revisit: }
      end

      def revisit_occurrence(candidate, after_id:, rows_scanned:, row_budget:)
        pending_allowed = candidate.message_snapshot.dig("rules", "audience", "include_pending_students") == true &&
          candidate.message_snapshot.dig("rules", "category") == "required_logistics"

        while rows_scanned < row_budget
          return [ :paused, after_id, rows_scanned ] if exhausted?(REVISIT_BUDGET)

          limit = [ ENROLLMENTS, row_budget - rows_scanned ].min
          page = newly_eligible_enrollments(candidate, after_id:, pending_allowed:, limit:)
          return [ :done, 0, rows_scanned ] if page.empty?

          rows_scanned += page.size
          return [ :retry, 0, rows_scanned ] if revisit_occurrence_page(candidate, page) == :retry

          after_id = page.last.first
          return [ :done, 0, rows_scanned ] if page.size < limit || after_id >= candidate.initial_fanout_last_enrollment_id
        end

        [ :paused, after_id, rows_scanned ]
      end

      def revisit_occurrence_page(candidate, page)
        locked(candidate.cohort_id, revision_id: candidate.schedule_revision_id, user_ids: page.map(&:last)) do |cohort, revision, audience, users|
          row = occurrences(cohort.id, [ candidate.id ]).where.not(initial_fanout_completed_at: nil)
            .lock("FOR NO KEY UPDATE").first
          next unless row && row.schedule_revision_id == revision.id && !row.resolved_separately?

          approved_at = approval_times(revision, [ row.message_snapshot ])[approval_sequence(revision, row.message_snapshot)]
          next unless approved_at

          learners = page.filter_map do |enrollment_id, user_id|
            recipient = audience.learner(user_id)
            recipient if recipient&.enrollment&.id == enrollment_id
          end
          next if learners.empty?

          captures = CohortEmailTriggerEvent.where(school_id: @school_id, cohort_id: cohort.id, kind: "first_enrollment",
            recipient_user_id: learners.map { |recipient| recipient.enrollment.user_id }).pluck(:recipient_user_id, :occurred_at).to_h
          plan_learners(row, cohort, audience, users, learners, approved_at, captures:)
        end
        :ok
      rescue RetryPlanning, PlanningEntries::ConcurrentMaterialization, ActiveRecord::LockWaitTimeout
        :retry
      end

      def base_completed_fixed_occurrences
        CohortEmailOccurrence.where(
          school_id: @school_id,
          schedule_revision_id: revisions.select(:id),
          source_kind: "fixed_schedule",
          state: PlanningEntries::LIVE
        )
          .where.not(initial_fanout_completed_at: nil)
          .where("initial_fanout_last_enrollment_id > 0")
          .where("expires_at IS NULL OR expires_at > ?", @now)
          .where("message_snapshot #>> '{rules,audience,students}' = 'true'")
      end

      def completed_fixed_occurrences
        base_completed_fixed_occurrences
          .where("EXISTS (?)", revisit_enrollment_candidates(occurrence_scope: true).select(1))
      end

      def newly_eligible_enrollments(occurrence, after_id:, pending_allowed:, limit: ENROLLMENTS)
        revisit_enrollment_candidates(occurrence:, after_id:, pending_allowed:).order(:id).limit(limit).pluck(:id, :user_id)
      end

      def revisit_enrollment_candidates(occurrence_scope: false, occurrence: nil, after_id: 0, pending_allowed: nil)
        scope = Enrollment.active(at: @now)
          .joins(<<~SQL.squish)
            INNER JOIN school_memberships ON school_memberships.user_id = enrollments.user_id
              AND school_memberships.school_id = enrollments.school_id
            INNER JOIN users ON users.id = enrollments.user_id
          SQL
          .merge(SchoolMembership.student)
          .merge(User.not_archived)
          .where("BTRIM(users.email) <> ''")
          .where.not(user_id: DataDeletionRequest.excluding_from_grade_exports.select(:user_id))

        if occurrence_scope
          audit_since = @revisit_audit_since || (base_completed_fixed_occurrences.minimum(:created_at) || @now) - AUDIT_LOOKBACK
          planned = CohortEmailRecipientDelivery
            .where("cohort_email_recipient_deliveries.school_id = cohort_email_occurrences.school_id")
            .where("cohort_email_recipient_deliveries.occurrence_id = cohort_email_occurrences.id")
            .where("cohort_email_recipient_deliveries.recipient_user_id = enrollments.user_id")
          scope
            .joins("INNER JOIN cohorts ON cohorts.id = enrollments.cohort_id AND cohorts.curriculum_id = enrollments.curriculum_id")
            .where("enrollments.school_id = cohort_email_occurrences.school_id")
            .where("enrollments.cohort_id = cohort_email_occurrences.cohort_id")
            .where("enrollments.id <= cohort_email_occurrences.initial_fanout_last_enrollment_id")
            .where("NOT EXISTS (?)", planned.select(1))
            .where("(#{OCCURRENCE_ACTIVE_REVISIT_SQL}) OR (#{OCCURRENCE_PENDING_REVISIT_SQL})",
              audit_school_id: @school_id, audit_since:, invite_cutoff: @now - User::INVITE_LINK_LIFETIME)
        else
          audit_since = occurrence.created_at - AUDIT_LOOKBACK
          planned = CohortEmailRecipientDelivery.where(school_id: @school_id, occurrence_id: occurrence.id)
            .where.not(recipient_user_id: nil)
          scope = scope
            .where(school_id: @school_id, cohort_id: occurrence.cohort_id, curriculum_id: occurrence.cohort.curriculum_id,
              id: (after_id + 1)..occurrence.initial_fanout_last_enrollment_id)
            .where.not(user_id: planned.select(:recipient_user_id))
          if pending_allowed
            scope.where("(#{ACTIVE_REVISIT_SQL}) OR (#{PENDING_REVISIT_SQL})",
              audit_school_id: @school_id, audit_since:, occurrence_created_at: occurrence.created_at,
              invite_cutoff: @now - User::INVITE_LINK_LIFETIME)
          else
            scope.where(ACTIVE_REVISIT_SQL, audit_school_id: @school_id, audit_since:, occurrence_created_at: occurrence.created_at)
          end
        end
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
          timing = policy.timing(user: nil, learner: false, joined_at: manual_at(row), approved_at:, catch_up: false) if approved_at
          insert_deliveries(row, audience.staff(ids).map { |id| [ users.fetch(id), timing ] }) if timing
          next true if timing && ids.size == ENROLLMENTS

          row.update!(staff_fanout_completed_at: @now)
          false
        end
      end

      def trigger_pass(cursor)
        after = cursor.values_at(:capture_seq, :id)
        revisit = cursor[:revisit] == true
        stopped = false
        TRIGGER_PAGES.times do
          if exhausted?
            stopped = true
            break
          end

          page = triggers_after(after).order(:capture_seq, :id).limit(TRIGGERS).to_a
          page.each do |trigger|
            if exhausted?
              stopped = true
              break
            end

            revisit = true if work_remains? { plan_trigger(trigger) }
            after = [ trigger.capture_seq, trigger.id ]
          end
          break if stopped
          break if page.size < TRIGGERS
        end

        done = !stopped && !triggers_after(after).exists?
        { capture_seq: after.first, id: after.last, done:, revisit: }
      end

      def work_remains?
        yield
      rescue RetryPlanning, PlanningEntries::ConcurrentMaterialization, ActiveRecord::LockWaitTimeout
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
          write_trigger_page(scope, trigger, entries, effects, user, cohort:) do |locked_trigger|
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

        transitions = SchoolAuditEvent.where(school_id: @school_id, subject_type: "SchoolMembership", subject_id: membership.id)
          .where("changeset -> 'state' IS NOT NULL AND created_at >= ?", trigger.occurred_at)
          .order(:created_at, :id)
        first_change, changed_at = transitions.pick(:changeset, :created_at)
        first_state = first_change&.fetch("state", nil)
        pending_at_capture = first_state&.first == "pending" ||
          (first_state == [ nil, "pending" ] && changed_at == trigger.occurred_at)
        return trigger.occurred_at unless pending_at_capture

        transitions.where("changeset -> 'state' = ?::jsonb", '["pending","active"]').pick(:created_at) || trigger.occurred_at
      end

      def write_trigger_page(scope, trigger, entries, effects, user, cohort: nil)
        page = effects.map(&:first)
        existing = entries.lock_existing(page, trigger:, mode: "FOR SHARE")
        deliveries = effects.filter_map do |entry, timing|
          row = entries.occurrence_for(entry, existing, trigger:)
          if entries.live?(row)
            [ row, timing, false ]
          elsif entry["review_required"] && entries.held_for_review?(row)
            [ row, timing, true ]
          end
        end

        locked = scope.lock("FOR NO KEY UPDATE").find_by(id: trigger.id)
        raise ActiveRecord::Rollback unless locked

        progress = %w[planned_revision planned_through_entry_key]
        raise RetryPlanning unless locked.attributes.slice(*progress) == trigger.attributes.slice(*progress)

        held_attention = []
        deliveries.each do |row, timing, held|
          if held
            insert_deliveries(row, [ [ user, timing.merge(next_eligible_at: nil) ] ],
              state: "review_required", reason_code: "reapproval_required")
            if cohort && EffectiveDateObserver.required_entry?(row.message_snapshot)
              held_attention << {
                dedupe_key: "reapproval_required:occurrence:#{row.id}",
                schedule_revision_id: row.schedule_revision_id,
                occurrence_id: row.id
              }
            end
          else
            insert_deliveries(row, [ [ user, timing ] ])
          end
        end
        EffectiveDateObserver.record_unmaterialized_attention!(cohort:, items: held_attention) if cohort && held_attention.any?
        yield locked if block_given?
      end

      def plan_learners(row, cohort, audience, users, learners, approved_at, captures:)
        entry = row.message_snapshot
        selected = audience.for_entry(entry, learners, template: templates([ entry ]).fetch(row.template_version_id))
        policy = EnrollmentPolicy.new(entry, cohort:, now: @now)
        deliveries = selected.filter_map do |recipient|
          enrollment = recipient.enrollment
          user = users.fetch(enrollment.user_id)
          joined = manual_at(row) || captures[user.id] || enrollment.enrolled_at
          timing = policy.timing(user:, learner: true, joined_at: joined, approved_at:,
            catch_up: false, pending: recipient.pending)
          [ user, timing ] if timing
        end
        insert_deliveries(row, deliveries)
      end

      # A manual occasion sends from its confirmation, to learners already
      # enrolled as well as new ones.
      def manual_at(row)
        row.scheduled_at if row.source_kind == "manual"
      end

      def recipient_keys(user)
        @key_ring ||= RecipientKey.from_env
        @key_ring.all_for(school_id: @school_id, user_id: user.id)
      end

      def insert_deliveries(occurrence, deliveries, state: "planned", reason_code: nil)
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
            state:, reason_code:)
        end
        CohortEmailRecipientDelivery.insert_all(rows, returning: false) if rows.any?
        @planned += rows.size
        rows.size
      end

      def locked(cohort_id, revision_id: nil, user_ids: [])
        School.transaction do
          School.connection.execute("SET LOCAL lock_timeout = #{School.connection.quote(LOCK_TIMEOUT)}")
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
        CohortEmailTriggerEvent.pending.where(school_id: @school_id, kind: PLANNER_TRIGGER_KINDS)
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
