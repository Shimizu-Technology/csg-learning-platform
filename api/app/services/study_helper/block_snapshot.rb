require "digest"
require "json"

module StudyHelper
  # One turn's copy of everything the payload reads about its exercise and
  # learner, read once when the turn is made. The payload and the reply check
  # both read this copy, never the block again, and its digest is saved on
  # the turn (study_helper_turns.block_fingerprint holds the turn digest, not
  # BlockFingerprint.for). Dispatch and serve go ahead only while a fresh read
  # still has that digest, so a turn can't send one version's text and check
  # the reply against another's, even when the newer version has its own
  # passing block check.
  #
  # The digest covers every field the copy holds: the exercise's title,
  # visible text, starter code, staff solution and protected text; its
  # lesson's title and goals; the course name and the title and goals of each
  # lesson the learner can read; and the learner's state on the exercise. It
  # leaves out every id, so a cohort copy of the curriculum, which moves the
  # learner to identical content with new ids, doesn't count as a change; the
  # recorder resolves the copied block through the cohort's content redirect
  # and Availability checks it, which is where identity is checked.
  # BlockFingerprint stays the gate and block-check fingerprint; it leaves out
  # the instructions before the first box, which the payload sends.
  #
  # Bump DIGEST_VERSION with any change to the fields or how they are
  # normalized: digests saved by in-flight turns of the old version then stop
  # matching, and those turns end as a block change.
  BlockSnapshot = Data.define(
    :id, :title, :visible_text, :protected_text, :solution, :starter_code,
    :lesson_title, :lesson_goals, :course_name, :course_lessons, :learner_state, :digest
  ) do
    # learner: the turn's Availability::Subject (user, context, cohort).
    def self.read(block, learner:)
      from_block(ContentBlock.uncached { ContentBlock.find(block.id) }, learner: learner)
    end

    def self.from_block(block, learner:)
      fields = {
        id: block.id, title: block.display_title(fallback: "Exercise"), visible_text: ExerciseText.visible(block.body),
        protected_text: ExerciseText.protected_text(block.body), solution: block.solution.to_s,
        starter_code: block.submission_config.to_h.dig("runner", "starter_code").to_s,
        **BlockSnapshot::Learner.new(block, learner).fields
      }
      new(**fields, digest: digest_of(fields.except(:id)))
    end

    def self.digest_of(fields)
      Digest::SHA256.hexdigest(JSON.generate({ "version" => BlockSnapshot::DIGEST_VERSION }.merge(fields.transform_keys(&:to_s))))
    end

    # Whether the block, read fresh, still has this copy's digest for the
    # learner. The block and the learner's progress are both read past the
    # query cache, so a read earlier in the request can't stand in for them.
    # A missing block never does.
    def self.matches?(block_id, digest, learner:)
      ActiveRecord::Base.uncached do
        block = ContentBlock.find_by(id: block_id)
        block.present? && from_block(block, learner: learner).digest == digest
      end
    end

    def taught_names = ExerciseText.code_names(visible_text)
  end
  BlockSnapshot::DIGEST_VERSION = 3

  # The course and learner parts of a snapshot: the course name, the lessons
  # the learner can read now (LessonReadAccess's rule, through
  # LearnerProgress) in course order with their goals, the exercise's lesson
  # and its goals, and the learner's state on the exercise. A lesson's goals
  # are the titles of the active learning objectives aligned to it, as text,
  # never their ids.
  class BlockSnapshot::Learner
    def initialize(block, learner)
      @block = block
      @learner = learner
    end

    def fields
      lesson = @block.lesson
      readable = progress ? progress.lessons.select { |item| progress.readable?(item) } : []
      goals = goals_for([ lesson, *readable ].compact.uniq)
      {
        lesson_title: lesson&.title.to_s, lesson_goals: goals.fetch(lesson&.id, []),
        course_name: course_name(lesson&.curriculum_module&.curriculum),
        course_lessons: readable.map { |item| { "title" => item.title.to_s, "goals" => goals.fetch(item.id, []) } },
        learner_state: progress ? progress.block_state(@block) : LearnerProgress::BlockState::NOT_STARTED
      }
    end

    private

    # A cohort's own copy of the course is stored as "<name> (copy)"
    # (CurriculumName). The payload names the course without that suffix, so
    # a copy made while a turn runs doesn't change what the turn sent.
    def course_name(curriculum)
      curriculum&.name.to_s.sub(/(?:#{Regexp.escape(CurriculumName::COPY_SUFFIX)})+\z/, "")
    end

    def progress
      return @progress if defined?(@progress)

      enrollment = Enrollment.for_school(context: @learner.context).find_by(user_id: @learner.user.id, cohort_id: @learner.cohort.id)
      @progress = enrollment && LearnerProgress.new(enrollment)
    end

    # { lesson id => [goal text] } in alignment order, each goal once.
    def goals_for(lessons)
      return {} if lessons.empty?

      curricula = lessons.to_h { |lesson| [ lesson.id, lesson.curriculum_id || lesson.curriculum_module&.curriculum_id ] }
      ObjectiveAlignment.includes(:learning_objective).where(lesson_id: curricula.keys).ordered.to_a
        .select { |alignment| alignment.learning_objective&.active? && alignment.learning_objective.curriculum_id == curricula[alignment.lesson_id] }
        .group_by(&:lesson_id).transform_values { |alignments| alignments.map { |alignment| alignment.learning_objective.title.to_s }.uniq }
    end
  end
end
