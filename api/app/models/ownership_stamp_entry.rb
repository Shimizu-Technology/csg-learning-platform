# One row stamped by schools:stamp_legacy_ownership, written in the stamp's
# own transaction (see LegacyOwnershipStamp).
class OwnershipStampEntry < ApplicationRecord
  scope :live, -> { where(unstamped_at: nil) }
end
