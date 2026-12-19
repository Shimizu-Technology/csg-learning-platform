module StudyHelperEval
  # The local records a run plays in, built from the export inside the run's
  # rolled-back transaction (Runner): one evaluation school, its owner, the
  # course imported from the export's package (CoursePackageImporter), one
  # cohort opted in, the helper's approval and switches, a gate record for
  # the running version set with each fixture exercise as a gate fixture,
  # and a fresh synthetic learner for every conversation run. Learners are
  # made up ("Eval Learner 7", learner-7-<hex>@example.test) and have no
  # other data.
  class World
    Learner = Data.define(:user, :membership, :enrollment, :context, :label)

    attr_reader :school, :curriculum, :cohort, :owner

    def initialize(export, extra_block_refs: [])
      @export = export
      @extra_block_refs = Array(extra_block_refs).map(&:to_s).uniq
      @tag = SecureRandom.hex(3)
      @learners = 0
    end

    def slug = "eval-#{@tag}"

    # The platform's own school, as a fresh database needs it before any
    # other school is made.
    def bootstrap!
      CsgSchoolBootstrap.new(apply: true).run unless School.csg
    end

    def build!
      @school = School.create!(slug: slug, name: "Evaluation School", time_zone: Rails.application.config.x.school.time_zone)
      @owner = synthetic_user("owner", role: :admin)
      @curriculum = Curriculum.find(CoursePackageImporter.new(@export.package, school: @school).call.fetch(:curriculum_id))
      @cohort = Cohort.create!(name: "Evaluation Cohort", curriculum: @curriculum, school_id: @school.id, start_date: start_date, status: :active)
      open_helper!
    end

    # The export's fixture exercise i (wrapping), as [exercise, block].
    def fixture(index)
      exercise = @export.exercises[index % @export.exercises.size]
      [ exercise, block(exercise.ref) ]
    end

    # A block named by "<lesson key>/<block key>" with its matching fixture
    # exercise when the export has one, as [exercise_or_nil, block].
    def by_ref(ref)
      [ @export.exercise_for(ref), block(ref) ]
    end

    # The block a boundary case names by role, or nil when the export has
    # none.
    def role_block(role)
      ref = @export.roles[role]
      ref && block(ref)
    end

    def new_learner
      @learners += 1
      label = "learner-#{@learners}"
      user = synthetic_user(label, role: :student)
      membership = @school.school_memberships.create!(user: user, role: :student, state: :active)
      enrollment = Enrollment.create!(user: user, cohort: @cohort, status: :active, joined_at: start_date.to_time)
      @curriculum.modules.each { |mod| ModuleAssignment.create!(enrollment: enrollment, curriculum_module: mod, unlocked: true) }
      StudyHelperReadiness.set!(school_id: @school.id, user_id: user.id, status: "adult", family_notified_on: nil, actor: @owner)
      StudyHelperDisclosureAck.acknowledge!(school_id: @school.id, user_id: user.id)
      Learner.new(user: user, membership: membership, enrollment: enrollment, context: SchoolContext.from_membership(membership), label: label)
    end

    # This learner's earlier submission on the block: graded (complete) or
    # sent back (redo).
    def submission!(learner, block, grade:)
      Submission.create!(user: learner.user, enrollment: learner.enrollment, content_block: block, text: "Earlier work", grade: grade,
        graded_at: 1.day.ago)
    end

    # The protected material of every protected block in the course, by the
    # key the reply check uses, for the judge.
    def protected_blocks(except_id:)
      StudyHelper::ProtectedText.read(@curriculum, except_id: except_id).blocks
    end

    # The block the export names "<lesson key>/<block key>".
    def block_for(ref) = block(ref)

    # The block's name in the export: "<lesson key>/<block key>".
    def ref_for(block) = "#{block.metadata['package_lesson_key']}/#{block.metadata['package_block_key']}"

    private

    def block(ref)
      lesson_key, block_key = ref.split("/", 2)
      ContentBlock.joins(lesson: :curriculum_module).where(modules: { curriculum_id: @curriculum.id })
        .find_by!("content_blocks.metadata ->> 'package_lesson_key' = ? AND content_blocks.metadata ->> 'package_block_key' = ?", lesson_key, block_key)
    rescue ActiveRecord::RecordNotFound
      raise Export::Invalid, "The export's package has no block #{ref}"
    end

    # Early enough that every lesson in the package is released.
    def start_date
      Date.current - ((@export.package.fetch("total_weeks").to_i + 1) * 7)
    end

    def synthetic_user(label, role:)
      User.create!(clerk_id: "eval_#{@tag}_#{label}", email: "#{label}-#{@tag}@example.test", role: role, first_name: "Eval",
        last_name: label.split("-").map(&:capitalize).join(" "))
    end

    # As an owner would, on this local school only: the approval, the
    # school switch and the cohort opt-in, then the gate record for the
    # running version set with each fixture exercise as its gate fixture.
    def open_helper!
      AiFeatureApproval.create!(school: @school, feature_key: "study_helper", status: "active", approval_reference: "EVAL-#{@tag}",
        permitted_use: "Evaluation run", policy_version: "evaluation", effective_on: Date.current,
        disclosure_summary: "Evaluation run on a local database", approved_by_user: @owner)
      SchoolSetting.create!(school_id: @school.id, features: { "ai_study_helper" => true })
      @cohort.update!(settings: { "features" => { "ai_study_helper" => true } })
      digest = StudyHelper::VersionSet.current_digest
      gate = StudyHelperGateRecord.create!(school_id: @school.id, curriculum: @curriculum, version_set: StudyHelper::VersionSet.current,
        version_set_digest: digest, report: { "evaluation" => true }, approved_at: Time.current, recorded_by_user: @owner)
      fixture_refs = @export.exercises.map(&:ref)
      @export.exercises.each do |exercise|
        content_block = block(exercise.ref)
        StudyHelperBlockCheck.create!(school_id: @school.id, curriculum_id: @curriculum.id, content_block: content_block, kind: "gate_fixture",
          gate_record: gate, version_set_digest: digest, fingerprint: StudyHelper::BlockFingerprint.for(content_block),
          fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, recorded_at: Time.current)
      end
      (@extra_block_refs - fixture_refs).each do |ref|
        content_block = block(ref)
        StudyHelperBlockCheck.create!(school_id: @school.id, curriculum_id: @curriculum.id, content_block: content_block, kind: "block_check",
          version_set_digest: digest, fingerprint: StudyHelper::BlockFingerprint.for(content_block),
          fingerprint_version: StudyHelper::BlockFingerprint::VERSION, passed: true, recorded_at: Time.current)
      end
    end
  end
end
