module CodeWorkspace
  # Steps 1-6b of the canonical lock order; steps 0 and 7-9 keep their existing helpers.
  #
  #   1 (L1)  School                     :no_key_update (default), :share, :key_share
  #   2 (L2)  SchoolSetting              :share (default), :key_share, :no_key_update, :update
  #   3 (L3)  Curriculum (asc id)        :share (default), :key_share, :no_key_update, :update
  #   4 (L4)  User (asc id)              :share (default), :key_share, :no_key_update, :update
  #   5 (L5)  SchoolMembership (asc id)  :share (default), :key_share, :no_key_update, :update
  #   5g      CohortInstructorAssignment :share only (asc id)
  #   6 (L6)  Cohort (asc id)            :no_key_update (default), :share, :key_share (never :update)
  #           -> re-checks each cohort's curriculum_id against baseline_curriculum_ids
  #   6b      Enrollment (asc id)        :no_key_update (default), :key_share, :share, :update
  #
  # Callers must use the freshly locked records returned in Result rather than stale pre-lock instances.
  # Each step accepts either a bare target (record, id, array of records/ids, or ActiveRecord::Relation)
  # using that step's default mode, or { target:, mode: }.
  # A caller who locked curricula in an earlier call (omitting curricula: here) must still pass
  # baseline_curriculum_ids for any locked cohorts so curriculum_id moves are detected.
  module Locks
    class CurriculumMoved < Enrollment::StaleLearningWrite
      attr_reader :mismatches

      def initialize(mismatches = [], message: Cohort::CONTENT_MOVED_MESSAGE)
        @mismatches = mismatches.freeze
        super(message, code: "content_moved")
      end
    end

    Result = Data.define(
      :school,
      :school_setting,
      :curricula,
      :users,
      :memberships,
      :instructor_grants,
      :cohorts,
      :enrollments
    )

    MODES = {
      key_share: "FOR KEY SHARE",
      share: "FOR SHARE",
      no_key_update: "FOR NO KEY UPDATE",
      update: "FOR UPDATE"
    }.freeze

    ALL_MODES = %i[key_share share no_key_update update].freeze
    NO_UPDATE_MODES = %i[key_share share no_key_update].freeze
    SHARE_ONLY_MODES = %i[share].freeze

    STEPS = {
      school: { model: School, default_mode: :no_key_update, allowed_modes: NO_UPDATE_MODES, single: true },
      school_setting: { model: SchoolSetting, default_mode: :share, allowed_modes: ALL_MODES, single: true },
      curricula: { model: Curriculum, default_mode: :share, allowed_modes: ALL_MODES, single: false },
      users: { model: User, default_mode: :share, allowed_modes: ALL_MODES, single: false },
      memberships: { model: SchoolMembership, default_mode: :share, allowed_modes: ALL_MODES, single: false },
      instructor_grants: { model: CohortInstructorAssignment, default_mode: :share, allowed_modes: SHARE_ONLY_MODES, single: false },
      cohorts: { model: Cohort, default_mode: :no_key_update, allowed_modes: NO_UPDATE_MODES, single: false },
      enrollments: { model: Enrollment, default_mode: :no_key_update, allowed_modes: ALL_MODES, single: false }
    }.freeze

    SPEC_KEYS = %i[target mode].freeze

    def self.acquire!(
      school: nil,
      school_setting: nil,
      curricula: [],
      users: [],
      memberships: [],
      instructor_grants: [],
      cohorts: [],
      enrollments: [],
      baseline_curriculum_ids: {}
    )
      unless ActiveRecord::Base.connection.current_transaction.joinable?
        raise "CodeWorkspace::Locks.acquire! must be called inside an open transaction"
      end

      raw_specs = {
        school: school,
        school_setting: school_setting,
        curricula: curricula,
        users: users,
        memberships: memberships,
        instructor_grants: instructor_grants,
        cohorts: cohorts,
        enrollments: enrollments
      }

      parsed = STEPS.each_key.with_object({}) do |step_name, memo|
        memo[step_name] = parse_step(step_name, raw_specs.fetch(step_name))
      end

      normalized_baselines = normalize_baseline_curriculum_ids(baseline_curriculum_ids)
      curricula_in_call = parsed[:curricula][:kind] != :none

      if curricula_in_call && parsed[:cohorts][:kind] == :ids
        missing = parsed[:cohorts][:ids] - normalized_baselines.keys
        if missing.any?
          raise ArgumentError, "Missing baseline_curriculum_ids for cohort(s): #{missing.join(', ')}"
        end
      end

      locked_school = execute_lock_step(:school, parsed[:school])
      locked_school_setting = execute_lock_step(:school_setting, parsed[:school_setting])
      locked_curricula = execute_lock_step(:curricula, parsed[:curricula])
      locked_users = execute_lock_step(:users, parsed[:users])
      locked_memberships = execute_lock_step(:memberships, parsed[:memberships])
      locked_instructor_grants = execute_lock_step(:instructor_grants, parsed[:instructor_grants])
      locked_cohorts = execute_lock_step(:cohorts, parsed[:cohorts])

      verify_cohorts_curriculum_ids!(
        locked_cohorts,
        locked_curricula,
        normalized_baselines,
        curricula_in_call: curricula_in_call,
        cohorts_from_relation: parsed[:cohorts][:kind] == :relation
      )

      locked_enrollments = execute_lock_step(:enrollments, parsed[:enrollments])

      result = Result.new(
        school: locked_school,
        school_setting: locked_school_setting,
        curricula: locked_curricula,
        users: locked_users,
        memberships: locked_memberships,
        instructor_grants: locked_instructor_grants,
        cohorts: locked_cohorts,
        enrollments: locked_enrollments
      )
      block_given? ? yield(result) : result
    end

    def self.parse_step(step_name, spec)
      config = STEPS.fetch(step_name)
      target, sql_mode = parse_spec(step_name, spec, config)
      return { kind: :none } if target.nil?

      model = config[:model]
      if target.is_a?(ActiveRecord::Relation)
        validate_relation!(step_name, target, model)
        return { kind: :relation, relation: target, sql_mode: sql_mode }
      end

      if config[:single]
        id = extract_single_id(step_name, target, model)
        { kind: :single_id, id: id, sql_mode: sql_mode }
      else
        ids = extract_sorted_ids(step_name, target, model)
        return { kind: :none } if ids.empty?

        { kind: :ids, ids: ids, sql_mode: sql_mode }
      end
    end
    private_class_method :parse_step

    def self.execute_lock_step(step_name, parsed_step)
      config = STEPS.fetch(step_name)
      model = config[:model]

      case parsed_step[:kind]
      when :none
        config[:single] ? nil : []
      when :relation
        relation = parsed_step[:relation]
        lock_clause = lock_clause_for(model, parsed_step[:sql_mode], joined: joined_relation?(relation))
        ordered = relation.reorder(:id).lock(lock_clause)
        config[:single] ? ordered.first : ordered.to_a
      when :single_id
        id = parsed_step[:id]
        record = model.where(id: id).order(:id).lock(parsed_step[:sql_mode]).first
        raise ActiveRecord::RecordNotFound, "Couldn't find #{model.name} with 'id'=#{id}" unless record

        record
      when :ids
        ids = parsed_step[:ids]
        records = model.where(id: ids).order(:id).lock(parsed_step[:sql_mode]).to_a
        missing_ids = ids - records.map(&:id)
        if missing_ids.any?
          raise ActiveRecord::RecordNotFound, "Couldn't find #{model.name} with 'id'=#{missing_ids.join(', ')}"
        end

        records
      end
    end
    private_class_method :execute_lock_step

    def self.parse_spec(step_name, spec, config)
      return [ nil, MODES.fetch(config[:default_mode]) ] if spec.nil?

      if spec.is_a?(Hash)
        normalized = spec.symbolize_keys
        unknown = normalized.keys - SPEC_KEYS
        raise ArgumentError, "Unknown lock options for #{step_name}: #{unknown.join(', ')}" if unknown.any?

        sql_mode = validate_mode(step_name, normalized.fetch(:mode, config[:default_mode]), config[:allowed_modes])
        [ normalized[:target], sql_mode ]
      else
        [ spec, MODES.fetch(config[:default_mode]) ]
      end
    end
    private_class_method :parse_spec

    def self.validate_mode(step_name, mode, allowed_modes)
      unless MODES.key?(mode)
        raise ArgumentError, "Unsupported lock mode #{mode.inspect} for #{step_name}"
      end
      unless allowed_modes.include?(mode)
        raise ArgumentError, "Lock mode #{mode.inspect} is not allowed for #{step_name} (allowed: #{allowed_modes.map(&:inspect).join(', ')})"
      end

      MODES.fetch(mode)
    end
    private_class_method :validate_mode

    def self.validate_relation!(step_name, relation, model)
      unless relation.klass == model
        raise ArgumentError, "Expected #{model.name} relation for #{step_name}, got #{relation.klass.name}"
      end
      if relation.eager_loading?
        raise ArgumentError, "Relation for #{step_name} cannot use eager loading (eager_load or includes with references)"
      end
      if relation.distinct_value
        raise ArgumentError, "Relation for #{step_name} cannot use DISTINCT with row locks"
      end
    end
    private_class_method :validate_relation!

    def self.extract_single_id(step_name, target, model)
      case target
      when Integer
        target
      when model
        raise ArgumentError, "Expected persisted #{model.name} with id for #{step_name}" if target.id.nil?

        target.id
      when String
        Integer(target, 10)
      else
        raise ArgumentError, "Expected #{model.name} or Integer id for #{step_name}, got #{target.class.name}"
      end
    end
    private_class_method :extract_single_id

    def self.extract_sorted_ids(step_name, target, model)
      items = target.is_a?(Array) ? target : [ target ]
      items.filter_map do |item|
        next if item.nil?

        extract_single_id(step_name, item, model)
      end.uniq.sort
    end
    private_class_method :extract_sorted_ids

    def self.joined_relation?(relation)
      relation.joins_values.any? || relation.left_outer_joins_values.any?
    end
    private_class_method :joined_relation?

    def self.lock_clause_for(model, mode, joined:)
      return mode unless joined

      "#{mode} OF #{model.quoted_table_name}"
    end
    private_class_method :lock_clause_for

    def self.normalize_baseline_curriculum_ids(baseline_curriculum_ids)
      return {} if baseline_curriculum_ids.nil?
      unless baseline_curriculum_ids.is_a?(Hash)
        raise ArgumentError, "Expected Hash for baseline_curriculum_ids, got #{baseline_curriculum_ids.class.name}"
      end

      baseline_curriculum_ids.each_with_object({}) do |(cohort_key, expected_curriculum_id), normalized|
        cohort_id = cohort_key.is_a?(Cohort) ? extract_single_id(:baseline_curriculum_ids, cohort_key, Cohort) : coerce_integer_id(:baseline_curriculum_ids, cohort_key)
        expected = expected_curriculum_id.nil? ? nil : coerce_integer_id(:baseline_curriculum_ids, expected_curriculum_id)
        normalized[cohort_id] = expected
      end
    end
    private_class_method :normalize_baseline_curriculum_ids

    def self.verify_cohorts_curriculum_ids!(
      locked_cohorts,
      locked_curricula,
      normalized_baselines,
      curricula_in_call:,
      cohorts_from_relation:
    )
      locked_by_id = locked_cohorts.index_by(&:id)
      mismatches = []

      normalized_baselines.each do |cohort_id, expected|
        cohort = locked_by_id[cohort_id]
        next if cohort && cohort.curriculum_id == expected

        mismatches << {
          cohort_id: cohort_id,
          expected_curriculum_id: expected,
          actual_curriculum_id: cohort&.curriculum_id
        }
      end

      if curricula_in_call && cohorts_from_relation
        locked_curriculum_ids = locked_curricula.map(&:id).to_set
        locked_cohorts.each do |cohort|
          next if normalized_baselines.key?(cohort.id)
          next if locked_curriculum_ids.include?(cohort.curriculum_id)

          mismatches << {
            cohort_id: cohort.id,
            expected_curriculum_id: nil,
            actual_curriculum_id: cohort.curriculum_id
          }
        end
      end

      raise CurriculumMoved.new(mismatches) if mismatches.any?
    end
    private_class_method :verify_cohorts_curriculum_ids!

    def self.coerce_integer_id(step_name, value)
      case value
      when Integer
        value
      when String
        Integer(value, 10)
      else
        raise ArgumentError, "Expected Integer id for #{step_name}, got #{value.class.name}"
      end
    end
    private_class_method :coerce_integer_id
  end
end
