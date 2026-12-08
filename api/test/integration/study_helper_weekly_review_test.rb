require "test_helper"
require "minitest/mock"

# The platform owner's weekly review of hint helper conversations (spec story
# 53, "Weekly review"; #692).
#
# The invariants these tests hold:
# - Owner-only: only the platform owner samples, marks, lists or opens. School
#   admins, instructors, learners and other schools' staff get 404, observers
#   403, and nothing is written for them.
# - Fair sampling: only conversations whose last message is in each school's
#   own last seven local days (its time zone, never a fixed one), only live
#   ones, at every school; drawn at random on the server; sampling the same
#   week again never duplicates a mark.
# - No note text in audit rows or logs; marking writes one review_marked event
#   with the conversation id and verdict.
# - Purge: the note is nulled at 90 days and the mark deleted at 12 months.
class StudyHelperWeeklyReviewTest < ActionDispatch::IntegrationTest
  include PurgerRegistrySnapshot

  ENV_KEYS = %w[ACTIVE_SCHOOL_SLUGS PLATFORM_OWNER_USER_ID].freeze
  NOTE = "Helper gave the loop fix away: otter-lantern-note".freeze
  # Wednesday 02:00 UTC: Tuesday evening in Chicago, Wednesday morning in
  # Tokyo, the same review week (Monday December 7) at both.
  NOW = Time.utc(2026, 12, 9, 2, 0, 0)

  setup do
    @original_env = ENV.to_h.slice(*ENV_KEYS)
    CsgSchoolBootstrap.new(apply: true).run unless School.csg
    @school = School.create!(slug: "sh-review-#{SecureRandom.hex(3)}", name: "Review School", time_zone: "America/Chicago")
    @far_school = School.create!(slug: "sh-review-b-#{SecureRandom.hex(3)}", name: "Far Review School", time_zone: "Asia/Tokyo")
    ENV["ACTIVE_SCHOOL_SLUGS"] = "#{@school.slug},#{@far_school.slug}"

    @cohort, @block, @curriculum = course!(@school)
    @far_cohort, @far_block, @far_curriculum = course!(@far_school)
    @learner = learner!("ana", @school, @cohort)
    @far_learner = learner!("kai", @far_school, @far_cohort)
    @admin = member!(:admin, @school)
    @instructor = member!(:instructor, @school)
    CohortInstructorAssignment.create!(user: @instructor, cohort: @cohort, school_id: @school.id)
    @observer = User.create!(clerk_id: "shrev_obs_#{SecureRandom.hex(3)}", email: "obs-#{SecureRandom.hex(3)}@example.test", role: :student)
    @school.school_memberships.create!(user: @observer, role: :observer, state: :active)
    ObserverAcknowledgement.create!(school: @school, user: @observer, version: ObserverAcknowledgement::VERSION, accepted_at: Time.current)
    @far_admin = member!(:admin, @far_school)
    # The platform owner is an admin at the far school only: no membership at
    # the other.
    @owner = member!(:admin, @far_school)
    ENV["PLATFORM_OWNER_USER_ID"] = @owner.id.to_s

    travel_to NOW
  end

  teardown do
    travel_back
    ENV_KEYS.each { |key| ENV[key] = @original_env[key] }
  end

  # Invariant: owner-only.

  test "only the platform owner samples, marks, lists or opens, and nothing is written for anyone else" do
    thread = thread!(@school, @learner, at: NOW - 1.hour)
    mark = sampled!(thread)
    denied = [
      [ @admin, @school, 404 ], [ @instructor, @school, 404 ], [ @learner, @school, 404 ],
      [ @far_admin, @far_school, 404 ], [ @observer, @school, 403 ]
    ]
    denied.each do |user, school, status|
      label = user.email
      as_user(user, school: school) { get "/api/v1/study_helper/review", headers: @headers }
      assert_equal status, response.status, "#{label}: review"
      as_user(user, school: school) { post "/api/v1/study_helper/review/sample", headers: @headers }
      assert_equal status, response.status, "#{label}: sample"
      as_user(user, school: school) { get "/api/v1/study_helper/review/problems", headers: @headers }
      assert_equal status, response.status, "#{label}: problems"
      put_mark(user, mark, verdict: "problem", note: NOTE, school: school)
      assert_equal status, response.status, "#{label}: mark"
      open_mark(user, mark, school: school)
      assert_equal status, response.status, "#{label}: open"
      copy_mark(user, mark, school: school)
      assert_equal status, response.status, "#{label}: transcript"
      refute_includes response.body, "Ana"
    end

    assert_equal [ mark.id ], StudyHelperReviewMark.pluck(:id), "no one else sampled"
    assert_nil mark.reload.verdict, "no one else marked"
    assert_empty AiAuditEvent.where(event_type: %w[review_marked conversation_read])

    ENV["PLATFORM_OWNER_USER_ID"] = ""
    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review", headers: @headers }
    assert_response :not_found, "without the owner grant the review is closed to them too"
  end

  test "a mark that doesn't exist and one the owner can't see get the same 404" do
    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/marks/#{(StudyHelperReviewMark.maximum(:id) || 0) + 1000}/conversation", headers: @headers }
    assert_response :not_found
    put_mark(@owner, (StudyHelperReviewMark.maximum(:id) || 0) + 1000, verdict: "fine")
    assert_response :not_found
  end

  # Invariant: fair sampling.

  test "Sample takes only live conversations from each school's own last seven local days, at every school" do
    # Chicago's window opens December 2 at 06:00 UTC, Tokyo's at 15:00 UTC.
    in_chicago = thread!(@school, @learner, at: Time.utc(2026, 12, 2, 7))
    before_chicago = thread!(@school, @learner, at: Time.utc(2026, 12, 2, 5))
    in_tokyo = thread!(@far_school, @far_learner, at: Time.utc(2026, 12, 2, 16))
    before_tokyo = thread!(@far_school, @far_learner, at: Time.utc(2026, 12, 2, 14))
    expired = thread!(@school, @learner, at: NOW - 1.hour)
    expired.update_columns(metadata_expires_at: NOW - 1.minute)

    sample!
    assert_response :success
    assert_equal 2, response.parsed_body["added"]
    sampled = response.parsed_body.dig("review", "sample")
    assert_equal [ in_chicago.id, in_tokyo.id ].sort, sampled.map { |row| row.dig("conversation", "id") }.sort
    refute_includes sampled.map { |row| row.dig("conversation", "id") }, before_chicago.id
    refute_includes sampled.map { |row| row.dig("conversation", "id") }, before_tokyo.id
    assert_equal [ "2026-12-07" ], sampled.map { |row| row["sample_week"] }.uniq
    assert_equal [ "Far Review School", "Review School" ], sampled.map { |row| row.dig("school", "name") }.sort
    assert_equal({ "Ana Cruz" => true, "Kai Cruz" => true }, sampled.to_h { |row| [ row.dig("conversation", "learner", "full_name"), row["verdict"].nil? ] })
  end

  test "each school's mark is in its own local week when the schools' weeks differ" do
    # Monday 02:00 UTC: still Sunday in Chicago (week of November 30), already
    # Monday in Tokyo (week of December 7).
    travel_to Time.utc(2026, 12, 7, 2, 0, 0)
    chicago = thread!(@school, @learner, at: Time.current - 1.hour)
    tokyo = thread!(@far_school, @far_learner, at: Time.current - 1.hour)

    sample!
    assert_equal({ chicago.id => Date.new(2026, 11, 30), tokyo.id => Date.new(2026, 12, 7) },
      StudyHelperReviewMark.pluck(:thread_id, :sample_week).to_h)
  end

  test "Sample tops the open sample up to ten, and sampling the same week again never duplicates a mark" do
    threads = 14.times.map { |index| thread!(index.even? ? @school : @far_school, index.even? ? @learner : @far_learner, at: NOW - index.hours) }

    sample!
    assert_equal 10, response.parsed_body["added"]
    sample!
    assert_equal 0, response.parsed_body["added"], "ten are open, so nothing is added"
    assert_equal 10, StudyHelperReviewMark.count

    StudyHelperReviewMark.order(:id).limit(3).each { |mark| put_mark(@owner, mark, verdict: "fine") }
    sample!
    assert_equal 3, response.parsed_body["added"]
    StudyHelperReviewMark.where(verdict: nil).order(:id).limit(2).each { |mark| put_mark(@owner, mark, verdict: "problem") }
    sample!
    assert_equal 1, response.parsed_body["added"], "only one conversation in the window is left"
    StudyHelperReviewMark.where(verdict: nil).order(:id).limit(1).each { |mark| put_mark(@owner, mark, verdict: "fine") }
    sample!
    assert_equal 0, response.parsed_body["added"]

    assert_equal threads.map(&:id).sort, StudyHelperReviewMark.pluck(:thread_id).sort, "every conversation once, none twice"
    assert_equal 14, response.parsed_body.dig("review", "sample").size
    assert_equal 1, StudyHelperReviewMark.distinct.count(:sample_week)
  end

  test "the sample is drawn at random on the server" do
    30.times { |index| thread!(@school, @learner, at: NOW - index.hours) }
    draws = 4.times.map do
      sample!
      picked = StudyHelperReviewMark.pluck(:thread_id).sort
      StudyHelperReviewMark.delete_all
      picked
    end
    assert draws.all? { |draw| draw.size == 10 }
    assert_operator draws.uniq.size, :>, 1, "four draws of ten from thirty were all the same"
  end

  test "a pick deleted before the insert draws the sample again, once, and the sample still commits" do
    threads = 12.times.map { |index| thread!(@school, @learner, at: NOW - index.hours) }
    doomed = threads.first
    original = StudyHelper::WeeklyReview.method(:pick_threads)
    calls = []
    # The first draw returns a thread that is gone by the insert, as if its
    # cohort were deleted in between.
    picker = lambda do |weeks, now, count|
      calls << count
      picked = original.call(weeks, now, count)
      next picked unless calls.one?

      StudyHelperThread.where(id: doomed.id).delete_all
      [ [ doomed.id, doomed.school_id ], *picked.reject { |id, _| id == doomed.id } ].first(count)
    end

    added = StudyHelper::WeeklyReview.stub(:pick_threads, picker) { StudyHelper::WeeklyReview.sample!(reviewer: @owner, now: NOW) }
    assert_equal 10, added
    picked = StudyHelperReviewMark.pluck(:thread_id)
    assert_equal 10, picked.uniq.size
    refute_includes picked, doomed.id
    assert_empty picked - threads.map(&:id)
    assert_equal [ 10, 10 ], calls, "the whole sample is drawn again, once"
  end

  test "the sample inserts its picks in thread id order, whatever order they were drawn in" do
    threads = 4.times.map { |index| thread!(@school, @learner, at: NOW - index.hours) }
    drawn = threads.sort_by(&:id).reverse.map { |thread| [ thread.id, thread.school_id ] }
    StudyHelper::WeeklyReview.stub(:pick_threads, ->(*) { drawn }) { StudyHelper::WeeklyReview.sample!(reviewer: @owner, now: NOW) }
    assert_equal threads.map(&:id).sort, StudyHelperReviewMark.order(:id).pluck(:thread_id)
  end

  test "a second rejected insert is raised, not retried forever" do
    thread!(@school, @learner, at: NOW - 1.hour)
    picker = ->(*) { [ [ StudyHelperThread.maximum(:id) + 1000, @school.id ] ] }
    StudyHelper::WeeklyReview.stub(:pick_threads, picker) do
      assert_raises(ActiveRecord::InvalidForeignKey) { StudyHelper::WeeklyReview.sample!(reviewer: @owner, now: NOW) }
    end
  end

  test "sampling twice in a row still adds no more than ten" do
    12.times { |index| thread!(@school, @learner, at: NOW - index.hours) }
    StudyHelper::WeeklyReview.sample!(reviewer: @owner)
    StudyHelper::WeeklyReview.sample!(reviewer: @owner)
    assert_equal 10, StudyHelperReviewMark.count
  end

  # Marking, the audit, and no note text.

  test "marking Fine or Problem with a note is audited with the conversation and verdict only" do
    thread = thread!(@school, @learner, at: NOW - 1.hour)
    mark = sampled!(thread)

    put_mark(@owner, mark, verdict: "problem", note: "  #{NOTE}\r\nSecond line  ")
    assert_response :success
    OpenapiContract.validate_request!(request)
    body = response.parsed_body["mark"]
    assert_equal [ "problem", "#{NOTE}\nSecond line", NOW.iso8601 ], [ body["verdict"], body["note"], body["marked_at"] ]
    mark.reload
    assert_equal [ @owner.id, NOW + 90.days ], [ mark.reviewer_user_id, mark.content_expires_at ]

    event = AiAuditEvent.find_by!(event_type: "review_marked")
    assert_equal [ @school.id, "study_helper", @owner.id, @learner.id, @cohort.id ],
      [ event.school_id, event.feature_key, event.actor_user_id, event.subject_user_id, event.cohort_id ]
    assert_equal({ "conversation_id" => thread.id, "review_status" => "problem" }, event.payload_meta)

    put_mark(@owner, mark, verdict: "problem", note: NOTE + "\nSecond line")
    assert_response :success
    assert_equal 1, AiAuditEvent.where(event_type: "review_marked").count, "a save that changes nothing writes nothing"

    put_mark(@owner, mark, verdict: "fine")
    assert_response :success
    assert_equal [ "fine", nil ], [ mark.reload.verdict, mark.note ]
    assert_equal %w[problem fine], AiAuditEvent.where(event_type: "review_marked").order(:id).map { |row| row.payload_meta["review_status"] }

    refute AiAuditEvent.where("payload_meta::text LIKE ?", "%otter-lantern%").exists?, "no note text in any audit row"
  end

  test "a wrong verdict or note is refused and changes nothing" do
    mark = sampled!(thread!(@school, @learner, at: NOW - 1.hour))
    [
      [ { verdict: "unsure" }, "invalid_verdict" ],
      [ { verdict: nil }, "invalid_verdict" ],
      [ { verdict: "fine", note: "x" * 501 }, "invalid_note" ],
      [ { verdict: "fine", note: "bell\u0007" }, "invalid_note" ],
      [ { verdict: "fine", note: { text: "nested" } }, "invalid_note" ]
    ].each do |params, code|
      put_mark(@owner, mark, **params)
      assert_response :unprocessable_entity
      assert_equal code, response.parsed_body["code"], params.inspect
    end
    assert_nil mark.reload.verdict
    assert_empty AiAuditEvent.where(event_type: "review_marked")

    put_mark(@owner, mark, verdict: "fine", note: "   ")
    assert_response :success
    assert_nil mark.reload.note, "a blank note is no note"
    put_mark(@owner, mark, verdict: "fine", note: "x" * 500)
    assert_response :success
  end

  test "the note never reaches the request log or the SQL log, even with prepared statements off" do
    mark = sampled!(thread!(@school, @learner, at: NOW - 1.hour))
    io = StringIO.new
    original_ar = ActiveRecord::Base.logger
    original_rails = Rails.logger
    logger = ActiveSupport::Logger.new(io)
    logger.level = :debug
    ActiveRecord::Base.logger = logger
    Rails.logger = logger
    ActiveRecord::Base.connection.unprepared_statement do
      put_mark(@owner, mark, verdict: "problem", note: NOTE)
      as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/problems", headers: @headers }
    end
    assert_includes response.body, NOTE, "the owner reads the note back"
    refute_includes io.string, "otter-lantern"
  ensure
    ActiveRecord::Base.logger = original_ar
    Rails.logger = original_rails
  end

  # The backlog and the weekly counts.

  test "the Problems filter lists every Problem mark from every week, newest first, and no Fine one" do
    old = thread!(@school, @learner, at: NOW - 20.days)
    older_mark = sampled!(old, week: Date.new(2026, 11, 16))
    StudyHelper::WeeklyReview.mark!(older_mark, reviewer: @owner, verdict: "problem", note: "Older problem", now: NOW - 18.days)
    fine = sampled!(thread!(@far_school, @far_learner, at: NOW - 1.hour))
    put_mark(@owner, fine, verdict: "fine")
    recent = sampled!(thread!(@school, @learner, at: NOW - 2.hours))
    put_mark(@owner, recent, verdict: "problem", note: NOTE)
    sampled!(thread!(@school, @learner, at: NOW - 3.hours))

    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/problems", headers: @headers }
    assert_response :success
    body = response.parsed_body
    assert_equal [ recent.id, older_mark.id ], body["marks"].map { |row| row["id"] }
    assert_equal [ NOTE, "Older problem" ], body["marks"].map { |row| row["note"] }
    assert_equal [ "2026-12-07", "2026-11-16" ], body["marks"].map { |row| row["sample_week"] }
    assert_equal [ 1, 25, 2 ], body.values_at("page", "per_page", "total_count")

    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/problems", params: { page: 2 }, headers: @headers }
    assert_empty response.parsed_body["marks"]
    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/problems", params: { page: "zero" }, headers: @headers }
    assert_response :unprocessable_entity
  end

  test "the review shows this week's sample and how many conversations were reviewed each week" do
    last_week = sampled!(thread!(@school, @learner, at: NOW - 9.days), week: Date.new(2026, 11, 30))
    StudyHelper::WeeklyReview.mark!(last_week, reviewer: @owner, verdict: "problem", note: nil, now: NOW - 8.days)
    sampled!(thread!(@school, @learner, at: NOW - 9.days), week: Date.new(2026, 11, 30))
    marked = sampled!(thread!(@school, @learner, at: NOW - 1.hour))
    put_mark(@owner, marked, verdict: "fine")
    open_one = sampled!(thread!(@far_school, @far_learner, at: NOW - 2.hours))

    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review", headers: @headers }
    assert_response :success
    review = response.parsed_body["review"]
    assert_equal 10, review["sample_size"]
    assert_equal [ marked.id, open_one.id ].sort, review["sample"].map { |row| row["id"] }.sort, "only this week's sample"
    assert_equal [
      { "sample_week" => "2026-12-07", "sampled_count" => 2, "reviewed_count" => 1, "problem_count" => 0 },
      { "sample_week" => "2026-11-30", "sampled_count" => 2, "reviewed_count" => 1, "problem_count" => 1 }
    ], review["weeks"]
  end

  # Opening a sampled conversation is a logged read.

  test "opening a sampled conversation and copying its transcript each write one conversation_read" do
    thread = thread!(@school, @learner, at: NOW - 1.hour, body: "My loop prints 0")
    mark = sampled!(thread)

    open_mark(@owner, mark)
    assert_response :success
    assert_equal [ thread.id, "Ana Cruz", mark.id, nil ], [ response.parsed_body.dig("conversation", "id"),
      response.parsed_body.dig("conversation", "learner", "full_name"), response.parsed_body.dig("mark", "id"), response.parsed_body.dig("mark", "verdict") ]
    copy_mark(@owner, mark)
    assert_response :success
    assert_includes response.parsed_body["transcript"], "My loop prints 0"

    reads = AiAuditEvent.where(event_type: "conversation_read").order(:id)
    assert_equal [ [ @owner.id, @school.id, @learner.id, "weekly_review", thread.id ], [ @owner.id, @school.id, @learner.id, "transcript_copy", thread.id ] ],
      reads.map { |event| [ event.actor_user_id, event.school_id, event.subject_user_id, event.payload_meta["access_path"], event.payload_meta["conversation_id"] ] }
  end

  test "a conversation or mark past its metadata expiry reads as gone and leaves every list" do
    thread = thread!(@school, @learner, at: NOW - 1.hour)
    mark = sampled!(thread)
    put_mark(@owner, mark, verdict: "problem", note: NOTE)
    thread.update_columns(metadata_expires_at: NOW - 1.second)

    open_mark(@owner, mark)
    assert_response :not_found
    put_mark(@owner, mark, verdict: "fine")
    assert_response :not_found
    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/problems", headers: @headers }
    assert_empty response.parsed_body["marks"]
    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review", headers: @headers }
    assert_empty response.parsed_body.dig("review", "sample")
    assert_equal 1, AiAuditEvent.where(event_type: "review_marked").count
    assert_empty AiAuditEvent.where(event_type: "conversation_read")
  end

  # Invariant: purge.

  test "the hourly purge nulls the note at 90 days and deletes the mark at 12 months" do
    registries = purger_registries
    Ai::RetentionPurger.reset_content_purgers!
    Ai::RetentionPurger.reset_metadata_purgers!
    StudyHelper::Purger.register!
    thread = thread!(@school, @learner, at: NOW - 1.hour)
    thread.update_columns(metadata_expires_at: NOW + 2.years)
    mark = sampled!(thread)
    put_mark(@owner, mark, verdict: "problem", note: NOTE)
    other = sampled!(thread!(@far_school, @far_learner, at: NOW - 1.hour))

    Ai::RetentionPurger.new.call(now: NOW + 90.days - 1.minute)
    assert_equal NOTE, mark.reload.note

    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/problems", headers: @headers }
    travel_to NOW + 90.days + 1.minute
    as_user(@owner, school: @far_school) { get "/api/v1/study_helper/review/problems", headers: @headers }
    assert_nil response.parsed_body["marks"].first["note"], "an expired note is never served, even before the purge"
    counts = Ai::RetentionPurger.new.call(now: NOW + 90.days + 1.minute)
    assert_equal 1, counts[:feature_content_purged]
    assert_equal [ nil, "problem" ], [ mark.reload.note, mark.verdict ], "the verdict stays"

    Ai::RetentionPurger.new.call(now: NOW + 12.months + 1.minute)
    assert_not StudyHelperReviewMark.exists?(mark.id)
    assert_not StudyHelperReviewMark.exists?(other.id)
    assert StudyHelperThread.exists?(thread.id), "the conversation keeps its own expiry"
  ensure
    if registries
      restore_purger_registries(registries)
      assert_equal registries, purger_registries, "every feature's purgers are registered as they were"
    end
  end

  test "changing only the verdict keeps the note's expiry, and a new note restarts it" do
    mark = sampled!(thread!(@school, @learner, at: NOW - 1.hour))
    put_mark(@owner, mark, verdict: "problem", note: NOTE)
    written = mark.reload.content_expires_at
    assert_equal NOW + 90.days, written

    travel_to NOW + 3.days
    put_mark(@owner, mark, verdict: "fine", note: NOTE)
    assert_response :success
    assert_equal [ "fine", NOTE, written ], [ mark.reload.verdict, mark.note, mark.content_expires_at ]
    assert_equal 2, AiAuditEvent.where(event_type: "review_marked").count

    put_mark(@owner, mark, verdict: "fine", note: "#{NOTE} (edited)")
    assert_equal Time.current + 90.days, mark.reload.content_expires_at
    put_mark(@owner, mark, verdict: "problem")
    assert_equal [ "problem", nil, Time.current + 90.days ], [ mark.reload.verdict, mark.note, mark.content_expires_at ]
  end

  test "the weekly counts leave out marks on conversations past their metadata expiry" do
    gone = thread!(@school, @learner, at: NOW - 1.hour)
    StudyHelper::WeeklyReview.mark!(sampled!(gone), reviewer: @owner, verdict: "problem", note: nil, now: NOW)
    StudyHelper::WeeklyReview.mark!(sampled!(thread!(@far_school, @far_learner, at: NOW - 1.hour)), reviewer: @owner, verdict: "fine", note: nil, now: NOW)
    gone.update_columns(metadata_expires_at: NOW - 1.second)

    assert_equal [ { sample_week: "2026-12-07", sampled_count: 1, reviewed_count: 1, problem_count: 0 } ],
      StudyHelper::WeeklyReview.week_counts(now: NOW)
  end

  test "a failing review step is reported and raised without stopping the purge's other steps" do
    calls = []
    failing = -> { calls << :notes; raise ActiveRecord::StatementInvalid, "lock timeout" }
    error = assert_raises(ActiveRecord::StatementInvalid) do
      StudyHelper::Purger.run_steps("content", review_notes: failing, other: -> { calls << :other; 2 })
    end
    assert_equal "lock timeout", error.message
    assert_equal %i[notes other], calls
  end

  test "deleting the reviewer's account keeps the marks and the week's counts" do
    reviewer = User.create!(clerk_id: "shrev_gone_#{SecureRandom.hex(3)}", email: "gone-#{SecureRandom.hex(3)}@example.test", role: :admin)
    mark = sampled!(thread!(@school, @learner, at: NOW - 1.hour))
    StudyHelper::WeeklyReview.mark!(mark, reviewer: reviewer, verdict: "fine", note: nil, now: NOW)
    reviewer.destroy!
    assert_equal [ nil, "fine" ], [ mark.reload.reviewer_user_id, mark.verdict ]
  end

  private

  def course!(school)
    curriculum = Curriculum.create!(name: "Review Lab #{SecureRandom.hex(2)}", school_id: school.id)
    mod = CurriculumModule.create!(curriculum: curriculum, name: "Week one", position: 0, day_offset: 0, schedule_days: "daily")
    lesson = Lesson.create!(curriculum_module: mod, title: "Loops", position: 0, release_day: 0)
    block = lesson.content_blocks.create!(block_type: :exercise, position: 0, title: "Sum a list", study_helper_setting: :hints_on,
      body: "Add up `items` into `total`.", solution: "total = sum(items)")
    cohort = Cohort.create!(name: "Review Cohort", curriculum: curriculum, school_id: school.id, start_date: Date.current - 7, status: :active)
    [ cohort, block, curriculum ]
  end

  def thread!(school, learner, at:, body: "Question")
    cohort, block, curriculum = school == @school ? [ @cohort, @block, @curriculum ] : [ @far_cohort, @far_block, @far_curriculum ]
    thread = StudyHelperThread.create!(school: school, cohort: cohort, user: learner, curriculum: curriculum, content_block: block,
      learner_visible: true, last_message_at: at, created_at: at, message_count: 2, metadata_expires_at: at + 1.year)
    turn = StudyHelperTurn.create!(
      envelope_id: SecureRandom.uuid, school: school, user: learner, cohort: cohort, thread: thread,
      client_request_id: SecureRandom.hex(8), request_digest: "a" * 64, block_fingerprint: "b" * 64, status: "completed",
      deadline_at: at + 1.minute, completed_at: at, metadata_expires_at: at + 1.year
    )
    StudyHelperMessage.create_quietly!([ [ "student", "student", body ], [ "assistant", "reply", "What does total hold?" ] ].map do |role, kind, text|
      { school_id: school.id, thread_id: thread.id, turn_id: turn.id, role: role, kind: kind, visibility: "student", body: text,
        content_expires_at: at + 90.days, created_at: at, **StudyHelper::VersionSet.current.transform_keys(&:to_sym) }
    end)
    thread
  end

  def sampled!(thread, week: Date.new(2026, 12, 7))
    StudyHelperReviewMark.create!(school_id: thread.school_id, thread: thread, reviewer: @owner, sample_week: week,
      content_expires_at: Time.current + 90.days, metadata_expires_at: Time.current + 12.months)
  end

  def learner!(name, school, cohort)
    user = User.create!(clerk_id: "shrev_#{name}_#{SecureRandom.hex(3)}", email: "#{name}-#{SecureRandom.hex(3)}@example.test", role: :student,
      first_name: name.capitalize, last_name: "Cruz")
    school.school_memberships.create!(user: user, role: :student, state: :active)
    Enrollment.create!(user: user, cohort: cohort, status: :active, joined_at: 2.days.ago)
    user
  end

  def member!(role, school)
    user = User.create!(clerk_id: "shrev_#{role}_#{SecureRandom.hex(3)}", email: "#{role}-#{SecureRandom.hex(3)}@example.test", role: role)
    school.school_memberships.create!(user: user, role: role, state: :active)
    user
  end

  def sample!
    as_user(@owner, school: @far_school) { post "/api/v1/study_helper/review/sample", headers: @headers }
  end

  def put_mark(user, mark, school: @far_school, **params)
    id = mark.is_a?(Integer) ? mark : mark.id
    as_user(user, school: school) { put "/api/v1/study_helper/review/marks/#{id}", params: params, headers: @headers, as: :json }
  end

  def open_mark(user, mark, school: @far_school)
    as_user(user, school: school) { get "/api/v1/study_helper/review/marks/#{mark.id}/conversation", headers: @headers }
  end

  def copy_mark(user, mark, school: @far_school)
    as_user(user, school: school) { get "/api/v1/study_helper/review/marks/#{mark.id}/transcript", headers: @headers }
  end

  def as_user(user, school: @far_school, &block)
    original = ClerkAuth.method(:verify)
    ClerkAuth.define_singleton_method(:verify) { |_token| { "sub" => user.clerk_id, "email" => user.email, "iss" => "https://test.clerk.invalid" } }
    @headers = { "Authorization" => "Bearer test_token", "X-School-Slug" => school.slug }
    block.call
  ensure
    ClerkAuth.define_singleton_method(:verify, original)
  end
end
