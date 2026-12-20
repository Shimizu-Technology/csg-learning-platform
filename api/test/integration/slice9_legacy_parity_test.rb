require "test_helper"
require "minitest/mock"
require "ostruct"
require_relative "../support/offering_price_test_support"

class Slice9LegacyParityTest < ActionDispatch::IntegrationTest
  include OfferingPriceTestSupport

  # Captured on origin/main at 1fbd1c1a before the slice 9 changes.
  GOLDEN = Rails.root.join("test/fixtures/slice9_legacy.json")
  # x-maintenance-mode reports the platform maintenance switch on every response; maintenance_mode_test covers it.
  VOLATILE_HEADERS = %w[x-request-id x-runtime date x-maintenance-mode].freeze

  setup do
    @activation = ENV.delete("ACTIVE_SCHOOL_SLUGS")
    @frontend = ENV["FRONTEND_URL"]
    ENV["FRONTEND_URL"] = "https://learn.example.test"
  end

  teardown do
    ENV["ACTIVE_SCHOOL_SLUGS"] = @activation
    ENV["FRONTEND_URL"] = @frontend
  end

  test "checkout and enrollment certificate responses match main with activation off" do
    %w[users cohorts course_purchases enrollments certificates].each do |table|
      ApplicationRecord.connection.execute("ALTER SEQUENCE #{ApplicationRecord.connection.quote_table_name("#{table}_id_seq")} RESTART WITH 900001")
    end

    travel_to Time.utc(2026, 11, 30, 4) do
      buyer = account("Buyer", :student)
      buyer.update!(community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
      learner = account("Learner", :student)
      admin = account("Admin", :admin)
      instructor = account("Instructor", :instructor)
      curriculum = Curriculum.create!(name: "Parity curriculum", status: :active)
      mod = curriculum.modules.create!(name: "Module")
      lesson = mod.lessons.create!(title: "Read this")
      lesson.content_blocks.create!(block_type: :text, body: "Text")
      cohort = Cohort.create!(curriculum: curriculum, name: "Fixture Course", status: :active, course_delivery: :self_paced,
        start_date: Date.current, public_checkout_enabled: true, stripe_price_id: "price_parity", public_price_cents: 14_900,
        purchase_terms_text: "Placeholder course terms.")
      cohort.cohort_instructor_assignments.create!(user: instructor)
      cohort.update!(support_instructor: instructor)
      stamp_verified_offering_price(cohort)
      pending = buyer.course_purchases.create!(cohort: cohort, stripe_price_id: cohort.stripe_price_id,
        price_cents: 14_900, stripe_session_id: "cs_test_parity",
        purchase_terms_acceptance: PurchaseTermsAcceptance.build(cohort: cohort, attempt_id: "cs_test_parity"))
      receipt = learner.course_purchases.create!(cohort: cohort, stripe_price_id: cohort.stripe_price_id,
        status: "paid", price_cents: 14_900, stripe_payment_intent_id: "pi_test_parity")
      enrollment = learner.enrollments.create!(cohort: cohort, status: :active, completed_at: Time.current)
      enrollment.certificates.create!(code: "0123456789AB", holder_name: "A Learner",
        course_title: "Fixture Course", issuer_name: "Code School of Guam", issued_at: Time.current)
      checkout_url = "/api/v1/course_checkouts"
      certificate_url = "/api/v1/enrollments/#{enrollment.id}/certificate"
      requests = {
        "index" => [ :get, checkout_url, buyer ],
        "status" => [ :get, "#{checkout_url}/#{pending.id}/status", buyer ],
        "receipt" => [ :get, "#{checkout_url}/#{receipt.id}/receipt", learner ],
        "create" => [ :post, checkout_url, buyer, { cohort_id: cohort.id } ],
        "show" => [ :get, certificate_url, learner ],
        "update" => [ :patch, certificate_url, learner, { holder_name: "Updated Learner" } ],
        "reissue" => [ :post, "#{certificate_url}/reissue", admin, { reason: "Parity reissue" } ],
        "revoke" => [ :post, "#{certificate_url}/revoke", admin, { reason: "Parity revoke" } ]
      }

      CourseCheckout.stub(:enabled?, true) do
        CourseCheckout.stub(:client, stripe_client) do
          Certificate.stub(:generate_code, "0123456789AC") do
            actual = requests.transform_values { |request| capture(*request) }
            if (destination = ENV["CAPTURE_SLICE9_LEGACY_GOLDEN"])
              File.write(destination, JSON.pretty_generate(actual) + "\n")
            else
              assert_equal JSON.parse(GOLDEN.read), actual
            end
          end
        end
      end
    end
  end

  private

  def account(name, role)
    User.create!(email: "#{name.downcase}@example.test", first_name: name, role: role, clerk_id: "slice9_parity_#{name}")
  end

  def capture(method, url, actor, params = nil)
    public_send(method, url, headers: { "Authorization" => "Bearer test_token_#{actor.id}", "X-School-Slug" => "stale-school" },
      params: params, as: :json)
    assert_response :ok
    {
      "status" => response.status,
      "headers" => response.headers.to_h.transform_keys(&:downcase).except(*VOLATILE_HEADERS).sort.to_h,
      "body" => response.body
    }
  end

  def stripe_client
    sessions = Object.new
    sessions.define_singleton_method(:retrieve) do |_id|
      OpenStruct.new(payment_status: "unpaid", status: "open", url: "https://checkout.stripe.test/parity")
    end
    intents = Object.new
    intents.define_singleton_method(:retrieve) do |_id, _options|
      OpenStruct.new(latest_charge: OpenStruct.new(receipt_url: "https://pay.stripe.test/receipt"))
    end
    OpenStruct.new(v1: OpenStruct.new(payment_intents: intents, checkout: OpenStruct.new(sessions: sessions)))
  end
end
