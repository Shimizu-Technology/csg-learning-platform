namespace :delivery do
  desc "Read-only check that each school's email, push, alert and schedule paths are wired (SCHOOL=slug for one)"
  task canary: :environment do
    schools = ENV["SCHOOL"].present? ? School.where(slug: ENV["SCHOOL"]).to_a : School.order(:id).to_a
    abort "No school matches SCHOOL=#{ENV['SCHOOL']}" if schools.empty?

    results = DeliveryCanary.new.call(schools)
    results.each do |result|
      result[:checks].each do |check|
        puts({ school: result[:school], mode: result[:mode], check: check.name, status: check.status, detail: check.detail }.to_json)
      end
    end
    statuses = results.flat_map { |result| result[:checks].map(&:status) }
    puts({ summary: true, schools: results.size, pass: statuses.count("pass"), warn: statuses.count("warn"), fail: statuses.count("fail") }.to_json)
    exit 1 if statuses.include?("fail")
  end

  desc "Release a school's send hold as an operator (SCHOOL=slug HOLD_ID=id NOTE='why')"
  task release_hold: :environment do
    school = School.find_by!(slug: ENV.fetch("SCHOOL"))
    hold = SchoolSendHold.active_for(school.id)
    abort "#{school.slug} has no active send hold" unless hold
    abort "#{school.slug}'s active hold is #{hold.id} (#{hold.reason}), not #{ENV.fetch('HOLD_ID')}" unless hold.id == ENV.fetch("HOLD_ID").to_i

    abort "#{school.slug} send hold #{hold.id} was not released: it is no longer active" unless hold.release!(user: nil, note: ENV.fetch("NOTE"))
    puts "Released #{school.slug} send hold #{hold.id} (#{hold.reason})."
  end
end
