class SchoolSetting < ApplicationRecord
  LEARNER_WORK_EXPORT_WINDOW_KEY = "learner_work_export_window_days".freeze

  def learner_work_export_window_days
    value = features&.[](LEARNER_WORK_EXPORT_WINDOW_KEY)
    value.is_a?(Integer) && (0..30).cover?(value) ? value : 14
  end

  # School audit ledger rows join this save's transaction (W5-AUDIT).
  after_update { SchoolAuditLedger.setting_updated(self) }
  after_update do
    if self[:school_id] && saved_change_to_features?
      previous = features_before_last_save.to_h
      if previous["public_recording_links"] && (!features["public_recording_links"] || features["recordings"] == false)
        RecordingShare.revoke_all!(school_id)
      end
    end
  end

  validates :public_catalog_mode, inclusion: { in: %w[automatic always hidden] }

  validates :review_response_time, presence: true, length: { maximum: 200 }

  normalizes :cohort_email_reply_to, with: ->(value) { value.strip.presence }
  before_update :advance_cohort_email_activation, if: :will_save_change_to_features?
  around_save :silence_unprepared_reply_to_sql, if: -> { has_attribute?(:cohort_email_reply_to) && will_save_change_to_cohort_email_reply_to? }

  validate do
    if has_attribute?(:cohort_email_reply_to) && cohort_email_reply_to && !self.class.valid_cohort_email_address?(cohort_email_reply_to)
      errors.add(:cohort_email_reply_to, "must be an email address up to 254 characters")
    end
    if has_attribute?(:cohort_email_defaults) && !cohort_email_defaults.is_a?(Hash)
      errors.add(:cohort_email_defaults, "must be an object")
    end
  end

  def self.valid_cohort_email_address?(value)
    value.is_a?(String) && value.length <= 254 && URI::MailTo::EMAIL_REGEXP.match?(value)
  end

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
    return load_for_school(context.school_id) unless cache

    key = [ context.school_id, context.user_id, context.membership_id ]
    cache.fetch(key) { cache[key] = load_for_school(context.school_id) }
  end

  def self.for_school_id(school_id)
    return current unless SchoolContext.enabled?
    return unless school_id
    return for_context(SchoolContext.current) if SchoolContext.current&.school_id == school_id
    return unless column_names.include?("school_id")

    cache = RequestCache.scoped_settings
    return load_for_school(school_id) unless cache

    key = [ :school_id, school_id ]
    cache.fetch(key) { cache[key] = load_for_school(school_id) }
  end

  def self.load_for_school(school_id)
    # A fresh or rolled-back app can create the legacy row before CSG is
    # bootstrapped or without ownership. Only CSG can read that reserved row.
    if school_id == School::CSG_ID
      find_by(id: 1, school_id: [ school_id, nil ])
    else
      find_by(school_id: school_id)
    end
  end
  private_class_method :load_for_school

  def self.catalog_mode_for(school_id)
    for_school_id(school_id)&.public_catalog_mode || "hidden"
  end

  def self.find_or_create_for_context!(context)
    return current unless context

    if context.csg?
      create_or_find_by!(id: 1) { |setting| setting.school_id = context.school_id }
    else
      create_or_find_by!(school_id: context.school_id)
    end
  end

  def self.load_current
    existing = find_by(id: 1)
    return existing if existing
    return new(id: 1, features: {}, public_catalog_mode: "automatic") if MaintenanceMode.enabled?

    # Isolate a failed lazy INSERT so reads can continue in an outer transaction.
    transaction(requires_new: true) { create_or_find_by!(id: 1) }
  rescue ActiveRecord::StatementInvalid, ActiveRecord::ReadOnlyError, ActiveRecord::RecordInvalid
    new(id: 1, features: {}, public_catalog_mode: "automatic")
  end

  private

  # Owns the version increment when cohort email turns off. Disable handlers must reuse it.
  def advance_cohort_email_activation
    return unless has_attribute?(:cohort_email_activation_version)
    return unless features_in_database.to_h[CohortEmails::Gate::SWITCH] == true && features.to_h[CohortEmails::Gate::SWITCH] != true

    self.cohort_email_activation_version += 1
  end

  def silence_unprepared_reply_to_sql
    logger = self.class.logger
    return yield if !logger || self.class.with_connection(&:prepared_statements?)

    # Rails interpolates values into SQL when prepared statements are off.
    # Its bind filtering cannot redact that SQL, so omit this write's debug logs.
    logger.silence { yield }
  end
end
