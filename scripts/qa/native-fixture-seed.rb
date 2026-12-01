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
abort "Unexpected personas" unless users.keys.sort == %w[admin dual instructor learner]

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
  SchoolCommunityPolicy.create!(school: School.find_by!(slug: DemoSchoolSeed::SLUG), version: "2026-12-01",
                                privacy_url: "https://example.com/privacy", terms_url: "https://example.com/terms",
                                deletion_url: "https://example.com/delete")
end

dual = User.find(9)
selectable = SchoolContext.selectable_schools_for(dual, slugs: %w[csg actualize-demo]).map { |row| row.fetch(:slug) }.sort
abort "Dual persona must be dual-school" unless selectable == %w[actualize-demo csg]
puts JSON.pretty_generate(users.transform_values { |persona| User.find(persona.fetch("railsId")).slice(:id, :email, :role) })
