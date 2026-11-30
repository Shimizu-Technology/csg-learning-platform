class SchoolSetting < ApplicationRecord
  LEARNER_WORK_EXPORT_WINDOW_KEY = "learner_work_export_window_days".freeze

  def learner_work_export_window_days
    value = features&.[](LEARNER_WORK_EXPORT_WINDOW_KEY)
    value.is_a?(Integer) && (0..30).cover?(value) ? value : 14
  end

  validates :public_catalog_mode, inclusion: { in: %w[automatic always hidden] }

  validates :review_response_time, presence: true, length: { maximum: 200 }

  def self.current
    return load_current unless RequestCache.enabled

    RequestCache.school_setting ||= load_current
  end

  class RequestCache < ActiveSupport::CurrentAttributes
    attribute :enabled, :school_setting, :scoped_settings
  end

  def self.for_context(context)
    return current unless SchoolContext.enabled?
    return unless context && column_names.include?("school_id")

    cache = RequestCache.scoped_settings
    return find_by(school_id: context.school_id) unless cache

    key = [ context.school_id, context.user_id, context.membership_id ]
    cache.fetch(key) { cache[key] = find_by(school_id: context.school_id) }
  end

  def self.for_school_id(school_id)
    return current unless SchoolContext.enabled?
    return unless school_id
    return for_context(SchoolContext.current) if SchoolContext.current&.school_id == school_id
    return unless column_names.include?("school_id")

    cache = RequestCache.scoped_settings
    return find_by(school_id: school_id) unless cache

    key = [ :school_id, school_id ]
    cache.fetch(key) { cache[key] = find_by(school_id: school_id) }
  end

  def self.load_current
    # Isolate a failed lazy INSERT so reads can continue in an outer transaction.
    find_by(id: 1) || transaction(requires_new: true) { create_or_find_by!(id: 1) }
  rescue ActiveRecord::StatementInvalid, ActiveRecord::ReadOnlyError, ActiveRecord::RecordInvalid
    new(id: 1, features: {}, public_catalog_mode: "automatic")
  end
end
