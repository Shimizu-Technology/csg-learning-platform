url = ENV.fetch("DATABASE_URL")
abort "QA requires matching database URLs" unless ENV.fetch("PRIMARY_DATABASE_URL") == url && url.match?(%r{\Apostgresql://localhost/csg_qa_[a-z0-9_]+\z})
puts "DATABASE_URL=#{url}\nPRIMARY_DATABASE_URL=#{url}"
require_relative "boot"
student = User.find_by!(id: 3, clerk_id: 'qa_program', email: 'program@example.invalid')
if ARGV.empty?
  CsgSchoolBootstrap.new(apply: true).run
  other = School.create!(name: 'Pacific Demo School', short_name: 'Pacific Demo', slug: 'pacific-demo', time_zone: 'Pacific/Guam', accent_color: '#0f766e')
  SchoolCommunityPolicy.create!(school: other, version: 'qa-pacific-demo-v1',
    privacy_url: 'https://example.invalid/privacy', terms_url: 'https://example.invalid/terms',
    deletion_url: 'https://example.invalid/account-deletion')
  SchoolMembership.create!(school: School.csg, user: student, role: 'student', state: 'active')
  SchoolMembership.create!(school: other, user: student, role: 'student', state: 'active')
  abort 'Fixture must be dual-school' unless SchoolContext.selectable_schools_for(student).map { |row| row.fetch(:slug) } == %w[csg pacific-demo]
else
  action = ARGV.fetch(0)
  membership = SchoolMembership.find_by!(school: School.find_by!(slug: 'pacific-demo', name: 'Pacific Demo School'), user: student, role: 'student')
  case action
  when 'pause' then membership.update!(state: :paused)
  when 'restore' then membership.update!(state: :active)
  else abort 'Unknown QA fixture action'
  end
end
