require "test_helper"
require_relative "../support/row_lock_race_helpers"

class CohortEmailDeliveryConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  include NonTransactionalTestCleanup
  include RowLockRaceHelpers

  setup do
    @threads = []
    @school = School.create!(slug: "cohort-email-delivery-race", name: "Delivery Race School", time_zone: "UTC")
    @curriculum = Curriculum.create!(school_id: @school.id, name: "Delivery race curriculum")
    @cohort = Cohort.create!(school_id: @school.id, curriculum: @curriculum, name: "Delivery race cohort", start_date: Date.current)
    @occurrence = CohortEmailOccurrence.create!(school: @school, cohort: @cohort, template_key: "welcome",
      occurrence_key: "entry:welcome", source_kind: "manual", source_key: "request", activation_version: 1, state: "active")
    @recipient = User.create!(email: "cohort-email-delivery-race@example.test", clerk_id: "cohort-email-delivery-race")
  end

  teardown do
    finish_test_threads(@threads)
    if @school
      CohortEmailAttentionItem.where(school_id: @school.id).delete_all
      CohortEmailRecipientDelivery.where(school_id: @school.id).delete_all
      CohortEmailOccurrence.where(school_id: @school.id).delete_all
      SchoolAuditEvent.where(school_id: @school.id).delete_all
    end
    delete_test_users(@recipient) if @recipient
    @cohort&.destroy!
    @curriculum&.destroy!
    @school&.destroy!
  end

  test "same generation delivery writers return the committed winner and keep their transaction usable" do
    assert_delivery_race(winner: "v1", contender: "v1")
  end

  test "mixed generation delivery writers converge through the named user index" do
    assert_delivery_race(winner: "v1", contender: "v2")
  end

  test "overlapping required mail checks return the same open attention item" do
    delivery = plan_delivery("v1")
    attributes = { dedupe_key: "required_mail_held:delivery:#{delivery.id}", reason_code: "required_mail_held",
      recipient_delivery_id: delivery.id }
    contender = nil
    first = CohortEmailAttentionItem.transaction do
      item = CohortEmailAttentionItem.create_or_find_open!(cohort: @cohort, **attributes)
      contender = in_thread do
        CohortEmailAttentionItem.transaction do
          match = CohortEmailAttentionItem.create_or_find_open!(cohort: Cohort.find(@cohort.id), **attributes)
          [ match.id, CohortEmailAttentionItem.open.where(cohort_id: @cohort.id).count ]
        end
      end
      wait_until_blocked_or_done(contender)
      assert contender.alive?, "the second writer waits for the open item's insert to commit"
      item
    end

    assert_equal [ first.id, 1 ], Timeout.timeout(30) { contender.value }
    assert_equal [ first.id ], CohortEmailAttentionItem.open.where(cohort: @cohort).pluck(:id)
  end

  private

  def assert_delivery_race(winner:, contender:)
    thread = nil
    first = CohortEmailRecipientDelivery.transaction do
      delivery = plan_delivery(winner)
      thread = in_thread do
        CohortEmailRecipientDelivery.transaction do
          match = plan_delivery(contender)
          [ match.id, CohortEmailRecipientDelivery.where(occurrence: @occurrence).count ]
        end
      end
      wait_until_blocked_or_done(thread)
      assert thread.alive?, "the second writer waits for the winning insert to commit"
      delivery
    end

    assert_equal [ first.id, 1 ], Timeout.timeout(30) { thread.value }
    assert_equal [ first.id ], CohortEmailRecipientDelivery.where(occurrence: @occurrence).pluck(:id)
    assert first.recipient_key.start_with?("#{winner}:")
  end

  def plan_delivery(generation)
    # Simulate writers whose keyrings do not overlap. The named-user arbiter still converges.
    hex = generation == "v1" ? "ab" * 32 : "cd" * 32
    key_ring = CohortEmails::RecipientKey.new({ current: generation, keys: { generation => hex } }.to_json)
    CohortEmailRecipientDelivery.create_or_find_planned!(occurrence: @occurrence, recipient_user: @recipient, key_ring: key_ring)
  end
end
