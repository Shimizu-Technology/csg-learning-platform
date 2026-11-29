require "base64"

module Api
  module V1
    class CoursePackagesController < ApplicationController
      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :require_admin!

      def preview
        render json: { preview: importer.preview }
      rescue CoursePackageImporter::InvalidPackage, ActionController::ParameterMissing => error
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      end

      def create
        render json: { import: importer.call }, status: :created
      rescue CoursePackageImporter::InvalidPackage, ActionController::ParameterMissing => error
        render json: { errors: [ error.message ] }, status: :unprocessable_entity
      end

      private

      # Parse JSON request bodies once into request_parameters without Rails's
      # deep_munge stripping `null` elements from arrays (e.g. `video_segments: [null]`),
      # while preserving Rails's standard query/body parameter precedence and 400
      # responses for malformed JSON or invalid UTF-8.
      def process_action(*)
        parse_unmunged_json_request! if json_request?
        super
      end

      def importer
        raise @json_parse_error if @json_parse_error
        return CoursePackageImporter.new(decoded_package) if params.key?(:package_base64)

        package = params.require(:package)
        raise CoursePackageImporter::InvalidPackage, "Package must be an object" unless package.is_a?(ActionController::Parameters)
        CoursePackageImporter.new(package.to_unsafe_h)
      end

      def json_request?
        request.content_mime_type&.symbol == :json
      end

      def parse_unmunged_json_request!
        return if request.has_header?("action_dispatch.request.request_parameters")

        raw = request.raw_post
        return if raw.empty?

        data = begin
          ActiveSupport::JSON.decode(raw)
        rescue StandardError
          @json_parse_error = ActionDispatch::Http::Parameters::ParseError.new("Error occurred while parsing request parameters")
          request.request_parameters = {}
          return
        end

        parsed = data.is_a?(Hash) ? data : { "_json" => data }
        ActionDispatch::Request::Utils.check_param_encoding(parsed)
        request.request_parameters = normalize_unmunged_params(parsed)
      rescue ActionDispatch::ParamError, Rack::Utils::InvalidParameterError, EOFError => error
        @json_parse_error = ActionController::BadRequest.new("Invalid request parameters: #{error.message}")
        request.request_parameters = {}
      end

      def normalize_unmunged_params(value)
        case value
        when Array
          value.map { |element| normalize_unmunged_params(element) }
        when Hash
          hwia = ActiveSupport::HashWithIndifferentAccess.new
          value.each_pair do |key, val|
            if key.is_a?(String) && !key.valid_encoding?
              raise Rack::Utils::InvalidParameterError, "Invalid encoding for parameter: #{key.scrub}"
            end
            hwia[key] = normalize_unmunged_params(val)
          end
          hwia
        else
          value
        end
      end

      def decoded_package
        raise CoursePackageImporter::InvalidPackage, "Choose one package format" if params.key?(:package)

        encoded = params[:package_base64]
        max_encoded_bytes = ((CoursePackageImporter::MAX_BYTES + 2) / 3) * 4
        unless encoded.is_a?(String) && encoded.bytesize <= max_encoded_bytes
          raise CoursePackageImporter::InvalidPackage, "Encoded package is invalid or exceeds 2 MB"
        end
        decoded = Base64.strict_decode64(encoded).force_encoding(Encoding::UTF_8)
        if decoded.bytesize > CoursePackageImporter::MAX_BYTES || !decoded.valid_encoding?
          raise CoursePackageImporter::InvalidPackage, "Package is invalid UTF-8 or exceeds 2 MB"
        end
        package = JSON.parse(decoded)
        raise CoursePackageImporter::InvalidPackage, "Package must be an object" unless package.is_a?(Hash)
        package
      rescue ArgumentError, JSON::ParserError
        raise CoursePackageImporter::InvalidPackage, "Package must contain valid base64-encoded UTF-8 JSON"
      end
    end
  end
end
