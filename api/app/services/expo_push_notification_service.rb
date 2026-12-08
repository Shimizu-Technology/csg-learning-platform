require "json"
require "net/http"
require "openssl"

class ExpoPushNotificationService
  ENDPOINT = URI("https://exp.host/--/api/v2/push/send")
  BATCH_SIZE = 100
  OPEN_TIMEOUT = 3
  READ_TIMEOUT = 5
  WRITE_TIMEOUT = 5
  # Every batch for one notification finishes within this many seconds.
  # read_timeout applies to each read, so a response that trickles in could
  # otherwise hold the request, and its Puma thread, indefinitely.
  DELIVERY_DEADLINE = 10

  def self.announcement_published(announcement, notifications)
    return false if SchoolContext.enabled? && announcement.respond_to?(:school_id) && announcement.school_id.nil?

    scoped = matching_notifications_for(announcement, notifications)
    new.deliver_notifications(scoped) do |notification|
      {
        title: announcement.title,
        body: "#{announcement.author&.full_name || SchoolBranding.for_notification_school(announcement.try(:school_id)).name} · #{MarkdownExcerpt.call(announcement.body, max_length: 150)}".truncate(180),
        data: { destination: RecordDestination.build(kind: "announcement", id: announcement.id), path: "/updates", destination_path: "/updates?announcement_id=#{announcement.id}" },
        sound: "default",
        channelId: "announcements"
      }
    end
  end

  def self.message_created(message, notifications)
    if SchoolContext.enabled?
      destination = message.destination
      return false if message.school_id.nil? || destination.nil? || destination.school_id != message.school_id
    end

    scoped = matching_notifications_for(message, notifications)
    new.deliver_notifications(scoped) do |notification|
      path = message.direct_message? ? "/conversation/dm/#{message.direct_conversation_id}" : "/conversation/channel/#{message.channel_id}"
      {
        title: notification.title,
        # Notification bodies keep the message's Markdown; the lock screen gets plain text.
        body: MarkdownExcerpt.call(notification.body),
        data: {
          destination: notification.destination,
          path: path,
          destination_path: "#{path}?messageId=#{message.id}",
          message_id: message.id
        },
        sound: "default",
        channelId: "messages"
      }
    end
  end

  def self.matching_notifications_for(record, notifications)
    if notifications.is_a?(ActiveRecord::Relation)
      scope = notifications.where(notifiable: record)
      scope = scope.where(school_id: record.school_id) if SchoolContext.enabled? && record.respond_to?(:school_id)
      scope
    else
      Array.wrap(notifications).select do |notification|
        next false unless notification.notifiable_type == record.class.name && notification.notifiable_id == record.id
        next true unless SchoolContext.enabled? && record.respond_to?(:school_id)

        record.school_id.present? && notification.school_id == record.school_id
      end
    end
  end

  def self.submission_changed(submission, notifications)
    new.deliver_notifications(notifications) do |notification|
      staff = notification.staff_recipient?
      destination_path = notification.destination_path(staff_viewer: staff)
      path = staff ? mobile_staff_submission_path(submission, notification) : "/lesson/#{submission.content_block.lesson_id}"
      {
        title: notification.title,
        body: MarkdownExcerpt.call(notification.body),
        data: { destination: notification.destination(destination_path), path: path, destination_path: staff ? path : mobile_learning_path(destination_path) },
        sound: "default",
        channelId: "learning"
      }
    end
  end

  def self.help_request_changed(help_request, notifications)
    new.deliver_notifications(notifications) do |notification|
      staff = notification.staff_recipient?
      destination_path = notification.destination_path(staff_viewer: staff)
      path = staff ? "/staff/support/#{help_request.id}" : mobile_help_path(help_request)
      {
        title: notification.title,
        body: notification.body,
        data: { destination: notification.destination(destination_path), path: path, destination_path: staff ? path : mobile_learning_path(destination_path) },
        sound: "default",
        channelId: "learning"
      }
    end
  end

  def self.intervention_follow_ups(notifications)
    new.deliver_notifications(notifications, drain_receipts: false) do |notification|
      path = "/staff/intervention/#{notification.notifiable_id}"
      { title: notification.title, body: notification.body,
        data: { destination: RecordDestination.from_path(notification.path), path: path, destination_path: path },
        sound: "default", channelId: "learning" }
    end
  end

  def self.intervention_changed(intervention, notifications)
    new.deliver_notifications(notifications) do |notification|
      {
        title: notification.title,
        body: notification.body,
        data: { destination: notification.destination, path: "/staff/intervention/#{intervention.id}", destination_path: "/staff/intervention/#{intervention.id}" },
        sound: "default",
        channelId: "learning"
      }
    end
  end

  def self.system_notice(_record, notifications)
    new.deliver_notifications(notifications) do |notification|
      destination = RecordDestination.from_path(notification.path)
      { title: notification.title, body: notification.body,
        data: { destination: destination, path: RecordDestination.to_native_href(destination) || notification.path, destination_path: RecordDestination.to_native_href(destination) || notification.path },
        sound: "default", channelId: "learning" }
    end
  end

  # The app has no Safety or purchase screens yet: the descriptor is web-only
  # (its native href is nil), so the tap opens Updates, where the alert is listed.
  # A purchase's student page does exist natively.
  def self.admin_alert(_record, notifications)
    new.deliver_notifications(notifications) do |notification|
      destination = notification.destination
      native = RecordDestination.to_native_href(destination) || "/updates"
      {
        title: notification.title,
        body: notification.body.to_s,
        data: { destination: destination, path: "/updates", destination_path: native },
        sound: "default",
        channelId: "announcements"
      }
    end
  end

  # A worrying hint helper message for the platform owner. The app has no
  # screen for the conversation, so the web path itself goes as the
  # destination path: the app hands it to the browser ("Open on the web")
  # instead of opening Updates. The path is the owner's alert route, which
  # works at any school, and the payload carries no school_slug: the owner
  # may have no membership there, and the app drops a tap for a school it
  # can't switch to.
  def self.study_helper_alert(_record, notifications)
    new.deliver_notifications(notifications, school_slug: false) do |notification|
      { title: notification.title, body: notification.body.to_s,
        data: { destination: nil, path: notification.path, destination_path: notification.path },
        sound: "default", channelId: "announcements" }
    end
  end

  def self.mobile_help_path(help_request)
    return "/lesson/#{help_request.context_path.delete_prefix('/lessons/').split(/[?#]/, 2).first}" if help_request.context_path.start_with?("/lessons/")

    "/recordings"
  end

  def self.mobile_learning_path(path)
    RecordDestination.to_native_href(RecordDestination.from_path(path)) || path
  end

  def self.mobile_staff_submission_path(submission, notification)
    web_prefix = "/admin/submissions/#{submission.id}"
    suffix = notification.path.delete_prefix(web_prefix)
    return "/staff/submission/#{submission.id}" unless notification.path.start_with?(web_prefix) && (suffix.empty? || suffix.start_with?("?"))

    "/staff/submission/#{submission.id}#{suffix}"
  end

  # school_slug: false leaves the school out of the payload's data.
  def deliver_notifications(notifications, drain_receipts: true, school_slug: true)
    @attempt_failure = nil
    @failed_notification_ids = []
    @completed_notification_ids = []
    notification_list = Array.wrap(notifications).sort_by(&:id)
    scoped = SchoolContext.enabled?
    associations = { user: :mobile_push_tokens }
    associations = [ associations, :school ] if scoped
    ActiveRecord::Associations::Preloader.new(records: notification_list, associations: associations).call
    multi_school_ids = SchoolBranding.multi_school_notification_user_ids(notification_list.map(&:user_id).uniq) if scoped
    entries = notification_list.flat_map do |notification|
      next [] if scoped && !notification.push_delivery_allowed?
      next [] unless notification.user.mobile_push_notifications_enabled?

      tokens = notification.user.mobile_push_tokens.select { |token| token.failed_at.nil? }.sort_by(&:id)
      next [] if tokens.empty?

      payload = yield(notification)
      if scoped
        payload = notification.push_school_fields(payload, native: true, multi_school: multi_school_ids.include?(notification.user_id))
        payload = payload.merge(data: payload.fetch(:data).except(:school_slug)) unless school_slug
      end
      payload = payload.merge(data: (payload[:data] || {}).merge(recipient_user_id: notification.user_id))
      tokens.map { |token| [ token, payload.merge(to: token.token), notification.id ] }
    end

    if entries.empty?
      ExpoPushReceiptJob.drain_due_inline if drain_receipts
      return false
    end

    batches = entries.each_slice(BATCH_SIZE).to_a
    not_started = deliver_batches(batches)
    # An error response, an unfinished request or an unreadable reply is one
    # failure of this attempt for each school with a request in a failed
    # batch (W5-SIGNALS). This service is the one owner of that count: the
    # job does not count the PushDeliveryNotStarted raised below. Retry rules
    # are unchanged.
    if @attempt_failure
      DeliverySignals.push_attempt_failed!(schools_for(notification_list, @failed_notification_ids),
        provider: "ExpoPushNotificationService", reason: @attempt_failure)
    end
    ExpoPushReceiptJob.drain_due_inline if drain_receipts
    raise_not_started(batches, not_started) if not_started.any?
    true
  rescue OpenSSL::SSL::SSLError, SocketError, SystemCallError, Timeout::Error => e
    Rails.logger.warn("[ExpoPush] delivery failed: #{e.class} #{e.message}")
    # Count the requests that never completed (the failing batch and any not
    # started) and any batch that already failed, never a batch that
    # completed before the error.
    unfinished_ids = Array(entries).map(&:last) - @completed_notification_ids
    DeliverySignals.push_attempt_failed!(schools_for(Array(notification_list), unfinished_ids + @failed_notification_ids),
      provider: "ExpoPushNotificationService", reason: "network")
    true
  end

  private

  def schools_for(notifications, notification_ids)
    ids = notification_ids.to_set
    notifications.select { |notification| ids.include?(notification.id) }.map(&:school_id).uniq
  end

  # Sends the batches in order on one connection, all within
  # DELIVERY_DEADLINE, and returns the batches that were never started.
  #
  # A batch whose request started and then timed out (the deadline, or
  # Net::HTTP's own timeouts) is uncertain: Expo may have accepted it, so it
  # is logged and never retried. The batches after it, and any left when the
  # deadline passes between batches, were never sent. A failure to connect
  # at all still propagates to deliver_notifications' rescue, as before.
  def deliver_batches(batches)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DELIVERY_DEADLINE
    not_started = []
    build_connection.start do |http|
      batches.each_with_index do |batch, index|
        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if remaining <= 0
          not_started = batches.drop(index)
          break
        end

        begin
          deliver_batch(batch, http, remaining)
          @completed_notification_ids.concat(batch.map(&:last))
        rescue Timeout::Error => e
          @attempt_failure ||= "timeout"
          @failed_notification_ids.concat(batch.map(&:last))
          Rails.logger.warn("[ExpoPush] batch unfinished: #{e.class} #{e.message} tokens=#{batch.size}")
          not_started = batches.drop(index + 1)
          break
        end
      end
    end
    not_started
  end

  # Only notifications with no token in a started batch are listed: a token
  # in a started batch may already have been notified.
  def raise_not_started(batches, not_started)
    started_ids = (batches - not_started).flatten(1).map(&:last)
    not_started_ids = not_started.flatten(1).map(&:last)
    Rails.logger.warn("[ExpoPush] deadline_exceeded not_started_batches=#{not_started.size} total_batches=#{batches.size}")
    retryable_ids = (not_started_ids - started_ids).uniq
    raise PushDeliveryNotStarted.new(provider: "expo", notification_ids: retryable_ids) if retryable_ids.any?
  end

  # Only the HTTP call is inside the timeout: the token updates below run
  # after it.
  def deliver_batch(entries, connection, time_limit)
    body = entries.map { |entry| entry[1] }.to_json
    response = Timeout.timeout(time_limit) { post(body, connection) }
    unless response.is_a?(Net::HTTPSuccess)
      @attempt_failure ||= "http_#{response.code}"
      @failed_notification_ids.concat(entries.map(&:last))
      Rails.logger.warn("[ExpoPush] request failed with HTTP #{response.code}")
      return
    end

    receipts = Array(JSON.parse(response.body)["data"])
    receipt_requests = []
    seen_ids = []
    failed_ids = []
    now = Time.current
    entries.zip(receipts).each do |(token, _payload, _notification_id), receipt|
      if receipt&.dig("status") == "error" && receipt.dig("details", "error") == "DeviceNotRegistered"
        failed_ids << token.id
        token.assign_attributes(failed_at: now, updated_at: now)
      elsif receipt&.dig("status") == "ok"
        seen_ids << token.id
        token.assign_attributes(last_seen_at: now, failed_at: nil, updated_at: now)
        receipt_id = receipt["id"].to_s
        receipt_requests << { "receipt_id" => receipt_id, "mobile_push_token_id" => token.id } if receipt_id.present?
      end
    end
    MobilePushToken.where(id: failed_ids).update_all(failed_at: now, updated_at: now) if failed_ids.any?
    MobilePushToken.where(id: seen_ids - failed_ids).update_all(last_seen_at: now, failed_at: nil, updated_at: now) if seen_ids.any?
    ExpoPushReceiptJob.track(receipt_requests)
  rescue JSON::ParserError => e
    @attempt_failure ||= "unreadable_response"
    @failed_notification_ids.concat(entries.map(&:last))
    Rails.logger.warn("[ExpoPush] delivery failed: #{e.class} #{e.message}")
  end

  def build_connection
    connection = Net::HTTP.new(ENDPOINT.host, ENDPOINT.port)
    connection.use_ssl = true
    connection.open_timeout = OPEN_TIMEOUT
    connection.read_timeout = READ_TIMEOUT
    connection.write_timeout = WRITE_TIMEOUT
    connection
  end

  def post(body, connection)
    request = Net::HTTP::Post.new(ENDPOINT.request_uri, "Content-Type" => "application/json", "Accept" => "application/json")
    request["Authorization"] = "Bearer #{ENV.fetch('EXPO_ACCESS_TOKEN')}" if ENV["EXPO_ACCESS_TOKEN"].present?
    request.body = body
    connection.request(request)
  end
end
