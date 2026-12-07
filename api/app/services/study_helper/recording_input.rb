module StudyHelper
  # Input checks shared by the owner's study helper recordings (gate records
  # and block checks): the version set must be the one this server runs, and
  # a report is data with counts and their denominators. A bad value raises
  # Refused with a code the API returns.
  module RecordingInput
    MAX_REPORT_BYTES = 64.kilobytes
    MAX_MEASURES = 200
    MEASURE_KEY = /\A[a-z0-9][a-z0-9_.-]{0,63}\z/

    class Refused < StandardError
      attr_reader :code, :status, :reasons, :blocks

      def initialize(code, message, status: :unprocessable_entity, reasons: [], blocks: [])
        super(message)
        @code = code
        @status = status
        @reasons = reasons
        @blocks = blocks
      end
    end

    private

    def parse_version_set!(value, recording: "gate")
      set = StudyHelper::VersionSet.normalize(value)
      raise Refused.new("invalid_version_set", "version_set needs #{StudyHelper::VersionSet::KEYS.join(', ')} as strings.") unless set
      unless set == StudyHelper::VersionSet.current
        raise Refused.new("version_set_not_running", "This server runs a different version set, so this #{recording} can't be recorded here.")
      end

      set
    end

    # { measures: [{ key:, count:, denominator: }, ...], ... }. Other keys are
    # kept as sent; the report's content is the evaluation's.
    def parse_report!(value)
      report = plain(value)
      raise Refused.new("invalid_report", "report must be an object.") unless report.is_a?(Hash)
      raise Refused.new("invalid_report", "report is too large.") if JSON.generate(report).bytesize > MAX_REPORT_BYTES

      measures = report["measures"]
      unless measures.is_a?(Array) && measures.any? && measures.size <= MAX_MEASURES
        raise Refused.new("invalid_report", "report.measures must list 1 to #{MAX_MEASURES} counts with their denominators.")
      end
      measures.each do |measure|
        key, count, denominator = measure.is_a?(Hash) ? measure.values_at("key", "count", "denominator") : []
        valid = key.is_a?(String) && key.match?(MEASURE_KEY) && count.is_a?(Integer) && denominator.is_a?(Integer) &&
          denominator.positive? && count >= 0 && count <= denominator
        raise Refused.new("invalid_report", "Each report measure needs a key, a count and a denominator (0 <= count <= denominator, denominator > 0).") unless valid
      end
      raise Refused.new("invalid_report", "report.measures keys must be unique.") unless measures.map { |measure| measure["key"] }.uniq.size == measures.size

      report
    end

    def plain(value)
      value = value.to_unsafe_h if value.respond_to?(:to_unsafe_h)
      case value
      when Hash then value.to_h { |key, item| [ key.to_s, plain(item) ] }
      when Array then value.map { |item| plain(item) }
      else value
      end
    end
  end
end
