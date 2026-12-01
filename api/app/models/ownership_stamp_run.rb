# One stamp or unstamp apply (see OwnershipStampLedger).
class OwnershipStampRun < ApplicationRecord
  has_many :entries, class_name: "OwnershipStampEntry", foreign_key: :run_id, primary_key: :run_id, inverse_of: false
end
