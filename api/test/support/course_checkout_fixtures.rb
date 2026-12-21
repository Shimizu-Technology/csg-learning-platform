require_relative "offering_price_test_support"

module CourseCheckoutFixtures
  extend ActiveSupport::Concern
  include OfferingPriceTestSupport

  TERMS_V1 = "Placeholder terms v1: access period, refund rule, and sales scope."
  TERMS_V2 = "Placeholder terms v2: updated refund rule and sales scope."

  included do
    setup do
      @env = %w[ACTIVE_SCHOOL_SLUGS COURSE_CHECKOUT_ENABLED OPEN_COURSE_SIGNUPS STRIPE_RESTRICTED_KEY STRIPE_WEBHOOK_SECRET FRONTEND_URL].index_with { |k| ENV[k] }
      ENV.update(
        "ACTIVE_SCHOOL_SLUGS" => "csg,other-terms",
        "COURSE_CHECKOUT_ENABLED" => "true",
        "OPEN_COURSE_SIGNUPS" => "true",
        "STRIPE_RESTRICTED_KEY" => "rk_test_purchase_terms",
        "STRIPE_WEBHOOK_SECRET" => "whsec_test_purchase_terms",
        "FRONTEND_URL" => "https://learn.example.test"
      )

      CsgSchoolBootstrap.new(apply: true).run unless School.csg
      @csg = School.csg
      @other_school = School.create!(slug: "other-terms", name: "Other School", time_zone: "America/Chicago")
      SchoolCommunityPolicy.create!(
        school: @other_school,
        version: CommunityPolicy::VERSION,
        privacy_url: CommunityPolicy::PRIVACY_URL,
        terms_url: CommunityPolicy::TERMS_URL,
        deletion_url: CommunityPolicy::DELETION_URL
      )

      @admin = create_user("admin", :admin)
      @instructor = create_user("instructor", :instructor)
      @buyer = create_user("buyer", :student)

      @csg_admin_membership = @csg.school_memberships.create!(user: @admin, role: :admin, state: :active)
      @csg.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
      @csg_buyer_membership = @csg.school_memberships.create!(user: @buyer, role: :student, state: :active)
      @other_school.school_memberships.create!(user: @instructor, role: :instructor, state: :active)
      @other_buyer_membership = @other_school.school_memberships.create!(user: @buyer, role: :student, state: :active)

      CommunityPolicy.accept!(@buyer, version: CommunityPolicy::VERSION, context: SchoolContext.from_membership(@csg_buyer_membership))
      CommunityPolicy.accept!(@buyer, version: CommunityPolicy::VERSION, context: SchoolContext.from_membership(@other_buyer_membership))

      @csg_self_paced = build_offering(school: @csg, delivery: "self_paced", slug: "csg-self-paced-terms", terms: TERMS_V1)
      @csg_guided = build_offering(school: @csg, delivery: "guided", slug: "csg-guided-terms", terms: nil)
      @other_self_paced = build_offering(school: @other_school, delivery: "self_paced", slug: "other-self-paced-terms", terms: nil)

      ENV.delete("ACTIVE_SCHOOL_SLUGS")
    end

    teardown do
      @env.each { |key, value| ENV[key] = value }
    end
  end

  private

  def create_user(name, role)
    User.create!(
      clerk_id: "purchase_terms_#{name}",
      email: "purchase-terms-#{name}@example.test",
      first_name: name.capitalize,
      role: role,
      community_terms_accepted_at: Time.current,
      community_terms_version: CommunityPolicy::VERSION
    )
  end

  def auth_headers(user, school_slug: nil)
    headers = { "Authorization" => "Bearer test_token_#{user.id}" }
    headers["X-School-Slug"] = school_slug if school_slug
    headers
  end

  def build_offering(school:, delivery:, slug:, terms:)
    curriculum = Curriculum.create!(name: "Curriculum #{slug}", status: :active, school_id: school.id)
    mod = curriculum.modules.create!(name: "Module", position: 0)
    lesson = mod.lessons.create!(title: "Lesson", position: 0)
    lesson.content_blocks.create!(block_type: :text, position: 0, body: "Fixture lesson")
    cohort = Cohort.create!(
      curriculum: curriculum,
      school_id: school.id,
      name: "Cohort #{slug}",
      public_title: "Course #{slug}",
      public_description: "Placeholder description.",
      public_image_url: "https://example.test/course.png",
      public_slug: slug,
      start_date: LearningCalendar.today(school_id: school.id),
      status: :active,
      cohort_type: :workshop,
      course_delivery: delivery,
      public_checkout_enabled: true,
      stripe_price_id: "price_#{slug.tr('-', '_')}",
      public_price_cents: 14_900,
      purchase_terms_text: terms
    )
    cohort.cohort_instructor_assignments.create!(user: @instructor)
    cohort.update!(support_instructor: @instructor)
    stamp_verified_offering_price(cohort)
    cohort
  end

  def with_stripe_spy(session_id: "cs_spy", session_url: "https://checkout.stripe.test/spy", retrieve_status: "expired", retrieve_payment_status: "unpaid", retrieve_url: nil, on_price: nil)
    calls = []
    prices = Object.new
    prices.define_singleton_method(:retrieve) do |_id|
      calls << :price_retrieve
      on_price&.call
      OpenStruct.new(active: true, currency: "usd", type: "one_time", unit_amount: 14_900)
    end
    sessions = Object.new
    sessions.define_singleton_method(:retrieve) do |id|
      calls << :session_retrieve
      OpenStruct.new(id: id, status: retrieve_status, payment_status: retrieve_payment_status, url: retrieve_url,
        payment_intent: "pi_#{id}", mode: "payment", livemode: false, amount_total: 14_900, amount_subtotal: 14_900, currency: "usd")
    end
    sessions.define_singleton_method(:create) do |_params, _opts|
      calls << :session_create
      OpenStruct.new(id: session_id, url: session_url, expires_at: 1.hour.from_now.to_i)
    end
    intents = Object.new
    intents.define_singleton_method(:retrieve) do |id, _|
      OpenStruct.new(id: id, status: "succeeded", currency: "usd", amount: 14_900, latest_charge: OpenStruct.new(disputed: false, refunded: false))
    end
    client = OpenStruct.new(v1: OpenStruct.new(payment_intents: intents, prices: prices, checkout: OpenStruct.new(sessions: sessions)))
    CourseCheckout.stub(:client, client) { yield calls }
  end
end
