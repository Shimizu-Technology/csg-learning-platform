module CohortEmails
  module PreferenceFooter
    PATH = "/profile#cohort-email-preference".freeze

    def self.html(category, preferences_url)
      if category == "optional"
        raise Preview::Unavailable, "Configure a secure school profile URL for optional email." if preferences_url.blank?

        %(<p><a href="#{CGI.escapeHTML(preferences_url)}">Manage school email preferences</a></p>)
      else
        "<p>This is essential class information. You receive it even if optional email is off.</p>"
      end
    end
  end
end
