class AiGradingExerciseConfig < ApplicationRecord
  ALLOWED_SUBMISSION_TYPES = %w[
    text_submission
    repo_url_submission
    repo_and_live_url_submission
  ].freeze
  EVIDENCE_KINDS = %w[external_artifact reflection].freeze
  DEFAULT_EVIDENCE_KIND = "external_artifact".freeze
  CRITERION_KEY_FORMAT = /\A[1-9]\d*\z/
  APPROVED_FORMATS_META_KEY = "_approved_exercise_formats".freeze
  USED_GATE_REFS_META_KEY = "_used_gate_decision_refs".freeze
  INTERNAL_META_KEYS = [ APPROVED_FORMATS_META_KEY, USED_GATE_REFS_META_KEY ].freeze

  belongs_to :school
  belongs_to :pilot_cohort, class_name: "Cohort", optional: true
  belongs_to :updated_by_user, class_name: "User", optional: true

  before_validation :normalize_config_inputs

  validates :school_id, presence: true, uniqueness: true
  validates :config_version, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 1 }
  validates :gate_decision_ref, length: { maximum: 160 }, allow_nil: true
  validate :pilot_cohort_belongs_to_school
  validate :approved_exercise_ids_and_overrides_are_valid

  def self.normalize_gate_ref(ref)
    normalized = ref.to_s.strip.downcase
    normalized.empty? ? nil : normalized
  end

  def criterion_overrides=(value)
    @rejected_caller_override_keys = if value.is_a?(Hash)
      value.keys.map(&:to_s).reject { |key| CRITERION_KEY_FORMAT.match?(key) }
    else
      []
    end
    super
  end

  def public_criterion_overrides
    return {} unless criterion_overrides.is_a?(Hash)

    criterion_overrides.each_with_object({}) do |(key, value), out|
      key_str = key.to_s
      next unless CRITERION_KEY_FORMAT.match?(key_str) && EVIDENCE_KINDS.include?(value)

      out[key_str] = value
    end.sort.to_h
  end

  def approved_exercise_formats
    return {} unless criterion_overrides.is_a?(Hash)

    raw = criterion_overrides[APPROVED_FORMATS_META_KEY]
    return {} unless raw.is_a?(Hash)

    raw.each_with_object({}) do |(key, value), out|
      key_str = key.to_s
      val_str = value.to_s
      next unless CRITERION_KEY_FORMAT.match?(key_str) && ALLOWED_SUBMISSION_TYPES.include?(val_str)

      out[key_str] = val_str
    end.sort.to_h
  end

  def approved_format_for(block_id)
    return nil if block_id.nil?

    approved_exercise_formats[block_id.to_s]
  end

  def used_gate_decision_refs
    refs = []
    if criterion_overrides.is_a?(Hash)
      stored = criterion_overrides[USED_GATE_REFS_META_KEY]
      if stored.is_a?(Array)
        stored.each do |entry|
          norm = self.class.normalize_gate_ref(entry)
          refs << norm if norm
        end
      end
    end
    current_norm = self.class.normalize_gate_ref(gate_decision_ref)
    refs << current_norm if current_norm
    refs.uniq.sort
  end

  def evidence_kind_for(criterion_id)
    return DEFAULT_EVIDENCE_KIND if criterion_id.nil?

    public_criterion_overrides[criterion_id.to_s] == "reflection" ? "reflection" : DEFAULT_EVIDENCE_KIND
  end

  def approved_exercise?(content_block_id)
    return false unless content_block_id.present? && approved_exercise_ids.is_a?(Array)

    approved_exercise_ids.include?(content_block_id.to_i)
  end

  def reflection_criterion_ids
    public_criterion_overrides.each_with_object([]) do |(key, value), list|
      list << key if value == "reflection"
    end.sort
  end

  def overrides_for_criteria(criteria)
    Array(criteria).each_with_object({}) do |criterion, map|
      map[criterion.id.to_s] = evidence_kind_for(criterion.id)
    end
  end

  def self.exercise_eligible_for_approval?(block, school_id:)
    return false unless block && school_id && block.school_id == school_id
    return false unless block.gradable_work_block?
    return false unless ALLOWED_SUBMISSION_TYPES.include?(block.submission_type.to_s)
    return false if block.runner_config["enabled"] == true

    rubric = block.rubric
    return false unless rubric&.active?
    return false if rubric.school_id.present? && rubric.school_id != school_id

    rubric.rubric_criteria.any?
  end

  private

  def normalize_config_inputs
    if gate_decision_ref.is_a?(String)
      stripped = gate_decision_ref.strip
      self.gate_decision_ref = stripped.empty? ? nil : stripped
    end

    if approved_exercise_ids.is_a?(Array) && approved_exercise_ids.all? { |item| item.is_a?(Integer) && item.positive? }
      self.approved_exercise_ids = approved_exercise_ids.uniq.sort
    end

    return unless criterion_overrides.is_a?(Hash)
    return if @rejected_caller_override_keys.present?

    public_entries = criterion_overrides.each_with_object({}) do |(raw_key, raw_value), out|
      key = raw_key.to_s
      next if INTERNAL_META_KEYS.include?(key)

      out[key] = raw_value
    end.sort.to_h

    normalized = public_entries.merge(
      APPROVED_FORMATS_META_KEY => compute_approved_exercise_formats,
      USED_GATE_REFS_META_KEY => compute_used_gate_decision_refs
    )
    write_attribute(:criterion_overrides, normalized)
  end

  def compute_approved_exercise_formats
    return {} unless school_id.present? && approved_exercise_ids.is_a?(Array)
    return {} unless approved_exercise_ids.all? { |item| item.is_a?(Integer) && item.positive? }
    return {} if approved_exercise_ids.empty?

    ContentBlock
      .where(id: approved_exercise_ids, school_id: school_id)
      .each_with_object({}) do |block, out|
        raw_type = block.submission_type.to_s
        out[block.id.to_s] = raw_type if ALLOWED_SUBMISSION_TYPES.include?(raw_type)
      end.sort.to_h
  end

  def compute_used_gate_decision_refs
    refs = []
    persisted_overrides = persisted? ? criterion_overrides_in_database : nil
    if persisted_overrides.is_a?(Hash)
      Array(persisted_overrides[USED_GATE_REFS_META_KEY]).each do |entry|
        norm = self.class.normalize_gate_ref(entry)
        refs << norm if norm
      end
    end
    if persisted?
      persisted_ref = self.class.normalize_gate_ref(gate_decision_ref_in_database)
      refs << persisted_ref if persisted_ref
    end
    current_ref = self.class.normalize_gate_ref(gate_decision_ref)
    refs << current_ref if current_ref
    refs.uniq.sort
  end

  def pilot_cohort_belongs_to_school
    return if pilot_cohort_id.nil? || school_id.nil?
    return if Cohort.exists?(id: pilot_cohort_id, school_id: school_id)

    errors.add(:pilot_cohort_id, "must belong to the same school")
  end

  def approved_exercise_ids_and_overrides_are_valid
    blocks_by_id = validate_approved_exercise_ids
    validate_criterion_overrides(blocks_by_id)
  end

  def validate_approved_exercise_ids
    unless approved_exercise_ids.is_a?(Array)
      errors.add(:approved_exercise_ids, "must be an array of exercise IDs")
      return {}
    end

    unless approved_exercise_ids.all? { |item| item.is_a?(Integer) && item.positive? }
      errors.add(:approved_exercise_ids, "must contain only positive integer exercise IDs")
      return {}
    end

    unique_ids = approved_exercise_ids.uniq.sort
    return {} if unique_ids.empty? || school_id.nil?

    blocks_by_id = ContentBlock
      .includes(:lesson, rubric: :rubric_criteria)
      .where(id: unique_ids, school_id: school_id)
      .index_by(&:id)

    missing_ids = unique_ids - blocks_by_id.keys
    if missing_ids.any?
      errors.add(:approved_exercise_ids, "contains unknown or cross-school exercise IDs: #{missing_ids.join(', ')}")
    end

    blocks_by_id.each do |block_id, block|
      submission_type = block.submission_type.to_s
      unless block.gradable_work_block? && ALLOWED_SUBMISSION_TYPES.include?(submission_type)
        errors.add(:approved_exercise_ids, "exercise #{block_id} has unsupported submission type #{submission_type.presence || 'none'}")
      end

      if block.runner_config["enabled"] == true
        errors.add(:approved_exercise_ids, "exercise #{block_id} has an enabled code runner and cannot be approved")
      end

      rubric = block.rubric
      if rubric.nil? || !rubric.active? || (rubric.school_id.present? && rubric.school_id != school_id) || rubric.rubric_criteria.empty?
        errors.add(:approved_exercise_ids, "exercise #{block_id} must have an active rubric with at least one criterion")
      end
    end

    blocks_by_id
  end

  def validate_criterion_overrides(blocks_by_id)
    unless criterion_overrides.is_a?(Hash)
      errors.add(:criterion_overrides, "must be an object mapping rubric criterion IDs to evidence kinds")
      return
    end

    if @rejected_caller_override_keys.present?
      @rejected_caller_override_keys.each do |bad_key|
        errors.add(:criterion_overrides, "contains invalid criterion ID key: #{bad_key.inspect}")
      end
      return
    end

    allowed_criterion_ids = blocks_by_id.values.flat_map do |block|
      block.rubric&.rubric_criteria&.map(&:id) || []
    end.to_set

    criterion_overrides.each do |raw_key, raw_value|
      key = raw_key.to_s
      next if INTERNAL_META_KEYS.include?(key)

      unless CRITERION_KEY_FORMAT.match?(key)
        errors.add(:criterion_overrides, "contains invalid criterion ID key: #{raw_key.inspect}")
        next
      end

      unless EVIDENCE_KINDS.include?(raw_value)
        errors.add(:criterion_overrides, "criterion #{key} must be one of #{EVIDENCE_KINDS.join(', ')}")
        next
      end

      unless allowed_criterion_ids.include?(key.to_i)
        errors.add(:criterion_overrides, "criterion #{key} does not belong to an approved exercise rubric")
        next
      end
    end
  end
end
