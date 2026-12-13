module CohortEmails
  class TimelineBuilder
    def self.progress_message_digest(base_digest, progress_scope, progress_modules)
      ApprovedInputs.progress_message_digest(base_digest, progress_scope, progress_modules)
    end

    def initialize(cohort, school:, setting:, context:, admin: false, now: Time.current)
      @cohort, @school, @setting, @context, @admin = cohort, school, setting, context, admin
      @inputs = ApprovedInputs.new(cohort, school:, setting:, configuration: context.scope(CohortEmailConfiguration).find_by(cohort:),
        context:, now:)
      @configuration, @resolver, @bindings, @phase_validator = @inputs.configuration, @inputs.resolver, @inputs.bindings, @inputs.phase_validator
      @sequence = @resolver.sequence
      @versions = @resolver.resolved_entries(@sequence)
      phase_result = @inputs.resolve_phases(
        aliases: @resolver.aliases,
        roles: @resolver.roles,
        entries: @versions,
        ignore_unused_phases: @resolver.self_paced_class_defaults?,
        inherited_phase_alias_keys: @resolver.inherited_only_phase_alias_keys
      )
      @phases, @errors = phase_result.values_at(:resolved_phases, :validation_errors)
      @dates = TimelineDates.new(cohort, @phases)
      @school_zone = @inputs.school_zone
      @window = @configuration.send_window_override.presence || @resolver.default_for("send_window_override").presence || {}
      identities = @versions.filter_map { |entry| [ entry.fetch(:key), entry[:template].template_key ] if entry[:template] }
      @window_review = TimelineWindowReview.new(cohort, school_zone: @school_zone, window: @window, identities:, now:)
      @audience = TimelineAudience.new(cohort, context:, setting:, bindings: @bindings, phases: @phase_validator, now:)
      @signer_resolver = SignerResolver.new(cohort, school:, setting:)
      @validator = TemplateValidator.new(@resolver)
    end

    attr_reader :configuration, :sequence

    def revision_scope
      @context.scope(CohortEmailScheduleRevision).where(cohort_id: @cohort.id)
    end

    def latest_revision
      return @latest_revision if defined?(@latest_revision)

      @latest_revision = revision_scope.order(revision: :desc).first
    end

    def call
      current_entries = entries
      change_list = changes
      approval = latest_revision
      needs_reapproval = approval.present? && (
        !approval.current_activation?(activation_version) || change_list.any? || errors.any?
      )

      {
        activation_version: activation_version, draft_fingerprint: @admin ? fingerprint : nil,
        cohort_start: @cohort.start_date, cohort_end: @cohort.end_date, school_time_zone: @school_zone,
        send_window: @window, phases: @phases.map { |key, dates| dates.merge(key: key, label: @bindings.dig(key, "label")) },
        entries: current_entries.map { |entry| entry.except(:snapshot) }, validation_errors: errors,
        inactivity_reminder_overlap: inactivity_reminder_overlap?,
        changes: change_list, needs_reapproval: needs_reapproval, can_approve: @admin && errors.empty? && (approval.nil? || needs_reapproval),
        last_approval: approval && { revision: approval.revision, approved_at: approval.approved_at, approved_by_id: approval.approved_by_id,
          active: !needs_reapproval }
      }
    end

    def activation_version = @setting.cohort_email_activation_version

    def fingerprint
      @fingerprint ||= digest([ @cohort.id, activation_version, latest_revision&.id, @cohort.start_date, @cohort.end_date, @phases, snapshot_entries, errors,
        entries.map { |entry| entry.values_at(:warnings, :send_projections) } ])
    end

    def timing_warning?
      entries.any? do |entry|
        entry[:warnings].any? { |warning| TimelineWindowReview::REVIEWABLE_WARNING_CODES.include?(warning[:code]) }
      end
    end

    def required_timing_issues
      entries.count do |entry|
        next false unless entry.fetch(:warnings).any? { |warning| warning[:code] == "no_eligible_tick" }

        rules = entry.fetch(:snapshot).fetch(:rules)
        rules["category"] == "required_logistics" ||
          rules.fetch("variants").any? { |variant| variant["enabled"] && variant["category"] == "required_logistics" }
      end
    end

    def errors
      entries
      result = @errors.dup
      result << issue("schedule", "empty_schedule", "Add an automated email to approve a schedule.") if
        @versions.none? { |entry| entry[:template] && entry[:template].rules.dig("trigger", "kind") != "manual" }
      result << issue("schedule", "archived_cohort", "Archived cohorts cannot approve email.") if @cohort.archived?
      result.uniq
    end

    def signers_ready?
      entries
      !@missing_signer
    end

    def snapshot_entries = entries.filter_map { |entry| entry[:snapshot] }

    def pin!(sequence)
      configuration.assign_attributes(@resolver.defaults_for_draft) if configuration.new_record?
      configuration.update!(sequence_overrides: sequence)
    end

    def adopt!(key, version_id)
      item = entries.find { |entry| entry[:key] == key }
      unless item && item.dig(:newer_template, :id) == version_id
        raise ScheduleApprover::Conflict.new("template_changed", "Review the current template versions again.")
      end

      next_sequence = sequence.deep_dup
      next_sequence.fetch("entries").each do |entry|
        next unless entry["key"] == key

        entry["template_version_id"] = version_id
        entry["variant_overrides"] = entry.fetch("variant_overrides").slice(*item.fetch(:newer_template).fetch(:variant_keys))
      end
      pin!(@resolver.pin_sequence(next_sequence))
      SchoolAuditLedger.record!(school_id: @school.id, action: "cohort_email.config_updated",
        subject_type: "CohortEmailConfiguration", subject_id: configuration.id, details: { sections: [ "sequence_overrides" ] })
    end

    private

    def inactivity_reminder_overlap?
      school_features = FeatureSwitches.for_setting(@setting, school_id: @cohort.school_id, school_slug: @context.school_slug)
      LearnerNudges.enabled_for?(@cohort, school: school_features) && @versions.any? do |entry|
        template = entry[:template]
        template && progress_check_in?(rules_for(entry, template))
      end
    end

    def progress_check_in?(rules)
      trigger, audience = rules.values_at("trigger", "audience")
      start_based = trigger["kind"] == "personal_start" ||
        (trigger["kind"] == "date_offset" && %w[cohort_start phase_start].include?(trigger["anchor"]) && trigger["offset_days"] >= 0)
      start_based && audience["students"] && AudienceEvaluator.reaches_not_started?(rules)
    end

    def entries
      @entries ||= @versions.map { |entry| build_entry(entry) }
    end

    def build_entry(entry)
      key, template = entry.values_at(:key, :template)
      path = "sequence_overrides.#{key}"
      unless template
        @errors << issue(path, "unresolved_template", "Choose an available version for this entry.")
        return { key: key, template: nil, audience: nil, trigger: nil, cutoff: nil, date: nil, recipient_local: false, warnings: [], newer_template: nil }
      end

      rules = rules_for(entry, template)
      trigger, validity = rules.values_at("trigger", "validity")
      target, cutoff = [ trigger, validity ].map { |rule| @dates.resolve(rule) }
      if TimelineDates::FIXED.include?(trigger["kind"]) && !target
        @errors << issue(path, "missing_anchor", "#{template.name} needs a date anchor.")
      end
      if validity["kind"] != "first_eligible_day" && !cutoff
        @errors << issue(path, "missing_cutoff", "#{template.name} needs a cutoff date.")
      end

      fields = @inputs.field_names(template, rules)
      signer_inputs, template_warnings = validate_fields(path, template, rules, fields)
      pending_allowed = EnrollmentPolicy.pending_allowed?(@cohort, rules, target:, template:)
      if rules.dig("audience", "include_pending_students") && (!target || !@cohort.start_date || target >= @cohort.start_date)
        @errors << issue(path, "pending_students_pre_start", "Pending students require a dated email before the cohort starts.")
      end
      estimate, learners = @audience.estimate(rules, pending_allowed:, on: target)
      recipient_local = rules.fetch("recipient_local_send_window") && rules.dig("audience", "students")
      identity = [ key, template.template_key ]
      learners = @window_review.before_start_audience(target, cutoff, learners, identity:, recipient_local:)
      estimate[:pending_students] = learners.count(&:pending)
      session = bound_session(trigger["phase_key"])
      send_projections, window_warnings = @window_review.projections(target, cutoff, learners, staff_count: estimate.fetch(:staff),
        identity:, recipient_local:, session_at: session&.starts_at,
        phase_start: @phases.dig(trigger["phase_key"], :start_date))
      warnings = window_warnings + template_warnings.map { |warning| { code: warning.fetch(:code), message: warning.fetch(:message) } }
      inputs = {
        template_version_id: template.id, rules: rules, target_date: target, cutoff_date: cutoff,
        school_time_zone: @school_zone, send_window: @window, quiet_window: @cohort.settings["quiet_window"],
        cohort_delivery: @cohort.course_delivery, signer_inputs: signer_inputs, fields: @inputs.field_inputs(template, fields, rules, signers: signer_inputs),
        progress_modules: @inputs.progress_modules(rules),
        bound_session: @inputs.timing_session(rules)
      }
      base_message_digest = @inputs.base_message_digest(template, rules, signer_inputs, inputs[:fields])
      snapshot = inputs.except(:fields).merge(sequence_entry_key: key, name: template.name, template_key: template.template_key,
        template_version: template.version, material_digest: digest(inputs),
        message_digest: self.class.progress_message_digest(base_message_digest, rules["progress_scope"], inputs[:progress_modules]))
      {
        key: key, template: template_data(template, compare: @admin), newer_template: newer_template(template),
        audience: estimate, trigger: trigger, cutoff: cutoff, date: target, recipient_local: recipient_local,
        late_joiner_policy: (rules["late_joiner_policy"] if TimelineDates::FIXED.include?(trigger["kind"])),
        warnings: warnings, send_projections: send_projections, category: rules["category"], variants: rules.fetch("variants").select { |variant| variant["enabled"] }.pluck("key"),
        signer: signer_summary(rules, signer_inputs), snapshot: snapshot
      }
    rescue Preview::Unavailable => error
      @errors << issue(path, error.code, error.message)
      { key: key, template: template_data(template, compare: @admin), trigger: rules["trigger"], date: target, cutoff: cutoff,
        recipient_local: false, audience: nil, warnings: [], newer_template: newer_template(template) }
    end

    # The resolved signature the approved copy carries, shown when confirming a send.
    def signer_summary(rules, signer_inputs)
      key = rules.fetch("signer_role_key")
      signature = signer_inputs.find { |signer| signer[:role_key] == key }&.dig(:signature)
      { role_key: key, label: @signer_resolver.roles.dig(key, "label"), name: signature&.dig(:name), title: signature&.dig(:title) }
    end

    # A turned-off variant stays in the approved rules so its learners are
    # skipped instead of receiving the main message.
    def rules_for(entry, template)
      template.rules.merge("variants" => template.rules.fetch("variants").map do |variant|
        variant.merge("enabled" => entry.fetch(:variant_overrides).fetch(variant.fetch("key"), variant.fetch("enabled")))
      end)
    end

    def validate_fields(path, template, rules, fields)
      copy = template.dup
      copy.rules = rules
      validation = @validator.call(copy)
      @errors.concat(validation.fetch(:validation_errors).map { |error| error.merge(path: path) })
      TemplateRules.new(rules).errors.each do |message|
        @errors << issue(path, "invalid_template_rule", "#{template.name}: #{message}.")
      end
      key = rules.fetch("signer_role_key")
      role_keys = @inputs.role_keys(fields, rules)
      @signers ||= {}
      roles = role_keys.map { |role| @signers[role] ||= @signer_resolver.resolve([ role ]).first }
      if (signer_issue = @signers.dig(key, :issue))
        @missing_signer = true
        message = signer_issue[:code] == "unavailable_signer" ? "Signer is unavailable." : signer_issue[:message]
        @errors << issue(path, signer_issue[:code], message)
      end
      fields.each do |field|
        role_key = @inputs.field_role(field, key)
        if !rules.dig("fields", field).present? && (role_key || SchoolDefaults::ROLE_ALIASES.key?(field))
          attribute = field.end_with?("title") ? :title : :name
          unless @signers.dig(role_key, :signature, attribute).present?
            @missing_signer = true
            @errors << issue(path, "unresolved_field", "Set a signer value or an explicit fallback for {#{field}}.")
          end
        end
        if (match = MergeFieldCatalog::RESOURCE_FIELDS.match(field)) && !rules.dig("fields", field).present?
          required = rules.fetch("audience").slice("students", "staff").select { |_, enabled| enabled }.keys
          required << "pending_students" if rules.dig("audience", "include_pending_students")
          link = @configuration.approved_resource_links.find { |item| item["key"] == match[1] }
          unless link && (required - link.fetch("allowed_audiences")).empty?
            @errors << issue(path, "unresolved_field", "Approve a resource for each audience or set a fallback for {#{field}}.")
          end
        end
        next if rules.dig("fields", field).present?

        if field == "start_date" && rules.dig("trigger", "kind") != "personal_start" && !@cohort.start_date
          @errors << issue(path, "unresolved_field", "Set a cohort start date or a fallback for {start_date}.")
        elsif field == "live_class_link" && !bound_session(@resolver.aliases[field])&.event_kind_live_class?
          @errors << issue(path, "unresolved_field", "Choose a live class or set a fallback for {live_class_link}.")
        end
      end
      [ roles.map { |role| role.except(:issue) }, validation.fetch(:warnings) ]
    end

    def bound_session(key) = @inputs.bound_session(key)

    def newer_template(template)
      return unless @admin

      version = @resolver.template_options.find do |candidate|
        candidate.template_key == template.template_key && candidate.cohort_id == template.cohort_id && candidate.version > template.version
      end
      template_data(version, compare: true) if version
    end

    def template_data(template, compare:)
      data = { id: template.id, name: template.name, version: template.version, cutoff_rule: template.rules["validity"] }
      return data unless compare

      data.merge(subject: template.subject, body: template.body, trigger: template.rules["trigger"],
        variant_keys: template.rules.fetch("variants").pluck("key"),
        signer_role: { key: template.rules.fetch("signer_role_key"), label: @signer_resolver.roles.dig(template.rules.fetch("signer_role_key"), "label") },
        audience_rule: template.rules["audience"], category: template.rules["category"],
        recipient_local: template.rules.fetch("recipient_local_send_window"))
    end

    def changes
      return [] unless latest_revision

      old = latest_revision.schedule_snapshot.fetch("entries", []).index_by { |entry| entry["sequence_entry_key"] }
      current = entries.index_by { |entry| entry[:key] }
      (old.keys | current.keys).filter_map do |key|
        before = old[key]
        entry = current[key]
        # An entry held for review (for example after its signer lost authority) needs approval again.
        next if before && entry && before["material_digest"] == entry.dig(:snapshot, :material_digest) && !before["review_required"]

        kind = entry ? (before ? "changed" : "added") : "removed"
        { key: key, name: entry&.dig(:template, :name) || before&.fetch("name") || key, kind: kind,
          previous_date: before&.fetch("target_date", nil), date: entry&.dig(:date),
          previous_version: before&.fetch("template_version", nil), version: entry&.dig(:template, :version) }
      end
    end

    def issue(path, code, message) = { path: path, code: code, message: message }

    def digest(inputs) = ApprovedInputs.digest(inputs)
  end
end
