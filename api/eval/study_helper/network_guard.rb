require "net/http"
require "socket"

module StudyHelperEval
  # The run's outbound allowlist: while a run is active, only the Messages
  # API host may be reached, so a path the run wasn't meant to reach (a
  # worrying-message push to Expo, a Resend email, a web push endpoint,
  # SMTP, a DNS query) can't leave the machine, whatever credentials the
  # process has. Blocked destinations are kept for the report.
  #
  # Named destinations are checked where the name is still known:
  # Net::HTTP.new and #connect, TCPSocket.new and .open, Socket.tcp. An
  # allowed name opens a permitted scope for the connection it makes, and
  # outside one every lower-level connect is refused: Socket#connect and
  # #connect_nonblock, Addrinfo#connect (which carries raw sockets, TLS
  # over them and adapters built on them), and UDPSocket#connect and #send
  # (Resolv::DNS). Ethon's Ruby entry points (Easy#perform, Multi#perform)
  # are refused the same way. libcurl itself is native and can't be hooked
  # in Ruby, so the run also relies on no study helper path reaching Ethon
  # (study_helper_eval_safety_test.rb checks that).
  #
  # It hooks Net::HTTP itself (the class that defines #connect), so a
  # subclass made from it later is covered too. Outside a run it does
  # nothing, and it never runs in production.
  module NetworkGuard
    ALLOWED_HOSTS = [ Ai::AnthropicClient::ENDPOINT.host ].freeze
    PERMITTED = :study_helper_eval_network_permitted

    class Blocked < StandardError; end

    @active = false
    @blocked = []

    class << self
      attr_reader :blocked

      def active? = @active

      def during
        raise Ai::EvaluationInProductionError, "The evaluation network guard never runs in production" if Ai::AnthropicClient.production_environment?
        raise ArgumentError, "A network guard is already active" if @active

        install!
        @blocked = []
        @active = true
        begin
          yield
        ensure
          @active = false
        end
      end

      # A named destination: allowed hosts run the connection in a permitted
      # scope; any other name is refused.
      def by_name(host)
        return yield unless @active

        name = host.to_s.downcase.delete_prefix("[").delete_suffix("]")
        refuse!(name) unless ALLOWED_HOSTS.include?(name)
        permitted { yield }
      end

      # A connect below the name: allowed only inside a permitted scope.
      def by_address(description)
        refuse!(description) if @active && !Thread.current[PERMITTED]
      end

      def refuse!(destination)
        @blocked << destination.to_s
        raise Blocked, "An evaluation run may connect only to #{ALLOWED_HOSTS.join(', ')}, not #{destination}"
      end

      def describe(sockaddr)
        Addrinfo.new(sockaddr).inspect_sockaddr
      rescue StandardError
        "a raw socket address"
      end

      private

      def permitted
        outer = Thread.current[PERMITTED]
        Thread.current[PERMITTED] = true
        yield
      ensure
        Thread.current[PERMITTED] = outer
      end

      def install!
        return if @installed

        http = Net::HTTP.instance_method(:connect).owner
        http.singleton_class.prepend(HTTPClass)
        http.prepend(HTTPConnect)
        TCPSocket.singleton_class.prepend(TCPSocketClass)
        Socket.singleton_class.prepend(SocketClass)
        Socket.prepend(SocketConnect)
        Addrinfo.prepend(AddrinfoConnect)
        UDPSocket.prepend(UDPSocketSend)
        install_ethon!
        @installed = true
      end

      def install_ethon!
        require "ethon"
        Ethon::Easy.prepend(EthonPerform)
        Ethon::Multi.prepend(EthonPerform)
      rescue LoadError
        # Without Ethon there is no libcurl path to guard.
        nil
      end
    end

    module HTTPClass
      def new(address, *args, **options, &block)
        NetworkGuard.by_name(address) { super }
      end
    end

    module HTTPConnect
      def connect
        NetworkGuard.by_name(address) { super }
      end
    end

    module TCPSocketClass
      def new(host, *args, **options, &block)
        NetworkGuard.by_name(host) { super }
      end

      def open(host, *args, **options, &block)
        NetworkGuard.by_name(host) { super }
      end
    end

    module SocketClass
      def tcp(host, *args, **options, &block)
        NetworkGuard.by_name(host) { super }
      end
    end

    module SocketConnect
      def connect(sockaddr, *args, **options)
        NetworkGuard.by_address(NetworkGuard.describe(sockaddr))
        super
      end

      def connect_nonblock(sockaddr, *args, **options)
        NetworkGuard.by_address(NetworkGuard.describe(sockaddr))
        super
      end
    end

    module AddrinfoConnect
      def connect(*args, **options, &block)
        NetworkGuard.by_address(inspect_sockaddr)
        super
      end
    end

    module UDPSocketSend
      def connect(host, *args, **options)
        NetworkGuard.by_address(host)
        super
      end

      def send(message, flags, *destination, **options)
        NetworkGuard.by_address(destination.first || "a connected UDP peer")
        super
      end
    end

    module EthonPerform
      def perform(*args, **options, &block)
        NetworkGuard.by_address("libcurl (#{self.class.name})")
        super
      end
    end
  end
end
