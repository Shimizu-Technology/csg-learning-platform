require_relative "guard"
require "json"
repo = ENV.fetch("JAY_REPO")
require File.join(repo, "scripts/qa/demo-school-fixtures")

school = School.find_by!(slug: DemoSchoolSeed::SLUG)
policy = SchoolCommunityPolicy.find_by!(school: school)
cohort = Cohort.find_by!(school_id: school.id, name: "Demo Cohort A")
students = User.where(first_name: %w[Wren Tamsin Bram Odette]).index_by { |user| user.first_name.downcase }
people = students.merge("admin1" => User.find_by!(email: "admin1@example.com"),
  "instructor1" => User.find_by!(email: "instructor1@example.com"))
wren = people.fetch("wren")
instructor = people.fetch("instructor1")
admin_context = SchoolContext.resolve(user: people.fetch("admin1"), selector: school.slug)
ActiveRecord::Base.transaction do
  # Provisioning accepts absolute HTTPS logos. The School model also accepts an
  # app-relative URL, so keep the supplied public bitmap entirely on loopback.
  school.update!(logo_url: DemoSchoolSeed.attributes.fetch(:logo_url), email_sender_name: "Actualize via Hafa Class")
  observer = User.create!(email: "observer1@example.com", clerk_id: "qa_demo_observer",
    first_name: "Observer", last_name: "1", role: :student, skip_legacy_csg_membership_on_create: true)
  people["observer1"] = observer
  SchoolMembership.create!(school: school, user: observer, role: :observer, state: :active)
  ClerkIdentity.create!(user: observer, issuer: "https://test.clerk.invalid", clerk_user_id: observer.clerk_id)
  # Scene 4.5: by default Observer 1 meets the "Student records access" gate (#498) on first sign-in.
  # up.sh --observer-accepted seeds the current acknowledgement so the scene opens on School overview.
  if ENV["JAY_OBSERVER_ACCEPTED"] == "1"
    ObserverAcknowledgement.create!(school: school, user: observer, version: ObserverAcknowledgement::VERSION,
      accepted_at: 1.day.ago)
  end
  clerk = JSON.parse(File.read(ENV.fetch("NATIVE_QA_STATE"))) if File.file?(ENV.fetch("NATIVE_QA_STATE"))
  people.each do |handle, user|
    if clerk
      account = clerk.fetch("users").fetch(handle)
      user.update!(clerk_id: account.fetch("id"), email: account.fetch("email"))
      user.clerk_identities.delete_all
      ClerkIdentity.create!(user: user, issuer: clerk.fetch("issuer"), clerk_user_id: user.clerk_id)
    end
    CommunityPolicyAcceptance.create!(school: school, user: user, version: policy.version, accepted_at: Time.current)
  end
  wren.update!(time_zone: "America/Los_Angeles", time_zone_source: "manual")

  # Keep four learners in the cohort. A staff invitation makes the pending
  # state visible in Team without sending mail or creating another learner.
  setting = SchoolSetting.find_by!(school_id: school.id)
  setting.update!(features: setting.features.merge("grade_progress_csv" => true))
  cohort.update!(settings: cohort.settings.deep_merge("features" => { "grade_progress_csv" => true }))
  SchoolDirectory.new(admin_context).invite(email: "instructor2@example.com", role: :instructor)

  lesson = Lesson.find_by!(title: "Lesson 2: Sort a seedling list")
  lesson.update!(video_layout: "steps")
  recording = lesson.content_blocks.recording.first!
  exercise = lesson.content_blocks.exercise.first!
  progress = Progress.find_by!(user: wren, content_block: recording)
  enrollment = progress.enrollment
  progress.destroy!
  clip_root = File.join(repo, ".qa-local")
  attach_clip = lambda do |block, name, seconds, **attributes|
    filename = "w4g-jay-#{name}.mp4"
    path = "content_videos/block_#{block.id}/#{Time.current.utc.strftime('%Y%m%d%H%M%S')}_#{SecureRandom.hex(4)}_#{filename}"
    block.update!(s3_video_key: path, s3_video_size: File.size(File.join(clip_root, filename)),
      s3_video_content_type: "video/mp4", s3_video_duration_seconds: seconds, **attributes)
    block
  end

  exercise.update!(position: 3)
  recording.update!(position: 2)
  intro = lesson.content_blocks.create!(block_type: :recording, title: "Load the seedling list", position: 1)
  attach_clip.call(intro, "load", 40)
  # Section 3 start (seconds), tunable with up.sh --section3-start so the stop lands on its narration word.
  section3 = Integer(ENV.fetch("JAY_SECTION3_START", "53"))
  attach_clip.call(recording, "sort", 60, title: "Walkthrough: sort and print", metadata: {
    video_segments: [
      { label: "Start the seedling list", start_seconds: 0, end_seconds: 20, required: true },
      { label: "Loop through the list", start_seconds: 20, end_seconds: section3, required: true },
      { label: "Sort and print the list", start_seconds: section3, end_seconds: 60, required: true }
    ]
  })
  extra = lesson.content_blocks.create!(block_type: :recording, title: "Sort by two fields", position: 4,
    metadata: { optional_extra: true })
  attach_clip.call(extra, "extra", 20)
  lesson.content_blocks.find_by!(position: 0).update!(body: <<~MARKDOWN)
    A fictional greenhouse keeps a list of seedling heights in centimeters.

    ### Step 1: Load the list

    Put the four sample heights into a list.

    <div data-lesson-video="#{intro.id}"></div>

    ### Step 2: Sort and print

    Sort from shortest to tallest, then print one height per line.

    ```ruby
    heights = [12, 7, 15, 9]
    sorted = heights.sort
    puts sorted
    # One height per line.
    ```

    <div data-lesson-video="#{recording.id}"></div>
  MARKDOWN
  Progress.create!(user: wren, enrollment: enrollment, content_block: intro, status: :completed, completed_at: 1.day.ago)
  source = LessonVideoSections.new(recording).sources.fetch("default")
  Progress.create!(user: wren, enrollment: enrollment, content_block: recording, status: :in_progress,
    video_duration: 60, video_last_position: section3, video_total_watched: section3,
    completed_video_sections: { source => ["0:20", "20:#{section3}"] })

  # Dec 3 (N-6): both open slots sit in the CURRENT course week (Week 5, the week of
  # Lesson 2), so My meetings shows one card. Course week 5 runs from today through
  # today + 6 (start_date = today - 28). Meetings cover five weeks, so no empty Week 6
  # card follows. Slots: Tue 10:00 and Thu 2:00 PM Central when both fit at least two
  # days out (past the 24-hour cutoff); otherwise the first two weekdays in that window.
  central = Time.find_zone!("America/Chicago")
  today = central.today
  cohort.update!(start_date: today - 28)
  config = cohort.private_meeting_config
  config.update!(weeks: 5)
  window = (today + 2..today + 6).to_a
  tuesday = window.find(&:tuesday?)
  days = if tuesday && window.include?(tuesday + 2)
    [ tuesday, tuesday + 2 ]
  else
    window.reject { |day| day.saturday? || day.sunday? }.first(2)
  end
  config.private_meeting_slots.order(:starts_at).zip(days.zip([ 10, 14 ])).each do |slot, (day, hour)|
    starts_at = central.local(day.year, day.month, day.day, hour)
    slot.update!(starts_at: starts_at, ends_at: starts_at + 30.minutes)
  end
  abort "Both meeting slots must fall in course week 5" unless config.private_meeting_slots.all? { |slot| config.week_for(slot.starts_at) == 5 }
  abort "Instructor 1 must use the class time zone" unless instructor.time_zone.nil?

  redo_submission = Submission.find_by!(user: wren, grade: :R)
  announcement = Announcement.find_by!(cohort: cohort, title: "Week 5 check-in")
  [
    [ :announcement, announcement, "Week 5 check-in", "/announcements", 1.hour.ago ],
    [ :redo, redo_submission, "Your seedling list needs another pass", "/lessons/#{lesson.id}#block-#{redo_submission.content_block_id}", 2.hours.ago ],
    [ :recording, recording, "Seedling walkthrough is ready", "/lessons/#{lesson.id}", 1.day.ago ]
  ].each do |type, source, title, path, at|
    wren.notifications.create!(school: school, actor: instructor, notifiable: source, notification_type: type,
      title: title, path: path, created_at: at)
  end

  # v3 (up.sh --live-cohort): the live Spring Cohort, Instructor 2 and its learners (live_cohort.rb).
  live = nil
  if ENV["JAY_LIVE_COHORT"] == "1"
    require_relative "live_cohort"
    live = JayLiveCohort.seed(school: school, policy: policy, self_paced: cohort, repo: repo)
    people.merge!(live[:personas])
    # v4 (up.sh --live-cohort --attendance): attendance taken through AttendanceSession (live_attendance.rb).
    if ENV["JAY_ATTENDANCE"] == "1"
      require_relative "live_attendance"
      live[:fixture].merge!(JayLiveAttendance.seed(school: school, cohort: Cohort.find(live[:fixture][:live_cohort]),
        instructor: live[:personas].fetch("instructor2"), learners: live[:personas].slice("mira", "jonah", "priya", "teo")))
    end
  end

  File.write(File.join(ENV.fetch("JAY_STATE"), "fixture.json"), JSON.pretty_generate({
    cohort: cohort.id, lesson: lesson.id, steps_videos: [intro.id, recording.id], recording: recording.id, extra: extra.id,
    exercise: redo_submission.content_block_id,
    personas: people.transform_values { |user| { id: user.id, email: user.email } }
  }.merge(live ? live[:fixture] : {})))
end
