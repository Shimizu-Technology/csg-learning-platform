module CohortEmails
  class Preview
    # A learner preview shows this in place of {start_date} until the personal
    # start event happens. Sending still requires the real date or a fallback.
    PENDING_START_DATE = "[start date pending]".freeze

    class Unavailable < StandardError
      attr_reader :code, :field

      def initialize(message, code: "unresolved_preview_field", field: nil)
        super(message)
        @code = code
        @field = field
      end
    end

    def initialize(cohort, school:, context:, setting:, template_key:, entry_key:, now: Time.current,
      approved_occurrence: nil, approved_inputs: nil, approved_signers: nil)
      @cohort, @school, @context, @now = cohort, school, context, now
      @approved_occurrence = approved_occurrence
      @library_preview = !approved_occurrence && template_key.present?
      @inputs = approved_inputs || ApprovedInputs.new(cohort, school:, setting:, now:, context:,
        configuration: context.scope(CohortEmailConfiguration).find_by(cohort:))
      @configuration, @resolver, @bindings, @phases = @inputs.configuration, @inputs.resolver, @inputs.bindings, @inputs.phase_validator
      @entry = if approved_occurrence
        { template: approved_template(approved_occurrence), variant_overrides: {} }
      else
        select_entry(template_key, entry_key)
      end
      @template = @entry.fetch(:template)
      @snapshot = approved_occurrence&.message_snapshot
      @rules = @snapshot ? @snapshot.fetch("rules") : @template.rules
      @catalog = MergeFieldCatalog.new(@resolver)
      @signers = SignerResolver.new(cohort, school:, setting:) unless approved_signers
      @signatures = approved_signers || {}
      progress unless @snapshot
    end

    def eligible_recipients(recipients)
      candidates = recipients.select { |recipient| audience_includes?(recipient) }
      return candidates unless progress_rules?

      candidates.each_slice(50).flat_map do |batch|
        projections = progress.projections(batch)
        batch.select { |recipient| AudienceEvaluator.sends?(evaluator.choose(projections[recipient.enrollment.id], on: send_date)) }
      end
    end

    def call(recipient)
      return unless audience_includes?(recipient)

      @recipient = recipient
      @dispatch_user = @dispatch_timing = @personal_start_context = nil
      @projection = @progress_counts = nil
      @learner_preview = true
      variant = progress_rules? ? evaluator.choose(projection, on: send_date) : nil
      return unless AudienceEvaluator.sends?(variant)

      @links = PreviewLinks.new(@cohort, @configuration, school_slug: @school.slug, audience: recipient.pending ? "pending_students" : "students")
      @linked_lesson = nil
      timing = timing_preview
      @scheduled_preview = timing&.dig(:send_at).present?
      copy = render_copy(variant)
      copy[:footer] = footer((variant || @rules).fetch("category"))
      copy[:timing] = timing.merge(linked_lesson_access: linked_lesson_access(timing[:send_at])) if timing
      copy
    end

    # Dispatch uses the approved copy and the recipient's projection at
    # authorization time, without the preview's projected lesson availability.
    # The first attempt chooses the audience and variant together. A replay
    # keeps the variant frozen by that attempt, whatever the learner did since.
    def dispatch(recipient:, user:, variant_key: nil, replay: false, dispatch_timing: nil, projection: nil)
      return if recipient ? !audience_includes?(recipient) : !@rules.dig("audience", "staff") || progress_rules?

      @recipient, @dispatch_user, @dispatch_timing = recipient, user, dispatch_timing
      @learner_preview = false
      @personal_start_context = @progress_counts = @current_enrollment = nil
      @projection = projection
      if replay
        variant = enabled_variants.find { |item| item["key"] == variant_key }
        return { category: (variant || @rules).fetch("category") }
      end

      variant = progress_rules? && recipient ? choose_at_authorization(prefetched: !projection.nil?) : nil
      if variant == AudienceEvaluator::UNKNOWN
        raise Unavailable.new("Learner progress could not be read for this email.", code: "progress_unavailable", field: "progress_scope")
      end
      return if variant == AudienceEvaluator::SKIP

      category = (variant || @rules).fetch("category")

      audience = recipient ? (recipient.pending ? "pending_students" : "students") : "staff"
      @links = PreviewLinks.new(@cohort, @configuration, school_slug: @school.slug, audience:)
      copy = render_copy(variant)
      copy.merge(category:, variant_key: variant&.fetch("key"), preferences_url: preference_link(category))
    end

    # Test mail renders the base copy with a fictional learner and checks
    # resource links against the template's configured audiences.
    def synthetic
      @recipient = @dispatch_user = @dispatch_timing = @personal_start_context = nil
      @scheduled_preview = false
      @learner_preview = false
      audience = @rules.fetch("audience")
      audiences = {
        "students" => audience["students"], "staff" => audience["staff"],
        "pending_students" => audience["include_pending_students"]
      }.select { |_name, enabled| enabled }.keys
      @links = PreviewLinks.new(@cohort, @configuration, school_slug: @school.slug, audience: audiences)
      render_copy(nil).merge(footer: footer(@rules.fetch("category")))
    end

    private

    def preference_link(category)
      @links.app_link(PreferenceFooter::PATH) if category == "optional"
    end

    def footer(category)
      PreferenceFooter.html(category, preference_link(category))
    end

    def render_copy(variant)
      subject, body = variant ? variant.values_at("subject", "body") : [ @template.subject, @template.body ]
      sender = signer(@rules.fetch("signer_role_key"))
      if (issue = sender.fetch(:issue))
        raise Unavailable.new(issue.fetch(:message), code: issue.fetch(:code), field: "sender_name")
      end

      signature = sender.fetch(:signature)
      signature.each_value { |value| @links.validate!(value, field: "signature") if value.present? }
      {
        subject: render_text(subject, "subject"),
        body: render_text(body, "body"),
        signature: ends_with_sender_signoff?(body) ? { name: nil, title: nil } : signature
      }
    end

    def ends_with_sender_signoff?(body)
      # Only the last non-blank line can mark the body's sign-off. Sender
      # fields earlier in the message leave the full automatic signature intact.
      last_line = body.split(/\r\n?|\n/).reverse_each.find(&:present?)
      fields_in(last_line.to_s).intersect?(%w[sender_name sender_title])
    end

    # An ad hoc occurrence renders its own confirmed copy.
    def approved_template(occurrence)
      AdHocIntent.occurrence?(occurrence) ? AdHocIntent.template_for(occurrence.message_snapshot) : occurrence.template_version
    end

    def select_entry(template_key, entry_key)
      if [ template_key, entry_key ].count(&:nil?) != 1 || !PhaseBindingValidator.key?(template_key || entry_key)
        raise Unavailable.new("Choose one template or sequence entry.", code: "invalid_preview_template")
      end

      if entry_key
        entry = @resolver.resolved_entries(@resolver.sequence).find { |item| item[:key] == entry_key }
      else
        options = @resolver.template_options.select { |version| version.template_key == template_key }
        entry = { template: options.find { |version| version.cohort_id == @cohort.id } || options.first, variant_overrides: {} }
      end
      return entry if entry&.dig(:template)

      raise Unavailable.new("Choose an available template version for this cohort.", code: "invalid_preview_template")
    end

    def audience_includes?(recipient)
      audience = @rules.fetch("audience")
      return false unless audience["students"]
      return true unless recipient.pending

      audience["include_pending_students"] && @rules["category"] == "required_logistics" && !progress_rules? &&
        (fields_in(@template.subject, @template.body) & MergeFieldCatalog::PROGRESS_FIELDS.keys).empty?
    end

    def progress_rules? = AudienceEvaluator.progress_rules?(@rules)

    def fields_in(*texts) = texts.flat_map { |text| text.scan(TemplateValidator::MERGE_FIELD).flatten }

    def enabled_variants
      @enabled_variants ||= @rules.fetch("variants").select do |variant|
        @entry.fetch(:variant_overrides).fetch(variant.fetch("key"), variant.fetch("enabled"))
      end
    end

    # A prefetched read can be a few seconds old, and recording work only moves
    # a learner away from "Hasn't started". So a learner the prefetch shows
    # without work is read again here, inside the authorization, from the
    # current enrollment and its assignments, and chosen from that read. That
    # read also decides whether any lesson is released yet. Learners the
    # prefetch already shows with work keep it.
    def choose_at_authorization(prefetched:)
      if prefetched && projection && !progress.matches?("started", projection)
        @projection = nil
      end
      evaluator.choose(projection)
    end

    # A dated email's school date, which the preview and the timeline both
    # use to judge released lessons for a send that is still ahead.
    def send_date
      return @send_date if defined?(@send_date)

      @phase_result ||= @inputs.resolve_phases
      @send_date = TimelineDates.new(@cohort, @phase_result.fetch(:resolved_phases)).resolve(@rules.fetch("trigger"))
    end

    def evaluator
      @evaluator ||= AudienceEvaluator.new(@rules, progress, enabled: lambda { |variant|
        @entry.fetch(:variant_overrides).fetch(variant.fetch("key"), variant.fetch("enabled"))
      })
    end

    def progress
      @progress ||= PreviewProgress.new(@bindings, @phases, @rules, school_features: @inputs.school_features, now: @now,
        approved_modules: @snapshot && @snapshot.fetch("progress_modules"))
    end

    # At dispatch, a learner whose progress cannot be read is held for review
    # rather than treated as having no work. Database errors still abort the
    # authorization so it can run again.
    def projection
      return @projection if @projection
      return unless @recipient && !@recipient.pending

      @projection = progress.projection(@dispatch_user ? current_enrollment : @recipient.enrollment)
    rescue ActiveRecord::StatementInvalid, Unavailable
      raise
    rescue StandardError => error
      raise unless @dispatch_user

      Rails.logger.warn("[CohortEmails::Preview] progress_unavailable error_class=#{error.class.name}")
      raise Unavailable.new("Learner progress could not be read for this email.", code: "progress_unavailable", field: "progress_scope")
    end

    # Authorization renders from the learner's enrollment as it is now. The
    # pass's batched read may have loaded it, with its assignments, earlier.
    def current_enrollment
      @current_enrollment ||= Enrollment.find(@recipient.enrollment.id)
    end

    def signer(key)
      @signatures[key] ||= @signers&.resolve([ key ])&.first
    end

    def render_text(text, part)
      if text.match?(TemplateValidator::DRAFT_PLACEHOLDER) || text.gsub(TemplateValidator::MERGE_FIELD, "").match?(/[{}]/)
        raise Unavailable.new("Replace unfinished or malformed placeholders in the #{part}.", field: part)
      end

      fields = fields_in(text).uniq.index_with { |field| resolve(field) }
      merged = text.gsub(TemplateValidator::MERGE_FIELD) { fields.fetch(Regexp.last_match(1)) }
      @links.validate!(merged, field: part)
      controls = part == "subject" ? CohortEmailTemplateVersion::SUBJECT_CONTROL : CohortEmailTemplateVersion::BODY_CONTROL
      if merged.match?(controls)
        raise Unavailable.new("Remove unsupported control characters from the #{part}.", field: part)
      end

      escaped = CGI.escapeHTML(text)
      # Field keys are restricted to the catalog's plain ASCII identifiers.
      escaped.gsub(TemplateValidator::MERGE_FIELD) do
        value = fields.fetch(Regexp.last_match(1))
        safe = CGI.escapeHTML(value)
        part == "body" && @links.link?(value) ? %(<a href="#{safe}">#{safe}</a>) : safe
      end
    end

    def resolve(field)
      unless @catalog.include?(field)
        raise Unavailable.new("Choose a supported field in place of {#{field.truncate(100)}}.", field: "template")
      end

      resolved = field_value(field).presence
      value = resolved || @rules.fetch("fields")[field].presence
      value ||= PENDING_START_DATE if awaiting_personal_start?(field)
      unless value
        raise Unavailable.new("Set a value or an explicit fallback for {#{field.truncate(100)}}.", field: field)
      end

      text = value.to_s
      @links.validate!(text, field: field)
      if protected_link_field?(field) && CGI.unescapeHTML(text).match?(PreviewLinks::URL) && resolved.nil?
        raise Unavailable.new("Use the school’s own page for this link.", code: "unsafe_preview_link", field: field)
      end
      text
    end

    def field_value(field)
      case field
      when "first_name" then recipient_first_name
      when "cohort_name" then @cohort.name
      when "school_name" then @inputs.brand.name
      when "start_date" then format_date(start_date)
      when "sign_in_link" then sign_in_link
      when "first_lesson_link" then @recipient && !@recipient.pending ? first_lesson_link : class_page
      when "office_hours" then class_page if office_hours_enabled? && upcoming_office_hours?
      when "class_schedule" then @configuration.class_schedule_override.presence || schedule_summary
      when "live_class_link" then phase_session(@resolver.aliases[field], live_only: true)
      when "live_start_date" then phase_date(@resolver.aliases[field], "start_date")
      when "sender_name", "sender_title" then signature_value(@rules["signer_role_key"], field)
      when *SchoolDefaults::ROLE_ALIASES.keys then signature_value(@resolver.aliases[field], field)
      when *MergeFieldCatalog::PROGRESS_FIELDS.keys then progress_counts[field]
      when MergeFieldCatalog::RESOURCE_FIELDS then @links.resource_link(Regexp.last_match(1))
      when MergeFieldCatalog::PHASE_FIELDS
        _, key, attribute = field.split(".")
        attribute == "session_link" ? phase_session(key) : phase_date(key, attribute)
      when /\Arole\.([a-z0-9_-]+)\.(name|title)\z/
        signature_value(Regexp.last_match(1), Regexp.last_match(2))
      end
    end

    # Before a learner's personal start event, a preview shows where the date
    # will go and the awaiting-event timing instead of refusing.
    def awaiting_personal_start?(field)
      field == "start_date" && @learner_preview && @recipient && !@dispatch_user &&
        @rules.dig("trigger", "kind") == "personal_start"
    end

    def recipient_first_name
      user = @dispatch_user || @recipient&.enrollment&.user
      user ? user.first_name : "Sample Learner"
    end

    def signature_value(key, field)
      signer(key).dig(:signature, field.end_with?("title") ? :title : :name) if key
    end

    def phase_date(key, attribute)
      return if @inputs.contradictory_phase_dates?(key, template: @template, rules: @rules,
        variant_overrides: @entry.fetch(:variant_overrides), strict: @library_preview)

      @phase_result ||= @inputs.resolve_phases
      format_date(@phase_result.dig(:resolved_phases, key, attribute.to_sym))
    end

    def start_date
      return @cohort.start_date unless @rules.dig("trigger", "kind") == "personal_start"
      return @cohort.start_date || LearningCalendar.today(at: @now, school_id: @school.id) unless @recipient

      enrollment = @dispatch_user ? current_enrollment : @recipient.enrollment
      enrollment.personal_start_on(@cohort) || personal_start_event_date
    end

    def personal_start_event_date
      context = personal_start_context
      return unless context

      occurred_at = context[:occurred_at]
      occurred_at ||= @recipient.enrollment.first_opened_at if !@approved_occurrence && @rules.dig("trigger", "event") == "first_course_open"
      return unless occurred_at

      context[:zone].to_local(occurred_at).to_date
    end

    def personal_start_context(calculator: nil, zone: nil, frozen: nil)
      return @personal_start_context if @personal_start_context
      return unless @recipient && @rules.dig("trigger", "kind") == "personal_start"

      user = @recipient.enrollment.user
      recipient_local = @rules.fetch("recipient_local_send_window")
      calculator ||= begin
        school_zone = @snapshot&.fetch("school_time_zone", nil) || @inputs.school_zone
        window = @snapshot&.fetch("send_window", nil) || @configuration.send_window_override.presence || @resolver.default_for("send_window_override")
        WindowCalculator.new(school_zone:, window:, quiet_window: @cohort.quiet_window)
      end
      frozen_timing = @dispatch_timing || frozen&.dispatch_timing
      trigger_zone = if frozen_timing&.fetch("send_zone", nil).present?
        begin
          TZInfo::Timezone.get(frozen_timing.fetch("send_zone"))
        rescue TZInfo::InvalidTimezoneIdentifier
          nil
        end
      end
      trigger_zone ||= zone || calculator.zone_for(user.time_zone, recipient_local)

      occurred_at = if @approved_occurrence
        @approved_occurrence.scheduled_at if @approved_occurrence.source_kind == "event_trigger"
      else
        frozen_at = frozen&.occurrence&.scheduled_at if frozen&.occurrence&.source_kind == "event_trigger"
        frozen_at || begin
          kind = PlanningEntries.trigger_event_kind(@rules)
          if kind && CohortEmailTriggerEvent.table_exists?
            @context.scope(CohortEmailTriggerEvent)
              .where(cohort_id: @cohort.id, kind:, recipient_user_id: user.id, scrubbed: false)
              .pick(:occurred_at)
          end
        end
      end

      @personal_start_context = { occurred_at:, zone: trigger_zone }
    end

    def format_date(date) = date&.strftime("%B %-d, %Y")

    # The learner dashboard selects this cohort and gates access through the
    # normal school sign-in, invitation and community-policy flow.
    def class_page = @links.app_link(class_path)

    def class_path = "/dashboard?cohort_id=#{@cohort.id}"

    def sign_in_link
      destination = SchoolBranding.notification_path(class_path, @school.slug)
      @links.app_link("/sign-in?#{URI.encode_www_form(redirect_url: destination)}")
    end

    def protected_link_field?(field)
      field.in?(%w[sign_in_link first_lesson_link live_class_link office_hours]) || field.end_with?(".session_link")
    end

    def office_hours_enabled?
      @inputs.office_hours_enabled?
    end

    def upcoming_office_hours?
      @phases.sessions.values.any? do |session|
        session.event_kind_office_hours? && session.upcoming_occurrences(limit: 1, from: @now).any?
      end
    end

    def phase_session(key, live_only: false)
      session = @phases.sessions[@bindings.dig(key, "session_office_hour_id")]
      return unless office_hours_enabled? && session && (!live_only || session.event_kind_live_class?)

      class_page
    end

    def schedule_summary
      return unless office_hours_enabled?

      @inputs.schedule.summary
    end

    def first_lesson_link
      return unless projection

      @linked_lesson = if @scheduled_preview || @dispatch_user
        progress.lessons(projection).first
      else
        progress.released_lessons(projection).first
      end
      return unless @linked_lesson
      if @snapshot && !@inputs.lesson_catalog(@rules).include?(@linked_lesson.id)
        raise Unavailable.new("Review the assigned first lesson again.", code: "reapproval_required", field: "first_lesson_link")
      end

      path = RecordDestination.to_web_path(RecordDestination.build(kind: "lesson", id: @linked_lesson.id, context: { cohort_id: @cohort.id }))
      @links.app_link(path)
    end

    def timing_preview
      trigger = @rules.fetch("trigger")
      return if trigger["kind"] == "manual"

      school_zone = @inputs.school_zone
      window = @configuration.send_window_override.presence || @resolver.default_for("send_window_override")
      calculator = WindowCalculator.new(school_zone:, window:, quiet_window: @cohort.quiet_window)
      user = @recipient.enrollment.user
      recipient_local = @rules.fetch("recipient_local_send_window")
      profile_zone = calculator.profile_zone(user.time_zone) if recipient_local
      zone = profile_zone || calculator.school_zone
      frozen = planned_delivery(user.id)

      @phase_result ||= @inputs.resolve_phases
      dates = TimelineDates.new(@cohort, @phase_result.fetch(:resolved_phases))
      target, cutoff = [ trigger, @rules.fetch("validity") ].map { |rule| dates.resolve(rule) }
      personal = personal_start_context(calculator:, zone:, frozen:)
      plan = if personal
        occurred_at = personal[:occurred_at]
        calculator.plan(target: nil, cutoff:, zone: personal[:zone], event_at: occurred_at,
          offset_days: trigger.fetch("offset_days", 0)) if occurred_at && !frozen
      elsif target && !frozen
        calculator.plan(target:, cutoff:, zone:)
      end
      timing = frozen ? frozen.dispatch_timing : plan&.fetch(:dispatch_timing)
      send_at, send_zone, target_date = timing&.values_at("first_eligible_utc_at", "send_zone", "local_target_date")
      status = if frozen
        "frozen"
      elsif target || plan
        "projected"
      elsif TimelineDates::FIXED.include?(trigger["kind"])
        "unresolved_date"
      else
        "awaiting_event"
      end
      result = {
        send_at: send_at, send_zone: send_zone || zone.identifier, school_zone: timing&.fetch("school_zone", school_zone) || school_zone,
        target_date: target_date, cutoff_at: frozen ? frozen.resolved_cutoff_at : plan&.fetch(:resolved_cutoff_at),
        status:,
        school_fallback: frozen ? timing["school_fallback"] == true : recipient_local && !profile_zone
      }
      if personal
        occurred_at, trigger_zone = personal.values_at(:occurred_at, :zone)
        result.merge!(
          trigger_event: trigger.fetch("event"),
          trigger_date: occurred_at ? trigger_zone.to_local(occurred_at).to_date.iso8601 : nil,
          trigger_zone: trigger_zone.identifier,
          personal_start_date: @recipient.enrollment.personal_start_on(@cohort)&.iso8601
        )
      end
      result
    end

    def planned_delivery(user_id)
      return unless @entry[:key] && CohortEmailOccurrence.table_exists? && CohortEmailRecipientDelivery.table_exists?

      trigger = @rules.fetch("trigger")
      fixed = TimelineDates::FIXED.include?(trigger["kind"])
      source_kind = fixed ? "fixed_schedule" : "event_trigger"
      expected_kind = PlanningEntries.trigger_event_kind(@rules) unless fixed
      return if !fixed && expected_kind.nil?

      occurrences = @context.scope(CohortEmailOccurrence).where(cohort_id: @cohort.id, sequence_entry_key: @entry[:key],
        template_key: @template.template_key, source_kind:).where.not(state: "cancelled")
      deliveries = @context.scope(CohortEmailRecipientDelivery).where(occurrence_id: occurrences.select(:id), recipient_user_id: user_id, scrubbed: false)
        .where.not(state: "cancelled").where("dispatch_timing ? 'first_eligible_utc_at'").includes(:occurrence).order(occurrence_id: :desc)
      return deliveries.first if fixed

      deliveries.find { |delivery| PlanningEntries.trigger_event_kind(delivery.occurrence.message_snapshot) == expected_kind }
    end

    def linked_lesson_access(send_at)
      return unless send_at && @linked_lesson

      preview_time = Time.iso8601(send_at)
      at_send = progress.projection(@recipient.enrollment, now: preview_time)
      at_send.available?(@linked_lesson) ? "open" : "locked"
    end

    def progress_counts
      return {} if @dispatch_user && !projection
      return { "released_lessons_count" => 5, "completed_lessons_count" => 2 } unless @recipient

      @progress_counts ||= begin
        counts = progress.released_lesson_counts(projection)
        { "released_lessons_count" => counts.fetch(:total_lessons), "completed_lessons_count" => counts.fetch(:completed_lessons) }
      end
    end
  end
end
