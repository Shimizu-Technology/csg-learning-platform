require "cgi"

class UserInviteEmailService
  SCHOOL_ROLE_COPY = {
    "student" => "added you as a student at %{school}. Sign in to access your lessons and connect with your instructors.",
    "instructor" => "added you as an instructor at %{school}. Sign in to work with your students and give feedback.",
    "admin" => "added you as an administrator at %{school}. Sign in to manage your school’s team and learning workspace.",
    "observer" => "added you as a read-only observer for %{school}."
  }.freeze

  # Shown to the inviter when an invite is skipped for a suppressed address.
  SUPPRESSED_MESSAGE = "This address bounced or reported an earlier email as spam, so this school no longer " \
    "emails it. Check the address with the person, then try again.".freeze

  class << self
    # True when sent, false on failure, and :suppressed when the school's mail
    # to this address is suppressed (a bounce or spam complaint, W5-MAIL).
    # Invites are exempt from send holds and budgets (SendBudget), but not
    # from suppression.
    def send_invite(user:, invited_by:, invitation_url: nil, school: nil, membership_role: nil, app_url: nil, idempotency_key: nil)
      return false unless configured?

      button_link = invitation_url.presence || frontend_url
      brand = SchoolBranding.for_school(school || SchoolBranding.school_for(user))
      # A school-less invite is a legacy CSG invite, whatever school brands a
      # dual-membership account: it uses CSG's suppression list.
      suppression_school_id = school&.id || School::CSG_ID
      if SchoolMailDelivery.suppressed?(suppression_school_id, user.email)
        Rails.logger.warn("[InviteEmail] skipped recipient_user_id=#{user.id}: suppressed for school_id=#{suppression_school_id}")
        return :suppressed
      end
      sender = invite_sender(brand)
      unless sender
        Rails.logger.warn("[InviteEmail] skipped recipient_user_id=#{user.id}: no safe sender for school_id=#{brand.school_id}")
        return false
      end

      params = {
        from: sender,
        tags: [ { name: "application", value: "csg_learn" } ],
        to: user.email,
        subject: subject(brand),
        html: brand.paint_email(invite_html(user: user, invited_by: invited_by, button_link: button_link,
          brand: brand, membership_role: membership_role, app_url: app_url))
      }
      if school && SchoolContext.active_slugs.include?(school.slug)
        params[:tags] = [ { name: "school_slug", value: school.slug } ]
        params[:reply_to] = brand.support_email
      end
      response = if idempotency_key
        Resend::Emails.send(params, options: { idempotency_key: idempotency_key })
      else
        Resend::Emails.send(params)
      end

      Rails.logger.info(
        "[InviteEmail] delivered recipient_user_id=#{user.id} " \
        "provider_message_id=#{provider_message_id(response).presence || "unavailable"}"
      )
      true
    rescue StandardError => e
      Rails.logger.error(
        "[InviteEmail] delivery_failed recipient_user_id=#{user.id} error_class=#{e.class.name}"
      )
      false
    end

    def configured?
      if ENV["RESEND_API_KEY"].blank?
        Rails.logger.warn("[InviteEmail] RESEND_API_KEY not configured; skipping invite email")
        return false
      end

      if from_email.blank?
        Rails.logger.warn("[InviteEmail] from email not configured; skipping invite email")
        return false
      end

      true
    end

    private

    def subject(brand = SchoolBranding.deployment)
      brand.invite_subject
    end

    def invite_sender(brand)
      sender = brand.email_sender
      return sender unless sender && brand.deployment? && brand.product_name != brand.name

      address = Mail::Address.new(sender)
      return sender unless address.display_name == brand.product_name

      SchoolBranding.format_sender(brand.platform_name, address.address) || sender
    rescue Mail::Field::ParseError
      sender
    end

    def provider_message_id(response)
      return response[:id] || response["id"] if response.respond_to?(:[])
      return response.id if response.respond_to?(:id)

      nil
    end

    def from_email
      SchoolBrand.email_sender
    end

    def frontend_url
      FrontendUrlResolver.resolve
    end

    # Each side of the address encoded on its own, so an ordinary address is unchanged.
    def mailto(address)
      "mailto:#{address.to_s.split('@', 2).map { |part| ERB::Util.url_encode(part) }.join('@')}"
    end

    def h(value)
      CGI.escapeHTML(value.to_s)
    end

    def invite_course_names(user)
      enrollment_names = user.enrollments.with_read_access.includes(:cohort).order(:id).filter_map do |enrollment|
        enrollment.cohort&.public_title.presence || enrollment.cohort&.name.presence
      end.uniq
      return enrollment_names if enrollment_names.any?
      return user.assigned_cohorts.order(:id).pluck(:name).uniq if user.staff?

      []
    end

    def legacy_invite_copy(user, brand)
      role = h(user.role.to_s.capitalize)
      course_names = invite_course_names(user)
      course_phrase = if course_names.any?
        " for <strong style=\"color: #0f172a;\">#{h(course_names.to_sentence)}</strong>"
      else
        ""
      end
      workspace = "#{h(brand.name)}'s learning workspace"
      workspace += " on #{h(brand.invite_product_name)}" if brand.invite_product_name != brand.name
      "added you as a <strong style=\"color: #0f172a;\">#{role}</strong>#{course_phrase} in #{workspace} for lessons, feedback, and messages with your instructor."
    end

    # Email clients cannot load the app's web fonts; Georgia stands in for Newsreader.
    def invite_html(user:, invited_by:, button_link:, brand: SchoolBranding.deployment, membership_role: nil, app_url: nil)
      inviter = h(invited_by&.full_name.presence || invited_by&.email.presence || "An administrator")
      copy = if membership_role
        format(SCHOOL_ROLE_COPY.fetch(membership_role), school: h(brand.name))
      else
        legacy_invite_copy(user, brand)
      end
      invite_days = User::INVITE_LINK_LIFETIME.in_days.to_i
      support_email = brand.support_email
      app_link = if app_url
        %(<br><a href="#{h(app_url)}" style="color: #842225; text-decoration: underline;">Already have an account? Open in the app</a>)
      end

      <<~HTML
        <!doctype html>
        <html>
          <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1.0">
            <title>#{h(brand.invite_product_name)} invitation</title>
          </head>
          <body style="margin: 0; padding: 0; background-color: #faf7f0; font-family: Manrope, -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Arial, sans-serif; -webkit-font-smoothing: antialiased;">
            <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #faf7f0;">
              <tr>
                <td align="center" style="padding: 40px 16px;">

                  <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="max-width: 520px; background-color: #ffffff; border: 1px solid #ded7c9; border-radius: 6px; overflow: hidden;">

                    <tr>
                      <td style="padding: 32px 32px 0 32px;">
                        <p style="margin: 0 0 12px 0; color: #842225; font-size: 12px; letter-spacing: 0.12em; text-transform: uppercase; font-weight: 700;">
                          #{h(brand.name)}
                        </p>
                        <h1 style="margin: 0; color: #0f172a; font-family: Newsreader, Georgia, 'Times New Roman', serif; font-size: 28px; line-height: 1.2; font-weight: 500;">
                          You're invited to #{h(brand.invite_product_name)}
                        </h1>
                        <p style="margin: 16px 0 0 0; font-size: 16px; line-height: 1.6; color: #475569;">
                          #{inviter} #{copy}
                        </p>
                      </td>
                    </tr>

                    <tr>
                      <td style="padding: 20px 32px 0 32px;">
                        <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color: #faf7f0; border: 1px solid #ded7c9; border-radius: 6px;">
                          <tr>
                            <td style="padding: 16px;">
                              <p style="margin: 0; font-size: 14px; line-height: 1.6; color: #475569;">
                                Create your account with
                                <strong style="color: #0f172a; word-break: break-all;">#{h(user.email)}</strong>,
                                the address this invitation was sent to. You can choose a password or continue with Google if your Google account uses that same email. If you already have an account, sign in instead.
                              </p>
                            </td>
                          </tr>
                        </table>
                      </td>
                    </tr>

                    <tr>
                      <td style="padding: 24px 32px 0 32px;">
                        <table role="presentation" cellspacing="0" cellpadding="0">
                          <tr>
                            <td style="border-radius: 6px; background-color: #9c292b;">
                              <a href="#{h(button_link)}" target="_blank" style="display: inline-block; padding: 14px 28px; color: #ffffff; text-decoration: none; font-size: 16px; font-weight: 700;">
                                Accept invitation
                              </a>
                            </td>
                          </tr>
                        </table>
                      </td>
                    </tr>

                    <tr>
                      <td style="padding: 16px 32px 0 32px;">
                        <p style="margin: 0 0 8px 0; font-size: 12px; line-height: 1.6; color: #5f6b7f;">
                          This invitation link expires in #{invite_days} days.
                        </p>
                        <p style="margin: 0 0 4px 0; font-size: 12px; color: #5f6b7f;">Or open this link in your browser:</p>
                        <p style="margin: 0; font-size: 12px; word-break: break-all;">
                          <a href="#{h(button_link)}" style="color: #842225; text-decoration: underline;">#{h(button_link)}</a>#{app_link}
                        </p>
                      </td>
                    </tr>

                    <tr>
                      <td style="padding: 28px 32px 32px 32px;">
                        <table role="presentation" width="100%" cellspacing="0" cellpadding="0">
                          <tr><td style="height: 1px; background-color: #ded7c9; font-size: 0;">&nbsp;</td></tr>
                        </table>
                        <p style="margin: 16px 0 0 0; font-size: 12px; line-height: 1.6; color: #5f6b7f;">
                          Need help or need a new link? Email <a href="#{h(mailto(support_email))}" style="color: #842225; text-decoration: underline;">#{h(support_email)}</a>.<br>
                          If you were not expecting this invitation, you can ignore this email.<br>
                          #{brand.invite_footer_names.map { |part| h(part) }.join(" &middot; ")}
                        </p>
                      </td>
                    </tr>

                  </table>

                </td>
              </tr>
            </table>
          </body>
        </html>
      HTML
    end
  end
end
