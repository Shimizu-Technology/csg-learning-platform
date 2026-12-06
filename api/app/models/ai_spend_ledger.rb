class AiSpendLedger < ApplicationRecord
  BILLING_MONTH_FORMAT = /\A\d{4}-(0[1-9]|1[0-2])\z/

  belongs_to :school

  scope :for_school_feature, ->(school_id, feature_key) { where(school_id: school_id, feature_key: feature_key.to_s) }

  validates :feature_key, presence: true, inclusion: { in: Ai::Features::KEYS }
  validates :billing_month, presence: true, format: { with: BILLING_MONTH_FORMAT },
    uniqueness: { scope: [ :school_id, :feature_key ] }
  validates :settled_microdollars, presence: true,
    numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :held_microdollars, presence: true,
    numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  def committed_microdollars
    settled_microdollars + held_microdollars
  end
end
