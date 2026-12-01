# The flag-off (legacy) path serves CSG only. It reaches CSG-owned rows and
# the unowned rows that predate school ownership, never a row another school
# owns. Production has only CSG data today, so this filters nothing there.
#
# Ownership backfill rule: a NULL-school row is legacy CSG only while its
# parent is. Skip any NULL-school row whose parent belongs to another school.
module LegacyCsgOwned
  extend ActiveSupport::Concern

  LEGACY_SCHOOL_IDS = [ nil, School::CSG_ID ].freeze

  included do
    scope :legacy_csg, -> { where(school_id: LEGACY_SCHOOL_IDS) }
  end

  def legacy_csg?
    return self.class.legacy_csg.exists?(id) unless has_attribute?(:school_id)

    LEGACY_SCHOOL_IDS.include?(self[:school_id])
  end
end
