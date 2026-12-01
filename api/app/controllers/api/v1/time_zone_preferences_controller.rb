module Api
  module V1
    class TimeZonePreferencesController < ApplicationController
      self.school_access = :account

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      def update
        source = params[:time_zone_source]
        zone = params[:time_zone]
        unless User::TIME_ZONE_SOURCES.include?(source) && (zone.is_a?(String) || (zone.nil? && source == "auto"))
          return render json: { error: "Choose a time zone or Automatic" }, status: :unprocessable_entity
        end

        TZInfo::Timezone.get(zone) if zone

        saved = current_user.with_lock do
          # Passive device detection must preserve a manual choice made elsewhere.
          if source == "auto" && current_user.time_zone_source == "manual" && params[:explicit] != true
            true
          elsif current_user.time_zone == zone && current_user.time_zone_source == source
            true
          else
            current_user.update(time_zone: zone, time_zone_source: source)
          end
        end

        if saved
          render json: { time_zone: current_user.time_zone, time_zone_source: current_user.time_zone_source }
        else
          render json: { error: current_user.errors.full_messages.to_sentence }, status: :unprocessable_entity
        end
      rescue TZInfo::InvalidTimezoneIdentifier
        render json: { error: "Time zone must be an IANA time zone" }, status: :unprocessable_entity
      end
    end
  end
end
