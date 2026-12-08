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
  # allowed name opens a permitted scope only while its own socket is made;
  # a block given to TCPSocket.open or Socket.tcp runs after that scope
  # closes, so anything it opens is checked like any other connection.
  # Outside a permitted scope every lower-level connect or datagram send is
  # refused: Socket#connect and #connect_nonblock, Addrinfo#connect (which
  # carries raw sockets, TLS over them and adapters built on them),
  # UDPSocket#connect and #send (Resolv::DNS), and BasicSocket#send,
  # #sendmsg and #sendmsg_nonblock on a datagram socket or to a named
  # destination, which covers Socket and UDPSocket. Ethon's Ruby entry points
  # (Easy#perform, Multi#perform) are refused whenever a run is active:
  # nothing on the allowed path uses libcurl. libcurl itself is native and
  # can't be hooked in Ruby, so the run also relies on no study helper path
  # reaching Ethon (study_helper_eval_safety_test.rb checks that).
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

      # allowed: the hosts a run may reach; tests name a local listener so a
      # real connection is never made.
      def during(allowed: ALLOWED_HOSTS)
        raise Ai::EvaluationInProductionError, "The evaluation network guard never runs in production" if Ai::AnthropicClient.production_environment?
        raise ArgumentError, "A network guard is already active" if @active

        install!
        @allowed = allowed.map(&:downcase).freeze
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
        refuse!(name) unless @allowed.include?(name)
        permitted { yield }
      end

      # A connect below the name: allowed only inside a permitted scope.
      def by_address(description)
        refuse!(description) if @active && !Thread.current[PERMITTED]
      end

      def refuse!(destination)
        @blocked << destination.to_s
        raise Blocked, "An evaluation run may connect only to #{@allowed.join(', ')}, not #{destination}"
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
        BasicSocket.prepend(DatagramSend)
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

    # Opens the socket inside the permitted scope, then runs a caller's block
    # (and closes the socket) outside it.
    module ScopedOpen
      def self.with_socket(socket)
        return socket unless block_given?

        begin
          yield socket
        ensure
          socket.close unless socket.closed?
        end
      end
    end

    module TCPSocketClass
      def new(host, *args, **options)
        NetworkGuard.by_name(host) { super(host, *args, **options, &nil) }
      end

      def open(host, *args, **options, &block)
        socket = NetworkGuard.by_name(host) { super(host, *args, **options, &nil) }
        ScopedOpen.with_socket(socket, &block)
      end
    end

    module SocketClass
      def tcp(host, *args, **options, &block)
        socket = NetworkGuard.by_name(host) { super(host, *args, **options, &nil) }
        ScopedOpen.with_socket(socket, &block)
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

    # A send on a datagram socket, or to a named destination, is a new
    # destination; a send on an already connected stream socket is not.
    module DatagramSend
      def send(message, flags, destination = nil, *rest, **options)
        guard_send(destination)
        super
      end

      def sendmsg(message, flags = 0, destination = nil, *controls, **options)
        guard_send(destination)
        super
      end

      def sendmsg_nonblock(message, flags = 0, destination = nil, *controls, **options)
        guard_send(destination)
        super
      end

      private

      def guard_send(destination)
        return unless NetworkGuard.active?
        return unless destination || datagram?

        NetworkGuard.by_address(destination ? NetworkGuard.describe(destination) : "a connected datagram peer")
      end

      def datagram?
        local_address.socktype == Socket::SOCK_DGRAM
      rescue StandardError
        false
      end
    end

    module EthonPerform
      def perform(*args, **options, &block)
        NetworkGuard.refuse!("libcurl (#{self.class.name})") if NetworkGuard.active?
        super
      end
    end
  end
end
