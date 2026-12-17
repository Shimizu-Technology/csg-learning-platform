# Rails' atomic cache increments keep limits independent of application caching.
# One Render Puma process today. Before scaling, replace STORE with a shared
# increment-capable store (e.g. RedisCacheStore); no controller changes needed.
module ApiRateLimits
  STORE = ActiveSupport::Cache::MemoryStore.new(size: 16.megabytes)

  AUTHENTICATED = {
    all: { to: 1200, within: 1.minute },
    messages: { to: 120, within: 1.minute },
    help: { to: 30, within: 10.minutes },
    uploads: { to: 180, within: 1.minute },
    enrollment: { to: 180, within: 10.minutes },
    checkout: { to: 30, within: 10.minutes },
    search: { to: 900, within: 1.minute },
    exports: { to: 20, within: 10.minutes },
    learner_work_export: { to: 2, within: 1.hour }
  }.freeze

  PUBLIC = {
    bootstrap: { to: 600, within: 1.minute },
    catalog: { to: 300, within: 1.minute },
    certificate: { to: 60, within: 1.minute },
    ai_disclosures: { to: 120, within: 1.minute },
    github_webhooks: { to: 600, within: 1.minute },
    resend_webhooks: { to: 600, within: 1.minute },
    calendar_feed_ip: { to: 120, within: 1.minute },
    calendar_feed_digest: { to: 12, within: 1.minute }
  }.freeze

  AGENT_TOKEN = {
    read: { to: 120, within: 1.minute },
    write: { to: 30, within: 1.minute }
  }.freeze

  def self.exceeded_agent_token_window(token_id:, scope:)
    bucket = scope == "read" ? :read : :write
    policy = AGENT_TOKEN.fetch(bucket)
    cache_key = "rate-limit:agent-token:#{bucket}:#{token_id}"
    count = STORE.increment(cache_key, 1, expires_in: policy[:within])
    count.to_i > policy[:to] ? policy[:within] : nil
  end

  def self.rate_limit_exceeded?(name, key:)
    policy = PUBLIC.fetch(name)
    cache_key = "rate-limit:public-api:#{name}:#{key}"
    count = STORE.increment(cache_key, 1, expires_in: policy[:within])
    count.to_i > policy[:to]
  end

  def self.exceeded_authenticated_window(user_id:, controller:, action:)
    AUTHENTICATED.each do |name, policy|
      next unless applies?(name, controller, action)

      cache_key = "rate-limit:authenticated-api:#{name}:#{user_id}"
      count = STORE.increment(cache_key, 1, expires_in: policy[:within])
      return policy[:within] if count.to_i > policy[:to]
    end
    nil
  end

  def self.applies?(name, controller, action)
    case name
    when :all then true
    when :messages
      (controller.in?([ "api/v1/messages", "api/v1/agent/messages" ]) && action.in?([ "create", "create_direct" ])) ||
        (controller == "api/v1/direct_conversations" && action == "create") ||
        (controller == "api/v1/cohort_files" && action == "create_comment")
    # Asking for help and replying in a help thread (staff replies and learner follow-ups) share one allowance.
    when :help then controller.in?([ "api/v1/help_requests", "api/v1/help_request_replies" ]) && action == "create"
    when :uploads
      action.include?("presign") ||
        (controller == "api/v1/uploads" && action == "multipart_initiate") ||
        (controller.in?([ "api/v1/curriculum_resources", "api/v1/cohort_files", "api/v1/curriculum_files" ]) && action == "create") ||
        (controller == "api/v1/cohort_files" && action == "create_version")
    when :enrollment
      (controller == "api/v1/users" && action.in?([ "create", "resend_invite" ])) ||
        (controller == "api/v1/enrollments" && action.in?([ "create", "bulk" ]))
    when :checkout then controller == "api/v1/course_checkouts" && action == "create"
    when :search then controller.in?([ "api/v1/messages_search", "api/v1/search" ])
    # ZIP and CSV exports share the per-user export allowance.
    when :exports
      (controller == "api/v1/cohort_files" && action == "export_zip") ||
        (controller == "api/v1/cohort_grading" && action == "export_csv")
    when :learner_work_export then controller == "api/v1/learner_work_exports" && action == "create"
    when :bootstrap then controller == "api/v1/sessions"
    when :catalog then controller == "api/v1/course_offerings"
    when :certificate then controller == "api/v1/certificates" && action == "show"
    when :ai_disclosures then controller == "api/v1/public/ai_disclosures" && action == "index"
    when :github_webhooks then controller == "api/v1/github_webhooks" && action == "create"
    end
  end
end
