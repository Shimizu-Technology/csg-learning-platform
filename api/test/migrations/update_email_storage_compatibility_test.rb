require "test_helper"
require "minitest/mock"
require Rails.root.join("db/migrate/20261213031346_add_cohort_email_options_to_announcements").to_s

class UpdateEmailStorageCompatibilityTest < ActionDispatch::IntegrationTest
  test "ordinary Update writes and account cleanup work without Update email storage" do
    old_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
    School.create!(id: School::CSG_ID, name: School::CSG_NAME, slug: School::CSG_SLUG, time_zone: "UTC") unless School.csg
    school = School.create!(name: "Storage Test", slug: "storage-test-#{SecureRandom.hex(4)}", time_zone: "UTC")
    ENV["ACTIVE_SCHOOL_SLUGS"] = school.slug
    SchoolSetting.create!(school_id: school.id, features: { "cohort_emails" => true }, cohort_email_reply_to: "test@example.test")
    curriculum = Curriculum.create!(school_id: school.id, name: "Synthetic course")
    cohort = Cohort.create!(school_id: school.id, curriculum:, name: "Synthetic cohort", start_date: Date.current,
      end_date: Date.current + 30, status: :active)
    admin = school_user(school, :admin)
    backup = school_user(school, :admin)
    instructor = school_user(school, :instructor)

    migration = AddCohortEmailOptionsToAnnouncements.new.tap { |step| step.verbose = false }
    migration.migrate(:down)
    reset_announcement_cache
    refute Announcement.column_names.include?("cohort_email_options")

    ClerkAuth.stub(:verify, { "sub" => admin.clerk_id, "email" => admin.email }) do
      headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
      post "/api/v1/announcements", headers:, as: :json,
        params: { title: "Synthetic Update", body: "Class meets tonight.", audience: "cohort", cohort_id: cohort.id, status: "published" }
      assert_response :created
      id = response.parsed_body.dig("announcement", "id")
      patch "/api/v1/announcements/#{id}", headers:, as: :json, params: { title: "Edited Update" }
      assert_response :ok
      delete("/api/v1/announcements/#{id}", headers:)
      assert_response :ok
      assert Announcement.find(id).archived?

      due_at = Time.current.change(usec: 0) + 1.hour
      post "/api/v1/announcements", headers:, as: :json,
        params: { title: "Synthetic Scheduled Update", body: "Class starts on time.", audience: "cohort", cohort_id: cohort.id,
          status: "draft", scheduled_for: due_at.iso8601 }
      assert_response :created
      scheduled_id = response.parsed_body.dig("announcement", "id")
      metrics = ScheduledAnnouncementPublisher.new.call(now: due_at)
      assert_equal 1, metrics[:sent]
      assert_equal 0, metrics[:failed]
      assert Announcement.find(scheduled_id).published?
    end

    membership = school.school_memberships.find_by!(user: backup)
    SchoolDirectory.new(SchoolContext.from_membership(membership)).revoke(instructor.id)
    assert school.school_memberships.find_by!(user: instructor).revoked?
    deleted = DataDeletionRequest.create!(user: admin, status: :processing)
    deleted.update!(status: :completed, resolved_by: backup, resolved_at: Time.current, retention_note: "Synthetic")
    assert deleted.reload.status_completed?
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = old_slugs
    migration&.migrate(:up)
    reset_announcement_cache
  end

  private

  def school_user(school, role)
    identity = "storage-test-#{SecureRandom.hex(6)}"
    User.create!(clerk_id: identity, email: "#{identity}@example.test", role: :student, first_name: "Synthetic", last_name: "User").tap do |user|
      school.school_memberships.create!(user:, role:, state: :active)
    end
  end

  def reset_announcement_cache
    ActiveRecord::Base.connection_handler.connection_pool_list.each { |pool| pool.with_connection(&:clear_cache!) }
    Announcement.reset_column_information
  end
end
