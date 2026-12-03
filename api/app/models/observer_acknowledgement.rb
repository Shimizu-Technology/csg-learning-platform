class ObserverAcknowledgement < ApplicationRecord
  # Draft copy for Leon and Jay to approve. Bump the version when the copy changes.
  VERSION = "2".freeze
  STATEMENTS = [
    "You have view-only access to student records.",
    "Student records are confidential.",
    "You may see attendance records and receive attendance escalation notifications if your school enables them.",
    "Do not share or export these records outside the program.",
    "Your access may be logged."
  ].each(&:freeze).freeze

  attr_readonly :school_id, :user_id, :version, :accepted_at

  belongs_to :school
  belongs_to :user

  after_create :record_acceptance

  def self.status_for(context)
    accepted_at = where(receipt_key(context)).pick(:accepted_at)
    { version: VERSION, statements: STATEMENTS, accepted: accepted_at.present?, accepted_at: accepted_at }
  end

  def self.accept_current!(context)
    # The unique index resolves concurrent submissions for the same receipt.
    find_or_create_by!(receipt_key(context)) { |receipt| receipt.accepted_at = Time.current }
  end

  def self.receipt_key(context)
    { school_id: context.school_id, user_id: context.user_id, version: VERSION }
  end
  private_class_method :receipt_key

  private

  def record_acceptance
    event = SchoolAuditLedger.record!(school_id: school_id, action: "observer_acknowledgement.accepted",
      subject_type: self.class.name, subject_id: id, details: { "version" => version })
    raise "School audit ledger is unavailable" unless event
  end
end
