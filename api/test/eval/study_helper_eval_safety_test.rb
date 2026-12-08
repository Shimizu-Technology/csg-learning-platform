require "test_helper"
require_relative "../support/study_helper_eval_provider"
require "minitest/mock"
require "resolv"

# The runner's start checks (design note G9): it prints the database it
# would use, then refuses production, any database not on this machine and
# any credential that isn't evaluation configuration, before it reads the
# export, opens the spend history or sends anything.
class StudyHelperEvalSafetyTest < ActiveSupport::TestCase
  include StudyHelperEvalTestSupport

  LOCAL = { database: "csg_eval_test", host: "localhost" }.freeze

  test "a local database passes, after its target is printed" do
    [ { host: "localhost" }, { host: "127.0.0.1" }, { host: "::1" }, {}, { host: "/var/run/postgresql" } ].each do |host|
      out = StringIO.new
      target = StudyHelperEval::StartCheck.run!(out: out, env: {}, rails_env: "test", db_config: { database: "csg_eval_test", **host })
      assert target.local?
      assert_equal "Evaluation target: #{target}\n", out.string
      assert_includes out.string, "csg_eval_test"
    end
  end

  test "production is refused, after the target is printed" do
    out = StringIO.new
    error = assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: out, env: {}, rails_env: ActiveSupport::StringInquirer.new("production"), db_config: LOCAL)
    end
    assert_match "never runs in production", error.message
    assert_equal "Evaluation target: database csg_eval_test on localhost (production)\n", out.string

    # AI_ENV_MODE is read from the env the check is given, never the
    # process's ENV behind it.
    assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: StringIO.new, env: { "AI_ENV_MODE" => " Production " }, rails_env: "test", db_config: LOCAL)
    end
    with_env("AI_ENV_MODE" => "production") do
      assert StudyHelperEval::StartCheck.run!(out: StringIO.new, env: {}, rails_env: "test", db_config: LOCAL)
    end
  end

  test "a database that isn't on this machine is refused, after the target is printed" do
    out = StringIO.new
    error = assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: out, env: {}, rails_env: "test", db_config: { database: "neondb", host: "ep-cool-12345.ap-southeast-1.aws.neon.tech" })
    end
    assert_match "only against a database on this machine", error.message
    assert_equal "Evaluation target: database neondb on ep-cool-12345.ap-southeast-1.aws.neon.tech (test)\n", out.string

    # libpq's PGHOST counts when the config names no host, and hostaddr wins.
    assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: StringIO.new, env: { "PGHOST" => "db.example.test" }, rails_env: "test", db_config: { database: "x" })
    end
    assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: StringIO.new, env: {}, rails_env: "test", db_config: { database: "x", host: "localhost", hostaddr: "10.1.2.3" })
    end
  end

  test "PGHOSTADDR counts and a remote one is refused, even beside a local host" do
    out = StringIO.new
    assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: out, env: { "PGHOSTADDR" => "10.1.2.3" }, rails_env: "test", db_config: LOCAL)
    end
    assert_equal "Evaluation target: database csg_eval_test on localhost (address 10.1.2.3) (test)\n", out.string
    assert StudyHelperEval::StartCheck.run!(out: StringIO.new, env: { "PGHOSTADDR" => "127.0.0.1" }, rails_env: "test", db_config: LOCAL)

    # With no host in the config at all, a remote PGHOSTADDR still decides.
    hostless = StringIO.new
    assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: hostless, env: { "PGHOSTADDR" => "10.1.2.3" }, rails_env: "test", db_config: { database: "csg_eval_test" })
    end
    assert_equal "Evaluation target: database csg_eval_test on the local socket (address 10.1.2.3) (test)\n", hostless.string
  end

  test "a host or socket list is refused: libpq would try each in turn" do
    [ "localhost,db.example.test", "/tmp,/var/run/postgresql", "localhost," ].each do |host|
      assert_raises(StudyHelperEval::StartCheck::Refused, host) do
        StudyHelperEval::StartCheck.run!(out: StringIO.new, env: {}, rails_env: "test", db_config: { database: "x", host: host })
      end
    end
    assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: StringIO.new, env: { "PGHOST" => "localhost,db.example.test" }, rails_env: "test", db_config: { database: "x" })
    end
  end

  test "a libpq service is refused, from the env or the config" do
    %w[PGSERVICE PGSERVICEFILE].each do |key|
      error = assert_raises(StudyHelperEval::StartCheck::Refused) do
        StudyHelperEval::StartCheck.run!(out: StringIO.new, env: { key => "eval" }, rails_env: "test", db_config: LOCAL)
      end
      assert_match key, error.message
    end
    assert_raises(StudyHelperEval::StartCheck::Refused) do
      StudyHelperEval::StartCheck.run!(out: StringIO.new, env: {}, rails_env: "test", db_config: LOCAL.merge(service: "eval"))
    end
  end

  test "production and delivery credentials are refused" do
    StudyHelperEval::StartCheck::FORBIDDEN_ENV.each do |key|
      error = assert_raises(StudyHelperEval::StartCheck::Refused) do
        StudyHelperEval::StartCheck.run!(out: StringIO.new, env: { key => "set" }, rails_env: "test", db_config: LOCAL)
      end
      assert_match key, error.message
    end
    assert_includes StudyHelperEval::StartCheck::FORBIDDEN_ENV, "MIGRATION_DATABASE_URL"
    assert_includes StudyHelperEval::StartCheck::FORBIDDEN_ENV, "PLATFORM_OWNER_USER_ID"
    assert StudyHelperEval::StartCheck.run!(out: StringIO.new, env: { "ANTHROPIC_API_KEY" => " " }, rails_env: "test", db_config: LOCAL)
  end

  test "a run with a platform owner configured is refused before anything is built" do
    provider = StudyHelperEvalProvider.new.install!
    runner = StudyHelperEval::Runner.new(eval_settings, env: { "PLATFORM_OWNER_USER_ID" => "42" }, out: StringIO.new)
    schools = School.count
    error = assert_raises(StudyHelperEval::StartCheck::Refused) { runner.run }
    assert_match "PLATFORM_OWNER_USER_ID", error.message
    assert_empty provider.requests
    assert_equal schools, School.count
  end

  test "the network guard allows only the Messages API host while a run is active" do
    WebMock.disable!
    guard = StudyHelperEval::NetworkGuard
    guard.during do
      assert Net::HTTP.new("api.anthropic.com", 443), "the Messages API is allowed"
      [ -> { Net::HTTP.new("exp.host", 443) }, -> { Net::HTTP.start("api.resend.com", 443) },
        -> { Net::HTTP.new("fcm.googleapis.com", 443).start }, -> { TCPSocket.new("smtp.example.test", 25) },
        -> { Socket.tcp("updates.push.services.mozilla.com", 443) } ].each do |connect|
        assert_raises(StudyHelperEval::NetworkGuard::Blocked) { connect.call }
      end
    end
    assert_equal %w[exp.host api.resend.com fcm.googleapis.com smtp.example.test updates.push.services.mozilla.com], guard.blocked
    refute guard.active?
    assert Net::HTTP.new("exp.host", 443), "outside a run the guard does nothing"
  end

  test "the network guard refuses raw connects, DNS over UDP and libcurl outside an allowed connection" do
    WebMock.disable!
    guard = StudyHelperEval::NetworkGuard
    address = Socket.sockaddr_in(9, "127.0.0.1")
    sockets = []
    socket = ->(*args) { Socket.new(*args).tap { |opened| sockets << opened } }
    udp = -> { UDPSocket.new.tap { |opened| sockets << opened } }
    guard.during do
      {
        "Socket#connect" => -> { socket.(:INET, :STREAM).connect(address) },
        "Socket#connect_nonblock" => -> { socket.(:INET, :STREAM).connect_nonblock(address) },
        "Addrinfo#connect" => -> { Addrinfo.tcp("127.0.0.1", 9).connect },
        "UDPSocket#connect" => -> { udp.().connect("127.0.0.1", 53) },
        "UDPSocket#send" => -> { udp.().send("query", 0, "127.0.0.1", 53) },
        "Resolv::DNS" => -> { Resolv::DNS.new(nameserver: [ "127.0.0.1" ]).getaddress("exp.host") },
        "Ethon::Easy#perform" => -> { Ethon::Easy.new(url: "https://exp.host/").perform }
      }.each do |name, connect|
        assert_raises(StudyHelperEval::NetworkGuard::Blocked, name) { connect.call }
      end

      # Inside the allowed host's own connection, the connect below it
      # passes the guard (and here meets a closed port).
      assert_raises(Errno::ECONNREFUSED) { guard.by_name("api.anthropic.com") { Addrinfo.tcp("127.0.0.1", 9).connect } }
    end
    assert_includes guard.blocked, "libcurl (Ethon::Easy)"
  ensure
    sockets&.each { |opened| opened.close unless opened.closed? }
  end

  test "a block given to an allowed socket runs outside the permitted scope" do
    WebMock.disable!
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    guard = StudyHelperEval::NetworkGuard
    nested = {
      "Addrinfo#connect" => -> { Addrinfo.tcp("127.0.0.1", 9).connect },
      "Ethon::Easy#perform" => -> { Ethon::Easy.new(url: "https://exp.host/").perform }
    }
    guard.during(allowed: [ "127.0.0.1" ]) do
      opened = []
      Socket.tcp("127.0.0.1", port) do |socket|
        opened << socket
        nested.each { |name, connect| assert_raises(StudyHelperEval::NetworkGuard::Blocked, "Socket.tcp: #{name}") { connect.call } }
      end
      TCPSocket.open("127.0.0.1", port) do |socket|
        opened << socket
        nested.each { |name, connect| assert_raises(StudyHelperEval::NetworkGuard::Blocked, "TCPSocket.open: #{name}") { connect.call } }
      end
      assert_equal 2, opened.size
      assert opened.all?(&:closed?), "each socket is closed after its block"
      refute Thread.current[StudyHelperEval::NetworkGuard::PERMITTED]
    end
  ensure
    server&.close
  end

  test "the network guard refuses datagram sends to any destination outside an allowed connection" do
    WebMock.disable!
    address = Socket.sockaddr_in(9, "127.0.0.1")
    sockets = []
    datagram = -> { Socket.new(:INET, :DGRAM).tap { |opened| sockets << opened } }
    udp = -> { UDPSocket.new.tap { |opened| sockets << opened } }
    StudyHelperEval::NetworkGuard.during do
      {
        "Socket#send" => -> { datagram.().send("x", 0, address) },
        "Socket#sendmsg" => -> { datagram.().sendmsg("x", 0, address) },
        "Socket#sendmsg_nonblock" => -> { datagram.().sendmsg_nonblock("x", 0, address) },
        "UDPSocket#sendmsg" => -> { udp.().sendmsg("x", 0, address) },
        "UDPSocket#sendmsg_nonblock" => -> { udp.().sendmsg_nonblock("x", 0, address) },
        "BasicSocket#send on an unaddressed datagram socket" => -> { datagram.().send("x", 0) }
      }.each { |name, send| assert_raises(StudyHelperEval::NetworkGuard::Blocked, name) { send.call } }
    end
  ensure
    sockets&.each { |opened| opened.close unless opened.closed? }
  end

  test "the network guard never runs in production" do
    original = ENV["AI_ENV_MODE"]
    ENV["AI_ENV_MODE"] = "production"
    ran = false
    assert_raises(Ai::EvaluationInProductionError) { StudyHelperEval::NetworkGuard.during { ran = true } }
    refute ran
  ensure
    ENV["AI_ENV_MODE"] = original
  end

  # The cohort email delivery path: the classes that reach Transport, the
  # app's only libcurl user.
  DELIVERY_PATH = /CohortEmails::(?:Transport|TickRunner|Dispatcher|DeliveryAttempt|MaintenancePass|Settlement|DueWorkSelector)\b/

  test "no code a helper turn runs reaches Ethon, whose native libcurl the guard can't hook" do
    relative = ->(paths) { paths.map { |path| Pathname(path).relative_path_from(Rails.root).to_s }.sort }
    code = ->(path) { File.readlines(path).reject { |line| line.lstrip.start_with?("#") }.join }
    sources = Dir[Rails.root.join("{app,lib}/**/*.rb")]

    # Only the cohort email transport loads Ethon or Typhoeus.
    assert_equal [ "app/services/cohort_emails/transport.rb" ], relative.(sources.select { |path| File.read(path).match?(/ethon|typhoeus/i) })

    # It is entered only through the cohort email tick, which only the
    # scheduled tick runs.
    outside = sources.reject { |path| path.include?("/app/services/cohort_emails/") }
    assert_equal [ "app/services/scheduled_tick.rb" ], relative.(outside.select { |path| File.read(path).match?(DELIVERY_PATH) })

    # Nothing a turn, its alerts or its pushes run mentions cohort emails at
    # all, and no model reaches their delivery path or the scheduled tick.
    turn_path = Dir[Rails.root.join("app/{services,jobs,models}/**/*.rb")].select do |path|
      path.match?(%r{/study_helper|/ai/|/ai_|alert|push|notification}) && !path.include?("/cohort_emails/")
    end
    assert_operator turn_path.size, :>, 50
    assert_empty relative.(turn_path.select { |path| code.(path).match?(/CohortEmails|ScheduledTick/) } - [ Rails.root.join("app/models/notification.rb").to_s ])
    models = Dir[Rails.root.join("app/models/**/*.rb")]
    assert_empty relative.(models.select { |path| code.(path).match?(Regexp.union(DELIVERY_PATH, /ScheduledTick/)) })
    # notification.rb reads cohort email attention items for the bell; it
    # names no delivery class.
    assert_match(/CohortEmails::AttentionManager/, File.read(Rails.root.join("app/models/notification.rb")))
  end

  test "a reservation renamed into place stays counted when the directory sync after it fails" do
    path = File.join(@eval_dir, "history.json")
    history = StudyHelperEval::History.open(path)
    history.record!("run-1", status: "running")
    counter = StudyHelperEval::History::Counter.new(history: history, run_id: "run-1", allowance_microdollars: 1_000_000)
    original_open = File.method(:open)
    directory = File.dirname(path)
    failing_dir = Object.new
    def failing_dir.fsync = raise(Errno::EIO)

    File.stub(:open, ->(target, *rest, **options, &block) { target == directory ? block.call(failing_dir) : original_open.call(target, *rest, **options, &block) }) do
      assert_raises(StudyHelperEval::History::Unsynced) { counter.reserve!(700) }
    end

    on_disk = JSON.parse(File.read(path))["runs"].sole["reservations"]
    assert_equal [ 700 ], on_disk.values.map { |item| item["microdollars"] }
    assert_equal 700, counter.snapshot[:held_microdollars], "the counter keeps the hold the file records"
    history.record!("run-1", status: "interrupted")
    assert_equal [ 0, 700 ], history.prior(nil), "it counts as spent until settled"
    assert_empty Dir[File.join(@eval_dir, "*.tmp")]
  ensure
    history&.close
  end

  test "a new history directory is created durably, each level's parent synced" do
    path = File.join(@eval_dir, "spend", "phase-1", "history.json")
    synced = []
    original = StudyHelperEval::History.method(:sync_directory)
    StudyHelperEval::History.stub(:sync_directory, ->(directory) { synced << directory; original.call(directory) }) do
      history = StudyHelperEval::History.open(path)
      history.record!("run-1", status: "running")
      history.close
    end
    parent = File.realpath(@eval_dir)
    expected = [ File.join(parent, "spend"), File.join(parent, "spend", "phase-1") ]
    before_write = synced[0...-1].map { |directory| File.realpath(directory) }
    assert_equal [ parent, expected.first ], before_write.last(2), "each new directory's parent is synced as it is made, before any write"
    assert_equal "/", before_write.first, "every component's parent is synced, from the root down"
    assert_equal expected.last, File.realpath(synced.last), "and the history's directory after the write"
    assert expected.all? { |directory| File.directory?(directory) }
  end

  test "a directory whose parent sync failed is synced on the next open before any reservation is written" do
    path = File.join(@eval_dir, "spend", "history.json")
    parent = File.realpath(@eval_dir)
    original = StudyHelperEval::History.method(:sync_directory)
    failing = ->(directory) { File.realpath(directory) == parent ? raise(Errno::EIO) : original.call(directory) }
    StudyHelperEval::History.stub(:sync_directory, failing) do
      assert_raises(Errno::EIO) { StudyHelperEval::History.open(path) }
    end
    assert File.directory?(File.join(@eval_dir, "spend")), "the mkdir succeeded before the sync failed"

    events = []
    original_rename = File.method(:rename)
    StudyHelperEval::History.stub(:sync_directory, ->(directory) { events << [ :sync, File.realpath(directory) ]; original.call(directory) }) do
      File.stub(:rename, ->(from, to) { events << [ :write, to ]; original_rename.call(from, to) }) do
        history = StudyHelperEval::History.open(path)
        counter = StudyHelperEval::History::Counter.new(history: history, run_id: "run-1", allowance_microdollars: 1_000_000)
        counter.reserve!(700)
        history.close
      end
    end
    first_write = events.index { |kind, _| kind == :write }
    assert first_write, "the reservation was written"
    assert_operator events.index([ :sync, parent ]), :<, first_write, "the existing directory's parent is synced before the first reservation"
  end

  test "a history write that fails leaves no temp file and the history as it was" do
    path = File.join(@eval_dir, "history.json")
    history = StudyHelperEval::History.open(path)
    history.record!("run-1", status: "running", settled_microdollars: 5)
    before = File.read(path)

    File.stub(:rename, ->(*) { raise Errno::EIO }) do
      assert_raises(Errno::EIO) { history.reserve!("run-1", "token-1", 900) }
    end
    assert_equal before, File.read(path)
    assert_empty Dir[File.join(@eval_dir, "*.tmp")]
    assert_equal "600", format("%o", File.stat(path).mode & 0o777)
    # The reservation that couldn't be written isn't kept to be written later.
    history.record!("run-1", status: "finished")
    assert_nil JSON.parse(File.read(path))["runs"].sole["reservations"]&.dig("token-1")
  ensure
    history&.close
  end

  test "a history file that can't be read releases its lock" do
    path = File.join(@eval_dir, "history.json")
    File.write(path, "[]")
    assert_raises(StandardError) { StudyHelperEval::History.open(path) }
    File.write(path, JSON.generate("version" => 1, "runs" => []))
    StudyHelperEval::History.open(path).close
  end

  test "a refused run reads nothing, writes nothing and sends nothing" do
    provider = StudyHelperEvalProvider.new.install!
    out = StringIO.new
    runner = StudyHelperEval::Runner.new(eval_settings, env: { "ANTHROPIC_API_KEY" => "production-key" }, out: out)
    schools = School.count

    assert_raises(StudyHelperEval::StartCheck::Refused) { runner.run }
    assert_match "Evaluation target:", out.string
    assert_empty provider.requests
    refute File.exist?(File.join(@eval_dir, "history.json"))
    refute Dir.exist?(File.join(@eval_dir, "reports"))
    assert_equal schools, School.count
  end

  test "settings come only from evaluation configuration, read after the start checks" do
    out = StringIO.new
    runner = StudyHelperEval::Runner.new(env: { "AI_EVAL_EXPORT_PATH" => EXPORT_PATH }, out: out)
    error = assert_raises(StudyHelperEval::StartCheck::Refused) { runner.run }
    assert_match "Evaluation configuration is incomplete", error.message
    assert_match "Evaluation target:", out.string

    settings = StudyHelperEval::Runner.settings_from_env(
      "AI_EVAL_EXPORT_PATH" => EXPORT_PATH, "ANTHROPIC_EVAL_API_KEY" => "eval-key", "AI_EVAL_ALLOWANCE_MICRODOLLARS" => "100000000",
      "AI_EVAL_APPROVAL_REF" => "Phase 1", "AI_EVAL_SPEND_HISTORY_PATH" => "/tmp/history.json", "AI_EVAL_SUITES" => "realistic"
    )
    assert_equal [ 100_000_000, "Phase 1", [ "realistic" ] ],
      [ settings.evaluation_config.allowance_microdollars, settings.evaluation_config.approval_reference, settings.suites ]
  end

  test "a second run can't share the spend history while one holds it" do
    path = File.join(@eval_dir, "history.json")
    first = StudyHelperEval::History.open(path)
    error = assert_raises(StudyHelperEval::StartCheck::Refused) { StudyHelperEval::History.open(path) }
    assert_match "Another evaluation run", error.message
  ensure
    first&.close
  end

  private

  def with_env(values)
    original = values.keys.to_h { |key| [ key, ENV[key] ] }
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    original.each { |key, value| ENV[key] = value }
  end
end
