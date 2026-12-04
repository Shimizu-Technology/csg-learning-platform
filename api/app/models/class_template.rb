class ClassTemplate < ApplicationRecord
  belongs_to :school
  belongs_to :curriculum
  belongs_to :created_by, class_name: "User"

  attr_readonly :school_id, :template_key, :version, :name, :curriculum_id, :defaults, :created_by_id

  validates :name, presence: true, length: { maximum: 120 }

  def self.heads
    where(id: select("DISTINCT ON (template_key) id").reorder(:template_key, version: :desc)).where(archived_at: nil)
  end

  def head
    self.class.where(school_id: school_id, template_key: template_key).order(version: :desc).first!
  end
end
