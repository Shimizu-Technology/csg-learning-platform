require "test_helper"

# Activation blocker #4: a request counts as having chosen its school only
# after school-scoped authorization resolves it. Webhooks, public and
# account actions never do, so a strict helper there needs an explicit school.
class SchoolRequestResolutionTest < ActionDispatch::IntegrationTest
  setup do
    @env = ENV.to_h.slice("ACTIVE_SCHOOL_SLUGS", "STRIPE_WEBHOOK_SECRET")
    @csg = School.csg || School.create!(id: School::CSG_ID, slug: "csg", name: School::CSG_NAME, time_zone: "Pacific/Guam")
    @actualize = School.create!(slug: "actualize", name: "Actualize", time_zone: "America/Chicago")
    ENV.update("ACTIVE_SCHOOL_SLUGS" => "csg,actualize", "STRIPE_WEBHOOK_SECRET" => "whsec_resolution")
    @admin = User.create!(clerk_id: "resolution-admin", email: "resolution-admin@example.test", role: :admin,
      community_terms_version: CommunityPolicy::VERSION, community_terms_accepted_at: Time.current)
    @admin.clerk_identities.create!(issuer: "https://test.clerk.invalid", clerk_user_id: @admin.clerk_id, last_seen_at: Time.current)
    @actualize.school_memberships.create!(user: @admin, role: :admin, state: :active)
    @student = User.create!(clerk_id: "resolution-student", email: "resolution-student@example.test", role: :student)
    @actualize.school_memberships.create!(user: @student, role: :student, state: :active)
    @verify = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) do |token|
      { "sub" => token, "email" => User.find_by!(clerk_id: token).email, "iss" => "https://test.clerk.invalid" }
    end
  end

  teardown do
    ClerkAuth.define_singleton_method(:verify, @verify)
    @env.each_key { |key| ENV[key] = @env[key] }
    ENV.delete("STRIPE_WEBHOOK_SECRET") unless @env.key?("STRIPE_WEBHOOK_SECRET")
  end

  test "the Stripe webhook alerts the purchase's school and refuses to guess a missing one" do
    actualize_purchase = purchase_for(@actualize, "cs_resolution_actualize")
    unowned_purchase = purchase_for(nil, "cs_resolution_unowned")

    with_fulfillment_alert do
      post_completed("cs_resolution_actualize")
      assert_response :success
      assert_equal [ [ @actualize.id, @admin.id ] ], Notification.where(notifiable: actualize_purchase).pluck(:school_id, :user_id)

      error = assert_raises(SchoolContext::MissingContext) { post_completed("cs_resolution_unowned") }
      assert_includes error.message, "admin_alert_school_id"
      assert_empty Notification.where(notifiable: unowned_purchase)
    end
  end

  test "an account action is not a resolved school request" do
    original = Api::V1::EditorPreferencesController.instance_method(:update)
    Api::V1::EditorPreferencesController.define_method(:update) { render json: { ids: current_user.accessible_cohorts.ids } }

    error = assert_raises(SchoolContext::MissingContext) do
      patch "/api/v1/editor_preferences", params: { mode: "rich" }, headers: auth("actualize"), as: :json
    end
    assert_includes error.message, "User#accessible_cohorts"
  ensure
    Api::V1::EditorPreferencesController.define_method(:update, original) if original
  end

  private

  def auth(slug) = { "Authorization" => "Bearer #{@admin.clerk_id}", "X-School-Slug" => slug }

  def purchase_for(school, session_id)
    curriculum = Curriculum.create!(name: "Resolution #{session_id}", school_id: school&.id)
    cohort = Cohort.create!(curriculum: curriculum, school_id: school&.id, name: "Resolution #{session_id}",
      start_date: Date.current, status: :active, stripe_price_id: "price_#{session_id}")
    CoursePurchase.create!(user: @student, cohort: cohort, stripe_price_id: cohort.stripe_price_id,
      price_cents: 14_900, stripe_session_id: session_id).tap { |purchase| purchase.update_columns(status: "paid") }
  end

  # Fulfillment itself is covered elsewhere. This keeps the real webhook
  # request and the admin alert it raises inline.
  def with_fulfillment_alert
    original = CoursePurchaseFulfillment.method(:fulfill!)
    CoursePurchaseFulfillment.define_singleton_method(:fulfill!) do |session, event:|
      NotificationDeliveryService.admin_alert(CoursePurchase.find_by!(stripe_session_id: session.id), push: false)
    end
    ready = CourseCheckout.method(:webhook_ready?)
    CourseCheckout.define_singleton_method(:webhook_ready?) { true }
    yield
  ensure
    CoursePurchaseFulfillment.define_singleton_method(:fulfill!, original)
    CourseCheckout.define_singleton_method(:webhook_ready?, ready)
  end

  def post_completed(session_id)
    payload = { id: "evt_#{session_id}", object: "event", type: "checkout.session.completed",
      data: { object: { id: session_id, object: "checkout.session" } } }.to_json
    timestamp = Time.current
    signature = Stripe::Webhook::Signature.compute_signature(timestamp, payload, ENV.fetch("STRIPE_WEBHOOK_SECRET"))
    post "/api/v1/course_checkout_webhooks", params: payload,
      headers: { "Stripe-Signature" => Stripe::Webhook::Signature.generate_header(timestamp, signature), "CONTENT_TYPE" => "application/json" }
  end
end
