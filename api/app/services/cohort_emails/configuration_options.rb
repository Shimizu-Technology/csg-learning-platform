require "uri"

module CohortEmails
  class ConfigurationOptions
    AUDIENCES = %w[students pending_students staff].freeze
    LINK_KEYS = %w[key label url allowed_audiences].freeze
    WINDOW_KEYS = %w[weekdays start_minute end_minute].freeze

    def initialize(cohort)
      @cohort = cohort
    end

    def validate!(class_schedule_override:, approved_resource_links:, aliases:, send_window:)
      if !class_schedule_override.nil? && !text?(class_schedule_override, 2_000, CohortEmailTemplateVersion::BODY_CONTROL)
        raise ArgumentError, "Enter a class schedule summary of up to 2,000 characters"
      end

      validate_links!(approved_resource_links)
      validate_aliases!(aliases)
      validate_window!(send_window)
    end

    def public_resource_url?(value)
      return false unless text?(value, 2_048, /[[:space:][:cntrl:]\\]/) && !MeetingLinks::JOIN_URL.match?(value)

      url = web_url(value)
      url.is_a?(URI::HTTPS) && !url.userinfo && !private_links.include?(normalized_url(url))
    end

    private

    def validate_links!(links)
      unless links.is_a?(Array) && links.length <= 100 && links.all? { |link| link.is_a?(Hash) && link.keys.sort == LINK_KEYS.sort }
        raise ArgumentError, "Each resource needs a key, label, URL and allowed audiences"
      end
      if links.pluck("key").uniq.size != links.size
        raise ArgumentError, "Resource keys must be distinct"
      end

      links.each do |link|
        unless key?(link["key"]) && text?(link["label"], 120, CohortEmailTemplateVersion::SUBJECT_CONTROL)
          raise ArgumentError, "Each resource needs a valid key and label"
        end
        unless public_resource_url?(link["url"])
          raise ArgumentError, "Resources need public HTTPS URLs. Use a session field for joining a class or meeting."
        end
        audiences = link["allowed_audiences"]
        unless audiences.is_a?(Array) && audiences.any? && audiences.uniq == audiences && (audiences - AUDIENCES).empty?
          raise ArgumentError, "Choose at least one allowed audience for each resource"
        end
      end
    end

    def validate_aliases!(aliases)
      keys = SchoolDefaults::ROLE_ALIASES.keys + SchoolDefaults::PHASE_ALIASES
      return if aliases.is_a?(Hash) && (aliases.keys - keys).empty? && aliases.values.all? { |target| target.nil? || key?(target) }

      raise ArgumentError, "Choose a valid role or phase for each field alias"
    end

    def validate_window!(window)
      return if window == {}

      if window.is_a?(Hash) && window.keys.sort == WINDOW_KEYS.sort
        days, start_minute, end_minute = window.values_at("weekdays", "start_minute", "end_minute")
        if days.is_a?(Array) && days.any? && days.uniq == days && (days - TemplateRules::WEEKDAYS).empty? &&
            start_minute.is_a?(Integer) && end_minute.is_a?(Integer) && (0...1440).cover?(start_minute) &&
            (1..1440).cover?(end_minute) && start_minute < end_minute
          return
        end
      end
      raise ArgumentError, "Choose send days and a start time before the end time on the same day"
    end

    def key?(value)
      value.is_a?(String) && CohortEmailTemplateVersion::KEY_FORMAT.match?(value)
    end

    def text?(value, limit, control_pattern)
      value.is_a?(String) && value.present? && value.size <= limit && !control_pattern.match?(value)
    end

    def web_url(value)
      return unless value.is_a?(String)

      url = URI.parse(value)
      url if url.is_a?(URI::HTTP) && url.host.present?
    rescue URI::InvalidURIError
      nil
    end

    def normalized_url(url)
      path = URI::DEFAULT_PARSER.unescape(url.path).b
      segments = path.split("/").each_with_object([]) do |segment, normalized|
        next if segment == "."

        segment == ".." ? normalized.pop : normalized.push(segment)
      end
      port = url.port unless url.port.in?([ 80, 443 ])
      [ url.host.downcase.delete_suffix("."), port, segments.join("/").sub(%r{/+\z}, "") ]
    end

    def private_links
      @private_links ||= if @cohort&.school_id
        scope = { school_id: @cohort.school_id }
        urls = OfficeHour.where(scope).pluck(:meeting_url) + PrivateMeetingBooking.where(scope).pluck(:zoom_url)
        urls.filter_map do |value|
          url = web_url(value)
          normalized_url(url) if url
        end.to_set
      else
        Set.new
      end
    end
  end
end
