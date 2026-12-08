# Retargets the module references in a cohort's class setup snapshot when the
# cohort moves to a private copy of its curriculum. The class template keeps
# its own defaults on the original curriculum.
class ClassSetupSnapshotRemap
  MODULE_ANCHOR = /\Amodule:(\d+):(start|end)\z/
  MODULE_SETUP_KEY = /\Amodule:(\d+)\z/

  def self.call(snapshot, module_map)
    new(module_map).call(snapshot)
  end

  def initialize(module_map)
    @map = module_map
  end

  def call(snapshot)
    return snapshot unless snapshot.is_a?(Hash) && @map.any?

    updated = snapshot.deep_dup
    defaults = updated["applied_defaults"]
    if defaults.is_a?(Hash)
      defaults["end"] = binding(defaults["end"]) if defaults.key?("end")
      Array(defaults["modules"]).each do |row|
        next unless row.is_a?(Hash)

        row["module_id"] = id(row["module_id"])
        row["start"] = binding(row["start"]) if row.key?("start")
      end
      Array(defaults["phases"]).each do |row|
        next unless row.is_a?(Hash)

        %w[start end].each { |field| row[field] = binding(row[field]) if row.key?(field) }
        row["module_ids"] = row["module_ids"].map { |value| id(value) } if row["module_ids"].is_a?(Array)
      end
      if defaults["module_start_dates"].is_a?(Hash)
        defaults["module_start_dates"] = defaults["module_start_dates"].transform_keys { |key| @map.key?(key.to_i) ? @map[key.to_i].to_s : key }
      end
      email = defaults["cohort_email"]
      if email.is_a?(Hash) && email["phase_bindings"].is_a?(Hash)
        email["phase_bindings"] = CohortEmailConfiguration.remap_phase_bindings(email["phase_bindings"], @map)
      end
    end
    Array(updated["setup_needed"]).each do |row|
      next unless row.is_a?(Hash) && (match = MODULE_SETUP_KEY.match(row["key"].to_s))

      row["key"] = "module:#{id(match[1].to_i)}"
    end
    updated
  end

  private

  def id(value)
    @map.fetch(value, value)
  end

  def binding(value)
    return value unless value.is_a?(Hash) && (match = MODULE_ANCHOR.match(value["anchor"].to_s))

    value.merge("anchor" => "module:#{id(match[1].to_i)}:#{match[2]}")
  end
end
