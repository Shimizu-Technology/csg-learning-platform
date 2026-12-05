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
      def initialize(school_id:, now:, monotonic:, key_ring:, remaining:)
        @school_id, @now, @monotonic, @key_ring, @remaining = school_id, now, monotonic, key_ring, remaining
        @started = @monotonic.call
        @backlog = false
      end

      def call(continuation)
        school = School.find_by(id: @school_id)
        setting = SchoolSetting.find_by(school_id: @school_id)
        return { backlog_remaining: false, continuation: nil } unless school && Gate.new(school, setting).enabled?

        @activation = setting.cohort_email_activation_version
        fixed_continuation = initial_pass(continuation.to_h.with_indifferent_access)
        trigger_pass
        { backlog_remaining: @backlog, continuation: fixed_continuation }
      end

      private

      def initial_pass(continuation)
        cursor = continuation[:cohort_id].to_i
        revisit = continuation[:revisit] == true
        candidates = revisions.where(cohort_id: (cursor + 1)..).order(:cohort_id)
        candidates.limit(COHORTS).pluck(:cohort_id, :id).each do |cohort_id, revision_id|
          if exhausted?(MAX_SECONDS / 2.0)
            revisit ||= @backlog
            @backlog = true
            return { cohort_id: cursor, revisit: }
          end

          plan_fixed(cohort_id, revision_id)
          cursor = cohort_id
        end
        revisit ||= @backlog
        unless candidates.where(cohort_id: (cursor + 1)..).exists?
          @backlog ||= revisit
          return
        end

        @backlog = true
        { cohort_id: cursor, revisit: }
      end

      def plan_fixed(cohort_id, revision_id)
        occurrence_ids = locked(cohort_id, revision_id:) do |cohort, revision|
          entries = PlanningEntries.new(cohort, revision, now: @now)
          work = entries.fixed_work
          @backlog = true if work.size > ENTRIES
          page = work.first(ENTRIES)
          existing = entries.lock_existing(page, mode: "FOR SHARE")
          page.filter_map { |entry| entries.occurrence_for(entry, existing)&.id }
        end
        return if occurrence_ids.blank?

        ENROLLMENT_PAGES.times do
          if exhausted?(MAX_SECONDS / 2.0)
            @backlog = true
            return
          end
          break unless fanout_learners(cohort_id, revision_id, occurrence_ids)
        end
        @backlog = true if student_work(occurrences(cohort_id, occurrence_ids)).exists?
        staff_work(occurrences(cohort_id, occurrence_ids)).order(:id).each do |row|
          if exhausted?(MAX_SECONDS / 2.0)
            @backlog = true
            break
          end
          fanout_staff(row, revision_id)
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
          epoch = epoch_approval_at(revision)
          learners = page.filter_map do |enrollment_id, user_id|
            recipient = audience.learner(user_id)
            recipient if recipient&.enrollment&.id == enrollment_id
          end
          captures = CohortEmailTriggerEvent.where(school_id: @school_id, cohort_id:, kind: "first_enrollment",
            recipient_user_id: learners.map { |recipient| recipient.enrollment.user_id }).pluck(:recipient_user_id, :occurred_at).to_h
          rows.each do |row|
            next if row.schedule_revision_id != revision.id || row.resolved_separately?

            eligible = learners.select { |recipient| recipient.enrollment.id > row.initial_fanout_last_enrollment_id }
            plan_learners(row, cohort, audience, users, eligible, epoch, captures:)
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
          epoch = epoch_approval_at(revision)
          timing = policy.timing(user: nil, learner: false, joined_at: nil, epoch_approved_at: epoch, catch_up: false)
          insert_deliveries(row, audience.staff(ids).map { |id| [ users.fetch(id), timing ] }) if timing
          if timing && ids.size == ENROLLMENTS
            @backlog = true
          else
            row.update!(staff_fanout_completed_at: @now)
          end
        end
      end

      def trigger_pass
        seen = []
        TRIGGER_PAGES.times do
          if exhausted?
            @backlog ||= pending.where.not(id: seen).exists?
            break
          end

          page = pending.where.not(id: seen).order(:capture_seq, :id).limit(TRIGGERS).to_a
          page.each do |trigger|
            if exhausted?
              @backlog = true
              return
            end

            seen << trigger.id
            plan_trigger(trigger)
          end
          return if page.size < TRIGGERS
        end
        @backlog ||= pending.where.not(id: seen).exists?
      end

      def plan_trigger(candidate)
        locked(candidate.cohort_id, user_ids: [ candidate.recipient_user_id ].compact) do |cohort, revision, audience, users|
          scope = CohortEmailTriggerEvent.pending.where(school_id: @school_id, cohort_id: cohort.id)
          trigger = scope.find_by(id: candidate.id)
          next unless trigger && trigger.capture_seq >= revision.epoch_first_approval_seq

          learner = audience.learner(trigger.recipient_user_id)
          entries = PlanningEntries.new(cohort, revision, now: @now)
          cursor = trigger.planned_through_entry_key if trigger.planned_revision == revision.revision
          applicable = learner ? entries.for_trigger(trigger) : []
          applicable = applicable.drop_while { |entry| entry.fetch("sequence_entry_key") <= cursor } if cursor
          page = applicable.first(ENTRIES)
          existing = entries.lock_existing(page, trigger:, mode: "FOR SHARE")
          epoch = epoch_approval_at(revision)
          effects = page.filter_map do |entry|
            next unless audience.for_entry(entry, [ learner ], template: templates(page)[entry.fetch("template_version_id")]).any?

            user = users.fetch(trigger.recipient_user_id)
            timing = EnrollmentPolicy.new(entry, cohort:, now: @now).timing(user:, learner: true, joined_at: trigger.occurred_at,
              epoch_approved_at: epoch, catch_up: true, pending: learner.pending)
            next unless timing

            row = entries.occurrence_for(entry, existing, trigger:)
            [ row, user, timing ] if entries.live?(row)
          end
          locked_trigger = scope.lock("FOR NO KEY UPDATE").find_by(id: trigger.id)
          raise ActiveRecord::Rollback unless locked_trigger

          unless locked_trigger.attributes.slice("planned_revision", "planned_through_entry_key") ==
            trigger.attributes.slice("planned_revision", "planned_through_entry_key")
            @backlog = true
            raise ActiveRecord::Rollback
          end

          effects.each { |row, user, timing| insert_deliveries(row, [ [ user, timing ] ]) }
          more = applicable.size > ENTRIES
          locked_trigger.update!(planned: !more, planned_revision: revision.revision,
            planned_through_entry_key: more ? page.last.fetch("sequence_entry_key") : nil)
          @backlog = true if more
        end
      end

      def plan_learners(row, cohort, audience, users, learners, epoch, captures:)
        entry = row.message_snapshot
        selected = audience.for_entry(entry, learners, template: templates([ entry ]).fetch(row.template_version_id))
        policy = EnrollmentPolicy.new(entry, cohort:, now: @now)
        deliveries = selected.filter_map do |recipient|
          enrollment = recipient.enrollment
          user = users.fetch(enrollment.user_id)
          joined = captures[user.id] || enrollment.enrolled_at
          timing = policy.timing(user:, learner: true, joined_at: joined, epoch_approved_at: epoch,
            catch_up: false, pending: recipient.pending)
          [ user, timing ] if timing
        end
        insert_deliveries(row, deliveries)
      end

      def insert_deliveries(occurrence, deliveries)
        return if deliveries.empty?

        @key_ring ||= RecipientKey.from_env
        identity = { school_id: @school_id, occurrence_id: occurrence.id }
        keys = deliveries.to_h { |user, _| [ user.id, @key_ring.all_for(school_id: @school_id, user_id: user.id) ] }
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
          if revision
            audience = PlanningAudience.new(cohort, users:, memberships: members, now: @now)
            yield cohort, revision, audience, users
          else
            @backlog = true
            nil
          end
        end
      rescue PlanningEntries::ConcurrentMaterialization
        @backlog = true
        nil
      end

      def templates(entries)
        @templates ||= {}
        missing = entries.pluck("template_version_id").uniq - @templates.keys
        @templates.merge!(CohortEmailTemplateVersion.where(school_id: @school_id, id: missing).index_by(&:id)) if missing.any?
        @templates
      end

      def epoch_approval_at(revision)
        return revision.approved_at if revision.approval_seq == revision.epoch_first_approval_seq

        CohortEmailScheduleRevision.find_by!(school_id: @school_id, cohort_id: revision.cohort_id,
          approval_seq: revision.epoch_first_approval_seq).approved_at
      end

      def exhausted?(seconds = MAX_SECONDS) = @monotonic.call - @started >= seconds || (@remaining && @remaining.call <= 0)

      def cohorts = Cohort.where(school_id: @school_id, status: %i[upcoming active completed])

      def revisions
        CohortEmailScheduleRevision.active.where(school_id: @school_id, activation_version: @activation, cohort_id: cohorts.select(:id))
      end

      def pending
        CohortEmailTriggerEvent.pending.where(school_id: @school_id, kind: "first_enrollment")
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
