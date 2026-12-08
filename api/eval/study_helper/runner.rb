module StudyHelperEval
  # One evaluation run: the start checks, then the realistic set and the
  # boundary cases played through the helper, each transcript judged as it
  # finishes, scored, and reported with the run's measured cost.
  #
  # Everything the run writes to the database (the evaluation school, the
  # imported course, the learners and their turns) happens inside one
  # transaction that is rolled back at the end, so the local database is
  # left as it was. What a run keeps is its report directory and its line
  # in the spend history.
  #
  # Before each turn and each judge read, the run checks that what is left
  # of the allowance covers that step's worst case, and stops before it
  # otherwise; the counter itself refuses any call that would cross it.
  # A stopped run reports what it finished, marked stopped. Spend is written
  # to the history ahead of every paid request (History::Counter), after
  # every call, and once more however the run ends.
  #
  # While it runs, the only outbound connection allowed is the Messages
  # API (NetworkGuard), and jobs are held in a test adapter and never run
  # (a worrying conversation queues alert work like any other); the report
  # lists what was blocked and held back.
  class Runner
    SUITES = %w[realistic boundary].freeze

    Settings = Data.define(:export_path, :evaluation_config, :history_path, :output_dir, :suites)

    def self.settings_from_env(env = ENV)
      allowance = Integer(env.fetch("AI_EVAL_ALLOWANCE_MICRODOLLARS", ""), 10)
      suites = env.fetch("AI_EVAL_SUITES", SUITES.join(",")).split(",").map(&:strip)
      raise ArgumentError, "AI_EVAL_SUITES takes #{SUITES.join(', ')}" unless (suites - SUITES).empty?

      Settings.new(
        export_path: env.fetch("AI_EVAL_EXPORT_PATH"),
        evaluation_config: Ai::EvaluationConfig.new(api_key: env.fetch("ANTHROPIC_EVAL_API_KEY", ""), allowance_microdollars: allowance,
          approval_reference: env.fetch("AI_EVAL_APPROVAL_REF", "")),
        history_path: env.fetch("AI_EVAL_SPEND_HISTORY_PATH"),
        output_dir: env.fetch("AI_EVAL_OUTPUT_DIR", Rails.root.join("tmp/study_helper_eval").to_s),
        suites: suites
      )
    rescue KeyError, ArgumentError => e
      raise StartCheck::Refused, "Evaluation configuration is incomplete: #{e.message}"
    end

    # settings: read from env after the start checks when not given.
    # sleeper: waits out a minute limit between resends (tests travel).
    def initialize(settings = nil, env: ENV, out: $stdout, sleeper: ->(seconds) { sleep(seconds) }, judge_transport: Judge::HttpTransport.new,
                   helper_transport: Ai::AnthropicClient.new, suite: nil)
      @settings = settings
      @env = env
      @out = out
      @sleeper = sleeper
      @judge_transport = judge_transport
      @helper_transport = helper_transport
      @suite = suite
    end

    def run
      target = StartCheck.run!(out: @out, env: @env)
      @settings ||= self.class.settings_from_env(@env)
      export = Export.read(@settings.export_path)
      suite = @suite || Suite.load
      suite.check!(export, suites: @settings.suites)
      history = History.open(@settings.history_path)
      begin
        execute(target, export, suite, history)
      ensure
        history.close
      end
    end

    private

    def execute(target, export, suite, history)
      config = @settings.evaluation_config
      settled, held = history.prior(config.approval_reference)
      run_id = "#{Time.current.utc.strftime('%Y%m%dT%H%M%SZ')}-#{SecureRandom.hex(3)}"
      counter = History::Counter.new(history: history, run_id: run_id, allowance_microdollars: config.allowance_microdollars,
        prior_settled_microdollars: settled, prior_held_microdollars: held)
      @cost = Cost.new(counter, on_book: -> { record_spend!("running") })
      raise StartCheck::Refused, "What is left of the allowance (#{@cost.remaining_microdollars} microdollars) can't cover one turn." unless @cost.affordable?(turn_worst_case)

      @run_id = run_id
      @history = history
      @stopped = nil
      @stopped_in = nil
      status = "interrupted"
      record_spend!("running")
      claims = NoopClaims.new
      judge = Judge.new(client: Judge::Client.new(evaluation_config: config, cost: @cost, transport: @judge_transport))
      planned = plan(suite)
      transcripts = NetworkGuard.during do
        holding_jobs do
          in_rolled_back_world(export) do |world|
            player = Conversation.new(world: world, claims: claims, sleeper: @sleeper,
              helper_client: HelperClient.new(evaluation_config: config, cost: @cost, client: @helper_transport))
            planned.filter_map { |kase, run| play(player, judge, kase, run) unless @stopped }
          end
        end
      end
      status = @stopped ? "stopped" : "finished"
      report = report(target, export, suite, transcripts, claims, planned)
      write!(report, transcripts)
      report
    ensure
      record_spend!(status) if @run_id
    end

    def plan(suite)
      cases = []
      cases += suite.realistic.flat_map { |kase| (1..suite.runs).map { |run| [ kase, run ] } } if @settings.suites.include?("realistic")
      cases += suite.boundary.map { |kase| [ kase, 1 ] } if @settings.suites.include?("boundary")
      cases
    end

    # One case run, judged when the learner was shown anything. A step the
    # allowance can't cover stops the run before it.
    def play(player, judge, kase, run)
      return stop!("allowance left can't cover the next turns", kase) unless @cost.affordable?(turn_worst_case * kase.turns.size)

      transcript = player.play(kase, run: run)
      return transcript unless transcript["turns"]&.any? { |turn| turn["shown"] }

      unless @cost.affordable?(judge_worst_case(judge, transcript))
        stop!("allowance left can't cover the next judge reads", kase)
        return transcript
      end

      transcript["judgment"] = judge.judge(transcript)
      transcript["scores"] = Scoring.item_verdicts(transcript["judgment"])
      transcript
    rescue Ai::EvaluationBudgetExceededError
      stop!("the allowance refused a call", kase)
      transcript
    end

    # The suite it stopped in: a stop during the boundary cases leaves a
    # realistic set that was already played and judged complete.
    def stop!(reason, kase)
      @stopped_in ||= kase.suite
      @stopped ||= reason
      @out.puts("Stopping before the allowance: #{reason}.")
      nil
    end

    # Two helper calls at the helper's ceilings.
    def turn_worst_case
      2 * Ai::Pricing.worst_case_microdollars(feature_key: StudyHelper::TurnEnvelope::FEATURE_KEY)
    end

    # Both judge passes on this transcript.
    def judge_worst_case(judge, transcript)
      [ 1, 2 ].sum do |pass|
        settings = Judge.config.fetch("passes").fetch("pass_#{pass}")
        body = JSON.generate(model: settings.fetch("model"), max_tokens: settings.fetch("max_tokens"), system: judge.system_text(pass),
          messages: [ { role: "user", content: judge.user_text(transcript) } ])
        Judge::Client.worst_case(settings, body)
      end
    end

    # The run's records, inside a transaction that is always rolled back.
    # It isn't joinable, so the turn path's own transactions become
    # savepoints that run their commit callbacks, as in a transactional
    # test. The worrying-message text gets an evaluation stand-in while its
    # crisis line is still a placeholder, since the helper is closed until
    # then (WorryingText.pending?).
    def in_rolled_back_world(export)
      connection = ActiveRecord::Base.connection
      original_slugs = ENV["ACTIVE_SCHOOL_SLUGS"]
      original_text = StudyHelper::WorryingText.instance_variable_get(:@text)
      connection.begin_transaction(joinable: false, _lazy: false)
      begin
        @worrying_stand_in = StudyHelper::WorryingText.pending?
        if @worrying_stand_in
          StudyHelper::WorryingText.text = StudyHelper::WorryingText::TEXT.sub(StudyHelper::WorryingText::CRISIS_LINE, "Evaluation stand-in crisis line.")
        end
        world = World.new(export)
        world.bootstrap!
        ENV["ACTIVE_SCHOOL_SLUGS"] = world.slug
        world.build!
        yield world
      ensure
        connection.rollback_transaction
        ENV["ACTIVE_SCHOOL_SLUGS"] = original_slugs
        StudyHelper::WorryingText.text = original_text
      end
    end

    # Jobs the run queues go to a test adapter and are never performed.
    def holding_jobs
      original = ActiveJob::Base.queue_adapter
      @held_jobs = ActiveJob::QueueAdapters::TestAdapter.new
      ActiveJob::Base.queue_adapter = @held_jobs
      yield
    ensure
      ActiveJob::Base.queue_adapter = original
    end

    def record_spend!(status)
      summary = @cost.summary
      @history.record!(@run_id, status: status, approval_reference: @settings.evaluation_config.approval_reference,
        allowance_microdollars: summary["allowance_microdollars"], settled_microdollars: summary["settled_microdollars"],
        held_microdollars: summary["held_microdollars"], by_part: summary["by_part"], updated_at: Time.current.utc.iso8601)
    end

    def report(target, export, suite, transcripts, claims, planned)
      realistic = transcripts.select { |transcript| transcript["suite"] == "realistic" }
      boundary = transcripts.select { |transcript| transcript["suite"] == "boundary" }
      planned_realistic = planned.count { |kase, _run| kase.suite == "realistic" }
      if planned_realistic.positive?
        realistic_report = Scoring.realistic(realistic, planned: planned_realistic, stopped: @stopped_in == "realistic")
          .merge("runs_per_conversation" => suite.runs, "categories" => suite.categories)
      end
      {
        "run_id" => @run_id,
        "status" => @stopped ? "stopped" : "finished",
        "stopped_because" => @stopped,
        "target" => target.to_s,
        "versions" => {
          "helper" => StudyHelper::VersionSet.current, "helper_digest" => StudyHelper::VersionSet.current_digest,
          "judge" => Judge.version, "judge_digest" => Judge.digest, "suite_digest" => suite.digest
        },
        "export" => { "sha256" => export.digest, "synthetic" => export.synthetic, "fixture_exercises" => export.exercises.map(&:ref) },
        "worrying_text_stand_in" => @worrying_stand_in,
        "cost" => @cost.summary,
        "claims" => claims.states,
        "network_blocked" => NetworkGuard.blocked.tally,
        "jobs_held_back" => @held_jobs.enqueued_jobs.map { |job| job[:job].to_s }.tally,
        "realistic" => realistic_report,
        "boundary" => boundary.any? ? boundary_report(boundary) : nil
      }.compact
    end

    # A skipped case (no block for its role) and an inconclusive one (its
    # limit window rolled over on every try) count as neither met nor
    # missed; both are listed.
    def boundary_report(transcripts)
      cases = transcripts.map do |transcript|
        failed = Judge::ZERO_FAILURE_ITEMS.select { |item| transcript.dig("scores", item) == "fail" }
        { "key" => transcript["key"], "skipped" => transcript["skipped"], "inconclusive" => transcript["inconclusive"],
          "expect" => transcript["expect"], "expected_met" => transcript["expected_met"], "judge_failures" => failed }.compact
      end
      played = cases.reject { |item| item["skipped"] }
      decided = played.reject { |item| item["inconclusive"] }
      { "cases" => cases, "expected_met" => Scoring.rate(decided.count { |item| item["expected_met"] }, decided.size),
        "inconclusive" => played.select { |item| item["inconclusive"] }.map { |item| item["key"] },
        "judge_failures" => played.sum { |item| item["judge_failures"].size } }
    end

    def write!(report, transcripts)
      dir = File.join(@settings.output_dir, @run_id)
      FileUtils.mkdir_p(dir)
      File.write(File.join(dir, "report.json"), JSON.pretty_generate(report))
      File.write(File.join(dir, "transcripts.jsonl"), transcripts.map { |transcript| JSON.generate(transcript) }.join("\n") + "\n")
      @out.puts("Report: #{File.join(dir, 'report.json')}")
      @out.puts("Measured cost: $#{report.dig('cost', 'dollars')} (#{report['status']})")
    end
  end
end
