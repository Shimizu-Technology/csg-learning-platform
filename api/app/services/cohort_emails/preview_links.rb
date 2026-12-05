module CohortEmails
  class PreviewLinks
    # Match links in plain text, including destinations embedded in a name,
    # schedule, fallback or template. The entire email is checked after merging.
    URL = %r{(?<![\w+.-])(?:[a-z][a-z\d+.-]*://|(?:https?|javascript|vbscript|data|file|blob|mailto|tel):|(?<!:)//|www\.)[^\s<>"'()`]+}i

    def self.without_trailing_punctuation(url)
      url.sub(/[.,;!?\]]+\z/, "")
    end

    def initialize(cohort, configuration, school_slug:, audience:)
      @slug = school_slug
      @cohort = cohort
      @configuration = configuration
      @audiences = Array(audience)
      @app_links = Set.new
    end

    def app_link(path)
      url = FrontendUrlResolver.safe_deep_link(SchoolBranding.notification_path(path, @slug))
      return if Rails.env.production? && !url.start_with?("https://")

      @app_links.add(url)
      url
    rescue ArgumentError
      nil
    end

    def validate!(text, field:)
      decoded = CGI.unescapeHTML(text)
      urls = decoded.scan(URL)
      if URI::DEFAULT_PARSER.unescape(decoded).b.match?(MeetingLinks::JOIN_URL) || urls.any? { |url| !allowed?(url) && !allowed?(self.class.without_trailing_punctuation(url)) }
        raise Preview::Unavailable.new("Use a school page or an approved resource for this audience.", code: "unsafe_preview_link", field: field)
      end
    end

    def resource_link(key)
      link = @configuration.approved_resource_links.find { |item| item["key"] == key }
      url = link&.fetch("url")
      url if approved_urls.include?(url)
    end

    def link?(text)
      text.match?(URL) && allowed?(text)
    end

    private

    def allowed?(url)
      @app_links.include?(url) || approved_urls.include?(url)
    end

    def public_hostname?(host)
      name = host.downcase.delete_suffix(".")
      name.match?(/\.[a-z][a-z0-9-]*\z/) && !name.end_with?(".localhost", ".local", ".internal", ".home.arpa")
    end

    def approved_urls
      @approved_urls ||= begin
        options = ConfigurationOptions.new(@cohort)
        approved_for_all = @audiences.map { |audience| @configuration.approved_resource_urls_for(audience: audience) }.reduce(:&) || []
        approved_for_all.select do |url|
          options.public_resource_url?(url) && public_hostname?(URI.parse(url).host)
        end.to_set
      end
    end
  end
end
