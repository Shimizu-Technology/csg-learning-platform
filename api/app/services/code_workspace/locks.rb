module CodeWorkspace
  # Steps 1-6b of the canonical lock order; steps 0 and 7-9 keep their existing helpers.
  #
  #   1 (L1)  School                     FOR NO KEY UPDATE (default), FOR SHARE, FOR KEY SHARE
  #   2 (L2)  SchoolSetting              FOR SHARE (default), FOR KEY SHARE, FOR NO KEY UPDATE, FOR UPDATE
  #   3 (L3)  Curriculum (asc id)        FOR SHARE (default), FOR KEY SHARE, FOR NO KEY UPDATE, FOR UPDATE
  #   4 (L4)  User (asc id)              FOR SHARE (default), FOR KEY SHARE, FOR NO KEY UPDATE, FOR UPDATE
  #   5 (L5)  SchoolMembership (asc id)  FOR SHARE (default), FOR KEY SHARE, FOR NO KEY UPDATE, FOR UPDATE
  #   5g      CohortInstructorAssignment FOR SHARE only (asc id)
  #   6 (L6)  Cohort (asc id)            FOR NO KEY UPDATE (default), FOR SHARE, FOR KEY SHARE (never FOR UPDATE)
  #           -> re-checks each cohort's curriculum_id against baseline_curriculum_ids
  #   6b      Enrollment (asc id)        FOR NO KEY UPDATE (default), FOR KEY SHARE, FOR SHARE, FOR UPDATE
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
      for_key_share: "FOR KEY SHARE",
      share: "FOR SHARE",
      for_share: "FOR SHARE",
      no_key_update: "FOR NO KEY UPDATE",
      for_no_key_update: "FOR NO KEY UPDATE",
      update: "FOR UPDATE",
      for_update: "FOR UPDATE"
    }.freeze

    ALL_MODES = [ "FOR KEY SHARE", "FOR SHARE", "FOR NO KEY UPDATE", "FOR UPDATE" ].freeze
    NO_UPDATE_MODES = [ "FOR KEY SHARE", "FOR SHARE", "FOR NO KEY UPDATE" ].freeze
    SHARE_ONLY_MODES = [ "FOR SHARE" ].freeze

    STEPS = {
      school: { model: School, default_mode: "FOR NO KEY UPDATE", allowed_modes: NO_UPDATE_MODES, single: true },
      school_setting: { model: SchoolSetting, default_mode: "FOR SHARE", allowed_modes: ALL_MODES, single: true },
      curricula: { model: Curriculum, default_mode: "FOR SHARE", allowed_modes: ALL_MODES, single: false },
      users: { model: User, default_mode: "FOR SHARE", allowed_modes: ALL_MODES, single: false },
      memberships: { model: SchoolMembership, default_mode: "FOR SHARE", allowed_modes: ALL_MODES, single: false },
      instructor_grants: { model: CohortInstructorAssignment, default_mode: "FOR SHARE", allowed_modes: SHARE_ONLY_MODES, single: false },
      cohorts: { model: Cohort, default_mode: "FOR NO KEY UPDATE", allowed_modes: NO_UPDATE_MODES, single: false },
      enrollments: { model: Enrollment, default_mode: "FOR NO KEY UPDATE", allowed_modes: ALL_MODES, single: false }
    }.freeze

    SINGLE_SPEC_KEYS = %i[id record scope mode].freeze
    MULTI_SPEC_KEYS = %i[id ids record records scope mode].freeze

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
      locked_school = lock_step(:school, school)
      locked_school_setting = lock_step(:school_setting, school_setting)
      locked_curricula = lock_step(:curricula, curricula)
      locked_users = lock_step(:users, users)
      locked_memberships = lock_step(:memberships, memberships)
      locked_instructor_grants = lock_step(:instructor_grants, instructor_grants)
      locked_cohorts = lock_step(:cohorts, cohorts)

      verify_baseline_curriculum_ids!(locked_cohorts, baseline_curriculum_ids)

      locked_enrollments = lock_step(:enrollments, enrollments)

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

    def self.lock_step(step_name, spec)
      config = STEPS.fetch(step_name)
      target, mode = parse_spec(step_name, spec, config)
      return config[:single] ? nil : [] if target.nil?

      model = config[:model]
      if target.is_a?(ActiveRecord::Relation)
        unless target.klass == model
          raise ArgumentError, "Expected #{model.name} relation for #{step_name}, got #{target.klass.name}"
        end

        lock_clause = lock_clause_for(model, mode, joined: joined_relation?(target))
        ordered = target.reorder(:id).lock(lock_clause)
        return config[:single] ? ordered.first : ordered.to_a
      end

      if config[:single]
        id = extract_single_id(step_name, target, model)
        return nil unless id

        model.where(id: id).order(:id).lock(mode).first
      else
        ids = extract_sorted_ids(step_name, target, model)
        return [] if ids.empty?

        model.where(id: ids).order(:id).lock(mode).to_a
      end
    end
    private_class_method :lock_step

    def self.parse_spec(step_name, spec, config)
      return [ nil, config[:default_mode] ] if spec.nil?

      if spec.is_a?(Hash)
        normalized = spec.symbolize_keys
        allowed_keys = config[:single] ? SINGLE_SPEC_KEYS : MULTI_SPEC_KEYS
        unknown = normalized.keys - allowed_keys
        raise ArgumentError, "Unknown lock options for #{step_name}: #{unknown.join(', ')}" if unknown.any?

        mode = normalize_mode(step_name, normalized.fetch(:mode, config[:default_mode]), config[:allowed_modes])
        target_keys = normalized.keys - [ :mode ]
        raise ArgumentError, "Specify at most one target for #{step_name}: #{target_keys.join(', ')}" if target_keys.length > 1

        target = target_keys.empty? ? nil : normalized[target_keys.first]
        [ target, mode ]
      else
        [ spec, config[:default_mode] ]
      end
    end
    private_class_method :parse_spec

    def self.normalize_mode(step_name, raw_mode, allowed_modes)
      mode = if raw_mode.is_a?(Symbol)
        MODES[raw_mode]
      elsif raw_mode.is_a?(String)
        canonical = raw_mode.strip.upcase.gsub(/\s+/, " ")
        canonical if ALL_MODES.include?(canonical)
      end

      raise ArgumentError, "Unsupported lock mode #{raw_mode.inspect} for #{step_name}" unless mode
      unless allowed_modes.include?(mode)
        raise ArgumentError, "Lock mode #{mode} is not allowed for #{step_name} (allowed: #{allowed_modes.join(', ')})"
      end

      mode
    end
    private_class_method :normalize_mode

    def self.extract_single_id(step_name, target, model)
      case target
      when Integer
        target
      when model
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

    def self.verify_baseline_curriculum_ids!(locked_cohorts, baseline_curriculum_ids)
      return if baseline_curriculum_ids.nil? || baseline_curriculum_ids.empty?

      locked_by_id = locked_cohorts.index_by(&:id)
      mismatches = []

      baseline_curriculum_ids.each do |cohort_key, expected_curriculum_id|
        cohort_id = cohort_key.is_a?(Cohort) ? cohort_key.id : coerce_integer_id(:baseline_curriculum_ids, cohort_key)
        expected = expected_curriculum_id.nil? ? nil : coerce_integer_id(:baseline_curriculum_ids, expected_curriculum_id)
        cohort = locked_by_id[cohort_id]

        next if cohort && cohort.curriculum_id == expected

        mismatches << {
          cohort_id: cohort_id,
          expected_curriculum_id: expected,
          actual_curriculum_id: cohort&.curriculum_id
        }
      end

      raise CurriculumMoved.new(mismatches) if mismatches.any?
    end
    private_class_method :verify_baseline_curriculum_ids!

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
