module Api
  module V1
    class NotificationsController < ApplicationController
      self.school_access = :required

      before_action :authenticate_user!
      include AuthenticatedRateLimits
      before_action :set_notification, only: [ :mark_read ]
      CATEGORY_TYPES = {
        "messages" => %i[message direct_message],
        "files" => %i[cohort_file submission redo]
      }.freeze

      # GET /api/v1/notifications
      def index
        notifications_scope = apply_index_filters(scoped_notifications).order(id: :desc)
        total_count = notifications_scope.count
        notifications = notifications_scope
          .includes(:actor, :notifiable)
          .offset((page_param - 1) * per_page_param)
          .limit(per_page_param)
          .to_a
        preload_alert_flags(notifications)

        render json: {
          notifications: notifications.map { |notification| notification_json(notification) },
          unread_count: scoped_notifications.unread.count,
          meta: pagination_json(total_count)
        }
      end

      # PATCH /api/v1/notifications/:id/read
      def mark_read
        @notification.mark_read!
        render json: {
          notification: notification_json(@notification),
          unread_count: scoped_notifications.unread.count
        }
      end

      # PATCH /api/v1/notifications/mark_all_read
      def mark_all_read
        scoped_notifications.unread.update_all(read_at: Time.current, updated_at: Time.current)
        render json: { unread_count: 0 }
      end

      private

      def set_notification
        @notification = visible_notifications.find(params[:id])
      end

      def scoped_notifications
        notifications = visible_notifications
        return notifications unless params[:notification_type].present?
        return notifications unless Notification.notification_types.key?(params[:notification_type])

        notifications.where(notification_type: params[:notification_type])
      end

      def visible_notifications
        base = if SchoolContext.enabled? && !PlatformOwner.granted_to?(current_user)
          current_school_context.scope(current_user.notifications)
        else
          current_user.notifications
        end
        base.visible_to(current_user, context: current_school_context)
      end

      def apply_index_filters(scope)
        scoped = scope
        scoped = scoped.where(read_at: nil) if params[:read] == "unread"
        scoped = scoped.where.not(read_at: nil) if params[:read] == "read"
        if params[:category] == "updates"
          scoped = scoped.where("notifications.notification_type = ? OR notifications.notifiable_type = ?",
            Notification.notification_types.fetch("announcement"), "Announcement")
        elsif CATEGORY_TYPES.key?(params[:category])
          scoped = scoped.where(notification_type: CATEGORY_TYPES.fetch(params[:category]))
        end

        case params[:sort]
        when "created_asc"
          scoped.order(created_at: :asc)
        when "read_desc"
          scoped.order(read_at: :desc, created_at: :desc)
        when "read_asc"
          scoped.order(read_at: :asc, created_at: :asc)
        else
          scoped.recent
        end
      end

      def page_param
        params.fetch(:page, 1).to_i.clamp(1, 10_000)
      end

      def per_page_param
        if params[:per_page].present?
          params[:per_page].to_i.clamp(1, 100)
        else
          params.fetch(:limit, 50).to_i.clamp(1, 100)
        end
      end

      def pagination_json(total_count)
        total_pages = (total_count.to_f / per_page_param).ceil

        {
          page: page_param,
          per_page: per_page_param,
          total_count: total_count,
          total_pages: total_pages,
          has_next_page: page_param < total_pages,
          has_prev_page: page_param > 1
        }
      end

      def notification_school_json
        return {} unless SchoolContext.enabled?

        { school_slug: current_school_context.school_slug }
      end

      # Leon's worrying-message alerts name the learner and course from the
      # live flag (StudyHelper::WorryingAlert.copy); the stored row doesn't.
      def preload_alert_flags(notifications)
        flags = notifications.select(&:study_helper_alert?).map(&:notifiable).grep(StudyHelperFlag)
        ActiveRecord::Associations::Preloader.new(records: flags, associations: { thread: [ :user, :school, { cohort: :curriculum } ] }).call
      end

      # Only the platform owner, the one recipient, ever sees the learner's
      # name and course on one.
      def live_alert_copy(notification)
        return unless notification.study_helper_alert? && notification.notifiable.is_a?(StudyHelperFlag)
        return unless PlatformOwner.granted_to?(current_user)

        ::StudyHelper::WorryingAlert.copy(notification.notifiable)
      end

      def notification_json(notification)
        destination_path = notification.destination_path(staff_viewer: current_school_staff?)
        live = live_alert_copy(notification)
        {
          id: notification.id,
          **(@notification_school_json ||= notification_school_json),
          notification_type: notification.notification_type,
          title: notification.title,
          body: live&.body || notification.body,
          path: notification.legacy_path,
          destination_path: destination_path,
          destination: notification.destination(destination_path),
          target_available: notification.notifiable.present? && !(notification.notifiable.respond_to?(:deleted_at) && notification.notifiable.deleted_at.present?),
          read_at: notification.read_at,
          created_at: notification.created_at,
          actor: notification.actor && {
            id: notification.actor.id,
            full_name: notification.actor.full_name
          },
          notifiable: {
            type: notification.notifiable_type,
            id: notification.notifiable_id
          }
        }
      end
    end
  end
end
