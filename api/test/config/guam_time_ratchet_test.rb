require "test_helper"
require "digest"
require "find"
require "yaml"

class GuamTimeRatchetTest < ActiveSupport::TestCase
  ROOT = Rails.root.parent
  SCAN_ROOTS = %w[api web/src mobile].freeze
  LOCAL_DIRECTORIES = %w[.git .bundle .cache .expo .gradle .maestro-cache .yarn Pods android-build build coverage dist log node_modules storage tmp].freeze
  GUAM_REFERENCES = Regexp.union(
    %w[Pacific Guam].join("/"), %w[CSG TIME ZONE].join("_"),
    /LearningCalendar(?:::TIMEZONE\b|\.time_zone\b(?!\s*\(\s*school_id:))/
  )

  test "every hard-coded Guam or deployment clock reference is accounted for" do
    allowlist = YAML.safe_load_file(Rails.root.join("test/config/guam_time_allowlist.yml"))
    actual = {}

    SCAN_ROOTS.each do |root|
      Find.find(ROOT.join(root)) do |path|
        if File.directory?(path)
          Find.prune if LOCAL_DIRECTORIES.include?(File.basename(path)) || path == Rails.root.join("vendor/bundle").to_s
          next
        end
        next unless File.file?(path) && !File.symlink?(path)

        references = File.binread(path).lines.select { |line| GUAM_REFERENCES.match?(line) }
        next if references.empty?

        actual[Pathname(path).relative_path_from(ROOT).to_s] = {
          "count" => references.sum { |line| line.scan(GUAM_REFERENCES).size },
          "signature" => Digest::SHA256.hexdigest(references.map(&:strip).join("\n"))
        }
      end
    end

    assert_equal allowlist.transform_values { |entry| entry.except("reason") }, actual,
      "Review each changed Guam or deployment clock reference and record its reason in guam_time_allowlist.yml"
  end
end
