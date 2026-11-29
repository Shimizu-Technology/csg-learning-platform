# Renders branded email previews for a CSG learner (persona 3) and the demo
# school's student (persona 23) without sending anything (W3-A). Requires a
# harness started with QA_DEMO_SCHOOL. From the api/ directory:
#   DATABASE_URL=postgresql://localhost/<qa db> bundle exec ruby ../scripts/qa/brand-email-previews.rb [out_dir]
require_relative 'boot'
require 'cgi'

abort 'Refusing: RESEND_API_KEY is set; previews never send mail' if ENV['RESEND_API_KEY'].present?
ENV['RESEND_FROM_EMAIL'] = 'noreply@shimizu-technology.com' # display only; no API key, so no delivery
out = Pathname(ARGV[0] || Rails.root.join('../.qa-local/email-previews')).tap(&:mkpath)
inviter = User.find(1)
cohort = Cohort.find_by!(name: 'QA Program')

{ 'csg' => User.find(3), 'actualize-demo' => User.find(23) }.each do |label, user|
  brand = SchoolBranding.for(user)
  emails = {
    'invite' => [ UserInviteEmailService.send(:subject, brand),
                  UserInviteEmailService.send(:invite_html, user: user, invited_by: inviter, button_link: 'https://learn.example.com', brand: brand) ],
    'reminder' => [ "Keep going - #{brand.name}",
                    NotificationEmailService.send(:learner_nudge_html, user: user, cohort: cohort, title: 'Keep going',
                                                  body: 'Your next synthetic lab is ready.', path: '/dashboard', essential: false,
                                                  school_brand: brand) ]
  }
  emails.each do |kind, (subject, html)|
    header = <<~HTML
      <div style="font:14px/1.5 -apple-system,system-ui,sans-serif;background:#fff;border-bottom:1px solid #e2e8f0;padding:12px 16px">
        <div><strong>From:</strong> #{CGI.escapeHTML(brand.email_sender.to_s)}</div>
        <div><strong>To:</strong> #{CGI.escapeHTML(user.email)}</div>
        <div><strong>Subject:</strong> #{CGI.escapeHTML(subject)}</div>
        <div style="color:#64748b">Preview only; delivery disabled.</div>
      </div>
    HTML
    html = brand.paint_email(html)
    out.join("#{label}-#{kind}.html").write(html.sub(/(<body[^>]*>)/) { "#{Regexp.last_match(1)}#{header}" })
    puts({ school: label, kind: kind, from: brand.email_sender, subject: subject }.to_json)
  end
end
