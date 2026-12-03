# App Store screenshot data (docs/app-store/screenshots.md): the fictional
# Harbor Demo School and its Web Foundations cohort, loaded by
# `scripts/qa/native-fixture up --schools on --harbor-demo` after
# native-fixture-seed.rb. The native learner persona becomes Ava Rivera, a
# learner in Harbor Demo School only, so sign-in lands on its brand without a
# school picker. Every other person is Rails-only and fictional. Local
# csg_qa_native_* databases only.
#
# Re-running is a no-op once Harbor Demo School exists: it prints the people and
# changes nothing. Dates are relative to the day of the first run, so for fresh
# dates run `native-fixture down` and `up` again.
DATABASE = /\Acsg_qa_native_[a-z0-9_]+\z/
LOOPBACK = [ nil, "127.0.0.1", "::1" ].freeze
url = ENV.fetch("DATABASE_URL")
abort "Harbor demo requires matching database URLs" unless ENV.fetch("PRIMARY_DATABASE_URL") == url && url.match?(%r{\Apostgresql://localhost/csg_qa_native_[a-z0-9_]+\z})
# libpq PG* variables (PGHOST, PGHOSTADDR, PGPORT, PGSERVICE, ...) override the URL.
refuse_libpq = ->(stage) { (keys = ENV.keys.grep(/\APG/)).empty? or abort "Harbor demo refuses libpq overrides #{stage}: #{keys.sort.join(', ')}" }
refuse_libpq.call("in the environment")
require_relative "boot"

# api/.env is loaded during boot, so check again and then ask the live
# connection where it is (as DemoSchoolSeed.check_target! does).
refuse_libpq.call("after loading api/.env")
live = ActiveRecord::Base.connection.select_one("SELECT current_database() AS database, host(inet_server_addr()) AS address")
unless live["database"].to_s.match?(DATABASE) && LOOPBACK.include?(live["address"])
  abort "Harbor demo refuses #{live['database'].inspect} at #{live['address'].inspect}; use a local csg_qa_native_* database"
end

SLUG = "harbor-demo".freeze
# The school's own zone, US Central. Run the capture simulator in the same zone:
# message times and the greeting use device time.
zone_name = ENV["HARBOR_DEMO_TIME_ZONE"].presence || "America/Chicago"
zone = ActiveSupport::TimeZone[zone_name] or abort "HARBOR_DEMO_TIME_ZONE #{zone_name.inspect} is not a known time zone"
abort "Run native-fixture-seed.rb first" unless School.csg && User.exists?(3)
people_json = -> { JSON.pretty_generate(User.where(id: [ 3, *30..34 ]).order(:id).map { |user| user.slice(:id, :first_name, :last_name, :role) }) }
if School.exists?(slug: SLUG)
  puts "Harbor Demo School already exists; nothing changed."
  puts people_json.call
  exit
end

today = zone.today
# The latest "this morning" event is at 8:52. Before 9:00 the whole timeline
# moves back a day, so every past event is already in the past.
today -= 1 if zone.now < zone.local(today.year, today.month, today.day, 9)
office_day = (today + 1).strftime("%A")
due_day = (today + 2).strftime("%A")
at = ->(days_ago, hour, minute = 0) { zone.local(today.year, today.month, today.day, hour, minute) - days_ago.days }

previous_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
# School-owned rows take their school from the parent only while the school is active.
ENV["ACTIVE_SCHOOL_SLUGS"] = "csg,actualize-demo,#{SLUG}"
# Uploaded recordings are checked in storage when S3 is configured (AWS_* from
# api/.env), and LocalHTTPOnly blocks that request. These keys are synthetic.
previous_bucket = ENV.delete("AWS_S3_BUCKET")
begin
  ActiveRecord::Base.transaction do
    harbor = School.create!(name: "Harbor Demo School", slug: SLUG, short_name: "Harbor", time_zone: zone.tzinfo.identifier,
                            accent_color: "#0b5563", support_email: "support@example.com", email_sender_name: "Harbor Demo School")
    policy = SchoolCommunityPolicy.create!(school: harbor, version: "2026-12-01", privacy_url: "https://example.com/privacy",
                                           terms_url: "https://example.com/terms", deletion_url: "https://example.com/delete")
    terms = { community_terms_accepted_at: Time.current, community_terms_version: CommunityPolicy::VERSION, last_seen_at: Time.current,
              invite_delivery_status: "accepted" }

    ava = User.find(3)
    ava.update!(first_name: "Ava", last_name: "Rivera", **terms)
    SchoolMembership.where(user: ava).where.not(school: harbor).find_each { |membership| membership.update!(state: "revoked") }
    people = { ava => "student" }
    { 30 => [ "Kai", "Tan", :instructor ], 31 => [ "Maya", "Chen", :student ], 32 => [ "Jonah", "Brooks", :student ],
      33 => [ "Priya", "Shah", :student ], 34 => [ "Theo", "Morales", :student ] }.each do |id, (first, last, role)|
      user = User.create!(id: id, clerk_id: "qa_harbor_#{first.downcase}", email: "#{first.downcase}.#{last.downcase}@example.invalid",
                          first_name: first, last_name: last, role: role, last_sign_in_at: 1.day.ago, **terms)
      people[user] = role.to_s
    end
    ActiveRecord::Base.connection.reset_pk_sequence!("users")
    people.each do |user, role|
      SchoolMembership.create!(school: harbor, user: user, role: role, state: "active")
      CommunityPolicyAcceptance.create!(school: harbor, user: user, version: policy.version, accepted_at: 3.weeks.ago)
    end
    kai = User.find(30)
    classmates = User.where(id: 31..34).order(:id).to_a

    curriculum = Curriculum.create!(name: "Web Foundations", school_id: harbor.id, status: :active)
    weeks = {
      1 => [ "HTML basics", [ "Welcome to the web", "HTML document structure", "Links and images" ] ],
      2 => [ "CSS layout", [ "CSS selectors", "The box model", "Flexbox layouts" ] ],
      3 => [ "Forms", [ "Build an accessible form", "Practice: newsletter sign-up form", "Validate form input" ] ],
      4 => [ "JavaScript and data", [ "Fetch data with JavaScript", "Render a list from data" ] ]
    }
    lessons = {}
    weeks.each do |week, (topic, titles)|
      mod = curriculum.modules.create!(name: topic, position: week - 1, day_offset: (week - 1) * 7, module_type: :live_class,
                                       schedule_days: "weekdays")
      titles.each_with_index do |title, index|
        lessons[title] = mod.lessons.create!(title: title, position: index, release_day: index, required: true,
                                             lesson_type: title.start_with?("Practice") ? :exercise : :reading)
      end
    end
    lessons.except("Build an accessible form", "Practice: newsletter sign-up form").each_value do |lesson|
      lesson.content_blocks.create!(block_type: :text, position: 0, title: "Read",
                                    body: "# #{lesson.title}\nA short reading with an example you can try in the browser.")
      lesson.content_blocks.create!(block_type: :exercise, position: 1, title: "Try it", submission_type: :manual_complete)
    end

    form = lessons.fetch("Build an accessible form")
    form.content_blocks.create!(block_type: :text, position: 0, title: "Label every field", body: <<~MD)
      Every input needs a label that says what to type. Screen readers read the label aloud, and tapping it focuses the field.

      Connect a label to its input with matching `for` and `id` values:

      ```html
      <label for="email">Email address</label>
      <input id="email" type="email">
      ```
    MD
    form.content_blocks.create!(block_type: :text, position: 1, title: "Group related choices", body: <<~MD)
      Wrap related radio buttons in a `fieldset` and name the group with a `legend`, so each choice keeps its context.

      ```html
      <fieldset>
        <legend>Contact me by</legend>
        <input id="text" type="radio">
        <label for="text">Text</label>
      </fieldset>
      ```
    MD
    form.content_blocks.create!(block_type: :exercise, position: 2, title: "Practice: label a contact form", submission_type: :text_submission,
                                body: "Add a label to each field in the starter contact form, then paste your HTML here.")
    form.content_blocks.create!(block_type: :exercise, position: 3, title: "Reflect", submission_type: :manual_complete)

    practice = lessons.fetch("Practice: newsletter sign-up form")
    practice.content_blocks.create!(block_type: :text, position: 0, title: "Brief",
                                    body: "Build a newsletter sign-up form with a name field, an email field and a submit button.")
    newsletter = practice.content_blocks.create!(block_type: :exercise, position: 1, title: "Newsletter sign-up form", submission_type: :text_submission,
                                                 body: "Paste the HTML for your form. Each field needs a visible label.")

    cohort = Cohort.create!(name: "Web Foundations", school_id: harbor.id, curriculum: curriculum, start_date: today - 16, status: :active,
                            cohort_type: :bootcamp, course_delivery: "program")
    cohort.instructors << kai
    workspace = Workspace.find_or_create_for_cohort!(cohort)

    enrollments = ([ ava ] + classmates).to_h do |user|
      enrollment = Enrollment.create!(user: user, cohort: cohort, status: :active)
      enrollment.assign_cohort_content_defaults!
      [ user, enrollment ]
    end
    ava_enrollment = enrollments.fetch(ava)
    done = weeks.slice(1, 2).values.flat_map(&:last).flat_map { |title| lessons.fetch(title).content_blocks.to_a }
    done.concat(form.content_blocks.where(position: [ 0, 3 ]).to_a)
    done.each do |block|
      Progress.create!(user: ava, enrollment: ava_enrollment, content_block: block, status: :completed, completed_at: 2.days.ago)
    end
    Submission.create!(user: ava, enrollment: ava_enrollment, content_block: newsletter, submission_type: :text_submission,
                       text: "<form>\n  <input placeholder=\"Name\">\n  <input type=\"email\">\n  <button>Sign up</button>\n</form>",
                       grade: :R, graded_by_id: kai.id, graded_at: at.call(0, 8, 12), num_submissions: 1,
                       created_at: at.call(1, 19, 30), updated_at: at.call(0, 8, 12), feedback: <<~MD)
                         Nice start, and the email input type is right. Placeholders disappear as soon as someone types, so they can't replace labels.

                         Add a visible label for each field and connect it with `for` and `id`:

                         ```html
                         <label for="name">Name</label>
                         <input id="name" type="text">
                         ```

                         Then resubmit and I'll take another look.
                       MD
    ava_enrollment.create_learning_plan!(title: "Web Foundations pace", active: true, target_date: today + 12, milestones: [
      { "title" => "Finish forms week", "due_on" => (today + 2).iso8601, "lesson_ids" => [ form.id, practice.id ] },
      { "title" => "Validate form input", "due_on" => (today + 4).iso8601, "lesson_ids" => [ lessons.fetch("Validate form input").id ] }
    ])

    # The cohort's provisioned chat becomes the "Web Foundations" thread.
    channel = workspace.channels.order(:position).first || cohort.channels.create!(name: "Class Chat", workspace: workspace)
    channel.update!(name: "Web Foundations", description: "Questions and help for the Web Foundations cohort.")
    [
      [ kai, 3, 9, 15, "Welcome to forms week! Post questions here as you work through the lessons." ],
      [ classmates[3], 3, 10, 2, "Is the fieldset example on the lesson page the one we should copy?" ],
      [ kai, 3, 10, 9, "Yes, start from that one and change the legend to fit your form." ],
      [ classmates[0], 2, 9, 5, "Morning! Is everyone else starting the contact form today?" ],
      [ classmates[2], 2, 9, 9, "Yep, I'm on the second fieldset now." ],
      [ classmates[1], 0, 8, 41, "Quick question on labels: if my input already has a placeholder, do I still need a label?" ],
      [ kai, 0, 8, 47, "Yes. A placeholder disappears once someone types, and screen readers may skip it. Keep a visible label and connect it with `for` and `id`." ],
      [ classmates[1], 0, 8, 49, "That makes sense. Updating mine now, thanks!" ],
      [ classmates[3], 0, 8, 52, "Same here, adding labels before I resubmit." ]
    ].each do |author, days_ago, hour, minute, body|
      created = at.call(days_ago, hour, minute)
      Message.create!(channel: channel, school_id: harbor.id, author: author, body: body, created_at: created, updated_at: created)
    end

    Announcement.create!(cohort: cohort, school_id: harbor.id, author: kai, title: "Week 3 office hours", audience: :cohort, status: :published, pinned: true,
                         published_at: at.call(1, 16), body: "Drop in #{office_day} from 5:00 to 6:00 PM for help with forms and validation. Bring your contact form and any questions about labels.")
    Announcement.create!(cohort: cohort, school_id: harbor.id, author: kai, title: "Reminder: newsletter form due #{due_day}", audience: :cohort, status: :published,
                         published_at: at.call(0, 7, 30), body: "Submit your newsletter sign-up form by #{due_day} at 9:00 PM. Check that every field has a visible label before you send it.")
    Announcement.create!(cohort: cohort, school_id: harbor.id, author: kai, title: "Welcome to week 3", audience: :cohort, status: :published,
                         published_at: at.call(3, 9), body: "This week is all about forms: labels, grouping and validation.")
    cohort.office_hours.create!(title: "Week 3 office hours", starts_at: at.call(-1, 17), ends_at: at.call(-1, 18), recurrence: :weekly,
                                meeting_url: "https://example.com/harbor-office-hours", created_by: kai, timezone: zone.tzinfo.identifier)

    replays = [
      [ "Forms and validation", 0, 3_120, 1_870, "Labels, fieldsets and the browser's built-in validation." ],
      [ "Flexbox layouts", 7, 2_880, 2_880, "Rows, columns and spacing with flexbox." ],
      [ "The box model", 9, 2_640, 2_640, "Margin, border, padding and content." ],
      [ "HTML document structure", 14, 2_460, 900, "Headings, landmarks and a page outline." ]
    ]
    replays.each_with_index do |(title, days_ago, duration, watched, description), index|
      recording = cohort.recordings.create!(title: title, description: description, source_kind: "uploaded", status: :published, position: index,
                                            s3_key: "recordings/cohort_#{cohort.id}/#{at.call(days_ago + 1, 19).utc.strftime('%Y%m%d%H%M%S')}_#{SecureRandom.hex(4)}_replay.mp4", content_type: "video/mp4",
                                            file_size: duration * 250_000, duration_seconds: duration, uploaded_by: kai,
                                            # Midday, so the date is the same in UTC, which the API formats it in.
                                            recorded_date: at.call(days_ago + 1, 12))
      # Publishing stamps published_at with the current time; backdate it to the evening of the class.
      recording.update_column(:published_at, at.call(days_ago + 1, 20))
      WatchProgress.create!(user: ava, recording: recording, duration_seconds: duration, total_watched_seconds: watched,
                            last_position_seconds: watched, last_watched_at: at.call(days_ago + 1, 21, 30))
    end

    now = Time.current
    future = {
      "announcements" => Announcement.where(cohort: cohort).where("published_at > ?", now).count,
      "messages" => Message.where(channel: channel).where("created_at > ?", now).count,
      "submissions" => Submission.where(enrollment: ava_enrollment).where("graded_at > ? OR created_at > ?", now, now).count,
      "recordings" => Recording.where(cohort: cohort).where("published_at > ?", now).count,
      "watch progress" => WatchProgress.where(user: ava, recording: cohort.recordings).where("last_watched_at > ?", now).count
    }.select { |_kind, count| count.positive? }
    raise "Harbor demo seeded future timestamps: #{future}" if future.any?
  end
ensure
  ENV["ACTIVE_SCHOOL_SLUGS"] = previous_slugs
  ENV["AWS_S3_BUCKET"] = previous_bucket if previous_bucket
end

puts people_json.call
