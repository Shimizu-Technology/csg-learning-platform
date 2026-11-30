require "base64"

module Api
  module V1
    class CoursePackagesController < ApplicationController
      include CurriculumSchoolBoundary
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      after_action :no_store_staff_response!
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

      def importer
        return CoursePackageImporter.new(decoded_package, context: current_school_context) if params.key?(:package_base64)

        package = params.require(:package)
        raise CoursePackageImporter::InvalidPackage, "Package must be an object" unless package.is_a?(ActionController::Parameters)
        reject_null_video_segments_in_json_body!
        CoursePackageImporter.new(package.to_unsafe_h, context: current_school_context)
      end

      def reject_null_video_segments_in_json_body!
        return unless request.content_mime_type&.symbol == :json && request.request_parameters.key?("package")

        raw = request.raw_post
        return if raw.empty?

        utf8 = raw.dup.force_encoding(Encoding::UTF_8)
        return unless utf8.valid_encoding?

        parsed = JSON.parse(utf8)
        raw_package = parsed["package"] if parsed.is_a?(Hash)
        return unless raw_package.is_a?(Hash) && raw_package["modules"].is_a?(Array)

        raw_package["modules"].each do |mod|
          next unless mod.is_a?(Hash) && mod["lessons"].is_a?(Array)

          mod["lessons"].each do |lesson|
            next unless lesson.is_a?(Hash) && lesson["blocks"].is_a?(Array)

            lesson["blocks"].each do |block|
              next unless block.is_a?(Hash) && CoursePackageImporter::MEDIA_BLOCK_TYPES.include?(block["block_type"])
              next unless block["video_segments"].is_a?(Array)

              null_index = block["video_segments"].index(&:nil?)
              next unless null_index

              raise CoursePackageImporter::InvalidPackage,
                "Recording section #{null_index + 1} must be an object (lesson '#{lesson["key"]}' block '#{block["key"]}')"
            end
          end
        end
      rescue JSON::ParserError
        nil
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
