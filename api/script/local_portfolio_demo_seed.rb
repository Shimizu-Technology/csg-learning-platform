# frozen_string_literal: true

# Use a dedicated, empty loopback PostgreSQL database. See api/README.md.
abort "This seed requires Rails test mode outside staging." unless Rails.env.test? && ENV["DEPLOYMENT_ENV"].blank?

database = ActiveRecord::Base.connection_db_config
allowed_hosts = [ "127.0.0.1", "::1", "localhost" ]
db_host = database.configuration_hash[:host].to_s
unless ENV["DATABASE_URL"].present? &&
       database.database.match?(/\Acsg_learn_portfolio_demo_[a-z0-9_]+\z/) &&
       (db_host.empty? || allowed_hosts.include?(db_host))
  abort "Set DATABASE_URL to a loopback PostgreSQL database named csg_learn_portfolio_demo_<suffix>."
end

guam = ActiveSupport::TimeZone["Pacific/Guam"]
today = guam.today
test_issuer = "https://test.clerk.invalid"

ApplicationRecord.transaction do
  ActiveRecord::Base.connection.execute("LOCK TABLE users IN SHARE ROW EXCLUSIVE MODE")
  if [ User, Curriculum, Cohort, Submission, Announcement ].any?(&:exists?)
    abort "This seed requires a fresh schema with no application data."
  end

  SchoolSetting.current.update!(
    features: {
      "student_experience_v2" => true,
      "knowledge_checks" => true,
      "learning_plans" => true,
      "certificates" => true
    },
    public_catalog_mode: "automatic",
    review_response_time: "Within 1 business day"
  )

  make_user = lambda do |first_name, last_name, role:, handle:|
    slug = "#{first_name.downcase}.#{last_name.downcase}"
    clerk_id = "portfolio_demo_#{first_name.downcase}_#{last_name.downcase}"
    user = User.create!(
      first_name: first_name,
      last_name: last_name,
      email: "#{slug}@csg.example.test",
      clerk_id: clerk_id,
      handle: handle,
      role: role,
      invite_delivery_status: "accepted",
      community_terms_accepted_at: 3.weeks.ago,
      community_terms_version: CommunityPolicy::VERSION,
      last_sign_in_at: 2.hours.ago,
      last_seen_at: 15.minutes.ago
    )
    ClerkIdentity.create!(
      user: user,
      issuer: test_issuer,
      clerk_user_id: clerk_id,
      last_seen_at: Time.current
    )
    user
  end

  admin = make_user.call("Devon", "Perez", role: :admin, handle: "devon_perez")
  instructor = make_user.call("Elena", "Cruz", role: :instructor, handle: "elena_cruz")

  maya = make_user.call("Maya", "Santos", role: :student, handle: "maya_santos")
  noah = make_user.call("Noah", "Camacho", role: :student, handle: "noah_camacho")
  tasi = make_user.call("Tasi", "Meno", role: :student, handle: "tasi_meno")
  koa = make_user.call("Koa", "Reyes", role: :student, handle: "koa_reyes")
  lina = make_user.call("Lina", "Guerrero", role: :student, handle: "lina_guerrero")
  students = [ maya, noah, tasi, koa, lina ]

  curriculum = Curriculum.create!(
    name: "Python & Full-Stack Foundations (Demo)",
    description: "Hands-on introduction to Python, REST APIs, databases, and React interfaces built for Guam learners.",
    status: :active,
    total_weeks: 12,
    grading_scale: "letter_abc_redo"
  )

  mod_python = curriculum.modules.create!(
    name: "Python Fundamentals",
    description: "Write clean scripts using variables, lists, loops, functions, and dictionaries.",
    module_type: :prework,
    position: 0,
    day_offset: 0,
    total_days: 10
  )

  mod_apis = curriculum.modules.create!(
    name: "Web APIs & Databases",
    description: "Design REST endpoints, validate payloads, and store structured data in PostgreSQL.",
    module_type: :live_class,
    position: 1,
    day_offset: 7,
    total_days: 14
  )

  mod_react = curriculum.modules.create!(
    name: "React Interfaces & Capstone",
    description: "Build accessible web interfaces connected to your API and ship a Guam capstone project.",
    module_type: :capstone,
    position: 2,
    day_offset: 21,
    total_days: 14
  )

  # Module 1 lessons
  l1 = mod_python.lessons.create!(
    title: "Variables, Strings, and User Input",
    lesson_type: :reading,
    position: 0,
    release_day: 0,
    required: true,
    requires_submission: false,
    published: true
  )
  l1_b1 = l1.content_blocks.create!(
    block_type: :text,
    position: 0,
    title: "Lesson Overview",
    body: <<~MD
      ## Why variables matter

      Every Python program keeps track of values using descriptive names. Start with clear, lowercase `snake_case` names so teammates can read your code at a glance.

      ```python
      village = "Tumon"
      temp_f = 84
      print(f"Hafa adai from {village}! Current water temp: {temp_f}F")
      ```

      ### Quick checklist
      - Use descriptive variable names (`water_temp_f` instead of `x`)
      - Combine values cleanly with f-strings
      - Test your script in Hafa Code before moving on
    MD
  )

  l2 = mod_python.lessons.create!(
    title: "Lists, Loops, and Guam Weather Data",
    lesson_type: :exercise,
    position: 1,
    release_day: 1,
    required: true,
    requires_submission: true,
    published: true
  )
  l2_b1 = l2.content_blocks.create!(
    block_type: :text,
    position: 0,
    title: "Looping over structured data",
    body: <<~MD
      ## Summarizing daily readings

      When data arrives as a list of records, a `for` loop lets you compute totals, averages, and readable console tables without repeating yourself.

      ```python
      readings = [
          {"beach": "Tumon Bay", "temp_f": 84, "surf": "Calm"},
          {"beach": "Ypao Beach", "temp_f": 83, "surf": "Light breeze"},
      ]

      for spot in readings:
          print(f"{spot['beach']}: {spot['temp_f']}F ({spot['surf']})")
      ```
    MD
  )
  l2_ex = l2.content_blocks.create!(
    block_type: :exercise,
    position: 1,
    title: "Build a Guam Beach Conditions Report",
    submission_type: :text_submission,
    body: <<~MD
      Write a Python function `format_report(entries)` that prints each beach name, water temperature in Fahrenheit, and surf note, then prints the average water temperature rounded to one decimal place.

      **Submit:** Paste your working Python script and a short note describing one edge case you checked.
    MD
  )

  l3 = mod_python.lessons.create!(
    title: "Functions and Dictionaries",
    lesson_type: :exercise,
    position: 2,
    release_day: 2,
    required: true,
    requires_submission: true,
    published: true
  )
  l3_ex = l3.content_blocks.create!(
    block_type: :exercise,
    position: 0,
    title: "Village Directory Lookup",
    submission_type: :text_submission,
    body: <<~MD
      Create a dictionary mapping Guam villages to their region (`North`, `Central`, or `South`) and write a `lookup_region(village)` helper that handles mixed capitalization cleanly.
    MD
  )

  # Module 2 lessons
  l4 = mod_apis.lessons.create!(
    title: "Building a REST Endpoint",
    lesson_type: :exercise,
    position: 0,
    release_day: 0,
    required: true,
    requires_submission: true,
    published: true
  )
  l4_b1 = l4.content_blocks.create!(
    block_type: :text,
    position: 0,
    title: "Designing predictable JSON responses",
    body: <<~MD
      ## Returning clean status codes and payloads

      A dependable API gives frontend screens the exact fields they need and returns clear HTTP status codes when validation fails.

      ```ruby
      class Api::V1::EventsController < ApplicationController
        def create
          event = Event.new(event_params)
          if event.save
            render json: { event: serialize(event) }, status: :created
          else
            render json: { errors: event.errors.full_messages },
                   status: :unprocessable_entity
          end
        end
      end
      ```

      ### What instructors check
      1. Valid requests return `201 Created` with the saved record.
      2. Missing required fields return `422 Unprocessable Entity` with helpful error messages.
      3. Strong parameters prevent unpermitted attributes from being written.
    MD
  )
  l4_ex = l4.content_blocks.create!(
    block_type: :exercise,
    position: 1,
    title: "Implement POST /api/v1/workshops",
    submission_type: :text_submission,
    body: <<~MD
      Build a `POST /api/v1/workshops` endpoint that validates `title`, `starts_at`, and `seat_limit > 0`, returning `201` on success and `422` with clear validation errors on invalid input.

      **Submit:** Paste your controller action, model validations, and sample request/response output.
    MD
  )

  l5 = mod_apis.lessons.create!(
    title: "Validating Data and Handling Errors",
    lesson_type: :exercise,
    position: 1,
    release_day: 2,
    required: true,
    requires_submission: true,
    published: true
  )
  l5_ex = l5.content_blocks.create!(
    block_type: :exercise,
    position: 0,
    title: "Add Model & Request Specs for Invalid Payloads",
    submission_type: :text_submission,
    body: <<~MD
      Write automated tests covering a missing title, a negative seat limit, and a duplicate workshop slug. Confirm all tests pass locally.
    MD
  )

  l6 = mod_apis.lessons.create!(
    title: "Deploying Your First API",
    lesson_type: :project,
    position: 2,
    release_day: 4,
    required: true,
    requires_submission: true,
    published: true
  )
  l6.content_blocks.create!(
    block_type: :text,
    position: 0,
    title: "Release Checklist",
    body: "Verify `/up` returns `200`, migrations run cleanly, and environment secrets stay out of Git."
  )

  # Module 3 lessons
  l7 = mod_react.lessons.create!(
    title: "Components, State, and Fetching Data",
    lesson_type: :reading,
    position: 0,
    release_day: 0,
    required: true,
    requires_submission: false,
    published: true
  )
  l7.content_blocks.create!(
    block_type: :text,
    position: 0,
    title: "Loading, empty, and error states",
    body: "Every data-driven screen handles four states cleanly: loading, populated, empty, and recoverable error."
  )

  l8 = mod_react.lessons.create!(
    title: "Capstone Project Pitch",
    lesson_type: :checkpoint,
    position: 1,
    release_day: 3,
    required: true,
    requires_submission: true,
    published: true
  )
  l8.content_blocks.create!(
    block_type: :checkpoint,
    position: 0,
    title: "Submit Your Capstone One-Pager",
    submission_type: :text_submission,
    body: "Describe the real problem your Guam capstone solves, the primary user journey, and your v1 milestone."
  )

  cohort = Cohort.create!(
    name: "Spring 2027 Cohort (Demo)",
    curriculum: curriculum,
    cohort_type: :bootcamp,
    status: :active,
    start_date: today - 14.days,
    end_date: today + 70.days,
    requires_github: false
  )

  CohortInstructorAssignment.create!(
    cohort: cohort,
    user: instructor,
    can_edit_lessons: true,
    edit_granted_by: admin,
    edit_granted_at: 2.weeks.ago
  )

  all_modules = [ mod_python, mod_apis, mod_react ]
  all_lessons = [ l1, l2, l3, l4, l5, l6, l7, l8 ]

  enrollments = students.index_with do |student|
    enrollment = Enrollment.create!(
      user: student,
      cohort: cohort,
      status: :active,
      enrolled_at: 2.weeks.ago,
      joined_at: 2.weeks.ago,
      first_opened_at: 13.days.ago,
      start_here_dismissed_at: 13.days.ago
    )

    all_modules.each do |mod|
      ModuleAssignment.create!(enrollment: enrollment, curriculum_module: mod, unlocked: true)
    end
    all_lessons.each do |lesson|
      LessonAssignment.create!(enrollment: enrollment, lesson: lesson, unlocked: true)
    end

    enrollment
  end

  # Maya Santos (featured student): completed Module 1, actively working through Module 2
  [ l1_b1, l2_b1, l2_ex, l3_ex, l4_b1 ].each_with_index do |block, idx|
    Progress.create!(
      user: maya,
      enrollment: enrollments[maya],
      content_block: block,
      status: :completed,
      completed_at: (10 - idx).days.ago
    )
  end
  Progress.create!(
    user: maya,
    enrollment: enrollments[maya],
    content_block: l4_ex,
    status: :in_progress
  )

  # Other students' progress
  [ noah, tasi, koa, lina ].each do |student|
    [ l1_b1, l2_b1, l2_ex, l3_ex, l4_b1 ].each do |block|
      Progress.create!(
        user: student,
        enrollment: enrollments[student],
        content_block: block,
        status: :completed,
        completed_at: 5.days.ago
      )
    end
  end

  # Graded submissions (clean history with instructor feedback)
  Submission.create!(
    user: maya,
    enrollment: enrollments[maya],
    content_block: l2_ex,
    submission_type: :text_submission,
    text: <<~PY,
      def format_report(entries):
          for name, temp_f, surf in entries:
              print(f"{name:<16} {temp_f}F | {surf}")
          avg = sum(t for _, t, _ in entries) / len(entries)
          print(f"Average water temp: {avg:.1f}F")
    PY
    notes: "Tested with an empty list guard and verified rounding to 1 decimal place.",
    grade: :A,
    feedback: "Super clean formatting and thoughtful empty-list guard, Maya. Ready for Functions & Dictionaries.",
    grader: instructor,
    graded_at: 4.days.ago
  )

  Submission.create!(
    user: maya,
    enrollment: enrollments[maya],
    content_block: l3_ex,
    submission_type: :text_submission,
    text: <<~PY,
      VILLAGES = {"tumon": "Central", "dededo": "North", "inarajan": "South"}
      def lookup_region(name):
          return VILLAGES.get(name.strip().lower(), "Unknown village")
    PY
    notes: "Normalized whitespace and case before lookup.",
    grade: :A,
    feedback: "Nice defensive `.strip().lower()` normalization and clear fallback value.",
    grader: instructor,
    graded_at: 2.days.ago
  )

  Submission.create!(
    user: koa,
    enrollment: enrollments[koa],
    content_block: l3_ex,
    submission_type: :text_submission,
    text: "VILLAGES = {'Tumon': 'Central', 'Yigo': 'North'}\nprint(VILLAGES['Tumon'])",
    notes: "Initial dictionary draft.",
    grade: :R,
    feedback: "Good start, Koa! Please wrap this in `lookup_region(village)` and handle lowercase or extra spaces so `'  tumon '` still matches.",
    grader: instructor,
    graded_at: 1.day.ago
  )

  Submission.create!(
    user: lina,
    enrollment: enrollments[lina],
    content_block: l2_ex,
    submission_type: :text_submission,
    text: "for b in beaches:\n    print(b['name'], b['temp_f'])",
    notes: "Completed beach summary loop.",
    grade: :B,
    feedback: "Works cleanly! Try adding column alignment (`<16`) and the average temperature summary line.",
    grader: instructor,
    graded_at: 3.days.ago
  )

  # Pending submissions in Instructor Grading Queue
  Submission.create!(
    user: maya,
    enrollment: enrollments[maya],
    content_block: l4_ex,
    submission_type: :text_submission,
    text: <<~RUBY,
      class Api::V1::WorkshopsController < ApplicationController
        def create
          workshop = Workshop.new(workshop_params)
          if workshop.save
            render json: { workshop: WorkshopSerializer.new(workshop) }, status: :created
          else
            render json: { errors: workshop.errors.full_messages }, status: :unprocessable_entity
          end
        end

        private

        def workshop_params
          params.require(:workshop).permit(:title, :starts_at, :seat_limit)
        end
      end
    RUBY
    notes: "Verified 201 Created with valid JSON and 422 Unprocessable Entity when seat_limit is 0.",
    created_at: 3.hours.ago
  )

  Submission.create!(
    user: noah,
    enrollment: enrollments[noah],
    content_block: l4_ex,
    submission_type: :text_submission,
    text: <<~RUBY,
      def create
        workshop = Workshop.new(params.require(:workshop).permit(:title, :starts_at, :seat_limit))
        return render json: { errors: workshop.errors.full_messages }, status: :unprocessable_entity unless workshop.save

        render json: { id: workshop.id, title: workshop.title, seat_limit: workshop.seat_limit }, status: :created
      end
    RUBY
    notes: "Added numericality check `greater_than: 0` on Workshop model and tested with curl.",
    created_at: 5.hours.ago
  )

  Submission.create!(
    user: tasi,
    enrollment: enrollments[tasi],
    content_block: l4_ex,
    submission_type: :text_submission,
    text: <<~RUBY,
      class Workshop < ApplicationRecord
        validates :title, :starts_at, presence: true
        validates :seat_limit, numericality: { only_integer: true, greater_than: 0 }
      end
    RUBY
    notes: "Tested both valid and invalid payloads locally; question on whether starts_at should reject past dates.",
    created_at: 7.hours.ago
  )

  Submission.create!(
    user: lina,
    enrollment: enrollments[lina],
    content_block: l5_ex,
    submission_type: :text_submission,
    text: <<~RUBY,
      test "rejects workshop with zero seats" do
        post api_v1_workshops_url, params: { workshop: { title: "Intro to APIs", starts_at: 1.week.from_now, seat_limit: 0 } }
        assert_response :unprocessable_entity
      end
    RUBY
    notes: "All 4 controller validation tests green in Minitest.",
    created_at: 9.hours.ago
  )

  Announcement.create!(
    cohort: cohort,
    author: instructor,
    audience: :cohort,
    status: :published,
    title: "Week 3 Office Hours & REST API Check-in",
    body: <<~MD
      Hafa adai, cohort! Bring your `POST /api/v1/workshops` endpoint to Tuesday office hours at 6:00 PM ChST. We will walk through status codes, strong parameters, and quick debugging patterns together.
    MD
  )

  puts "Seeded CSG Learn portfolio demo database (#{database.database}):"
  puts "  Admin:      id=#{admin.id} (#{admin.full_name}, #{admin.email})"
  puts "  Instructor: id=#{instructor.id} (#{instructor.full_name}, #{instructor.email})"
  puts "  Student:    id=#{maya.id} (#{maya.full_name}, #{maya.email})"
  puts "  Featured lesson: id=#{l4.id} (#{l4.title})"
  puts "  Cohort:     id=#{cohort.id} (#{cohort.name}, #{students.size} students)"
  puts "  Submissions: #{Submission.count} total (#{Submission.where(grade: nil).count} pending review)"
end
