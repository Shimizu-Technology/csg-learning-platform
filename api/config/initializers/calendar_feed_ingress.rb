require Rails.root.join("lib/calendar_feed_ingress")

Rails.application.config.middleware.insert_before 0, CalendarFeedIngress,
  Rails.application.config.action_dispatch.ip_spoofing_check,
  Rails.application.config.action_dispatch.trusted_proxies
