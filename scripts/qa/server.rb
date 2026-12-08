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
Rails.application.reload_routes!
server = Puma::Server.new(Rails.application)
server.add_tcp_listener('127.0.0.1', Integer(ENV.fetch('QA_API_PORT')))
%w[INT TERM].each { |signal| Signal.trap(signal) { server.stop } }
server.run.join
