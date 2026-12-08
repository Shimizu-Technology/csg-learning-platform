require "net/http"
require "socket"

module StudyHelperEval
  # The run's outbound allowlist: while a run is active, only the Messages
  # API host may be reached. Any other Net::HTTP connection, TCP socket or
  # Socket.tcp call raises Blocked before it connects, so a path the run
  # wasn't meant to reach (a worrying-message push to Expo, a Resend
  # email, a web push endpoint, SMTP) can't leave the machine, whatever
  # credentials the process has. Blocked hosts are kept for the report.
  #
  # It hooks Net::HTTP itself (the class that defines #connect), so a
  # subclass made from it later is covered too. Outside a run it does
  # nothing.
  module NetworkGuard
    ALLOWED_HOSTS = [ Ai::AnthropicClient::ENDPOINT.host ].freeze

    class Blocked < StandardError; end

    @active = false
    @blocked = []

    class << self
      attr_reader :blocked

      def active? = @active

      def during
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

      def check!(host)
        return unless @active

        name = host.to_s.downcase.delete_prefix("[").delete_suffix("]")
        return if ALLOWED_HOSTS.include?(name)

        @blocked << name
        raise Blocked, "An evaluation run may connect only to #{ALLOWED_HOSTS.join(', ')}, not #{name}"
      end

      private

      def install!
        return if @installed

        http = Net::HTTP.instance_method(:connect).owner
        http.singleton_class.prepend(HTTPClass)
        http.prepend(HTTPConnect)
        TCPSocket.singleton_class.prepend(TCPSocketClass)
        Socket.singleton_class.prepend(SocketClass)
        @installed = true
      end
    end

    module HTTPClass
      def new(address, *args, **options, &block)
        NetworkGuard.check!(address)
        super
      end
    end

    module HTTPConnect
      def connect
        NetworkGuard.check!(address)
        super
      end
    end

    module TCPSocketClass
      def new(host, *args, **options, &block)
        NetworkGuard.check!(host)
        super
      end

      def open(host, *args, **options, &block)
        NetworkGuard.check!(host)
        super
      end
    end

    module SocketClass
      def tcp(host, *args, **options, &block)
        NetworkGuard.check!(host)
        super
      end
    end
  end
end
