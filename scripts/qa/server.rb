require_relative 'boot'
require_relative 'demo-meeting-fixture' if ENV['QA_DEMO_SCHOOL'] == DemoSchoolSeed::CONFIRMATION
require 'puma'
if ENV['QA_STUDY_HELPER_SCRIPTED'] == '1'
  # Hint helper turns answer from the scripted client; nothing reaches a provider.
  require_relative '../../api/test/support/study_helper_scripted_client'
  StudyHelper::TurnService.client_factory = -> { StudyHelperScriptedClient.for_local_qa }
  # The helper stays closed while the worrying-message text has a placeholder;
  # local QA fills it with a stand-in that is never a real crisis line.
  StudyHelper::WorryingText.text = StudyHelper::WorryingText::TEXT.sub(StudyHelper::WorryingText::CRISIS_LINE, 'Local QA only: the approved crisis line goes here.')
end
ActionCable.server.config.cable = { 'adapter' => 'async' } if ENV['QA_ASYNC_CABLE'] == '1'
if ENV['QA_STUB_STRIPE_CHECKOUT'] == '1'
  # Local QA only: returns a deterministic stubbed hosted-checkout URL without contacting Stripe.
  require 'ostruct'
  ENV['FRONTEND_URL'] ||= "http://127.0.0.1:#{ENV.fetch('QA_WEB_PORT')}"
  CourseCheckout.define_singleton_method(:enabled?) { true }
  CourseCheckout.define_singleton_method(:client) do
    prices = Object.new
    prices.define_singleton_method(:retrieve) do |price_id|
      cohort = Cohort.find_by(stripe_price_id: price_id)
      OpenStruct.new(active: true, currency: 'usd', type: 'one_time', unit_amount: cohort&.public_price_cents || 14_900)
    end
    sessions = Object.new
    sessions.define_singleton_method(:retrieve) do |session_id|
      purchase = CoursePurchase.find_by(stripe_session_id: session_id)
      if purchase&.status == 'expired'
        OpenStruct.new(id: session_id, status: 'expired', payment_status: 'unpaid', url: nil)
      else
        OpenStruct.new(id: session_id, status: 'open', payment_status: 'unpaid', url: purchase&.checkout_url || "https://checkout.stripe.test/#{session_id}")
      end
    end
    sessions.define_singleton_method(:create) do |params, _opts|
      id = "cs_qa_#{params[:client_reference_id]}_#{SecureRandom.hex(4)}"
      OpenStruct.new(id: id, url: "https://checkout.stripe.test/#{id}", expires_at: 1.hour.from_now.to_i)
    end
    OpenStruct.new(v1: OpenStruct.new(prices: prices, checkout: OpenStruct.new(sessions: sessions)))
  end
end
Rails.application.reload_routes!
server = Puma::Server.new(Rails.application)
server.add_tcp_listener('127.0.0.1', Integer(ENV.fetch('QA_API_PORT')))
%w[INT TERM].each { |signal| Signal.trap(signal) { server.stop } }
server.run.join
