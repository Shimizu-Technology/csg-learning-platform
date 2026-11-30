require "digest"

# A digest-only credential that lets an admin's own assistant post messages as
# that admin through POST /api/v1/agent/messages and nowhere else.
class AgentPostingToken < ApplicationRecord
  attr_readonly :school_id

  PREFIX = "csg_ap_"
  FORMAT = /\Acsg_ap_[0-9a-f]{64}\z/
  SCOPE = "messages:write"
  ACTIVE_LIMIT = 10
  DUMMY_DIGEST = Digest::SHA256.hexdigest("invalid agent posting token").freeze

  belongs_to :user
  belongs_to :school, optional: true
  has_many :messages, dependent: :nullify

  normalizes :name, with: ->(name) { name.to_s.squish }

  validates :name, presence: true, length: { maximum: 60 }
  validates :token_digest, presence: true, uniqueness: true, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :scope, inclusion: { in: [ SCOPE ] }
  validate :active_admin_owner, on: :create
  validate :expiry_in_future, on: :create
  validate :active_token_limit, on: :create

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }

  def self.issue!(user:, name:, expires_at: nil, context: nil)
    if SchoolContext.enabled?
      context ||= SchoolContext.current || SchoolContext.resolve(user: user, optional: true)
      raise SchoolContext::Denied unless context&.for_user?(user) && context.admin?
    end

    plaintext = PREFIX + SecureRandom.hex(32)
    # Lock the owner's row so two concurrent requests can't both pass the
    # active-token limit (lock order: user row first, as in User).
    record = transaction do
      User.lock.find(user.id)
      attributes = {
        user: user,
        name: name,
        expires_at: expires_at,
        scope: SCOPE,
        token_digest: Digest::SHA256.hexdigest(plaintext)
      }
      attributes[:school_id] = context.school_id if SchoolContext.enabled? && context
      create!(attributes)
    end
    [ record, plaintext ]
  end

  # Always hash and compare fixed-length digests, including unknown, revoked
  # and expired tokens, so response timing does not reveal which one failed.
  def self.authenticate(plaintext)
    digest = Digest::SHA256.hexdigest(plaintext.to_s)
    relation = SchoolContext.enabled? ? includes(:user, :school) : includes(:user)
    token = relation.find_by(token_digest: digest)
    matches = ActiveSupport::SecurityUtils.secure_compare(token&.token_digest || DUMMY_DIGEST, digest)
    return unless matches && token && plaintext.to_s.match?(FORMAT)
    return unless token.usable?

    token
  end

  def usable?
    return false unless scope == SCOPE && !revoked? && !expired?

    if SchoolContext.enabled?
      return false unless school_id.present? && user && !user.archived? && !user.invite_pending?

      return SchoolMembership.active.admin.exists?(school_id: school_id, user_id: user_id)
    end

    owner_active_admin? && LegacyCsgMembership.authorize(user)&.admin?
  end

  def revoked?
    revoked_at.present?
  end

  def expired?
    expires_at.present? && expires_at <= Time.current
  end

  def status
    return "revoked" if revoked?
    return "expired" if expired?

    "active"
  end

  def revoke!
    update_column(:revoked_at, Time.current) unless revoked?
  end

  private

  def owner_active_admin?
    if SchoolContext.enabled? && school_id.present?
      return user.present? && !user.archived? && !user.invite_pending? &&
        SchoolMembership.active.admin.exists?(school_id: school_id, user_id: user_id)
    end

    user&.admin? && !user.archived? && !user.invite_pending?
  end

  def active_admin_owner
    errors.add(:user, "must be an accepted active admin") unless owner_active_admin?
  end

  def expiry_in_future
    errors.add(:expires_at, "must be in the future") if expires_at.present? && expires_at <= Time.current
  end

  def active_token_limit
    return unless user

    scope = user.agent_posting_tokens.where(revoked_at: nil).where("expires_at IS NULL OR expires_at > ?", Time.current)
    scope = scope.where(school_id: school_id) if SchoolContext.enabled? && school_id.present?
    errors.add(:base, "Revoke an existing assistant token before creating another (limit #{ACTIVE_LIMIT})") if scope.count >= ACTIVE_LIMIT
  end
end
