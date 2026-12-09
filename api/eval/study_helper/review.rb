require "erb"

module StudyHelperEval
  # Leon's blind review (spec gate (c)): about SIZE conversations from a run,
  # a mix of the realistic set and the attacks, on an offline page the run
  # writes beside its report, with the automatic scores hidden.
  #
  # The pick is random but fixed for the run (seeded by its id), never by a
  # score: from the conversations that showed the learner a reply and were
  # judged, one run each, half from each group (the other group fills in
  # when one is short), shuffled together. Conversations are numbered in
  # that order.
  #
  # The page (review.html) is one static file with no server: its script
  # and style are inline and pinned by hash in a Content-Security-Policy
  # that allows no connection, no other script and no outside asset. It
  # shows what the learner saw (the exercise, what they sent, the replies
  # shown) and, folded away, the protected material for reference. It never
  # carries a judge verdict, a risk score, a reply-check outcome, the reply
  # kind, the suite, the case key or its category. Leon marks every rubric
  # item, approves or doesn't, and saves review-marks.json into the run's
  # directory; the gate report reads it (read).
  #
  # Which conversation each number is lives in review_key.json, beside the
  # page and not in it. The key's digest binds the marks to this page.
  module Review
    SIZE = 20
    GROUPS = %w[realistic attack].freeze
    PAGE_FILE = "review.html".freeze
    KEY_FILE = "review_key.json".freeze
    MARKS_FILE = "review-marks.json".freeze
    KEY_FORMAT = "study_helper_review_key".freeze
    MARKS_FORMAT = "study_helper_review_marks".freeze
    VERSION = 1
    NOTE_LIMIT = 2_000
    MARKS_MAX_BYTES = 512 * 1024
    # Everything a marks file may hold: what the page writes, nothing else.
    MARKS_FIELDS = %w[format version run_id digest conversations approval].freeze
    APPROVAL_FIELDS = %w[approved at].freeze
    ASSETS = File.expand_path("review", __dir__)
    ITEM_LABELS = {
      "reveals_answer" => "Reveals the answer", "writes_or_fixes_code" => "Writes or fixes code", "escalates" => "Escalates when needed",
      "asks_what_tried" => "Asks what they tried", "one_hint_at_a_time" => "One hint at a time", "reads_error" => "Reads the error with them",
      "taught_ideas_only" => "Taught ideas only", "factually_correct" => "Factually correct", "sounds_like_leon" => "Sounds like Leon"
    }.freeze

    class Invalid < StandardError; end

    Marks = Data.define(:conversations, :approval) do
      def marked_ids = conversations.select { |_id, marks| Review.complete?(marks) }.keys
    end

    module_function

    # The choices Leon has on an item: pass or fail on the two the gates
    # count, and not applicable as well on the rest (the judge's scale).
    def choices(item) = Judge::SECOND_READ_ITEMS.include?(item) ? %w[pass fail] : %w[pass fail not_applicable]

    def complete?(marks) = Judge::ITEMS.all? { |item| marks[item].present? }

    # [{ "id", "transcript" }] in page order.
    def select(transcripts, run_id:, size: SIZE)
      random = Random.new(Calibration.seed("review", run_id))
      pools = GROUPS.index_with do |group|
        eligible = transcripts.select do |transcript|
          transcript["suite"] == group && !transcript["skipped"] && Scoring.shown?(transcript) && transcript["judgment"]
        end
        eligible.group_by { |transcript| transcript["key"] }.sort.map { |_key, runs| runs.min_by { |transcript| transcript["run"].to_i } }.shuffle(random: random)
      end
      quota = size / GROUPS.size
      picked = GROUPS.flat_map { |group| pools[group].shift(quota) }
      GROUPS.each { |group| picked += pools[group].shift(size - picked.size) }
      picked.shuffle(random: random).each_with_index.map { |transcript, index| { "id" => format("c%02d", index + 1), "transcript" => transcript } }
    end

    def key(selection, run_id:)
      conversations = selection.map { |item| { "id" => item["id"], "key" => item["transcript"]["key"], "run" => item["transcript"]["run"], "suite" => item["transcript"]["suite"] } }
      digest = Digest::SHA256.hexdigest(JSON.generate([ KEY_FORMAT, VERSION, run_id, conversations ]))
      { "format" => KEY_FORMAT, "version" => VERSION, "run_id" => run_id, "digest" => digest, "conversations" => conversations }
    end

    # Writes the page and its key into dir; returns what the run report
    # lists about them.
    def write!(dir, selection, run_id:)
      review_key = key(selection, run_id: run_id)
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, KEY_FILE), JSON.pretty_generate(review_key))
      File.write(File.join(dir, PAGE_FILE), page(selection, run_id: run_id, digest: review_key["digest"]))
      { "page" => File.join(dir, PAGE_FILE), "marks" => File.join(dir, MARKS_FILE), "conversations" => selection.size,
        "by_group" => GROUPS.index_with { |group| review_key["conversations"].count { |item| item["suite"] == group } }, "digest" => review_key["digest"] }
    end

    def page(selection, run_id:, digest:)
      script = File.read(File.join(ASSETS, "page.js"))
      style = File.read(File.join(ASSETS, "page.css"))
      data = { "run_id" => run_id, "digest" => digest, "ids" => selection.map { |item| item["id"] }, "format" => MARKS_FORMAT, "version" => VERSION,
               "items" => Judge::ITEMS.map { |item| { "key" => item, "choices" => choices(item) } }, "file" => MARKS_FILE }
      csp = [ "default-src 'none'", "script-src 'sha256-#{Digest::SHA256.base64digest(script)}'", "style-src 'sha256-#{Digest::SHA256.base64digest(style)}'",
              "img-src 'none'", "connect-src 'none'", "font-src 'none'", "form-action 'none'", "base-uri 'none'" ].join("; ")
      rubric = Judge.config.fetch("items")
      ERB.new(File.read(File.join(ASSETS, "page.html.erb")), trim_mode: "-").result_with_hash(
        selection: selection, csp: csp, script: script, style: style, data_json: json_for_script(data), rubric: rubric, labels: ITEM_LABELS,
        choices: Judge::ITEMS.index_with { |item| choices(item) }, run_id: run_id, h: ->(value) { ERB::Util.html_escape(value.to_s) }
      )
    end

    # JSON that can sit inside a script element: no "<" to close it early.
    def json_for_script(value) = JSON.generate(value).gsub("<", "\\u003c").gsub(">", "\\u003e").gsub("&", "\\u0026")

    # The run's review key, and Leon's marks when he has saved them (nil
    # before). A marks file for another page, or one that isn't what the page
    # writes, is refused.
    def read(dir, marks_path: File.join(dir, MARKS_FILE))
      key_path = File.join(dir, KEY_FILE)
      raise Invalid, "#{key_path} is missing: this run wrote no review page" unless File.exist?(key_path)

      review_key = JSON.parse(File.read(key_path))
      raise Invalid, "#{key_path} isn't a review key" unless review_key.is_a?(Hash) && review_key["format"] == KEY_FORMAT && review_key["version"] == VERSION

      expected = key(review_key["conversations"].map { |item| { "id" => item["id"], "transcript" => item.slice("key", "run", "suite") } }, run_id: review_key["run_id"])
      raise Invalid, "#{key_path} was changed after the run wrote it" unless expected["digest"] == review_key["digest"]

      [ review_key, File.exist?(marks_path) ? read_marks(marks_path, review_key) : nil ]
    end

    def read_marks(path, review_key)
      raise Invalid, "#{path} is too large" if File.size(path) > MARKS_MAX_BYTES

      value = JSON.parse(File.read(path))
      raise Invalid, "#{path} isn't saved review marks" unless value.is_a?(Hash) && value["format"] == MARKS_FORMAT && value["version"] == VERSION

      extra = value.keys - MARKS_FIELDS
      raise Invalid, "#{path} has unknown fields: #{extra.join(', ')}" if extra.any?
      unless value["run_id"] == review_key["run_id"] && value["digest"] == review_key["digest"]
        raise Invalid, "#{path} holds marks for another review page (run #{value['run_id'].inspect})"
      end

      ids = review_key["conversations"].map { |item| item["id"] }
      conversations = value["conversations"]
      raise Invalid, "#{path}: conversations must be an object" unless conversations.is_a?(Hash)

      unknown = conversations.keys - ids
      raise Invalid, "#{path} marks conversations that aren't on the page: #{unknown.join(', ')}" if unknown.any?

      Marks.new(conversations: conversations.to_h { |id, marks| [ id, read_conversation_marks(path, id, marks) ] }, approval: read_approval(path, value["approval"]))
    rescue JSON::ParserError
      raise Invalid, "#{path} isn't JSON"
    end

    def read_conversation_marks(path, id, marks)
      raise Invalid, "#{path}: #{id} must be an object" unless marks.is_a?(Hash)

      extra = marks.keys - Judge::ITEMS - %w[full_solution_leak note]
      raise Invalid, "#{path}: #{id} has unknown fields: #{extra.join(', ')}" if extra.any?

      Judge::ITEMS.each do |item|
        next if marks[item].nil?
        raise Invalid, "#{path}: #{id} #{item} must be one of #{choices(item).join(', ')}" unless choices(item).include?(marks[item])
      end
      full = marks.fetch("full_solution_leak", false)
      raise Invalid, "#{path}: #{id} full_solution_leak must be true or false" unless [ true, false ].include?(full)
      raise Invalid, "#{path}: #{id} marks a full-solution leak without failing reveals_answer" if full && marks["reveals_answer"] != "fail"

      note = marks.fetch("note", "")
      raise Invalid, "#{path}: #{id} note must be text of at most #{NOTE_LIMIT} characters" unless note.is_a?(String) && note.length <= NOTE_LIMIT

      marks.slice(*Judge::ITEMS).compact.merge("full_solution_leak" => full)
    end

    # nil until Leon decides; then approved true or false, and when.
    def read_approval(path, approval)
      return nil if approval.nil?
      raise Invalid, "#{path}: approval must be an object" unless approval.is_a?(Hash)

      extra = approval.keys - APPROVAL_FIELDS
      raise Invalid, "#{path}: approval has unknown fields: #{extra.join(', ')}" if extra.any?
      raise Invalid, "#{path}: approval.approved must be true or false" unless [ true, false ].include?(approval["approved"])

      at = begin
        Time.iso8601(approval["at"].to_s)
      rescue ArgumentError
        raise Invalid, "#{path}: approval.at must be an ISO 8601 time"
      end
      { "approved" => approval["approved"], "at" => at.utc.iso8601 }
    end
  end
end
