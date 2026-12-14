module CohortEmails
  # "Also email" on a cohort Update. A school admin previews the email an
  # Update would send and confirms it; the confirmation is stored on the Update
  # (announcements.cohort_email_options). Posting the Update now queues one
  # email occasion in the same transaction, and each learner gets their own
  # copy at the next eligible hourly tick. Posting again or editing the text
  # never queues a second one.
  #
  # The confirmation covers the title, body, audience and cohort (the
  # fingerprint), the category, the signer, the send time and the activation
  # version. Saving different text without confirming again clears it, and an
  # instructor posting or scheduling clears it. A posted Update whose words
  # change without a fresh confirmation holds its unsent email for review; a
  # fresh confirmation sends the new words instead. Archiving the Update
  # (DELETE, or PATCH to archived) stops unsent email. An admin whose account
  # deletion completed cannot confirm, and posting or scheduling a draft
  # another admin confirmed posts it in the app only.
  #
  # A scheduled Update keeps its confirmation until the hourly tick posts it
  # (ScheduledAnnouncementPublisher). The tick queues the email in the posting
  # transaction when the confirmation still covers the Update, the activation
  # is current and the confirming admin can still confirm. When that admin
  # lost their authority, the occasion is queued held for the ordinary
  # "Signer needs reassignment" review until a current admin confirms it
  # again. The in-app post follows the scheduler's own permission either way.
  # Turning email off, archiving, an edit, an instructor posting or
  # scheduling, posting it now, or a tick that can't email it clears a held
  # confirmation as it clears a given one, so nothing is queued for it.
  #
  # With the school's cohort email off, nothing here runs: no locks, no
  # writes, and Updates post exactly as before.
  #
  # Lock order, inside the Update's transaction: school (L1) and school
  # setting (L2) FOR SHARE, users (L4) and memberships (L5) FOR SHARE in id
  # order, the Update's cohorts FOR SHARE (L6), the Update itself FOR UPDATE
  # (L6a), dispatch control (L7), configuration and role mappings (L8) FOR
  # SHARE, then the occurrence (L10), deliveries (L11) and attention items
  # (L12). Deletion completion and revocation (DeletionHandler) take the
  # Update after the cohort too.
  class UpdateEmail
    SOURCE_KIND = "announcement".freeze
    OPEN = OneOffEmail::OPEN
    REPLANNABLE = OneOffEmail::REPLANNABLE
    PENDING_AND_AUTHORIZED = (ScheduleReconciler::PENDING_DELIVERIES + %w[authorized]).freeze
    REVIEW_ITEMS = OneOffEmail::REVIEW_ITEMS
    HOLD_ITEM = "required_mail_held".freeze
    STOPPED_REVIEW_ITEMS = (REVIEW_ITEMS + [ HOLD_ITEM ]).freeze
    HELD_REASON = "reapproval_required".freeze
    AMBIGUOUS_HELD_REASON = "reapproval_after_ambiguous_attempt".freeze
    STOPPED_REASON = "update_archived".freeze
    AUDIENCE = { "students" => true, "staff" => false }.freeze
    # Who still has a stake in a stored confirmation: DeletionHandler scrubs these.
    PERSON_KEYS = %w[actor_id signer_user_id].freeze
    # When each learner's copy goes: in the learner's own time zone, or the school's.
    SEND_TIMES = %w[learner_local school].freeze
    DEFAULT_SEND_TIME = "school".freeze
    SCHEDULED_DEFAULT_SEND_TIME = "learner_local".freeze
    # Cleared confirmations that a current admin can confirm again: the tick
    # queues their email held for review.
    HELD_AT_PUBLICATION = %w[authority_lost].freeze

    Request = Data.define(:enabled, :category, :signer_role_key, :preview_digest, :activation_version, :send_time)

    class Unavailable < ScheduleApprover::Unavailable; end
    class Conflict < ScheduleApprover::Conflict; end
    # The Update gained a confirmation between the unlocked read and the row
    # lock. The controller runs the save again with the email locks.
    class Retry < StandardError; end

    def self.occurrence_key(announcement_id) = "announcement:#{announcement_id}"

    # nil when the request says nothing about email. Raises Unavailable on a
    # malformed value.
    def self.request(raw)
      return nil if raw.nil?

      raw = raw.to_unsafe_h if raw.respond_to?(:to_unsafe_h)
      invalid = -> { raise Unavailable.new("invalid_request", "Preview the email and confirm it again.") }
      invalid.call unless raw.is_a?(Hash)
      raw = raw.stringify_keys
      invalid.call unless [ true, false ].include?(raw["enabled"])
      unless raw["enabled"]
        return Request.new(enabled: false, category: nil, signer_role_key: nil, preview_digest: nil, activation_version: nil, send_time: nil)
      end

      category, signer, digest, version = raw.values_at("category", "signer_role_key", "preview_digest", "activation_version")
      send_time = raw["send_time"]
      unless AdHocIntent::CATEGORIES.include?(category) && signer.is_a?(String) && PhaseBindingValidator.key?(signer) &&
          digest.is_a?(String) && version.is_a?(Integer) && (send_time.nil? || SEND_TIMES.include?(send_time))
        invalid.call
      end
      Request.new(enabled: true, category:, signer_role_key: signer, preview_digest: digest, activation_version: version, send_time:)
    end

    def self.storage_ready? = Announcement.column_names.include?("cohort_email_options")

    def self.default_send_time(scheduled_for: nil)
      scheduled_for.present? ? SCHEDULED_DEFAULT_SEND_TIME : DEFAULT_SEND_TIME
    end

    def self.resolve_send_time(send_time, scheduled_for: nil)
      send_time.nil? ? default_send_time(scheduled_for:) : send_time
    end

    def self.send_time_of(options) = SEND_TIMES.include?(options["send_time"]) ? options["send_time"] : DEFAULT_SEND_TIME

    # Canonical UTC ISO 8601 instant for a scheduled publication time, or nil
    # when immediate or unscheduled. Equivalent offsets normalize identically.
    def self.normalize_scheduled_for(value, strict: false)
      return nil if value.nil? || value == ""

      time = if value.is_a?(Time) || value.is_a?(ActiveSupport::TimeWithZone)
        value
      elsif value.is_a?(String) && Iso8601TimeInput.explicit_offset?(value)
        begin
          Time.iso8601(value.strip)
        rescue ArgumentError
          nil
        end
      end
      if time.nil?
        raise Unavailable.new("invalid_scheduled_for", "Send time must be an ISO 8601 time with a UTC offset.") if strict

        return nil
      end

      time.utc.iso8601(6)
    end

    def self.scheduled_for_of(announcement)
      announcement.draft? && announcement.scheduled_for.present? ? normalize_scheduled_for(announcement.scheduled_for) : nil
    end

    # The school's cohort email switch, read without locks. Off (or schools
    # off) means the Update takes the ordinary path.
    def self.enabled_for?(context)
      return false unless SchoolContext.enabled? && context
      return false unless SchoolContext.active_slugs.include?(context.school_slug)

      setting = SchoolSetting.for_context(context)
      return false unless setting && SchoolSetting.column_names.include?("cohort_email_activation_version") &&
        storage_ready?

      Gate.new(School.find(context.school_id), setting).enabled?
    end

    # Title, body, audience and cohort. A change to any of them is a material edit.
    def self.fingerprint(title:, body:, audience:, cohort_id:)
      ApprovedInputs.digest([ "update", title.to_s, body.to_s, audience.to_s, cohort_id&.to_i ])
    end

    def self.fingerprint_of(announcement)
      fingerprint(title: announcement.title, body: announcement.body, audience: announcement.audience, cohort_id: announcement.cohort_id)
    end

    # What the admin reviewed: the Update's fingerprint, the category, the
    # signer, the send time when it isn't the school's, and the scheduled
    # instant when scheduled. Immediate school-time calls keep the #781 digest.
    def self.confirmation_digest(fingerprint, category, signer, send_time = DEFAULT_SEND_TIME, scheduled_for: nil)
      normalized_schedule = normalize_scheduled_for(scheduled_for)
      parts = [ fingerprint, category, signer.except(:issue, :label).deep_stringify_keys ]
      parts << send_time unless send_time == DEFAULT_SEND_TIME
      parts << { "scheduled_for" => normalized_schedule } if normalized_schedule
      ApprovedInputs.digest(parts)
    end

    def self.consented?(options) = options.is_a?(Hash) && options["consent"] == true

    # A stored confirmation the tick may act on: one still given, or one held
    # for a current admin. Anything else posts in-app without the email locks.
    def self.publication_candidate?(options) = consented?(options) || held?(options)

    # A confirmation cleared for a current admin to confirm again, with no email queued yet.
    def self.held?(options)
      options.is_a?(Hash) && HELD_AT_PUBLICATION.include?(options["cleared_reason"]) && options["occurrence_id"].nil?
    end

    def initialize(context:, actor:, request: nil, clock: -> { Time.current })
      @context, @actor, @request, @clock = context, actor, request, clock
    end

    attr_reader :request

    # ---- composer reads -------------------------------------------------

    # Signer choices, audience size and the send window for one cohort.
    def options(cohort_id)
      school, setting = enabled_school!
      require_admin!
      cohort = @context.cohorts.find(cohort_id)
      now = @clock.call
      assignments = SignerResolver.assignments_for(cohort).order(:id).to_a
      signers = AdHocIntent.signer_options(cohort, admin_id: @actor.id, school:, setting:, assignments:)
      learners, = AdHocIntent.estimate(cohort, context: @context, now:, students: true, staff: false)
      {
        activation_version: setting.cohort_email_activation_version, archived: cohort.archived?,
        signers: signers.map { |signer| signer_json(signer) }, audience: { students: learners.size },
        send_window: send_window(inputs_for(cohort, school, setting, nil, now)), validity_days: AdHocIntent::VALIDITY_DAYS
      }
    end

    # The email one learner would get, with the digest the save must carry.
    def preview(cohort_id, params)
      school, setting = enabled_school!
      require_admin!
      cohort = @context.cohorts.find(cohort_id)
      raise Unavailable.new("archived_cohort", "Archived cohorts cannot send email.") if cohort.archived?

      params = params.to_h.stringify_keys
      title = params["title"].is_a?(String) ? params["title"] : ""
      body = params["body"].is_a?(String) ? Announcement.normalize_value_for(:body, params["body"]) : ""
      draft = draft_for(title, body, params["category"], params["signer_role_key"])
      scheduled_for = self.class.normalize_scheduled_for(params["scheduled_for"], strict: true)
      send_time = self.class.resolve_send_time(params["send_time"], scheduled_for:)
      raise Unavailable.new("invalid_send_time", "Choose when each learner gets the email.") unless SEND_TIMES.include?(send_time)

      now = @clock.call
      assignments = SignerResolver.assignments_for(cohort).order(:id).to_a
      signer = choose_signer!(cohort, school, setting, assignments, draft.signer_role_key, @actor.id)
      inputs = inputs_for(cohort, school, setting, nil, now)
      snapshot = snapshot_for(draft, signer, inputs, send_time, now)
      copy = render!(cohort, school, setting, inputs, snapshot, signer, now)
      learners, = AdHocIntent.estimate(cohort, context: @context, now:, students: true, staff: false, category: draft.category)
      fingerprint = self.class.fingerprint(title:, body:, audience: "cohort", cohort_id: cohort.id)
      {
        preview: copy.merge(category: draft.category, signer: signer_json(signer)),
        audience: { students: learners.size }, send_window: send_window(inputs), send_time:,
        activation_version: setting.cohort_email_activation_version,
        preview_digest: self.class.confirmation_digest(fingerprint, draft.category, signer, send_time, scheduled_for:)
      }
    end

    # ---- the Update's save ----------------------------------------------

    # True when this save has to take the email locks: the school's switch is
    # on and the request asks about email or the Update holds options.
    def involved?(announcement)
      return @involved if defined?(@involved)

      @involved = self.class.enabled_for?(@context) && (@request&.enabled || announcement.cohort_email_options.present?)
    end

    def involve! = (@involved = true)

    # Only a school admin can explicitly change an Update's email choice.
    def refuse_request!
      return unless @request

      if @request.enabled && !self.class.enabled_for?(@context)
        raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
      end
      require_admin!
    end

    # L1, L2, L4, L5, L6, before the Update's own row lock. cohort_ids are the
    # Update's cohort before and after this save; recipient_cohort is where
    # it would post with email now.
    def lock_prefix!(announcement, cohort_ids:, recipient_cohort: nil)
      @school = School.lock("FOR SHARE").find(@context.school_id) # L1
      @setting = SchoolSetting.for_context(@context)
      @setting&.lock!("FOR SHARE") # L2
      @enabled = @setting.present? && Gate.new(@school, @setting).enabled?
      raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable") if @request&.enabled && !@enabled

      @now = @clock.call
      stored = announcement.cohort_email_options || {}
      recipients = candidate_learner_ids(recipient_cohort)
      reconfirm_recipient_ids = signer_reconfirm_recipient_ids(announcement, stored)
      ids = ([ @actor&.id ] + stored.values_at(*PERSON_KEYS) + recipients + reconfirm_recipient_ids).compact.map(&:to_i).uniq
      @locked_user_ids = ids.to_set
      @locked_cohort_ids = cohort_ids.compact.map(&:to_i).uniq.to_set
      @locked_recipient_cohort_id = recipient_cohort&.id
      @users = User.where(id: ids).order(:id).lock("FOR SHARE").to_a # L4
      @memberships = @context.memberships.where(user_id: @users.map(&:id)).order(:id).lock("FOR SHARE").to_a # L5
      @cohorts = @context.cohorts.where(id: @locked_cohort_ids.to_a).order(:id).lock("FOR SHARE").to_a # L6
      @prefix_key = self.class.prefix_key(announcement)
    end

    # Under the Update's row lock (L6a): verify that every confirmer/signer and
    # cohort needed by the locked row was already included in L4-L6. If a
    # concurrent writer changed them before L6a, restart from L1.
    def verify_locked_prefix!(announcement, posting: false, target_cohort_id: nil)
      return unless @enabled

      stored = announcement.cohort_email_options || {}
      people = stored.values_at(*PERSON_KEYS).compact.map(&:to_i)
      raise Retry if people.any? { |id| !@locked_user_ids.include?(id) }

      cohort_id = announcement.cohort_id&.to_i
      raise Retry if cohort_id && !@locked_cohort_ids.include?(cohort_id)

      target_id = target_cohort_id&.to_i
      raise Retry if posting && target_id && @locked_recipient_cohort_id != target_id
    end

    # Check recipients again after locking the cohort and Update. A concurrent
    # enrollment restart can add a recipient who wasn't in the initial read.
    def covers?(announcement)
      return false unless @prefix_key == self.class.prefix_key(announcement)

      cohort = @cohorts.find { |record| record.id == @locked_recipient_cohort_id }
      Cohort.uncached { candidate_learner_ids(cohort).all? { |id| @locked_user_ids.include?(id) } }
    end

    def candidate_learner_ids(cohort)
      return [] unless cohort && @enabled

      learners, = AdHocIntent.candidate_ids(cohort, context: @context, now: @now, students: true, staff: false)
      learners
    end
    private :candidate_learner_ids

    # Signer-reviewed learners on a posted Update's email: any later
    # reconfirmation, edit hold, turn-off or archive decides them under L4/L5.
    def signer_reconfirm_recipient_ids(announcement, stored)
      return [] unless @enabled && announcement.persisted? && !announcement.draft? && announcement.cohort_id
      return [] unless @request&.enabled || stored.present?

      occurrence_id = CohortEmailOccurrence.uncached do
        stored["occurrence_id"] || occurrence_for(announcement, stored)&.id
      end
      AdHocIntent.signer_reconfirm_recipient_ids(school_id: @context.school_id, occurrence_id:)
    end
    private :signer_reconfirm_recipient_ids

    # The cohort and the people a stored confirmation names.
    def self.prefix_key(announcement)
      options = announcement.cohort_email_options || {}
      [ announcement.cohort_id, options.values_at(*PERSON_KEYS).compact.map(&:to_i) ]
    end

    # L7, L8, after the Update's row lock.
    def lock_cohort_rows!(cohort)
      return unless @enabled && cohort

      @cohort = @cohorts.find { |row| row.id == cohort.id } || cohort
      @context.scope(CohortEmailDispatchControl).where(cohort_id: cohort.id).lock("FOR SHARE").load # L7
      @configuration = @context.scope(CohortEmailConfiguration).where(cohort_id: cohort.id).lock("FOR SHARE").first # L8
      @assignments = SignerResolver.assignments_for(cohort).order(:id).lock("FOR SHARE").to_a # L8
    end

    # Under every lock, after the request's changes are assigned and before
    # the save. Decides what happens to the stored confirmation and what the
    # save does to email. Raises Unavailable or Conflict to refuse the save.
    # admin: whether the person saving is a current school admin.
    def prepare!(announcement, posting:, admin:, scheduling: false)
      @announcement, @posting, @plan, @scheduled_publication = announcement, posting, nil, false
      return unless @enabled
      if @request && !admin
        raise SchoolContext::Denied.new("Only school admins can control a cohort Update's email.", code: "forbidden")
      end

      stored = announcement.cohort_email_options.presence || {}
      fingerprint = self.class.fingerprint_of(announcement)
      material = stored["fingerprint"].present? && stored["fingerprint"] != fingerprint
      occurrence = occurrence_for(announcement, stored)
      posted_before = !announcement.draft? && !posting
      # Archived by this save (PATCH status archived): the same as DELETE.
      archiving = announcement.archived? && announcement.will_save_change_to_status?

      if announcement.archived? && @request&.enabled
        raise Unavailable.new("update_archived", "Archived Updates cannot send email.")
      end

      if archiving
        options = cleared(stored, "archived")
        @plan = :stop
      elsif @request&.enabled
        unless announcement.cohort? && announcement.cohort_id
          raise Unavailable.new("cohort_only", "Email goes only with an Update for one cohort.")
        end
        if posted_before && occurrence.nil?
          raise Unavailable.new("already_posted", "This Update was posted without email. Post a new Update to email it.")
        end

        options = confirm!(announcement, fingerprint)
        if posted_before && occurrence
          occurrence = occurrence_for(announcement, stored, lock: true) # L10
          return if current_confirmation?(occurrence, stored, options)
        end

        @plan = if posting then :queue
        elsif occurrence then :reconfirm
        end
      elsif @request # turned off
        options = cleared(stored, "turned_off")
        @plan = :stop if posted_before && occurrence
      elsif self.class.consented?(stored) || self.class.held?(stored)
        scheduling = announcement.draft? && announcement.scheduled_for.present? && (scheduling || announcement.will_save_change_to_scheduled_for?)
        stored_schedule = self.class.normalize_scheduled_for(stored["scheduled_for"])
        current_schedule = self.class.scheduled_for_of(announcement)
        schedule_changed = !posted_before && stored_schedule != current_schedule
        reason = if !admin && posting then "instructor_post"
        elsif !admin && scheduling then "instructor_schedule"
        # The admin posting or scheduling someone else's confirmation must still be one.
        elsif (posting || scheduling) && actor_lost? then "authority_lost"
        elsif material then "material_edit"
        elsif schedule_changed && !posting then "schedule_changed"
        end
        # An admin posting a held one now posts it in the app only. It keeps
        # the reason, and a posted Update without an occasion reports off.
        options = reason ? cleared(stored, reason) : stored
        if posting && !reason && self.class.consented?(stored)
          check_consent!(announcement, stored, fingerprint)
          @plan = :queue
        end
        @plan = :hold if posted_before && occurrence && material
      else
        options = stored
        @plan = :hold if posted_before && occurrence && material
      end

      announcement.cohort_email_options = options unless options == stored
    end

    # After the save, in the same transaction: queue, confirm again or hold.
    def commit!(announcement)
      return unless @enabled && @plan

      case @plan
      when :queue then queue!(announcement)
      when :queue_held then queue!(announcement, held: true)
      when :reconfirm then reconfirm!(announcement)
      when :hold then hold!(announcement)
      when :stop then stop!(announcement)
      end
    end

    # The tick posting a scheduled Update, under every lock and before the
    # save. The email follows the stored confirmation alone: the publisher
    # checks the scheduler's in-app permission separately, and nothing here
    # refuses the post. A confirmation that no longer covers the Update, or
    # predates the current activation, is cleared and the Update posts in-app
    # only. One whose confirming admin lost authority queues held for review.
    def prepare_publication!(announcement)
      @announcement, @posting, @plan, @scheduled_publication = announcement, true, nil, true
      return unless @enabled

      stored = announcement.cohort_email_options.presence || {}
      return if stored.empty? || stored["occurrence_id"]

      cohort = @cohorts.find { |row| row.id == announcement.cohort_id } if announcement.cohort? && announcement.cohort_id
      reason = publication_problem(announcement, stored, cohort)
      options = stored
      if reason
        # Neither a confirmation nor a held one can email this Update now.
        options = cleared(stored, reason)
      elsif self.class.consented?(stored)
        if publication_consent!(announcement, stored, cohort)
          @plan = :queue
        else
          options = cleared(stored, "authority_lost")
          @plan = :queue_held
        end
      elsif self.class.held?(stored)
        @plan = :queue_held
      end
      held_copy!(announcement, stored, cohort) if @plan == :queue_held
      announcement.cohort_email_options = options unless options == stored
    rescue ScheduleApprover::Conflict => error
      # The copy or its settings can't be emailed any more; the Update still posts.
      @plan = nil
      announcement.cohort_email_options = cleared(stored, error.code)
    end

    # The tick's email could not be queued (nobody to email). The caller rolled
    # back to before the occasion; the Update posts in-app only.
    def abandon!(announcement, reason)
      options = (announcement.cohort_email_options || {}).merge("consent" => false, "actor_id" => nil, "signer_user_id" => nil,
        "cleared_reason" => reason, "cleared_at" => @now.utc.iso8601(6))
      announcement.update_columns(cohort_email_options: options)
    end

    # Archiving a posted Update or turning its email off stops any new provider
    # attempt, including retries on ambiguous attempts, while preserving
    # in-flight authorized attempts so their receipts can still settle.
    def stop!(announcement)
      return unless @enabled

      occurrence = occurrence_for(announcement, announcement.cohort_email_options || {}, lock: true)
      return unless occurrence && occurrence.state.in?(OPEN)

      cohort = cohort_for_record(announcement)
      pending, private_ids = pending_deliveries(occurrence) # L11
      stopped_count = 0
      changed_ids = []
      private_alert_deliveries = []
      issues = []
      pending.each do |delivery|
        private_skip = private_ids.include?(delivery.id)
        if delivery.state == "authorized"
          if !delivery.retry_invalidated? || delivery.reason_code == HELD_REASON
            delivery.update!(reason_code: STOPPED_REASON)
          end
          if private_skip
            private_alert_deliveries << delivery
          else
            changed_ids << delivery.id
          end
          next
        end
        if ScheduleReconciler.ambiguous_attempt?(delivery)
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "uncertain", settled_at: @now,
            reason_code: private_skip ? "not_eligible_for_email" : STOPPED_REASON)
          if private_skip
            private_alert_deliveries << delivery
          else
            stopped_count += 1
            changed_ids << delivery.id
            issues << [ delivery, "required_mail_uncertain" ] if required_delivery?(occurrence, delivery)
          end
        elsif private_skip
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "skipped", reason_code: "not_eligible_for_email", settled_at: @now)
          private_alert_deliveries << delivery
        else
          attrs = { **ScheduleReconciler::CLEAR_RETRY, state: "cancelled", reason_code: STOPPED_REASON, settled_at: @now }
          # Keep the cancel, but close a signer review for a learner who is
          # no longer eligible under the recipient fence privately.
          fenced_ineligible = signer_review_ineligible_at_fence(delivery, occurrence, cohort)
          attrs[:dispatch_timing] = (delivery.dispatch_timing || {}).merge("signer_review_ineligible" => true) if fenced_ineligible
          delivery.update!(attrs)
          stopped_count += 1
          if fenced_ineligible
            private_alert_deliveries << delivery
          else
            changed_ids << delivery.id
          end
        end
      end
      occurrence.update!(state: "cancelled")
      resolve_reviews(occurrence, changed_ids, "no_longer_applicable", nil, private_deliveries: private_alert_deliveries, reasons: STOPPED_REVIEW_ITEMS)
      create_attention_items(cohort, occurrence, issues)
      stored = announcement.cohort_email_options || {}
      cleared_options = cleared(stored, "archived")
      announcement.update_columns(cohort_email_options: cleared_options) unless cleared_options == stored
      audit("cohort_email.update_email_stopped", occurrence, details: { announcement_id: announcement.id, stopped: stopped_count })
    end

    # ---- what the Update's JSON shows its admins ------------------------

    # Batch read for a page of Updates: { announcement_id => status }.
    def self.statuses(announcements, context:)
      rows = announcements.select { |announcement| announcement.cohort_email_options.present? }
      return {} if rows.empty?

      ids = rows.filter_map { |announcement| announcement.cohort_email_options["occurrence_id"] }
      occurrences = ids.empty? ? {} : context.scope(CohortEmailOccurrence).where(id: ids, source_kind: SOURCE_KIND).index_by(&:id)
      counts = occurrences.empty? ? {} : AdHocIntent.counts(occurrences.keys, school_id: context.school_id)
      names = User.where(id: rows.filter_map { |row| row.cohort_email_options["actor_id"] }).pluck(:id, :first_name, :last_name)
        .to_h { |id, first, last| [ id, [ first, last ].compact_blank.join(" ") ] }
      activation_version = SchoolSetting.for_context(context)&.cohort_email_activation_version
      now = Time.current
      rows.to_h do |announcement|
        options = announcement.cohort_email_options
        occurrence = occurrences[options["occurrence_id"]]
        [ announcement.id, status_json(announcement, options, occurrence, occurrence && counts[occurrence.id], names[options["actor_id"]],
          fingerprint_of(announcement), activation_version, now) ]
      end
    end

    # A posted or archived Update without an occasion never emails: it is off,
    # whatever the stored options still say.
    def self.status_json(announcement, options, occurrence, counts, actor_name, fingerprint, activation_version, now)
      active_consent = consented?(options) && (occurrence.present? || announcement.draft?)
      schedule_matches = occurrence.present? || !announcement.draft? ||
        normalize_scheduled_for(options["scheduled_for"]) == scheduled_for_of(announcement)
      state = if occurrence then delivery_state(occurrence, counts, now)
      elsif active_consent
        if options["fingerprint"] == fingerprint && options["activation_version"] == activation_version && schedule_matches
          "confirmed"
        else
          "needs_confirmation"
        end
      elsif announcement.draft? && held?(options) &&
          options["fingerprint"] == fingerprint && options["activation_version"] == activation_version
        "needs_confirmation"
      else "off"
      end
      {
        state:, consent: active_consent, category: options["category"], signer_role_key: options["signer_role_key"],
        send_time: send_time_of(options),
        confirmed_by: (actor_name if active_consent), confirmed_at: (options["confirmed_at"] if active_consent),
        cleared_reason: options["cleared_reason"], counts:
      }
    end

    def self.delivery_state(occurrence, counts, now)
      counts ||= { "queued" => 0, "sent" => 0, "needs_review" => 0, "not_sent" => 0 }
      expired = occurrence.expires_at && occurrence.expires_at <= now
      if counts["needs_review"].positive? && occurrence.state.in?(OPEN) && !expired then "needs_confirmation"
      elsif occurrence.state == "cancelled" then "stopped"
      elsif counts["queued"].positive? && occurrence.state.in?(%w[planned active]) && !expired then "queued"
      elsif counts["sent"].positive? then "sent"
      else "stopped"
      end
    end

    private

    def enabled_school!
      school = School.find(@context.school_id)
      setting = SchoolSetting.for_context(@context)
      unless setting && Gate.new(school, setting).enabled?
        raise SchoolContext::Denied.new("Cohort email is off or unavailable", code: "cohort_email_unavailable")
      end

      [ school, setting ]
    end

    def require_admin!
      return if @context&.admin? && @context.for_user?(@actor)

      raise SchoolContext::Denied.new("Only school admins can email a cohort.", code: "forbidden")
    end

    def draft_for(title, body, category, signer_role_key)
      if title.strip.length > AdHocIntent::SUBJECT_LIMIT
        raise Unavailable.new("invalid_draft", "Shorten the title to #{AdHocIntent::SUBJECT_LIMIT} characters to email this Update.")
      end
      if body.strip.length > AdHocIntent::BODY_LIMIT
        raise Unavailable.new("invalid_draft", "Shorten the Update to #{AdHocIntent::BODY_LIMIT} characters to email it.")
      end

      AdHocIntent.draft("subject" => title, "body" => body, "category" => category, "signer_role_key" => signer_role_key,
        "audience" => AUDIENCE)
    rescue ScheduleApprover::Unavailable => error
      raise if error.is_a?(Unavailable)

      raise Unavailable.new(error.code, error.message.sub("a subject", "a title").sub("the subject", "the title")
        .sub("a message", "the Update").sub("the message", "the Update"))
    end

    def choose_signer!(cohort, school, setting, assignments, role_key, admin_id, locked_users: nil)
      options = AdHocIntent.signer_options(cohort, admin_id:, school:, setting:, assignments:, locked_users:)
      options.find { |signer| signer[:role_key] == role_key } ||
        raise(Unavailable.new("signer_unavailable", "Sign as the school or as one of your own roles in this cohort."))
    end

    def inputs_for(cohort, school, setting, configuration, now)
      configuration ||= @context.scope(CohortEmailConfiguration).find_by(cohort_id: cohort.id)
      ApprovedInputs.new(cohort, school:, setting:, configuration:, context: @context, now:)
    end

    def send_window(inputs)
      inputs.configuration.send_window_override.presence || inputs.resolver.default_for("send_window_override") || WindowCalculator::DEFAULT
    end

    def render!(cohort, school, setting, inputs, snapshot, signer, now)
      occurrence = CohortEmailOccurrence.new(school_id: cohort.school_id, cohort_id: cohort.id, template_key: AdHocIntent::TEMPLATE_KEY,
        source_kind: SOURCE_KIND, message_snapshot: snapshot, scheduled_at: now)
      copy = Preview.new(cohort, school:, context: @context, setting:, template_key: nil, entry_key: nil, now:,
        approved_occurrence: occurrence, approved_inputs: inputs, approved_signers: { signer[:role_key] => signer }).synthetic
      copy.slice(:subject, :body, :signature, :footer)
    rescue Preview::Unavailable => error
      raise Unavailable.new(error.code, error.message)
    end

    # The person confirming must still be a current admin here.
    def require_current_admin!
      current = @memberships.any? { |member| member.user_id == @actor.id && member.id == @context.membership_id }
      return if current && !AdHocIntent.confirmer_lost?(@actor.id, users: @users, memberships: @memberships)

      raise SchoolContext::Denied.new("Only school admins can email a cohort.", code: "forbidden")
    end

    def cohort_for_record(announcement)
      @cohorts.find { |row| row.id == announcement.cohort_id } || raise(ActiveRecord::RecordNotFound)
    end

    def cohort_for(announcement)
      cohort = cohort_for_record(announcement)
      raise Unavailable.new("archived_cohort", "Archived cohorts cannot send email.") if cohort.archived?

      cohort
    end

    # A fresh confirmation: the digest must match the Update as it will be saved.
    def confirm!(announcement, fingerprint)
      require_current_admin!
      cohort = cohort_for(announcement)
      if @request.activation_version != @setting.cohort_email_activation_version
        raise Conflict.new("activation_changed", "Cohort email activation changed. Preview the email again.")
      end

      draft = draft_for(announcement.title, announcement.body, @request.category, @request.signer_role_key)
      signer = choose_signer!(cohort, @school, @setting, @assignments, draft.signer_role_key, @actor.id, locked_users: @users)
      scheduled_for = self.class.scheduled_for_of(announcement)
      send_time = self.class.resolve_send_time(@request.send_time, scheduled_for:)
      digest = self.class.confirmation_digest(fingerprint, draft.category, signer, send_time, scheduled_for:)
      unless ActiveSupport::SecurityUtils.secure_compare(@request.preview_digest, digest)
        raise Conflict.new("preview_changed", "The Update, its email or its signer changed since the preview. Preview it again.")
      end

      inputs = inputs_for(cohort, @school, @setting, @configuration, @now)
      snapshot = snapshot_for(draft, signer, inputs, send_time, @now)
      render!(cohort, @school, @setting, inputs, snapshot, signer, @now)
      @draft, @signer, @snapshot, @inputs = draft, signer, snapshot, inputs
      stored = announcement.cohort_email_options.presence || {}
      stored.slice("occurrence_id", "queued_at").merge(
        "consent" => true, "fingerprint" => fingerprint, "digest" => digest, "actor_id" => @actor.id,
        "signer_role_key" => signer[:role_key], "signer_user_id" => signer[:staff_user_id], "category" => draft.category,
        "send_window" => send_window(inputs), "send_time" => send_time, "scheduled_for" => scheduled_for,
        "activation_version" => @setting.cohort_email_activation_version, "confirmed_at" => @now.utc.iso8601(6)
      )
    end

    # A stored confirmation used at posting. It stands only while nothing it
    # covered changed; otherwise the admin posting confirms again or turns
    # email off.
    def check_consent!(announcement, stored, fingerprint)
      unless stored["activation_version"] == @setting.cohort_email_activation_version && stored["fingerprint"] == fingerprint &&
          self.class.normalize_scheduled_for(stored["scheduled_for"]).nil? &&
          self.class.send_time_of(stored) == DEFAULT_SEND_TIME &&
          publication_consent!(announcement, stored, cohort_for(announcement))
        raise Conflict.new("update_email_reconfirm", "Confirm the email again, or turn it off, before posting.")
      end
    end

    # Why a stored confirmation can't email this Update at all, or nil.
    def publication_problem(announcement, stored, cohort)
      if cohort.nil? then "cohort_only"
      elsif cohort.archived? then "archived_cohort"
      elsif stored["fingerprint"] != self.class.fingerprint_of(announcement) then "material_edit"
      elsif self.class.consented?(stored) &&
          self.class.normalize_scheduled_for(stored["scheduled_for"]) != self.class.scheduled_for_of(announcement)
        "schedule_changed"
      elsif stored["activation_version"] != @setting.cohort_email_activation_version then "activation_changed"
      elsif !(AdHocIntent::CATEGORIES.include?(stored["category"]) && stored["signer_role_key"].is_a?(String)) then "invalid_request"
      end
    end

    # The stored confirmation still stands: the confirming admin can still
    # confirm here, their signer is still theirs (or the school), and the
    # digest matches. Prepares the copy and returns true, or returns false.
    def publication_consent!(announcement, stored, cohort)
      actor_id = stored["actor_id"]
      return false if actor_id.nil? || AdHocIntent.confirmer_lost?(actor_id, users: @users, memberships: @memberships)

      fingerprint = self.class.fingerprint_of(announcement)
      send_time = self.class.send_time_of(stored)
      scheduled_for = self.class.scheduled_for_of(announcement)
      draft = draft_for(announcement.title, announcement.body, stored["category"], stored["signer_role_key"])
      signer = AdHocIntent.signer_options(cohort, admin_id: actor_id, school: @school, setting: @setting, assignments: @assignments,
        locked_users: @users).find { |option| option[:role_key] == draft.signer_role_key }
      return false unless signer && stored["digest"].is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(stored["digest"],
        self.class.confirmation_digest(fingerprint, draft.category, signer, send_time, scheduled_for:))

      inputs = inputs_for(cohort, @school, @setting, @configuration, @now)
      snapshot = snapshot_for(draft, signer, inputs, send_time, @now)
      render!(cohort, @school, @setting, inputs, snapshot, signer, @now)
      @draft, @signer, @snapshot, @inputs, @confirmer_id = draft, signer, snapshot, inputs, actor_id
      true
    end

    # The copy of an occasion held for a current admin's confirmation. It
    # names nobody: a school signature, or the role with no one signing yet.
    # Confirming it again replaces the copy.
    def held_copy!(announcement, stored, cohort)
      draft = draft_for(announcement.title, announcement.body, stored["category"], stored["signer_role_key"])
      school = if draft.signer_role_key == AdHocIntent::SCHOOL_ROLE
        AdHocIntent.signer_options(cohort, admin_id: nil, school: @school, setting: @setting, assignments: @assignments,
          locked_users: @users).find { |option| option[:role_key] == AdHocIntent::SCHOOL_ROLE }
      end
      signer = school || { role_key: draft.signer_role_key, staff_user_id: nil, title_override: nil, signature: nil }
      inputs = inputs_for(cohort, @school, @setting, @configuration, @now)
      @draft, @signer, @inputs, @confirmer_id = draft, signer, inputs, nil
      @snapshot = snapshot_for(draft, signer, inputs, self.class.send_time_of(stored), @now)
    end

    def snapshot_for(draft, signer, inputs, send_time, now)
      AdHocIntent.snapshot(draft, signer:, school_zone: inputs.school_zone, send_window: send_window(inputs), now:,
        recipient_local: send_time == "learner_local")
    end

    # Withdraws a confirmation, or one held for a current admin, whatever
    # cleared it before. Options that can't email any more stay as they are.
    def cleared(stored, reason)
      pending = self.class.consented?(stored) || HELD_AT_PUBLICATION.include?(stored["cleared_reason"])
      return stored unless pending || stored.values_at(*PERSON_KEYS).any?

      stored.merge("consent" => false, "actor_id" => nil, "signer_user_id" => nil, "cleared_reason" => reason,
        "cleared_at" => (@now || @clock.call).utc.iso8601(6))
    end

    def occurrence_for(announcement, stored, lock: false)
      return nil unless announcement.persisted? && announcement.cohort_id

      scope = AdHocIntent.occurrences(@context.scope(CohortEmailOccurrence).where(cohort_id: announcement.cohort_id, source_kind: SOURCE_KIND))
        .where(occurrence_key: self.class.occurrence_key(announcement.id))
      scope = scope.lock("FOR NO KEY UPDATE") if lock # L10
      stored["occurrence_id"] || lock ? scope.first : nil
    end

    # Posting with email: one occasion per Update, whatever happens next.
    # Held (the tick, after the confirming admin lost authority): its copies
    # wait in the ordinary reassignment review until a current admin confirms.
    def queue!(announcement, held: false)
      cohort = cohort_for(announcement)
      key = self.class.occurrence_key(announcement.id)
      confirmer = held ? nil : (@confirmer_id || @actor.id)
      cutoff = EnrollmentPolicy.new(@snapshot, cohort:, now: @now).cutoff_at
      inserted = CohortEmailOccurrence.insert({ school_id: cohort.school_id, cohort_id: cohort.id,
        template_key: AdHocIntent::TEMPLATE_KEY, occurrence_key: key, schedule_revision_id: nil, template_version_id: nil,
        sequence_entry_key: nil, source_kind: SOURCE_KIND, source_key: key, activation_version: @setting.cohort_email_activation_version,
        created_by_id: confirmer, scheduled_at: @now, expires_at: cutoff, message_snapshot: @snapshot, state: "active" }, returning: %w[id]) # L10
      return if inserted.empty? # an occasion for this Update already exists: never a second

      occurrence = CohortEmailOccurrence.find(inserted.rows.sole.sole)
      recipients = AdHocIntent.fan_out!(occurrence, cohort:, users: @users, memberships: @memberships, now: @now, held:,
        preserve_untimeable: @scheduled_publication == true) # L11
      if recipients.zero?
        raise Unavailable.new("no_recipients", "Nobody in this cohort can get email in the next week. Turn email off to post.")
      end

      if held
        hold_for_reassignment!(occurrence, cohort)
        queued_count = recipients
      else
        queued_count = CohortEmailRecipientDelivery.where(school_id: occurrence.school_id, occurrence_id: occurrence.id, state: "planned").count
        occurrence.update!(state: "review_required") if queued_count.zero?
      end
      announcement.update_columns(cohort_email_options: announcement.cohort_email_options.merge("occurrence_id" => occurrence.id,
        "queued_at" => @now.utc.iso8601(6)))
      details = { announcement_id: announcement.id, category: @draft.category, signer_role_key: @draft.signer_role_key, recipients: queued_count }
      details[:untimeable] = recipients - queued_count if !held && recipients > queued_count
      details[:held] = true if held
      audit("cohort_email.update_email_queued", occurrence, details:)
    end

    def hold_for_reassignment!(occurrence, cohort)
      pending, private_ids = pending_deliveries(occurrence) # L11
      deliveries, private_deliveries = pending.partition { |delivery| !private_ids.include?(delivery.id) }
      retire_private_deliveries(private_deliveries)
      deliveries.each do |delivery|
        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "review_required", reason_code: AdHocIntent::REVIEW, settled_at: nil)
      end
      occurrence.update!(state: "review_required")
      deliveries.each do |delivery| # L12
        CohortEmailAttentionItem.create_or_find_open!(cohort:, dedupe_key: "#{AdHocIntent::REVIEW}:delivery:#{delivery.id}",
          reason_code: AdHocIntent::REVIEW, occurrence_id: occurrence.id, recipient_delivery_id: delivery.id, cohort_locked: true)
      end
    end

    # Repeating a confirmation must preserve a current dispatch snapshot and
    # any attempts started after it. The confirmation time sets the lifetime,
    # so a new timestamp alone cannot turn an identical retry into an edit.
    def current_confirmation?(occurrence, stored, options)
      return false unless occurrence&.state == "active" && occurrence.created_by_id == @actor.id &&
        occurrence.activation_version == @setting.cohort_email_activation_version && self.class.consented?(stored)
      return false unless stored["digest"] == options["digest"] && stored["actor_id"] == options["actor_id"]

      snapshot = occurrence.message_snapshot
      return false unless AdHocIntent.intact?(snapshot)

      timestamp_fields = %w[confirmed_at cutoff_date message_digest]
      snapshot.except(*timestamp_fields) == @snapshot.except(*timestamp_fields) &&
        !@context.scope(CohortEmailRecipientDelivery).exists?(occurrence_id: occurrence.id, scrubbed: false, state: "review_required")
    end

    # A fresh confirmation for a posted Update's email: the new words and
    # signer replace the stored copy, and unsent copies go at the next tick.
    # Copies already sent or attempted stay as they were.
    def reconfirm!(announcement)
      cohort = cohort_for(announcement)
      occurrence = occurrence_for(announcement, announcement.cohort_email_options, lock: true) # L10
      return unless occurrence

      expired = occurrence.expires_at && occurrence.expires_at <= @now
      unless occurrence.state.in?(OPEN) && occurrence.activation_version == @setting.cohort_email_activation_version && !expired
        raise Unavailable.new("update_email_closed", "This Update's email can no longer be sent.")
      end

      pending, private_ids = pending_deliveries(occurrence) # L11
      unattempted, attempted = pending.partition { |delivery| !ScheduleReconciler.attempted?(delivery) && delivery.state.in?(REPLANNABLE) }
      deliveries, private_deliveries = unattempted.partition { |delivery| !private_ids.include?(delivery.id) }
      # Every copy already went out or is going now: nothing to confirm, and
      # the stored copy and its audit stay as they were. The save rolls back.
      if deliveries.empty?
        raise Unavailable.new("update_email_closed", "No copy of this Update's email is still waiting to go out.")
      end
      copy_changed = occurrence.message_snapshot["message_digest"] != @snapshot["message_digest"]
      policy = EnrollmentPolicy.new(@snapshot, cohort:, now: @now)
      occurrence.update!(message_snapshot: @snapshot, created_by_id: @actor.id, state: "active", scheduled_at: @now,
        expires_at: policy.cutoff_at)
      # Learner-local copies go by each learner's own zone, read as the planner reads it.
      local = @snapshot.dig("rules", "recipient_local_send_window") == true
      zones = local ? User.where(id: deliveries.map(&:recipient_user_id).compact).index_by(&:id) : {}
      replanned = []
      retired_public_ids = []
      reblocked_public_ids = []
      hidden_reviews = []
      issues = []
      deliveries.each do |delivery|
        fenced_ineligible = reconfirm_signer_ineligible(delivery, occurrence, cohort)
        hidden_reviews << delivery if fenced_ineligible

        user = zones[delivery.recipient_user_id]
        timing = policy.timing(user:, learner: !user.nil?, joined_at: @now, approved_at: @now, catch_up: false)
        if timing
          attrs = timing.merge(state: "planned", reason_code: nil, settled_at: nil)
          replanned << delivery.id
        elsif required_delivery?(occurrence, delivery)
          attrs = (policy.untimeable_timing(user:, learner: !user.nil?, joined_at: @now) || {}).merge(
            state: "review_required", reason_code: "no_eligible_tick", settled_at: nil, next_eligible_at: nil
          )
          unless fenced_ineligible
            reblocked_public_ids << delivery.id
            issues << [ delivery, HELD_REASON ]
          end
        elsif fenced_ineligible
          attrs = { state: "skipped", reason_code: "not_eligible_for_email", settled_at: @now, next_eligible_at: nil }
        else
          attrs = { state: "expired", reason_code: "no_eligible_tick", settled_at: @now, next_eligible_at: nil }
          retired_public_ids << delivery.id
        end

        raw_timing = attrs.fetch(:dispatch_timing, delivery.dispatch_timing)
        preserved = AdHocIntent.preserve_reconfirm_timing(delivery, raw_timing, fenced_ineligible:)
        attrs[:dispatch_timing] = preserved unless preserved == raw_timing
        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, **attrs)
      end
      # With no timeable copy, roll back the save and leave the existing hold.
      if replanned.empty?
        raise Unavailable.new("update_email_closed", "No waiting copy of this Update's email can go out before it expires. Turn email off to save.")
      end

      retire_private_deliveries(private_deliveries)
      if copy_changed
        attempted.each do |delivery|
          private_skip = private_ids.include?(delivery.id)
          outcome = retire_attempted_for_edit(occurrence, delivery, private_skip:)
          if outcome == :private
            private_deliveries << delivery
          elsif outcome
            retired_public_ids << delivery.id
            issues << [ delivery, outcome ] if outcome.is_a?(String)
          end
        end
      end
      resolve_reviews(occurrence, replanned, "reapproved", @actor, private_deliveries: private_deliveries + hidden_reviews) # L12
      if reblocked_public_ids.any?
        resolve_reviews(occurrence, reblocked_public_ids, "no_longer_applicable", nil, reasons: [ HOLD_ITEM, AdHocIntent::REVIEW ])
      end
      if retired_public_ids.any?
        resolve_reviews(occurrence, retired_public_ids, "no_longer_applicable", nil, reasons: STOPPED_REVIEW_ITEMS)
      end
      create_attention_items(cohort, occurrence, issues)
      audit("cohort_email.update_email_reconfirmed", occurrence, details: { announcement_id: announcement.id,
        signer_role_key: @draft.signer_role_key, recipients: replanned.size })
    end

    # Use the recipient fence and current time before resolving any named
    # signer review, including copies replanned or retired as optional.
    def reconfirm_signer_ineligible(delivery, occurrence, cohort)
      return unless DeletionHandler.unattempted_signer_tracked?(delivery)

      recipient_id = delivery.recipient_user_id
      raise Retry if recipient_id && !@locked_user_ids.include?(recipient_id)

      AdHocIntent.reconfirm_signer_ineligible(
        delivery:, occurrence:, cohort:, users: @users, memberships: @memberships, now: @clock.call
      )
    end

    # The Update's words changed after its email was confirmed. Unsent copies
    # wait for review, attempted copies stop retrying against the old copy, and
    # in-flight attempts stay settleable while retries are fenced.
    def hold!(announcement)
      occurrence = occurrence_for(announcement, announcement.cohort_email_options, lock: true) # L10
      return unless occurrence && occurrence.state.in?(OPEN)

      cohort = cohort_for_record(announcement)
      pending, private_ids = pending_deliveries(occurrence) # L11
      return if pending.empty?

      private_retired = []
      held_ids = []
      retired_public_ids = []
      issues = []
      pending.each do |delivery|
        private_skip = private_ids.include?(delivery.id)
        if delivery.state == "authorized" || ScheduleReconciler.attempted?(delivery)
          outcome = retire_attempted_for_edit(occurrence, delivery, private_skip:)
          if outcome == :private
            private_retired << delivery
          elsif outcome
            retired_public_ids << delivery.id
            issues << [ delivery, outcome ] if outcome.is_a?(String)
          end
        elsif private_skip
          delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "skipped", reason_code: "not_eligible_for_email", settled_at: @now)
          private_retired << delivery
        elsif delivery.resolved_cutoff_at && delivery.resolved_cutoff_at <= @now
          next
        else
          attrs = { **ScheduleReconciler::CLEAR_RETRY, state: "review_required", reason_code: HELD_REASON, settled_at: nil }
          # The edit hold stays recoverable either way. A signer-reviewed
          # learner decided under the recipient fence keeps it private when
          # no longer eligible and actionable when eligible.
          fenced_ineligible = signer_review_ineligible_at_fence(delivery, occurrence, cohort)
          unless fenced_ineligible.nil?
            timing = AdHocIntent.preserve_reconfirm_timing(delivery, delivery.dispatch_timing, fenced_ineligible:)
            attrs[:dispatch_timing] = timing unless timing == delivery.dispatch_timing
          end
          delivery.update!(attrs)
          if fenced_ineligible
            private_retired << delivery
          else
            held_ids << delivery.id
            issues << [ delivery, HELD_REASON ]
          end
        end
      end
      occurrence.update!(state: "review_required") unless occurrence.state == "review_required"
      resolve_reviews(occurrence, held_ids, "no_longer_applicable", nil, private_deliveries: private_retired,
        reasons: [ HOLD_ITEM, AdHocIntent::REVIEW ]) # L12
      if retired_public_ids.any?
        resolve_reviews(occurrence, retired_public_ids, "no_longer_applicable", nil, reasons: STOPPED_REVIEW_ITEMS)
      end
      create_attention_items(cohort, occurrence, issues)
    end

    # nil for a copy that is not an unattempted signer review; otherwise its
    # fenced eligibility at the current clock. The lock prefix covers these
    # recipients (signer_reconfirm_recipient_ids); one added since restarts
    # the save from L1.
    def signer_review_ineligible_at_fence(delivery, occurrence, cohort)
      return nil unless DeletionHandler.unattempted_signer_tracked?(delivery)

      !!reconfirm_signer_ineligible(delivery, occurrence, cohort)
    end

    def pending_deliveries(occurrence)
      rows = CohortEmailRecipientDelivery.where(school_id: occurrence.school_id, occurrence_id: occurrence.id, scrubbed: false,
        state: PENDING_AND_AUTHORIZED).order(:id).lock("FOR NO KEY UPDATE").to_a
      private_ids = AttentionManager.private_deliveries(occurrence.school_id).where(id: rows.map(&:id)).ids.to_set
      [ rows, private_ids ]
    end

    def retire_attempted_for_edit(occurrence, delivery, private_skip:)
      if delivery.state == "authorized"
        delivery.update!(reason_code: HELD_REASON) unless delivery.retry_invalidated?
        # The active attempt can settle, but its prior hold or review is moot.
        return private_skip ? :private : true
      end
      required = required_delivery?(occurrence, delivery)
      if ScheduleReconciler.ambiguous_attempt?(delivery)
        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "uncertain", settled_at: @now,
          reason_code: private_skip ? "not_eligible_for_email" : AMBIGUOUS_HELD_REASON)
        return :private if private_skip

        required ? "required_mail_uncertain" : true
      elsif private_skip
        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "skipped", reason_code: "not_eligible_for_email", settled_at: @now)
        :private
      elsif delivery.resolved_cutoff_at && delivery.resolved_cutoff_at <= @now
        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "expired", settled_at: @now, reason_code: "cutoff_expired_after_attempt")
        required ? "required_mail_at_cutoff" : true
      else
        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "failed", settled_at: @now, reason_code: HELD_REASON)
        required ? "required_mail_failed" : true
      end
    end

    def required_delivery?(occurrence, delivery)
      return delivery.attempt_required_logistics != false if ScheduleReconciler.attempted?(delivery)

      occurrence.message_snapshot.dig("rules", "category") == "required_logistics"
    end

    def create_attention_items(cohort, occurrence, issues)
      issues.each do |delivery, code|
        CohortEmailAttentionItem.create_or_find_open!(cohort:, dedupe_key: "#{code}:delivery:#{delivery.id}",
          reason_code: code, occurrence_id: occurrence.id, recipient_delivery_id: delivery.id, cohort_locked: true)
      end
    end

    def retire_private_deliveries(deliveries)
      deliveries.each do |delivery|
        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "skipped", reason_code: "not_eligible_for_email", settled_at: @now)
      end
    end

    def resolve_reviews(occurrence, delivery_ids, code, actor, private_deliveries: [], reasons: REVIEW_ITEMS)
      private_ids = private_deliveries.map(&:id).to_set
      items = CohortEmailAttentionItem.open.where(school_id: occurrence.school_id, cohort_id: occurrence.cohort_id, occurrence_id: occurrence.id)
      public_items = items.where(reason_code: reasons, recipient_delivery_id: [ nil, *delivery_ids ])
      private_items = items.where(recipient_delivery_id: private_ids.to_a)
      public_items.or(private_items).order(:id).lock("FOR NO KEY UPDATE").each do |item|
        if private_ids.include?(item.recipient_delivery_id)
          item.update!(resolved_at: @now, resolution_code: "no_longer_applicable")
        else
          item.update!(resolved_at: @now, resolved_by: actor, resolution_code: code)
        end
      end
    end

    # The person saving can no longer confirm email here (for example their
    # account deletion completed). Read after their users and membership rows
    # are locked (L4, L5), so it agrees with DeletionHandler.
    def actor_lost?
      return @actor_lost if defined?(@actor_lost)

      @actor_lost = AdHocIntent.confirmer_lost?(@actor.id, users: @users, memberships: @memberships)
    end

    # The ledger never names someone whose account deletion completed.
    def audit(action, occurrence, details:)
      actor = @actor if @actor && !DataDeletionRequest.status_completed.exists?(user_id: @actor.id)
      SchoolAuditLedger::Current.set(actor:) do
        SchoolAuditLedger.record!(school_id: occurrence.school_id, action:, subject_type: occurrence.class.name,
          subject_id: occurrence.id, details:)
      end
    end

    def signer_json(signer)
      { role_key: signer[:role_key], label: signer[:label], name: signer.dig(:signature, :name), title: signer.dig(:signature, :title) }
    end
  end
end
