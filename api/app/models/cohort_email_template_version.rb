class CohortEmailTemplateVersion < ApplicationRecord
  KEY_FORMAT = /\A[a-z0-9][a-z0-9_-]{0,79}\z/
  SUBJECT_CONTROL = /[[:cntrl:]]/
  BODY_CONTROL = /[\x00-\x08\x0B\x0C\x0E-\x1F\u007F-\u009F]/

  belongs_to :school
  belongs_to :cohort, optional: true
  belongs_to :created_by, class_name: "User", optional: true

  before_validation :normalize_rules, on: :create

  validates :template_key, format: { with: KEY_FORMAT }
  validates :version, numericality: { only_integer: true, greater_than: 0 }
  validates :name, presence: true, length: { maximum: 120 }
  validates :subject, presence: true, length: { maximum: 300 }
  validates :body, presence: true, length: { maximum: 40_000 }
  validate :validate_content, on: :create
  validate :validate_scope, if: :will_save_change_to_cohort_id?
  validate :validate_immutable_version, on: :update

  # The newest version controls library visibility. Archiving it never
  # promotes older copy or removes a row an approved schedule can reference.
  def self.latest_active
    latest_ids = except(:order).select(Arel.sql("DISTINCT ON (school_id, cohort_id, template_key) id"))
      .order(:school_id, :cohort_id, :template_key, version: :desc)
    where(id: latest_ids, archived_at: nil).order(:template_key)
  end

  def archive!
    update!(archived_at: Time.current) unless archived_at?
  end

  private

  def normalize_rules
    self.rules = CohortEmails::TemplateRules.normalize(rules)
  end

  def validate_content
    %i[name subject body].each do |attribute|
      pattern = attribute == :body ? BODY_CONTROL : SUBJECT_CONTROL
      errors.add(attribute, "contains unsupported control characters") if self[attribute]&.match?(pattern)
    end

    CohortEmails::TemplateRules.new(rules).errors.each { |message| errors.add(:rules, message) }
  end

  def validate_scope
    errors.add(:cohort, "must belong to the school") if cohort_id && cohort&.school_id != school_id
  end

  def validate_immutable_version
    return if (changes_to_save.keys - %w[archived_at updated_at]).empty? && archived_at_in_database.nil? && archived_at?

    errors.add(:base, "Template versions are immutable. Save a new version to make changes.")
  end
end
