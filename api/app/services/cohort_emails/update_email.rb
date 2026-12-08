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
    REVIEW_ITEMS = OneOffEmail::REVIEW_ITEMS
    HELD_REASON = "reapproval_required".freeze
    STOPPED_REASON = "update_archived".freeze
    AUDIENCE = { "students" => true, "staff" => false }.freeze
    # Who still has a stake in a stored confirmation: DeletionHandler scrubs these.
    PERSON_KEYS = %w[actor_id signer_user_id].freeze
    # When each learner's copy goes: in the learner's own time zone, or the school's.
    SEND_TIMES = %w[learner_local school].freeze
    DEFAULT_SEND_TIME = "school".freeze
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
      send_time = raw["send_time"].nil? ? DEFAULT_SEND_TIME : raw["send_time"]
      unless AdHocIntent::CATEGORIES.include?(category) && signer.is_a?(String) && PhaseBindingValidator.key?(signer) &&
          digest.is_a?(String) && version.is_a?(Integer) && SEND_TIMES.include?(send_time)
        invalid.call
      end
      Request.new(enabled: true, category:, signer_role_key: signer, preview_digest: digest, activation_version: version, send_time:)
    end

    def self.send_time_of(options) = SEND_TIMES.include?(options["send_time"]) ? options["send_time"] : DEFAULT_SEND_TIME

    # The school's cohort email switch, read without locks. Off (or schools
    # off) means the Update takes the ordinary path.
    def self.enabled_for?(context)
      return false unless SchoolContext.enabled? && context
      return false unless SchoolContext.active_slugs.include?(context.school_slug)

      setting = SchoolSetting.for_context(context)
      return false unless setting && SchoolSetting.column_names.include?("cohort_email_activation_version") &&
        Announcement.column_names.include?("cohort_email_options")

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
    # signer and, when it isn't the school's, the send time.
    def self.confirmation_digest(fingerprint, category, signer, send_time = DEFAULT_SEND_TIME)
      parts = [ fingerprint, category, signer.except(:issue, :label).deep_stringify_keys ]
      parts << send_time unless send_time == DEFAULT_SEND_TIME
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
      send_time = params["send_time"].nil? ? DEFAULT_SEND_TIME : params["send_time"]
      raise Unavailable.new("invalid_send_time", "Choose when each learner gets the email.") unless SEND_TIMES.include?(send_time)

      now = @clock.call
      assignments = SignerResolver.assignments_for(cohort).order(:id).to_a
      signer = choose_signer!(cohort, school, setting, assignments, draft.signer_role_key, @actor.id)
      inputs = inputs_for(cohort, school, setting, nil, now)
      snapshot = snapshot_for(draft, signer, inputs, send_time, now)
      copy = render!(cohort, school, setting, inputs, snapshot, signer, now)
      learners, = AdHocIntent.estimate(cohort, context: @context, now:, students: true, staff: false)
      fingerprint = self.class.fingerprint(title:, body:, audience: "cohort", cohort_id: cohort.id)
      {
        preview: copy.merge(category: draft.category, signer: signer_json(signer)),
        audience: { students: learners.size }, send_window: send_window(inputs), send_time:,
        activation_version: setting.cohort_email_activation_version,
        preview_digest: self.class.confirmation_digest(fingerprint, draft.category, signer, send_time)
      }
    end

    # ---- the Update's save ----------------------------------------------

    # True when this save has to take the email locks: the school's switch is
    # on and the request asks about email or the Update holds options.
    def involved?(announcement)
      return @involved if defined?(@involved)

      @involved = (@request&.enabled || announcement.cohort_email_options.present?) && self.class.enabled_for?(@context)
    end

    def involve! = (@involved = true)

    # A request to email while the school's switch is off, or from someone who
    # isn't a school admin. Turning email off is always accepted.
    def refuse_request!
      return unless @request&.enabled

      unless self.class.enabled_for?(@context)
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
      recipients = []
      if recipient_cohort && @enabled
        recipients, = AdHocIntent.candidate_ids(recipient_cohort, context: @context, now: @now, students: true, staff: false)
      end
      ids = ([ @actor&.id ] + stored.values_at(*PERSON_KEYS) + recipients).compact.map(&:to_i).uniq
      @users = User.where(id: ids).order(:id).lock("FOR SHARE").to_a # L4
      @memberships = @context.memberships.where(user_id: @users.map(&:id)).order(:id).lock("FOR SHARE").to_a # L5
      @cohorts = @context.cohorts.where(id: cohort_ids.compact.uniq).order(:id).lock("FOR SHARE").to_a # L6
      @prefix_key = self.class.prefix_key(announcement)
    end

    # The Update, now locked, still has the cohort and people the prefix locked.
    def covers?(announcement) = @prefix_key == self.class.prefix_key(announcement)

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
    def prepare!(announcement, posting:, admin:)
      @announcement, @posting, @plan = announcement, posting, nil
      return unless @enabled

      stored = announcement.cohort_email_options.presence || {}
      fingerprint = self.class.fingerprint_of(announcement)
      material = stored["fingerprint"].present? && stored["fingerprint"] != fingerprint
      occurrence = occurrence_for(announcement, stored)
      posted_before = !announcement.draft? && !posting
      # Archived by this save (PATCH status archived): the same as DELETE.
      archiving = announcement.archived? && announcement.will_save_change_to_status?

      if archiving
        raise Unavailable.new("update_archived", "Archived Updates cannot send email.") if @request&.enabled

        options = cleared(stored, "archived")
        @plan = :stop
      elsif @request&.enabled
        raise SchoolContext::Denied.new("Only school admins can email a cohort.", code: "forbidden") unless admin
        unless announcement.cohort? && announcement.cohort_id
          raise Unavailable.new("cohort_only", "Email goes only with an Update for one cohort.")
        end
        if posted_before && occurrence.nil?
          raise Unavailable.new("already_posted", "This Update was posted without email. Post a new Update to email it.")
        end

        options = confirm!(announcement, fingerprint)
        @plan = if posting then :queue
        elsif occurrence then :reconfirm
        end
      elsif @request # turned off
        options = cleared(stored, "turned_off")
        @plan = :stop if posted_before && occurrence
      elsif self.class.consented?(stored) || self.class.held?(stored)
        scheduling = announcement.draft? && announcement.scheduled_for.present? && announcement.will_save_change_to_scheduled_for?
        reason = if !admin && posting then "instructor_post"
        elsif !admin && scheduling then "instructor_schedule"
        # The admin posting or scheduling someone else's confirmation must still be one.
        elsif (posting || scheduling) && actor_lost? then "authority_lost"
        elsif material then "material_edit"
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
      @announcement, @posting, @plan = announcement, true, nil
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

    # Archiving a posted Update stops its unsent email.
    def stop!(announcement)
      return unless @enabled

      occurrence = occurrence_for(announcement, announcement.cohort_email_options || {}, lock: true)
      return unless occurrence && occurrence.state.in?(OPEN)

      deliveries = unsent(occurrence).to_a # L11
      deliveries.each do |delivery|
        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "cancelled", reason_code: STOPPED_REASON, settled_at: @now)
      end
      occurrence.update!(state: "cancelled") unless pending_attempts?(occurrence)
      resolve_reviews(occurrence, deliveries.map(&:id), "no_longer_applicable", nil)
      stored = announcement.cohort_email_options || {}
      options = cleared(stored, "archived")
      announcement.update_columns(cohort_email_options: options) unless options == stored
      audit("cohort_email.update_email_stopped", occurrence, details: { announcement_id: announcement.id, stopped: deliveries.size })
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
      now = Time.current
      rows.to_h do |announcement|
        options = announcement.cohort_email_options
        occurrence = occurrences[options["occurrence_id"]]
        [ announcement.id, status_json(options, occurrence, occurrence && counts[occurrence.id], names[options["actor_id"]],
          fingerprint_of(announcement), now, draft: announcement.draft?) ]
      end
    end

    # A posted or archived Update without an occasion never emails: it is off,
    # whatever the stored options still say.
    def self.status_json(options, occurrence, counts, actor_name, fingerprint, now, draft:)
      state = if occurrence then delivery_state(occurrence, counts, now)
      elsif !draft then "off"
      elsif consented?(options) then options["fingerprint"] == fingerprint ? "confirmed" : "needs_confirmation"
      elsif held?(options) && options["fingerprint"] == fingerprint then "needs_confirmation"
      else "off"
      end
      {
        state:, consent: consented?(options), category: options["category"], signer_role_key: options["signer_role_key"],
        send_time: send_time_of(options),
        confirmed_by: (actor_name if consented?(options)), confirmed_at: (options["confirmed_at"] if consented?(options)),
        cleared_reason: options["cleared_reason"], counts:
      }
    end

    def self.delivery_state(occurrence, counts, now)
      counts ||= { "queued" => 0, "sent" => 0, "needs_review" => 0, "not_sent" => 0 }
      expired = occurrence.expires_at && occurrence.expires_at <= now
      if counts["needs_review"].positive? && occurrence.state.in?(OPEN) && !expired then "needs_confirmation"
      elsif occurrence.state == "cancelled" && counts["queued"].zero? then "stopped"
      elsif counts["queued"].positive? && !expired then "queued"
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

    def cohort_for(announcement)
      cohort = @cohorts.find { |row| row.id == announcement.cohort_id }
      raise ActiveRecord::RecordNotFound unless cohort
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
      send_time = @request.send_time
      digest = self.class.confirmation_digest(fingerprint, draft.category, signer, send_time)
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
        "send_window" => send_window(inputs), "send_time" => send_time,
        "activation_version" => @setting.cohort_email_activation_version, "confirmed_at" => @now.utc.iso8601(6)
      )
    end

    # A stored confirmation used at posting. It stands only while nothing it
    # covered changed; otherwise the admin posting confirms again or turns
    # email off.
    def check_consent!(announcement, stored, fingerprint)
      unless stored["activation_version"] == @setting.cohort_email_activation_version && stored["fingerprint"] == fingerprint &&
          publication_consent!(announcement, stored, cohort_for(announcement))
        raise Conflict.new("update_email_reconfirm", "Confirm the email again, or turn it off, before posting.")
      end
    end

    # Why a stored confirmation can't email this Update at all, or nil.
    def publication_problem(announcement, stored, cohort)
      if cohort.nil? then "cohort_only"
      elsif cohort.archived? then "archived_cohort"
      elsif stored["fingerprint"] != self.class.fingerprint_of(announcement) then "material_edit"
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
      draft = draft_for(announcement.title, announcement.body, stored["category"], stored["signer_role_key"])
      signer = AdHocIntent.signer_options(cohort, admin_id: actor_id, school: @school, setting: @setting, assignments: @assignments,
        locked_users: @users).find { |option| option[:role_key] == draft.signer_role_key }
      return false unless signer && stored["digest"].is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(stored["digest"],
        self.class.confirmation_digest(fingerprint, draft.category, signer, send_time))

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
      recipients = AdHocIntent.fan_out!(occurrence, cohort:, users: @users, memberships: @memberships, now: @now) # L11
      if recipients.zero?
        raise Unavailable.new("no_recipients", "Nobody in this cohort can get email in the next week. Turn email off to post.")
      end

      hold_for_reassignment!(occurrence, cohort) if held
      announcement.update_columns(cohort_email_options: announcement.cohort_email_options.merge("occurrence_id" => occurrence.id,
        "queued_at" => @now.utc.iso8601(6)))
      details = { announcement_id: announcement.id, category: @draft.category, signer_role_key: @draft.signer_role_key, recipients: }
      details[:held] = true if held
      audit("cohort_email.update_email_queued", occurrence, details:)
    end

    def hold_for_reassignment!(occurrence, cohort)
      deliveries = unsent(occurrence).to_a # L11
      deliveries.each do |delivery|
        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "review_required", reason_code: AdHocIntent::REVIEW, settled_at: nil)
      end
      occurrence.update!(state: "review_required")
      deliveries.each do |delivery| # L12
        CohortEmailAttentionItem.create_or_find_open!(cohort:, dedupe_key: "#{AdHocIntent::REVIEW}:delivery:#{delivery.id}",
          reason_code: AdHocIntent::REVIEW, occurrence_id: occurrence.id, recipient_delivery_id: delivery.id, cohort_locked: true)
      end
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

      deliveries = replannable(occurrence).to_a # L11
      # Every copy already went out or is going now: nothing to confirm, and
      # the stored copy and its audit stay as they were. The save rolls back.
      if deliveries.empty?
        raise Unavailable.new("update_email_closed", "No copy of this Update's email is still waiting to go out.")
      end
      policy = EnrollmentPolicy.new(@snapshot, cohort:, now: @now)
      occurrence.update!(message_snapshot: @snapshot, created_by_id: @actor.id, state: "active", scheduled_at: @now,
        expires_at: policy.cutoff_at)
      # Learner-local copies go by each learner's own zone, read as the planner reads it.
      local = @snapshot.dig("rules", "recipient_local_send_window") == true
      zones = local ? User.where(id: deliveries.map(&:recipient_user_id).compact).index_by(&:id) : {}
      replanned = deliveries.filter_map do |delivery|
        user = zones[delivery.recipient_user_id]
        timing = policy.timing(user:, learner: !user.nil?, joined_at: @now, approved_at: @now, catch_up: false)
        next unless timing

        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, **timing, state: "planned", reason_code: nil, settled_at: nil)
        delivery.id
      end
      # Mail is waiting but none of it can go before the email expires: keep
      # the hold rather than report it confirmed. The save rolls back.
      if deliveries.any? && replanned.empty?
        raise Unavailable.new("update_email_closed", "No waiting copy of this Update's email can go out before it expires. Turn email off to save.")
      end
      resolve_reviews(occurrence, replanned, "reapproved", @actor) # L12
      audit("cohort_email.update_email_reconfirmed", occurrence, details: { announcement_id: announcement.id,
        signer_role_key: @draft.signer_role_key, recipients: replanned.size })
    end

    # The Update's words changed after its email was confirmed. Unsent copies
    # wait for review, with the usual alert, until an admin confirms again.
    def hold!(announcement)
      cohort = cohort_for(announcement)
      occurrence = occurrence_for(announcement, announcement.cohort_email_options, lock: true) # L10
      return unless occurrence && occurrence.state.in?(OPEN)

      deliveries = unsent(occurrence).to_a # L11
      deliveries.each do |delivery|
        delivery.update!(**ScheduleReconciler::CLEAR_RETRY, state: "review_required", reason_code: HELD_REASON, settled_at: nil)
      end
      occurrence.update!(state: "review_required") if deliveries.any?
      deliveries.each do |delivery| # L12
        CohortEmailAttentionItem.create_or_find_open!(cohort:, dedupe_key: "#{HELD_REASON}:delivery:#{delivery.id}",
          reason_code: HELD_REASON, occurrence_id: occurrence.id, recipient_delivery_id: delivery.id, cohort_locked: true)
      end
    end

    def unsent(occurrence)
      CohortEmailRecipientDelivery.where(school_id: occurrence.school_id, occurrence_id: occurrence.id, scrubbed: false,
        state: %w[planned held review_required], first_attempted_at: nil, attempt_number: 0, ever_ambiguous: false)
        .order(:id).lock("FOR NO KEY UPDATE")
    end

    def replannable(occurrence)
      CohortEmailRecipientDelivery.where(school_id: occurrence.school_id, occurrence_id: occurrence.id, scrubbed: false,
        state: REPLANNABLE, first_attempted_at: nil, attempt_number: 0, ever_ambiguous: false).order(:id).lock("FOR NO KEY UPDATE")
    end

    def pending_attempts?(occurrence)
      CohortEmailRecipientDelivery.where(school_id: occurrence.school_id, occurrence_id: occurrence.id,
        state: %w[authorized retryable_uncertain]).exists?
    end

    def resolve_reviews(occurrence, delivery_ids, code, actor)
      items = CohortEmailAttentionItem.open.where(school_id: occurrence.school_id, cohort_id: occurrence.cohort_id,
        occurrence_id: occurrence.id, reason_code: REVIEW_ITEMS).where(recipient_delivery_id: [ nil, *delivery_ids ])
      items.order(:id).lock("FOR NO KEY UPDATE").each do |item|
        item.update!(resolved_at: @now, resolved_by: actor, resolution_code: code)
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
