class CurriculumResource < ApplicationRecord
  MAX_FILE_SIZE = 50.megabytes
  DOWNLOAD_EXPIRY = 5.minutes.to_i

  attr_readonly :school_id

  belongs_to :school, optional: true
  belongs_to :curriculum
  scope :ready, -> { where(ready: true) }

  before_validation :derive_school_ownership, if: -> { SchoolContext.enabled? }
  validates :title, presence: true, length: { maximum: 160 }
  validates :filename, format: { with: /\A[a-zA-Z0-9._-]+\.zip\z/i }, length: { maximum: 180 }
  validates :file_size, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: MAX_FILE_SIZE }
  validates :s3_key, :upload_key, :upload_expires_at, presence: true

  before_save :record_ready_date

  def record_ready_date
    self.ready_at = Time.current if ready? && (will_save_change_to_ready? || ready_at.nil?)
  end

  def resource_json
    { id: "file-#{id}", download_id: id, title: title, filename: filename,
      file_size: file_size, ready: ready?, url: "", category: "download", description: "Course learner ZIP", curriculum_id: curriculum_id }
  end

  private

  def derive_school_ownership
    self.school_id ||= curriculum.school_id if curriculum&.school_id && (new_record? || school_id)
  end
end
