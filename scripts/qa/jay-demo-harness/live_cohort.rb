# Jay demo v3 (up.sh --live-cohort): a second, live cohort in the same Actualize school.
# Loaded by seed.rb inside its transaction. Synthetic people (@example.com) and reserved-domain
# meeting links only. Returns the extra fixture.json fields and personas.
module JayLiveCohort
  ZOOM = "https://zoom.example.com/j/0000000000".freeze
  CLASS_CLIPS = { 1 => "week-1-class-variables.mp4", 2 => "week-2-class-loops.mp4", 3 => "week-3-class-arrays.mp4" }.freeze
  CLASS_SECONDS = 180

  def self.seed(school:, policy:, self_paced:, repo:)
    central = Time.find_zone!("America/Chicago")
    today = central.today
    at = ->(day, hour, minute = 0) { central.local(day.year, day.month, day.day, hour, minute) }
    terms = { community_terms_accepted_at: Time.current, community_terms_version: CommunityPolicy::VERSION,
              last_sign_in_at: 1.day.ago, last_seen_at: Time.current }
    person = lambda do |email, first, last, role, handle|
      user = User.find_by(email: email) || User.new(email: email, skip_legacy_csg_membership_on_create: true)
      user.update!(clerk_id: "qa_demo_#{handle}", first_name: first, last_name: last, role: role, **terms)
      user.clerk_identities.delete_all
      ClerkIdentity.create!(user: user, issuer: "https://test.clerk.invalid", clerk_user_id: user.clerk_id)
      school.school_memberships.find_or_initialize_by(user: user).update!(role: role, state: :active)
      CommunityPolicyAcceptance.find_or_create_by!(school: school, user: user, version: policy.version) { |row| row.accepted_at = Time.current }
      user
    end
    # seed.rb leaves a pending Team invitation for instructor2@example.com; here that person has joined.
    instructor = person.call("instructor2@example.com", "Instructor", "2", :instructor, "instructor2")
    learners = %w[Mira Jonah Priya Teo].to_h do |name|
      user = person.call("#{name.downcase}@example.com", name, nil, :student, name.downcase)
      user.update!(time_zone: "America/Chicago", time_zone_source: "manual")
      [ name.downcase, user ]
    end
    mira, jonah, priya, teo = learners.values_at("mira", "jonah", "priya", "teo")

    # Weeks 1–3 so far; week 3 (Arrays) is the current week. Class nights are Tuesday and Thursday.
    week1 = today.beginning_of_week(:monday) - 14
    curriculum = Curriculum.create!(name: "Fictional Programming Basics", status: :active, grading_scale: "pass_redo", school_id: school.id)
    topics = { 1 => "Variables", 2 => "Loops", 3 => "Arrays", 4 => "Functions" }
    lessons = topics.to_h do |week, topic|
      mod = curriculum.modules.create!(name: "Week #{week}: #{topic}", position: week - 1, day_offset: (week - 1) * 7,
        module_type: :live_class, schedule_days: "weekdays")
      lesson = mod.lessons.create!(title: topic, position: 0, release_day: 1, required: true)
      lesson.content_blocks.create!(block_type: :text, position: 0, title: "Read",
        body: "# #{topic}\nA short fictional reading for week #{week}. Bring questions to Tuesday's class.")
      [ week, lesson ]
    end
    practice = lessons[2].content_blocks.create!(block_type: :exercise, position: 1, title: "Loop practice",
      submission_type: :repo_url_submission, body: "Print each number in a fictional list on its own line. Submit a link to your project.")
    lessons[1].content_blocks.create!(block_type: :exercise, position: 1, title: "Name a variable", submission_type: :manual_complete)

    # The Arrays lesson's own video: the class clip, in three timed sections (Live coding is Core).
    clip_root = File.join(repo, ".qa-local")
    arrays_video = lessons[3].content_blocks.create!(block_type: :recording, position: 1, title: "Week 3 class: Arrays")
    arrays_video.update!(
      s3_video_key: "content_videos/block_#{arrays_video.id}/#{Time.current.utc.strftime('%Y%m%d%H%M%S')}_#{SecureRandom.hex(4)}_#{CLASS_CLIPS[3]}",
      s3_video_size: File.size(File.join(clip_root, CLASS_CLIPS[3])), s3_video_content_type: "video/mp4",
      s3_video_duration_seconds: CLASS_SECONDS, metadata: { video_segments: [
        { label: "Recap", start_seconds: 0, end_seconds: 40, required: false },
        { label: "Live coding", start_seconds: 40, end_seconds: 130, required: true },
        { label: "Q&A", start_seconds: 130, end_seconds: 180, required: false }
      ] })

    cohort = Cohort.create!(name: "Spring Cohort", curriculum: curriculum, start_date: week1, status: :active, cohort_type: :bootcamp,
      course_delivery: "program", requires_github: false, school_id: school.id,
      settings: { "features" => { "student_experience_v2" => true, "office_hours" => true, "recordings" => true,
                                  "class_channels" => true, "announcements" => true, "private_meetings" => false,
                                  "github_sync" => false, "knowledge_checks" => false, "grade_progress_csv" => true } })
    cohort.instructors << instructor
    cohort.update!(support_instructor: instructor)
    # Admin 1 has let Instructor 2 edit this cohort's lessons, so the recording sections open in the editor (scene 3.2).
    CohortInstructorAssignment.find_by!(cohort: cohort, user: instructor)
      .set_lesson_editing!(true, by: User.find_by!(email: "admin1@example.com"))

    enrollments = learners.transform_values do |user|
      enrollment = Enrollment.create!(user: user, cohort: cohort, status: :active)
      enrollment.assign_cohort_content_defaults!
      enrollment.update_columns(joined_at: 16.days.ago, first_opened_at: 16.days.ago)
      enrollment
    end
    # Mira, Jonah and Priya are current through week 2; Teo hasn't opened week 1 or 2, so he is two weeks behind.
    done = lessons.values_at(1, 2).flat_map { |lesson| lesson.content_blocks.where.not(block_type: :exercise).to_a } +
      lessons[1].content_blocks.where(block_type: :exercise).to_a
    %w[mira jonah priya].each do |key|
      done.each do |block|
        Progress.create!(user: learners[key], enrollment: enrollments[key], content_block: block, status: :completed, completed_at: 5.days.ago)
      end
    end
    { "mira" => [ :P, 6 ], "jonah" => [ :P, 7 ], "priya" => [ nil, 1 ] }.each do |key, (grade, days)|
      graded = grade ? { grade: grade, graded_by_id: instructor.id, graded_at: (days - 2).days.ago, feedback: "Clear output, one number per line." } : {}
      Submission.create!(user: learners[key], enrollment: enrollments[key], content_block: practice, submission_type: :repo_url_submission,
        repo_url: "https://git.example.com/#{key}/loop-practice", created_at: days.days.ago, **graded)
    end

    # Live classes, Tuesday and Thursday 6–8 PM Central, weekly from week 1. Zoom stays outside: a reserved-domain link.
    [ [ "Tuesday live class", 1 ], [ "Thursday live class", 3 ] ].each do |title, offset|
      day = week1 + offset
      cohort.office_hours.create!(title: title, starts_at: at.call(day, 18), ends_at: at.call(day, 20), recurrence: :weekly,
        event_kind: :live_class, meeting_url: ZOOM, timezone: "America/Chicago", created_by: instructor,
        description: "Live class on Zoom. Bring your questions.")
    end

    # Past class recordings for weeks 1 and 2, each linked to its lesson. Week 3 is posted on camera (scene 3.2).
    recordings = { 1 => "Variables", 2 => "Loops" }.to_h do |week, topic|
      class_night = week1 + (week - 1) * 7 + 3
      recording = cohort.recordings.create!(title: "Week #{week} class: #{topic}", description: "Thursday's live class.",
        source_kind: "uploaded", status: :published, position: week,
        s3_key: "recordings/cohort_#{cohort.id}/#{at.call(class_night, 21).utc.strftime('%Y%m%d%H%M%S')}_#{SecureRandom.hex(4)}_#{CLASS_CLIPS[week]}",
        content_type: "video/mp4", file_size: File.size(File.join(clip_root, CLASS_CLIPS[week])), duration_seconds: CLASS_SECONDS,
        uploaded_by: instructor, recorded_date: at.call(class_night, 12))
      recording.update_column(:published_at, at.call(class_night, 21))
      recording.lesson_recordings.create!(lesson: lessons[week], school_id: school.id, cohort_id: cohort.id, curriculum_id: curriculum.id, position: 0)
      [ week, recording ]
    end
    # Watch progress on Week 2: Mira resumes at 60%, Jonah finished, Priya started, Teo hasn't watched.
    { mira: 108, jonah: 180, priya: 36 }.each do |key, seconds|
      WatchProgress.create!(user: learners[key.to_s], recording: recordings[2], duration_seconds: CLASS_SECONDS,
        total_watched_seconds: seconds, last_position_seconds: seconds, last_watched_at: 1.day.ago)
    end
    { mira: 180, jonah: 180, priya: 180, teo: 54 }.each do |key, seconds|
      WatchProgress.create!(user: learners[key.to_s], recording: recordings[1], duration_seconds: CLASS_SECONDS,
        total_watched_seconds: seconds, last_position_seconds: seconds, last_watched_at: 8.days.ago)
    end

    # The cohort's channel, a DM with Instructor 2, and announcements (one pinned) with Mira's notification.
    workspace = Workspace.find_or_create_for_cohort!(cohort)
    channel = workspace.channels.order(:position).first || cohort.channels.create!(name: "Spring Cohort", workspace: workspace)
    channel.update!(name: "Spring Cohort", description: "Questions and help between classes.")
    [
      [ priya, 2, 19, 40, "In the loops exercise, should the numbers print on one line or one per line?" ],
      [ instructor, 2, 19, 52, "One per line. `puts` inside the loop does that for you." ],
      [ jonah, 2, 20, 5, "If anyone missed the end of class, the [Loops lesson](/lessons/#{lessons[2].id}) has the recording." ],
      [ teo, 1, 17, 10, "Is Thursday's class still at six?" ],
      [ instructor, 1, 17, 22, "Yes, six to eight Central, same Zoom link as always." ]
    ].each do |author, days_ago, hour, minute, body|
      created = at.call(today - days_ago, hour, minute)
      Message.create!(channel: channel, school_id: school.id, author: author, body: body, created_at: created, updated_at: created)
    end
    dm = DirectConversation.find_or_create_for!(workspace: workspace, users: [ mira, instructor ])
    [ [ mira, 1, 19, 45, "I'll be about ten minutes late to Thursday's class. Should I catch up from the recording?" ],
      [ instructor, 1, 20, 3, "No problem. Join when you can, and the recording will be under Recordings after class." ] ].each do |author, days_ago, hour, minute, body|
      created = at.call(today - days_ago, hour, minute)
      Message.create!(direct_conversation: dm, school_id: school.id, author: author, body: body, created_at: created, updated_at: created)
    end
    friday = today + ((5 - today.wday) % 7)
    welcome = Announcement.create!(cohort: cohort, school_id: school.id, author: instructor, title: "Welcome to week 3", audience: :cohort,
      status: :published, published_at: [ at.call(today.beginning_of_week(:monday), 9), 1.day.ago ].min,
      body: "This week is arrays: making a list, reading from it and looping over it.")
    pinned = Announcement.create!(cohort: cohort, school_id: school.id, author: instructor, title: "Project 1 due Friday", audience: :cohort,
      status: :published, pinned: true, published_at: at.call(today - 1, 16),
      body: "Project 1 is due #{friday.strftime('%A, %B %-d')} at 11:59 PM Central. Bring questions to Thursday's class.")
    mira.notifications.create!(school: school, actor: instructor, notifiable: pinned, notification_type: :announcement,
      title: "Project 1 due Friday", path: "/announcements", created_at: at.call(today - 1, 16))

    # Self-paced cohort: Odette chose a pace and missed her first milestone, so the CSV shows a learner behind there too.
    odette = User.find_by!(first_name: "Odette")
    enrollment = Enrollment.find_by!(user: odette, cohort: self_paced)
    week5 = Lesson.where(title: [ "Lesson 1: Read a seedling list", "Lesson 3: Print the sorted list" ]).pluck(:id)
    enrollment.create_learning_plan!(title: "Odette's pace", active: true, source: "learner_pace", pace_weeks: 8,
      target_date: today + 30, milestones: [ { "title" => "Week 5 lessons", "due_on" => (today - 3).iso8601, "lesson_ids" => week5 } ])

    {
      fixture: { live_cohort: cohort.id, live_lessons: lessons.transform_values(&:id), live_recordings: recordings.transform_values(&:id),
                 arrays_video: arrays_video.id, live_channel: channel.id, live_dm: dm.id, live_pinned: pinned.id, live_welcome: welcome.id,
                 class_clip: File.join(clip_root, CLASS_CLIPS[3]),
                 # Scene 3.2 picks this name (the same file on the case-insensitive disk), so the draft's
                 # default title reads "Week 3 class Arrays" without retyping it on camera.
                 upload_clip: File.join(clip_root, "Week-3-class-Arrays.mp4") },
      personas: learners.merge("instructor2" => instructor)
    }
  end
end
