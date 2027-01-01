require "test_helper"
require "minitest/mock"

class FeatureRolloutRestrictionsTest < ActionDispatch::IntegrationTest
  SETTINGS = "/api/v1/feature_settings"
  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "rollout-school", name: "Rollout School", time_zone: "UTC")
    @admin = create_admin("school-admin")
    @owner = create_admin("platform-owner")
    ENV["ACTIVE_SCHOOL_SLUGS"] = @school.slug
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s
  end

  teardown do
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  %w[public_recording_links calendar_subscriptions class_templates learning_skip_dates voice_dictation].each do |key|
    test "school admin cannot enable #{key} or create a settings row" do
      assert_no_difference [ "SchoolSetting.count", "FeatureSwitchChange.count" ] do
        patch_settings(@admin, features: { key => true })
        assert_rollout_restricted
      end
    end

    test "enabling #{key} as school admin rejects the entire combined save" do
      setting = SchoolSetting.create!(school_id: @school.id, features: { "recordings" => true })
      before = setting.attributes

      assert_no_difference "FeatureSwitchChange.count" do
        patch_settings(@admin, features: { "recordings" => false, key => true },
          review_response_time: "Within one day", public_catalog_mode: "hidden")
        assert_rollout_restricted
      end

      assert_equal before, setting.reload.attributes
    end

    test "school admin can disable or clear #{key}" do
      setting = SchoolSetting.create!(school_id: @school.id, features: {})
      [ false, nil ].each do |value|
        setting.update!(features: { key => true })
        patch_settings(@admin, features: { key => value })

        assert_response :ok
        assert_equal false, response.parsed_body.fetch("features").fetch(key)
        assert_equal(value.nil? ? {} : { key => false }, setting.reload.features)
      end
    end

    test "platform owner can enable #{key}" do
      patch_settings(@owner, features: { key => true })

      assert_response :ok
      assert_equal true, response.parsed_body.fetch("features").fetch(key)
      assert_equal true, SchoolSetting.find_by!(school_id: @school.id).features.fetch(key)
    end
  end

  private

  def create_admin(name)
    user = User.create!(clerk_id: name, email: "#{name}@example.test", role: :admin)
    @school.school_memberships.create!(user: user, role: :admin, state: :active)
    user
  end

  def patch_settings(user, **params)
    ClerkAuth.stub(:verify, { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" }) do
      patch SETTINGS, params: params, headers: { "Authorization" => "Bearer test_token", "X-School-Slug" => @school.slug }, as: :json
    end
  end

  def assert_rollout_restricted
    assert_response :forbidden
    assert_equal "feature_rollout_restricted", response.parsed_body.fetch("code")
    assert_equal("Not available for schools yet.", response.parsed_body.fetch("error"))
  end
end
