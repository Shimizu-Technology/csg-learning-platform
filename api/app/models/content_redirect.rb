# One content id a cohort copy replaced (CurriculumCopyForCohort): the shared
# curriculum's old_id is the copy's new_id for this cohort only. Read through
# MovedContent, which applies a redirect only when the viewer can't reach the
# old record directly.
class ContentRedirect < ApplicationRecord
  attr_readonly :school_id

  RECORD_TYPES = %w[CurriculumModule Lesson ContentBlock KnowledgeCheck].freeze
  TYPED_COLUMNS = {
    "CurriculumModule" => :new_module_id,
    "Lesson" => :new_lesson_id,
    "ContentBlock" => :new_content_block_id,
    "KnowledgeCheck" => :new_knowledge_check_id
  }.freeze

  belongs_to :curriculum_copy
  belongs_to :cohort

  before_validation :derive_school_ownership

  validates :record_type, inclusion: { in: RECORD_TYPES }

  def self.typed_column_for(record_type)
    TYPED_COLUMNS.fetch(record_type)
  end

  def self.typed_target_attributes(record_type, new_id)
    column = typed_column_for(record_type)
    TYPED_COLUMNS.values.index_with { |name| name == column ? new_id : nil }
  end

  private

  def derive_school_ownership
    copy = curriculum_copy
    return unless copy&.school_id && (new_record? || school_id)

    self.school_id ||= copy.school_id
    self.destination_curriculum_id ||= copy.copy_curriculum_id
    return unless new_record? && record_type && TYPED_COLUMNS.key?(record_type) && new_id

    column = self.class.typed_column_for(record_type)
    self[column] = new_id if TYPED_COLUMNS.values.all? { |name| self[name].nil? }
  end
end
