# Local demo school for Actualize (W3-A branding). Loaded by seed.rb when
# QA_DEMO_SCHOOL is set to DemoSchoolSeed::CONFIRMATION:
#   QA_DEMO_SCHOOL=synthetic-actualize-demo QA_DB_TAG=hafa_w3a \
#     DEMO_SCHOOL_BRAND_DIR=<local folder with the logo and accent> scripts/qa/run start
# Without DEMO_SCHOOL_BRAND_DIR the school uses the letter tile and neutral accent.
# Adds staff with role labels and four fictional learners, all with active
# memberships in the demo school. Personas 1–8 keep no membership, so they stay
# on the CSG (deployment) brand.
#   21 Admin 1, 22 Instructor 1; learners 23 Wren Demo, 24 Tamsin Demo,
#   25 Bram Demo and 26 Odette Demo, all in QA Program beside persona 3.
require_relative 'boot'

demo_people = {}
ActiveRecord::Base.transaction do
  { 21 => %w[admin Admin 1], 22 => %w[instructor Instructor 1], 23 => %w[student Wren Demo], 24 => %w[student Tamsin Demo],
    25 => %w[student Bram Demo], 26 => %w[student Odette Demo] }.each do |id, (role, first, last)|
    key = role == 'student' ? first.downcase : role
    user = User.create!(id: id, clerk_id: "qa_demo_#{key}", email: "#{first.downcase}.#{last.downcase}@example.com", first_name: first, last_name: last,
                        # Odette has not signed in yet: she meets the community guidelines gate first.
                        role: role, community_terms_accepted_at: key == 'odette' ? nil : Time.current,
                        community_terms_version: key == 'odette' ? nil : CommunityPolicy::VERSION,
                        last_sign_in_at: 2.days.ago, last_seen_at: Time.current)
    ClerkIdentity.create!(user: user, issuer: 'https://test.clerk.invalid', clerk_user_id: user.clerk_id)
    demo_people[key] = user
  end
  ActiveRecord::Base.connection.reset_pk_sequence!('users')

  cohort = Cohort.find_by!(name: 'QA Program')
  first_lesson = cohort.curriculum.modules.order(:position).first.lessons.order(:position).first
  %w[wren tamsin bram odette].each do |key|
    enrollment = Enrollment.create!(user: demo_people.fetch(key), cohort: cohort, status: :active)
    enrollment.assign_cohort_content_defaults!
    next unless key == 'wren'

    enrollment.create_learning_plan!(title: 'Demo steady practice', active: true, target_date: Date.current + 14,
      milestones: [ { 'title' => 'Practice the first lab', 'due_on' => (Date.current + 7).iso8601, 'lesson_ids' => [ first_lesson.id ] } ])
  end

  DemoSchoolSeed.new(apply: true, confirm: ENV.fetch('QA_DEMO_SCHOOL'),
                     members: demo_people.values.index_with(&:role)).run

  # One explicit deadline instant: Friday 11:59 PM in the demo school's zone,
  # at least a week out. Staff module settings show it in Central time to
  # persona 21 and in Guam time to persona 1 (same instant).
  zone = ActiveSupport::TimeZone[DemoSchoolSeed.attributes.fetch(:time_zone)]
  friday = zone.today + 7
  friday += 1 until friday.friday?
  first_module = cohort.curriculum.modules.order(:position).first
  close_at = zone.local(friday.year, friday.month, friday.day, 23, 59)
  cohort.cohort_module_submission_windows.create!(curriculum_module: first_module, week_number: 1, submissions_close_at: close_at)
end
puts JSON.generate(demo_school: School.find_by!(slug: DemoSchoolSeed::SLUG).slice(:id, :slug, :name, :time_zone),
                   personas: demo_people.transform_values(&:id))
