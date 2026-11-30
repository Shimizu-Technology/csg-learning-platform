# One saved state of a Learn Doc. Revisions are numbered 1..n per doc under
# the doc's row lock and never change once written; `created_at` is when the
# doc had this state, so pause projections can pick the newest one a paused
# learner could read.
class CohortDocRevision < ApplicationRecord
  attr_readonly :school_id

  belongs_to :school, optional: true
  belongs_to :cohort_file
  belongs_to :edited_by, class_name: "User", optional: true

  before_validation :derive_school_ownership, if: -> { SchoolContext.enabled? }

  validate if: -> { SchoolContext.enabled? && school_id && will_save_change_to_edited_by_id? && edited_by_id } do
    unless SchoolMembership.exists?(school_id: school_id, user_id: edited_by_id)
      errors.add(:edited_by, "must belong to this school")
    end
  end
  before_validation :normalize_text

  validates :revision_number, numericality: { only_integer: true, greater_than: 0 }
  validates :title, presence: true, length: { maximum: 160 }
  validates :content, length: { maximum: CohortFile::MAX_DOC_LENGTH }
  validates :summary, length: { maximum: 200 }
  validate :no_null_bytes

  def revision_json(include_content: false)
    json = {
      id: id, cohort_file_id: cohort_file_id, revision_number: revision_number, title: title, summary: summary,
      edited_by_name: edited_by&.full_name, created_at: created_at.iso8601(6), content_length: content.length
    }
    include_content ? json.merge(content: content) : json
  end

  private

  def derive_school_ownership
    self.school_id ||= cohort_file.school_id if cohort_file&.school_id && (new_record? || school_id)
  end

  def no_null_bytes
    %i[title summary].each { |field| errors.add(field, "can't contain null characters") if @null_fields&.include?(field) || self[field]&.include?("\u0000") }
  end

  # Null characters are noted before squishing, which would drop trailing ones.
  def normalize_text
    @null_fields = %i[title summary].select { |field| self[field].to_s.include?("\u0000") }
    self.content = content.to_s
    self.summary = summary.to_s.squish.presence
  end
end
