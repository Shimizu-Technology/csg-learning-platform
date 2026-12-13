module CohortEmails
  # The content dependencies of one selected version. Keep live learner
  # progress, eligibility, and the revision's identity out of this digest.
  class ApprovedInputs
    APP_LINK_FIELDS = %w[sign_in_link first_lesson_link office_hours live_class_link].freeze

    def self.phase_date_field?(field)
      field == "live_start_date" || field.end_with?(".start_date", ".end_date")
    end

    def self.digest(inputs)
      Digest::SHA256.hexdigest(JSON.generate(canonical(inputs.as_json)))
    end

    def self.progress_message_digest(base_digest, progress_scope, progress_modules)
      Digest::SHA256.hexdigest(JSON.generate([ base_digest, progress_scope&.values_at("kind", "phase_key"), progress_modules ]))
    end

    def self.canonical(value)
      case value
      when Hash then value.sort.to_h.transform_values { |item| canonical(item) }
      when Array then value.map { |item| canonical(item) }
      else value
      end
    end
    private_class_method :canonical

    def initialize(cohort, school:, setting:, configuration:, context:, now:, teaching_slots: nil)
      @cohort, @school, @setting, @context, @now = cohort, school, setting, context, now
      @configuration = configuration || CohortEmailConfiguration.new(school:, cohort:)
      @resolver = TemplateResolver.new(cohort, setting:, configuration: @configuration)
      @bindings = @configuration.persisted? ? @configuration.phase_bindings : @resolver.defaults_for_draft.fetch("phase_bindings")
      teaching_slots ||= CohortLearningDateLookup.teaching_slots_reader(
        cohort,
        module_ids: PhaseBindingValidator.referenced_module_ids(@bindings),
        context:
      )
      @phase_validator = PhaseBindingValidator.new(cohort, @bindings, context:, teaching_slots:)
      @school_features = FeatureSwitches.for_setting(setting, school_id: school.id, school_slug: school.slug)
    end

    attr_reader :configuration, :resolver, :bindings, :phase_validator, :school_features

    def resolve_phases(**options)
      @phase_result ||= begin
        if options.empty? && @resolver.self_paced_class_defaults?
          options = @resolver.phase_validation_options(@resolver.resolved_entries(@resolver.sequence))
        end
        @phase_validator.call(**options)
      end
    end

    def field_names(template, rules)
      texts(template, rules).flat_map { |text| text.scan(TemplateValidator::MERGE_FIELD).flatten }.uniq
    end

    def field_phase(field)
      return resolver.aliases[field] if SchoolDefaults::PHASE_ALIASES.include?(field)

      field.split(".")[1] if field.match?(MergeFieldCatalog::PHASE_FIELDS)
    end

    def field_role(field, signer)
      return signer if %w[sender_name sender_title].include?(field)
      return resolver.aliases[field] if SchoolDefaults::ROLE_ALIASES.key?(field)

      field[/\Arole\.([a-z0-9_-]+)\.(?:name|title)\z/, 1]
    end

    def role_keys(fields, rules)
      signer = rules.fetch("signer_role_key")
      [ signer, *fields.filter_map { |field| field_role(field, signer) } ].uniq
    end

    def progress_modules(rules)
      bindings.dig(rules.dig("progress_scope", "phase_key"), "progress_module_ids")
    end

    def bound_session(key)
      id = bindings.dig(key, "session_office_hour_id")
      phase_validator.sessions[id] if id
    end

    def timing_session(rules)
      session = bound_session(rules.dig("trigger", "phase_key"))
      [ session.id, session.starts_at, session.ends_at ] if session
    end

    def schedule
      @schedule ||= PreviewSchedule.new(@cohort, sessions: phase_validator.sessions.values, school_features:, now: @now)
    end

    def office_hours_enabled?
      FeatureSwitches.enabled?(:office_hours, cohort: @cohort, school: school_features)
    end

    def brand
      @brand ||= SchoolBranding.for_school(@school)
    end

    def field_inputs(template, fields, rules, signers:, legacy_phase_dates: false)
      values = fields.index_with do |field|
        case field
        when "cohort_name" then @cohort.name
        when "school_name" then brand.name
        when "start_date" then @cohort.start_date
        when "first_lesson_link" then lesson_catalog(rules)
        when "class_schedule"
          configuration.class_schedule_override.presence || [ office_hours_enabled?, schedule.approved_inputs ]
        when "office_hours"
          [ office_hours_enabled?, phase_validator.sessions.values.select(&:event_kind_office_hours?).map { |session| session_input(session) } ]
        when *SchoolDefaults::PHASE_ALIASES, MergeFieldCatalog::PHASE_FIELDS
          phase_input(field_phase(field), field, legacy_phase_dates:)
        when MergeFieldCatalog::RESOURCE_FIELDS
          resource_key = Regexp.last_match(1)
          configuration.approved_resource_links.find { |item| item["key"] == resource_key }&.slice("url", "allowed_audiences")
        else field_role(field, rules.fetch("signer_role_key"))
        end
      end

      static_text = [ *texts(template, rules), *rules.fetch("fields").values, *values.values.grep(String) ]
      static_text.concat(signers.flat_map { |signer| (signer[:signature] || {}).values.compact })
      static_text.concat(schedule.approved_inputs.last.pluck(1).compact) if fields.include?("class_schedule") && configuration.class_schedule_override.blank?
      urls = static_text.flat_map { |text| CGI.unescapeHTML(text).scan(PreviewLinks::URL) }
        .flat_map { |url| [ url, PreviewLinks.without_trailing_punctuation(url) ] }.to_set
      # A recipient's name is live and can itself contain a URL. Bind the
      # applicable allowlist so the render can't start accepting a new link.
      literal_resources = configuration.approved_resource_links.filter_map do |link|
        if fields.include?("first_name") || urls.include?(link["url"])
          [ link.fetch("url"), link.fetch("allowed_audiences").sort ]
        end
      end
      values[:literal_resources] = literal_resources.sort if literal_resources.any?
      if fields.intersect?(APP_LINK_FIELDS) || fields.any? { |field| field.end_with?(".session_link") } ||
          [ rules, *enabled_variants(rules) ].any? { |rule| rule["category"] == "optional" }
        values[:app_link] = [ @school.slug, FrontendUrlResolver.resolve ]
      end
      values.merge(sender: brand.email_sender, reply_to: @setting.cohort_email_reply_to)
    end

    def base_message_digest(template, rules, signers, fields)
      self.class.digest([ template.subject, template.body, signers, fields, rules.slice("category", "fields", "signer_role_key", "variants") ])
    end

    def message_digest_for(template, rules, signers, fields, progress_modules, legacy_phase_dates: false)
      base_digest = base_message_digest(template, rules, signers, field_inputs(template, fields, rules, signers:, legacy_phase_dates:))
      self.class.progress_message_digest(base_digest, rules["progress_scope"], progress_modules)
    end

    def matches_snapshot?(snapshot, template, signers, fields, source_kind: "fixed_schedule")
      rules = snapshot.fetch("rules")
      trigger = rules.fetch("trigger")
      dates = TimelineDates.new(@cohort, resolve_phases.fetch(:resolved_phases))
      target_matches = case source_kind
      when "event_trigger"
        %w[first_enrollment personal_start].include?(trigger["kind"]) && snapshot["target_date"].nil?
      when "manual"
        trigger["kind"] == "manual" && snapshot["target_date"].nil?
      else
        TimelineDates::FIXED.include?(trigger["kind"]) && snapshot["target_date"].present? &&
          snapshot["target_date"] == dates.resolve(trigger)&.iso8601
      end
      return false unless target_matches &&
        snapshot["cutoff_date"] == dates.resolve(rules.fetch("validity"))&.iso8601 &&
        snapshot["bound_session"] == timing_session(rules).as_json &&
        snapshot["cohort_delivery"] == @cohort.course_delivery &&
        snapshot["school_time_zone"] == school_zone &&
        snapshot.key?("progress_modules") && snapshot["progress_modules"] == progress_modules(rules)

      return true if snapshot["message_digest"] == message_digest_for(template, rules, signers, fields, snapshot["progress_modules"])
      return false unless fields.any? { |field| self.class.phase_date_field?(field) }

      # Pre-#560 approvals hashed the full phase hash for start/end date fields.
      snapshot["message_digest"] == message_digest_for(
        template, rules, signers, fields, snapshot["progress_modules"], legacy_phase_dates: true
      )
    end

    def lesson_catalog(rules)
      scope = progress_modules(rules)
      @lesson_catalogs ||= {}
      @lesson_catalogs[scope] ||= begin
        modules = @cohort.teaching_modules(context: @context)
        modules = modules.where(id: scope) if scope
        Lesson.joins(:curriculum_module).where(school_id: @school.id, curriculum_id: @cohort.curriculum_id,
          module_id: modules.select(:id), published: true, archived_at: nil)
          .order("modules.position", "modules.id", :release_day, :position, :id).pluck(:id)
      end
    end

    def school_zone
      SchoolContext.enabled? ? @school.time_zone : LearningCalendar.time_zone(school_id: nil)
    end

    private

    def texts(template, rules)
      [ template.subject, template.body, *enabled_variants(rules).flat_map { |variant| variant.values_at("subject", "body") } ]
    end

    # Approved rules keep a turned-off variant so its group is skipped. Only
    # enabled variants contribute copy.
    def enabled_variants(rules) = rules.fetch("variants", []).select { |variant| variant["enabled"] }

    def phase_input(key, field, legacy_phase_dates: false)
      dates = resolve_phases.fetch(:resolved_phases)[key]
      if field == "live_class_link" || field.end_with?(".session_link")
        [ key, dates, office_hours_enabled?, session_input(bound_session(key)) ]
      elsif field == "live_start_date" || field.end_with?(".start_date")
        [ key, legacy_phase_dates ? legacy_phase_dates_input(key, dates) : phase_date_input(key, dates, :start_date) ]
      elsif field.end_with?(".end_date")
        [ key, legacy_phase_dates ? legacy_phase_dates_input(key, dates) : phase_date_input(key, dates, :end_date) ]
      else
        [ key, dates ]
      end
    end

    def phase_date_input(key, dates, attribute)
      return nil if contradictory_phase?(key)

      dates&.[](attribute)
    end

    def legacy_phase_dates_input(key, dates)
      return nil if contradictory_phase?(key)

      dates
    end

    def contradictory_phase?(key)
      resolve_phases.fetch(:validation_errors).any? do |issue|
        issue[:path].start_with?("phase_bindings.#{key}.") && issue[:code] == "contradictory_dates"
      end
    end

    def session_input(session)
      session&.attributes&.slice("id", "starts_at", "ends_at", "event_kind", "recurrence", "timezone")
    end
  end
end
