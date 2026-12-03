require_relative "guard"
repo = ENV.fetch("JAY_REPO")
# --clerk-invites (Dec 3): keep a handle on the unguarded connect before boot.rb
# blocks every non-loopback host, so only api.clerk.com can be let through below.
if ENV["JAY_INVITE_MODE"] == "clerk"
  require "net/http"
  JAY_UNGUARDED_CONNECT = Net::HTTP.instance_method(:connect)
end
require File.join(repo, "scripts/qa/boot")
require_relative "invite_stub"
require "fileutils"

# Keep the existing local media mock for recordings and override only the ZIP
# object methods. The real app builds the ZIP and enforces entitlement.
module JayWorkStorage
  PATH = "/api/jay-work-download/".freeze
  KEY = %r{\Alearner-work-exports/\d{10}-[0-9a-f-]{36}/\d+\.zip\z}
  PURPOSE = "jay-work-archive".freeze

  def self.path(key)
    raise ArgumentError, "Invalid archive key" unless key.match?(KEY)

    File.join(ENV.fetch("JAY_STATE"), "storage", key.delete_prefix("learner-work-exports/").tr("/", "-"))
  end

  def self.verifier
    Rails.application.message_verifier(PURPOSE)
  end

  def put_learner_work_archive(key, file, fingerprint:)
    path = JayWorkStorage.path(key)
    FileUtils.cp(file.path, path)
    File.write("#{path}.fingerprint", fingerprint)
  end

  def object_metadata(key)
    return super unless key.match?(KEY)

    path = JayWorkStorage.path(key)
    return unless File.file?(path) && File.file?("#{path}.fingerprint")

    { content_length: File.size(path), metadata: { "enrollments" => File.read("#{path}.fingerprint") } }
  end

  def generate_presigned_url(key, *args, **options)
    if (clip = key&.match(/_(w4g-jay-(?:load|sort|extra)\.mp4)\z/))
      return "/qa-media.mp4?clip=#{clip[1]}"
    end
    return super unless key&.match?(KEY)

    token = JayWorkStorage.verifier.generate(key, purpose: PURPOSE, expires_in: options.fetch(:expires_in))
    "#{PATH}#{token}"
  end

  class Download
    def initialize(app)
      @app = app
    end

    def call(env)
      path = env.fetch("PATH_INFO")
      return @app.call(env) unless env["REQUEST_METHOD"] == "GET" && path.start_with?(PATH)

      key = JayWorkStorage.verifier.verified(path.delete_prefix(PATH), purpose: PURPOSE)
      return [404, {}, []] unless key.is_a?(String) && key.match?(KEY)

      file = JayWorkStorage.path(key)
      return [404, {}, []] unless File.file?(file)

      [200, { "content-type" => "application/zip", "content-disposition" => 'attachment; filename="my-work.zip"',
              "cache-control" => "no-store" }, [File.binread(file)]]
    end
  end
end

S3Service.singleton_class.prepend(JayWorkStorage)
Rails.application.singleton_class.prepend(Module.new do
  def call(env)
    JayWorkStorage::Download.new(->(request) { super(request) }).call(env)
  end
end)
PrivateMeetingBooking.before_validation(on: :create, prepend: true) do
  self.zoom_url ||= "https://example.com/meet/demo"
end
# Selectively run this local job. All other dispatch remains on the test adapter.
LearnerWorkExportJob.queue_adapter = :inline unless ENV["JAY_QUEUE_ONLY"] == "1"
if File.file?(ENV.fetch("NATIVE_QA_STATE"))
  # Real Clerk mode accepts the verified development JWT, even in Rails test.
  ClerkAuth.singleton_class.prepend(Module.new do
    private

    def handle_test_token(_token) = nil
  end)
  load File.join(repo, "scripts/qa/native-server.rb")
else
  ENV["QA_ASYNC_CABLE"] = "1"
  load File.join(repo, "scripts/qa/server.rb")
end
