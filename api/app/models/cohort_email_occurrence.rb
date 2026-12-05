class CohortEmailOccurrence < ApplicationRecord
  SOURCE_KINDS = %w[fixed_schedule event_trigger manual announcement].freeze
  STATES = %w[planned active review_required completed expired cancelled].freeze

  belongs_to :school
  belongs_to :cohort
  belongs_to :schedule_revision, class_name: "CohortEmailScheduleRevision", optional: true
  belongs_to :template_version, class_name: "CohortEmailTemplateVersion", optional: true
  belongs_to :created_by, class_name: "User", optional: true

  attr_readonly :school_id, :cohort_id, :template_key, :sequence_entry_key, :occurrence_key

  validates :source_kind, inclusion: { in: SOURCE_KINDS }
  validates :state, inclusion: { in: STATES }
  validates :template_key, :occurrence_key, :source_key, presence: true
  validates :sequence_entry_key, presence: true, if: -> { source_kind.in?(%w[fixed_schedule event_trigger]) }

  # Permanent across approvals. Planners must honor this on a reused intent.
  def resolved_separately?
    message_snapshot["resolved_separately"] == true
  end

  # Retries reuse the original intent. Reapproval updates mutable fields explicitly.
  def self.create_or_find_intent!(school_id:, cohort_id:, template_key:, occurrence_key:, **attributes)
    identity = { school_id: school_id, cohort_id: cohort_id, template_key: template_key, occurrence_key: occurrence_key }

    find_by(identity) || transaction(requires_new: true) { create!(attributes.merge(identity)) }
  rescue ActiveRecord::RecordNotUnique
    # The savepoint keeps the caller's transaction usable. The history row
    # is durable, so the winner can be read without upgrading to FOR UPDATE.
    uncached { find_by(identity) } || raise
  end
end
