# A school on Hafa Class (wave 1). Each school has an immutable ID, a stable
# URL slug and an IANA time zone. Code School of Guam is always school 1 with
# slug `csg`; the database constraint `schools_csg_is_id_1` holds that pairing,
# the ID sequence starts at 2, and only CsgSchoolBootstrap creates that row.
#
# Not yet read by any request, job or authorization path. Branding, sender
# and calendar settings stay on SchoolSetting/SchoolBrand/SchoolTime until the
# later scoped slices move them here.
class School < ApplicationRecord
  CSG_ID = 1
  CSG_SLUG = "csg".freeze
  CSG_NAME = SchoolBrand::DEFAULT_NAME
  CSG_TIME_ZONE = "Pacific/Guam".freeze
  SLUG_FORMAT = /\A[a-z0-9]+(-[a-z0-9]+)*\z/
  # Would collide with app, API or platform paths under /s/:slug.
  RESERVED_SLUGS = %w[admin api app auth edit health new www].freeze

  has_many :school_memberships, dependent: :restrict_with_error
  has_many :members, through: :school_memberships, source: :user

  validates :name, presence: true, length: { maximum: 120 }
  validates :slug, presence: true, length: { in: 2..63 }, format: { with: SLUG_FORMAT }, uniqueness: true,
    exclusion: { in: RESERVED_SLUGS, message: "is reserved" }
  validates :time_zone, presence: true
  validate :time_zone_is_iana
  validate :csg_identity
  validate :slug_unchanged, on: :update

  def self.csg
    find_by(id: CSG_ID)
  end

  def csg?
    id == CSG_ID
  end

  private

  # Rails-only names such as "Eastern Time (US & Canada)" are not IANA zones.
  def time_zone_is_iana
    return if time_zone.blank?

    TZInfo::Timezone.get(time_zone)
  rescue TZInfo::InvalidTimezoneIdentifier
    errors.add(:time_zone, "must be an IANA time zone such as America/Chicago or Pacific/Guam")
  end

  # Links and cached school context key on the slug; later aliases add redirects.
  def slug_unchanged
    errors.add(:slug, "cannot change after the school is created") if will_save_change_to_slug?
  end

  # Mirrors schools_csg_is_id_1 for records whose ID is known before insert.
  def csg_identity
    if slug == CSG_SLUG && id != CSG_ID
      errors.add(:slug, "#{CSG_SLUG} is reserved for school #{CSG_ID}")
    elsif id == CSG_ID && slug != CSG_SLUG
      errors.add(:id, "#{CSG_ID} is reserved for the #{CSG_SLUG} school")
    end
  end
end
