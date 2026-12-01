# Native signed-in QA personas, loaded by scripts/qa/native-fixture after seed.rb.
# Reuses seed.rb's admin (1), instructor (2) and program learner (3), adds a
# dual-school staff member (9), creates CSG plus a synthetic actualize-demo
# school, and links each persona to its development Clerk user through
# clerk_identities (issuer + subject), the same rows sign-in looks up.
url = ENV.fetch("DATABASE_URL")
abort "Native QA requires matching database URLs" unless ENV.fetch("PRIMARY_DATABASE_URL") == url && url.match?(%r{\Apostgresql://localhost/csg_qa_native_[a-z0-9_]+\z})
require_relative "boot"
require "json"

state = JSON.parse(File.read(ENV.fetch("NATIVE_QA_STATE")))
issuer = ClerkEnvironment.normalize_issuer(state.fetch("issuer"))
abort "Issuer must match the server's development issuer" unless issuer == ClerkEnvironment.normalize_issuer(ENV.fetch("CLERK_DEVELOPMENT_ISSUER"))
users = state.fetch("users")
abort "Unexpected personas" unless users.keys.sort == %w[admin dual instructor learner observer]

ActiveRecord::Base.transaction do
  CsgSchoolBootstrap.new(apply: true).run
  csg = School.csg

  admin, instructor, learner = User.find(1), User.find(2), User.find(3)
  abort "seed.rb personas changed" unless admin.admin? && instructor.instructor? && learner.student? && learner.clerk_id == "qa_program"
  dual = User.create!(id: 9, clerk_id: "pending_native_dual", email: users.dig("dual", "email"), first_name: "Native", last_name: "Dual",
                      role: :instructor, community_terms_accepted_at: Time.current, community_terms_version: CommunityPolicy::VERSION,
                      last_sign_in_at: 2.days.ago, last_seen_at: Time.current)
  ActiveRecord::Base.connection.reset_pk_sequence!("users")
  Cohort.find_by!(name: "QA Program").instructors << dual

  { "admin" => [ admin, "admin" ], "instructor" => [ instructor, "instructor" ], "learner" => [ learner, "student" ], "dual" => [ dual, "instructor" ] }.each do |key, (user, csg_role)|
    persona = users.fetch(key)
    abort "Persona #{key} is not Rails user #{user.id}" unless persona.fetch("railsId") == user.id
    user.update!(email: persona.fetch("email"), clerk_id: persona.fetch("clerkUserId"), first_name: "Native", last_name: key.capitalize,
                 invite_delivery_status: "accepted")
    ClerkIdentity.create!(user: user, issuer: issuer, clerk_user_id: persona.fetch("clerkUserId"), last_seen_at: Time.current)
    SchoolMembership.create!(school: csg, user: user, role: csg_role, state: "active")
  end
  # The existing synthetic demo-school service: slug actualize-demo, America/Chicago,
  # local csg_qa_* databases only. A second school needs its own community policy.
  DemoSchoolSeed.new(apply: true, confirm: DemoSchoolSeed::CONFIRMATION, members: { dual => "admin" }).run
  actualize = School.find_by!(slug: DemoSchoolSeed::SLUG)
  SchoolCommunityPolicy.create!(school: actualize, version: "2026-12-01",
                                privacy_url: "https://example.com/privacy", terms_url: "https://example.com/terms",
                                deletion_url: "https://example.com/delete")

  # Observer memberships validate against active schools, and school-owned rows
  # take their school from the parent only while schools are active, so create
  # the rest the way the activated API would.
  previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
  ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,#{DemoSchoolSeed::SLUG}"
  begin
    # Observer (#437): an actualize-demo observer membership only. Observers are
    # activated-school members, so with the flag off this account is denied.
    terms = { community_terms_accepted_at: Time.current, community_terms_version: CommunityPolicy::VERSION, last_seen_at: Time.current }
    observer_persona = users.fetch("observer")
    observer = User.create!(id: 10, email: observer_persona.fetch("email"), clerk_id: observer_persona.fetch("clerkUserId"),
                            first_name: "Native", last_name: "Observer", role: :student, invite_delivery_status: "accepted", **terms)
    ClerkIdentity.create!(user: observer, issuer: issuer, clerk_user_id: observer_persona.fetch("clerkUserId"), last_seen_at: Time.current)
    SchoolMembership.create!(school: actualize, user: observer, role: "observer", state: "active")
    # A Rails-only synthetic learner (no Clerk user) so the observer has a roster,
    # progress and a graded submission to read.
    classmate = User.create!(id: 11, email: "actualize-learner@example.invalid", clerk_id: "qa_native_actualize_learner",
                             first_name: "Synthetic", last_name: "Learner", role: :student, **terms)
    SchoolMembership.create!(school: actualize, user: classmate, role: "student", state: "active")
    ActiveRecord::Base.connection.reset_pk_sequence!("users")

    curriculum = Curriculum.create!(name: "Actualize Demo Lab", school_id: actualize.id, status: :active)
    mod = curriculum.modules.create!(name: "Demo Week 1", position: 0, day_offset: 0, module_type: :live_class, schedule_days: "weekdays")
    lesson = mod.lessons.create!(title: "Demo Lab 1.1", position: 0, release_day: 0, required: true)
    lesson.content_blocks.create!(block_type: :text, position: 0, title: "Read", body: "# Synthetic seed tray\nCount fictional seedlings.")
    block = lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "Practice", body: "Explain a fictional counter.",
                                          submission_type: :text_submission)
    cohort = Cohort.create!(name: "Actualize Demo Cohort", school_id: actualize.id, curriculum: curriculum, start_date: Date.current - 7,
                            status: :active, cohort_type: :bootcamp, course_delivery: "program")
    enrollment = Enrollment.create!(user: classmate, cohort: cohort, status: :active)
    enrollment.assign_cohort_content_defaults!
    Submission.create!(user: classmate, enrollment: enrollment, content_block: block, submission_type: :text_submission,
                       text: "Synthetic counter explanation", grade: :A, graded_by_id: dual.id, graded_at: Time.current)
  ensure
    ENV["ACTIVE_SCHOOL_SLUGS"] = previous_slugs
  end
end

dual = User.find(9)
selectable = SchoolContext.selectable_schools_for(dual, slugs: %w[csg actualize-demo]).map { |row| row.fetch(:slug) }.sort
abort "Dual persona must be dual-school" unless selectable == %w[actualize-demo csg]
puts JSON.pretty_generate(users.transform_values { |persona| User.find(persona.fetch("railsId")).slice(:id, :email, :role) })
