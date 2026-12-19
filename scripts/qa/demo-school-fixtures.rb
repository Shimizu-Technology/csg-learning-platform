# Standalone synthetic Actualize walkthrough. Only loaded by the local QA seed.
# The school logo and accent come from local environment or asset directory settings.
# QA_DEMO_USE_PROVISIONED_SCHOOL=1 reuses the pending admin and school created by
# schools:provision and seeds the walkthrough with active-school ownership.
require_relative "boot"

# Nothing is written until the live connection passes the demo target check.
DemoSchoolSeed.check_target!

central = ActiveSupport::TimeZone["America/Chicago"]
today = central.today
out = {}

ActiveRecord::Base.transaction do
  provisioned_school = if ENV["QA_DEMO_USE_PROVISIONED_SCHOOL"] == "1"
    School.find_by!(slug: DemoSchoolSeed::SLUG)
  end
  provisioned_admin = if provisioned_school
    admin = User.find_by!(email: "admin1@example.com")
    provisioned_school.school_memberships.pending.admin.find_by!(user: admin)
    abort "Provisioned demo requires a fresh QA database with only the provisioned admin" if User.where.not(id: admin.id).exists? || Curriculum.exists?
    abort "Provisioned admin ID #{admin.id} overlaps reserved demo user IDs 22–26" if (22..26).cover?(admin.id)

    admin
  end
  people = {
    21 => [ "admin", "Admin", "1", "admin1" ],
    22 => [ "instructor", "Instructor", "1", "instructor1" ],
    23 => [ "student", "Wren", nil, "wren" ],
    24 => [ "student", "Tamsin", nil, "tamsin" ],
    25 => [ "student", "Bram", nil, "bram" ],
    26 => [ "student", "Odette", nil, "odette" ]
  }.map do |id, (role, first, last, handle)|
    key = role == "student" ? handle : role
    email = "#{handle}@example.com"
    user = if provisioned_admin && role == "admin"
      provisioned_admin
    else
      User.new(id: id, email: email, skip_legacy_csg_membership_on_create: provisioned_school.present?)
    end
    user.update!(clerk_id: "qa_demo_#{key}", first_name: first, last_name: last, role: role,
      community_terms_accepted_at: Time.current, community_terms_version: CommunityPolicy::VERSION,
      last_sign_in_at: 2.days.ago, last_seen_at: Time.current)
    ClerkIdentity.create!(user: user, issuer: "https://test.clerk.invalid", clerk_user_id: user.clerk_id)
    user
  end
  ActiveRecord::Base.connection.reset_pk_sequence!("users")
  _, instructor, wren, tamsin, bram, odette = people
  learners = { "wren" => wren, "tamsin" => tamsin, "bram" => bram, "odette" => odette }

  if provisioned_school
    people.each do |user|
      provisioned_school.school_memberships.find_or_initialize_by(user: user).update!(role: user.role, state: :active)
    end
  else
    DemoSchoolSeed.new(apply: true, confirm: ENV.fetch("QA_DEMO_SCHOOL"), members: people.index_with(&:role)).run
  end
  ownership = provisioned_school ? { school_id: provisioned_school.id } : {}

  # Fictional Web Course.
  curriculum = Curriculum.create!(name: "Fictional Web Course", status: :active, grading_scale: "pass_redo", **ownership)
  rubric = curriculum.rubrics.create!(title: "Seedling list rubric", rubric_criteria_attributes: [
    { title: "Sorts correctly", description: "The seedlings print from shortest to tallest", position: 0 },
    { title: "Output is readable", description: "Each seedling is on its own line", position: 1 }
  ])
  mods = {}
  { 4 => 21, 5 => 28, 6 => 35 }.each_with_index do |(week, offset), index|
    mods[week] = curriculum.modules.create!(name: "Week #{week}", position: index, day_offset: offset, module_type: :live_class, schedule_days: "weekdays")
  end
  done_blocks = []
  [ [ 4, "Read a plant label" ], [ 4, "Count the pots" ], [ 4, "Water on a schedule" ] ].each_with_index do |(week, title), i|
    lesson = mods[week].lessons.create!(title: "Lesson #{i + 1}: #{title}", position: i, release_day: i % 3, required: true)
    done_blocks << lesson.content_blocks.create!(block_type: :text, position: 0, title: "Read",
      body: "# #{title}\nA short fictional note about seedlings.")
  end
  l1 = mods[5].lessons.create!(title: "Lesson 1: Read a seedling list", position: 0, release_day: 0, required: true)
  l1_block = l1.content_blocks.create!(block_type: :text, position: 0, title: "Read", body: "# Read a seedling list\nA fictional list of seedling heights.")
  l2 = mods[5].lessons.create!(title: "Lesson 2: Sort a seedling list", position: 1, release_day: 1, required: true, lesson_type: :video)
  l2.content_blocks.create!(block_type: :text, position: 0, title: "Read", body: "# Sort a seedling list\nA fictional greenhouse keeps a list of seedling heights in centimeters.\n\nYou will sort the list from shortest to tallest, then print it.\n\nThe example below uses invented values.\n\n```ruby\nheights = [12, 7, 15, 9]\nputs heights.sort\n```")
  legacy_key = "content_videos/#{SecureRandom.uuid}/walkthrough.mp4" unless provisioned_school
  rec = l2.content_blocks.create!(block_type: :recording, position: 1, title: "Walkthrough: sort a seedling list",
    s3_video_key: legacy_key, s3_video_content_type: "video/mp4", s3_video_size: 1_000_000, s3_video_duration_seconds: 80,
    metadata: { video_segments: [
      { label: "Start the seedling list", start_seconds: 0, end_seconds: 20, required: true },
      { label: "Loop through the list", start_seconds: 20, end_seconds: 50, required: true },
      { label: "Sort and print the list", start_seconds: 50, end_seconds: 60, required: true },
      { label: "Extra: sort by two fields", start_seconds: 60, end_seconds: 80, required: false }
    ] })
  if provisioned_school
    rec.update!(s3_video_key: "content_videos/block_#{rec.id}/#{Time.current.utc.strftime('%Y%m%d%H%M%S')}_#{SecureRandom.hex(4)}_walkthrough.mp4")
  end
  exercise = l2.content_blocks.create!(block_type: :exercise, position: 2, title: "Seedling list project", rubric: rubric,
    submission_type: :repo_url_submission, body: "Sort the fictional seedling list from shortest to tallest and print it. Submit a link to your project.")
  l3 = mods[5].lessons.create!(title: "Lesson 3: Print the sorted list", position: 2, release_day: 2, required: true)
  l3.content_blocks.create!(block_type: :text, position: 0, title: "Read", body: "# Print the sorted list\nA fictional follow-up.")
  l6 = mods[6].lessons.create!(title: "Lesson 1: Group the seedlings", position: 0, release_day: 0, required: true)
  l6.content_blocks.create!(block_type: :text, position: 0, title: "Read", body: "# Group the seedlings\nA fictional next week.")

  # Demo Cohort A.
  cohort = Cohort.create!(name: "Demo Cohort A", curriculum: curriculum, start_date: today - 28, status: :active, cohort_type: :bootcamp,
    course_delivery: "self_paced", requires_github: false, **ownership,
    settings: { "features" => { "student_experience_v2" => true, "private_meetings" => true, "announcements" => true,
                                "knowledge_checks" => false, "github_sync" => false, "office_hours" => false, "help_requests" => true } })
  cohort.instructors << instructor
  cohort.update!(support_instructor: instructor)
  deadline = today + 7
  deadline += 1 until deadline.friday?
  window_close = central.local(deadline.year, deadline.month, deadline.day, 23, 59)
  cohort.cohort_module_submission_windows.create!(curriculum_module: mods[5], week_number: 1, submissions_close_at: window_close)

  enrollments = {}
  learners.each do |key, user|
    enrollment = Enrollment.create!(user: user, cohort: cohort, status: :active)
    enrollment.assign_cohort_content_defaults!
    enrollment.module_assignments.each { |a| a.update!(unlocked: a.curriculum_module != mods[6]) }
    enrollment.update_columns(joined_at: 3.days.ago, first_opened_at: 3.days.ago)
    enrollments[key] = enrollment
    # Done work: Week 4 for everyone; Week 5 lesson 1 for all but Odette.
    blocks = done_blocks + (key == "odette" ? [] : [ l1_block ])
    blocks.each { |block| Progress.create!(user: user, enrollment: enrollment, content_block: block, status: :completed, completed_at: 3.days.ago) }
  end

  # Wren: sections 1 and 2 checked, section 3 clean (earned live in scene 2.2).
  source = LessonVideoSections.new(rec).sources.fetch("default")
  Progress.create!(user: wren, enrollment: enrollments["wren"], content_block: rec, status: :in_progress,
    video_duration: 80, video_last_position: 50, video_total_watched: 50, completed_video_sections: { source => %w[0:20 20:50] })

  # Assignment queue.
  Submission.create!(user: wren, enrollment: enrollments["wren"], content_block: exercise, submission_type: :repo_url_submission,
    repo_url: "https://git.example.com/wren/seedling-draft", grade: :R, graded_by_id: instructor.id, graded_at: 2.days.ago, created_at: 3.days.ago,
    feedback: "Your list prints, but it isn't sorted yet. Sort it from shortest to tallest, then submit again.")
  { "tamsin" => [ 1.day.ago, "I compared each seedling to the one next to it." ], "bram" => [ Time.current, nil ], "odette" => [ 3.days.ago, nil ] }.each do |key, (at, note)|
    Submission.create!(user: learners.fetch(key), enrollment: enrollments[key], content_block: exercise,
      submission_type: :repo_url_submission, repo_url: "https://git.example.com/#{key}/seedling-list", notes: note, created_at: at)
  end

  # Meetings: upcoming Tuesday and Thursday, with both slots past the booking cutoff.
  config = PrivateMeetingConfig.create!(cohort: cohort, instructor: instructor, enabled: true, weeks: 6, duration_minutes: 30,
    timezone: "America/Chicago", reschedule_cutoff_hours: 24, max_student_changes: 1)
  slots = []
  [ [ 2, 10 ], [ 4, 14 ] ].each do |wday, hour|
    day = today + 2
    day += 1 until day.wday == wday
    start = central.local(day.year, day.month, day.day, hour, 0)
    slots << config.private_meeting_slots.create!(instructor: instructor, starts_at: start, ends_at: start + 30.minutes)
  end

  # Class update.
  posted_at = 1.day.ago
  Announcement.create!(cohort: cohort, author: instructor, title: "Week 5 check-in", status: :published, audience: :cohort,
    body: "Bring your seedling list questions to this week's meeting. Short fictional update, no deadline change.",
    created_at: posted_at, published_at: posted_at, **ownership)

  out.merge!(cohort: cohort.id, lesson: l2.id, recording_block: rec.id, exercise_block: exercise.id, source: source,
             slots: slots.map { |s| s.starts_at.in_time_zone(central).iso8601 }, today_central: today.iso8601)
end
puts JSON.pretty_generate(out)
