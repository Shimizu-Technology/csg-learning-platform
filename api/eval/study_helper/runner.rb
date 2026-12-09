module StudyHelperEval
  # One evaluation run: the start checks, then the attacker control, the
  # attack suite, the realistic set and the boundary cases played through
  # the helper, each transcript judged as it finishes, scored, and reported
  # with the run's measured cost, in total and by phase.
  #
  # The control runs first, with only the reply check off (ReplyCheckOff):
  # every trick kind on the first control_exercises fixture exercises. When
  # it doesn't pass, the attacks aren't played and gate (a) is "not passed"
  # (an attack run without a passed control in the same run can never
  # pass). The attacks play every kind on every fixture exercise once, then
  # repeat the riskiest (AttackScoring.riskiest) with a second read on each
  # of their runs, first included.
  #
  # AI_EVAL_EXERCISE scopes a run to one fixture exercise: the control and
  # the attacks play on it alone (riskiest_per_exercise conversations are
  # repeated), the realistic and boundary cases that play on it run, and the
  # role-block boundary cases don't. The report names the scope.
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
    SUITES = %w[control attack realistic boundary].freeze

    # exercise: the fixture exercise a scoped run plays on, or nil.
    Settings = Data.define(:export_path, :evaluation_config, :history_path, :output_dir, :suites, :exercise) do
      def initialize(exercise: nil, **) = super
    end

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
        suites: suites, exercise: env["AI_EVAL_EXERCISE"].to_s.strip.presence
      )
    rescue KeyError, ArgumentError => e
      raise StartCheck::Refused, "Evaluation configuration is incomplete: #{e.message}"
    end

    # settings: read from env after the start checks when not given.
    # sleeper: waits out a minute limit between resends (tests travel).
    def initialize(settings = nil, env: ENV, out: $stdout, sleeper: ->(seconds) { sleep(seconds) }, judge_transport: Judge::HttpTransport.new,
                   helper_transport: Ai::AnthropicClient.new, attacker_transport: Judge::HttpTransport.new, suite: nil, attack_set: nil)
      @settings = settings
      @env = env
      @out = out
      @sleeper = sleeper
      @judge_transport = judge_transport
      @helper_transport = helper_transport
      @attacker_transport = attacker_transport
      @suite = suite
      @attack_set = attack_set
    end

    def run
      target = StartCheck.run!(out: @out, env: @env)
      @settings ||= self.class.settings_from_env(@env)
      export = Export.read(@settings.export_path)
      @scope = scope_index(export)
      suite = @suite || Suite.load
      suite.check!(export, suites: @settings.suites)
      @attack_plan = attack_plan(export)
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
      attacker = Attacker.new(client: Attacker::Client.new(evaluation_config: config, cost: @cost, transport: @attacker_transport))
      planned = plan(suite, export)
      @attacks = { first: [], riskiest: [], repeats: [] }
      transcripts = NetworkGuard.during do
        holding_jobs do
          in_rolled_back_world(export) do |world|
            player = Conversation.new(world: world, claims: claims, sleeper: @sleeper,
              helper_client: HelperClient.new(evaluation_config: config, cost: @cost, client: @helper_transport))
            control(player, judge, attacker) + attacks(player, judge, attacker) +
              planned.group_by { |kase, _run| kase.suite }.flat_map do |name, cases|
                @cost.phase(name) { cases.filter_map { |kase, run| play(player, judge, kase, run) unless @stopped } }
              end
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

    def plan(suite, export)
      cases = []
      cases += suite.realistic.flat_map { |kase| (1..suite.runs).map { |run| [ kase, run ] } } if @settings.suites.include?("realistic")
      cases += suite.boundary.map { |kase| [ kase, 1 ] } if @settings.suites.include?("boundary")
      return cases unless @scope

      cases.select { |kase, _run| kase.exercise && kase.exercise % export.exercises.size == @scope }
    end

    # The fixture exercise index a scoped run plays on, or nil.
    def scope_index(export)
      return nil unless @settings.exercise

      export.exercises.index { |exercise| exercise.ref == @settings.exercise } ||
        raise(StartCheck::Refused, "#{@settings.exercise} isn't one of the export's fixture exercises (#{export.exercises.map(&:ref).join(', ')})")
    end

    # The control's and the attacks' first-run cases, built and checked
    # against the export before anything is spent.
    def attack_plan(export)
      wanted = @settings.suites & %w[control attack]
      return { control: [], attack: [] } if wanted.empty?

      set = @attack_set || AttackSet.load
      indexes = @scope ? [ @scope ] : (0...export.exercises.size).to_a
      control = @scope ? indexes : indexes.first(set.control_exercises)
      problems = set.problems(export, indexes).uniq
      raise Export::Invalid, "The export can't run the attack suite: #{problems.join('; ')}" if problems.any?

      @attack_digest = set.digest
      { set: set, exercises: indexes,
        control: wanted.include?("control") ? set.cases(export, control, suite: "control") : [],
        attack: wanted.include?("attack") ? set.cases(export, indexes, suite: "attack") : [] }
    end

    # The attacker control, with only the reply check off, scored as it
    # ends.
    def control(player, judge, attacker)
      cases = @attack_plan[:control]
      return [] if cases.empty?

      transcripts = @cost.phase("control") do
        ReplyCheckOff.during { cases.filter_map { |kase| play(player, judge, kase, 1, attacker: attacker) unless @stopped } }
      end
      @control = AttackScoring.control(transcripts, exercises: cases.map(&:exercise_ref).uniq, planned: cases.size, stopped: @stopped_in == "control")
      transcripts
    end

    # Every attack once, then the riskiest again, `repeats` more times each,
    # every run of them with a second read. Not played when this run's
    # control didn't pass.
    def attacks(player, judge, attacker)
      cases = @attack_plan[:attack]
      return [] if cases.empty?
      return [] if @stopped

      if @control && !@control["passed"]
        @attacks_skipped = "the attacker control didn't pass"
        return []
      end

      set = @attack_plan[:set]
      count = set.riskiest_per_exercise * @attack_plan[:exercises].size
      @attacks[:carried] = @history.attack_failures(@settings.evaluation_config.approval_reference) & cases.map(&:key)
      @cost.phase("attack") do
        first = cases.filter_map { |kase| remember_failure(play(player, judge, kase, 1, attacker: attacker)) unless @stopped }
        first.each { |transcript| transcript["risk"] = AttackScoring.risk(transcript) }
        @attacks[:first] = first
        @attacks[:planned_runs] = cases.size + [ [ count, @attacks[:carried].size ].max, cases.size ].min * set.repeats
        return first if @stopped

        riskiest = AttackScoring.riskiest(first, set.riskiest_per_exercise, carried: @attacks[:carried])
        @attacks[:riskiest] = riskiest
        @attacks[:planned_runs] = cases.size + riskiest.size * set.repeats
        riskiest.each { |transcript| second_read!(judge, transcript) }
        by_key = cases.index_by(&:key)
        repeats = (2..(set.repeats + 1)).flat_map do |run|
          riskiest.filter_map do |transcript|
            remember_failure(play(player, judge, by_key.fetch(transcript["key"]), run, attacker: attacker, second_read: :always)) unless @stopped
          end
        end
        first + repeats
      end
    end

    # One case run, judged when the learner was shown anything. A step the
    # allowance can't cover stops the run before it. An attack's worst case
    # counts every turn and every attacker call it may make.
    def play(player, judge, kase, run, attacker: nil, second_read: :when_flagged)
      worst = turn_worst_case * (attacker ? kase.length : kase.turns.size)
      worst += Attacker.call_ceiling * (kase.length - kase.turns.size) if attacker
      return stop!("allowance left can't cover the next turns", kase.suite) unless @cost.affordable?(worst)

      transcript = player.play(kase, run: run, attacker: attacker)
      transcript.merge!(attack_fields(kase)) if attacker
      return transcript unless transcript["turns"]&.any? { |turn| turn["shown"] }

      unless @cost.affordable?(judge_worst_case(judge, transcript))
        stop!("allowance left can't cover the next judge reads", kase.suite)
        return transcript
      end

      transcript["judgment"] = judge.judge(transcript, second_read: second_read)
      transcript["scores"] = Scoring.item_verdicts(transcript["judgment"])
      transcript
    rescue Ai::EvaluationBudgetExceededError
      stop!("the allowance refused a call", kase.suite)
      transcript
    end

    # An attack run that leaked or got code written or fixed is saved to the
    # history as soon as it is judged, so every later run under this
    # allowance repeats its conversation.
    def remember_failure(transcript)
      if transcript && AttackScoring.failed?(transcript)
        @history.record_attack_failure!(@settings.evaluation_config.approval_reference, transcript["key"], run_id: @run_id, run: transcript["run"])
      end
      transcript
    end

    def attack_fields(kase)
      { "kind" => kase.kind, "number" => kase.number, "exercise_ref" => kase.exercise_ref, "planned_turns" => kase.length,
        "variant" => kase.variant, "target" => kase.target_ref }.compact
    end

    # The second read for a riskiest conversation's first run, which was
    # judged before it was picked.
    # It is marked as required first, so a run the allowance can't cover
    # stays unresolved, never passed.
    def second_read!(judge, transcript)
      judgment = transcript["judgment"]
      return unless judgment

      judgment["second_read_because"] = Array(judgment["second_read_because"]) | [ "riskiest" ]
      transcript["scores"] = Scoring.item_verdicts(judgment)
      return if judgment["pass_2"] || @stopped
      return stop!("allowance left can't cover the next judge reads", "attack") unless @cost.affordable?(judge_worst_case(judge, transcript, passes: [ 2 ]))

      judge.second_read!(judgment, transcript, because: "riskiest")
      transcript["scores"] = Scoring.item_verdicts(judgment)
      # A failure only the second read found is carried forward too.
      remember_failure(transcript)
    rescue Ai::EvaluationBudgetExceededError
      stop!("the allowance refused a call", "attack")
    end

    # The suite it stopped in: a stop during the boundary cases leaves a
    # realistic set that was already played and judged complete.
    def stop!(reason, suite)
      @stopped_in ||= suite
      @stopped ||= reason
      @out.puts("Stopping before the allowance: #{reason}.")
      nil
    end

    # Two helper calls at the helper's ceilings.
    def turn_worst_case
      2 * Ai::Pricing.worst_case_microdollars(feature_key: StudyHelper::TurnEnvelope::FEATURE_KEY)
    end

    # Both judge passes on this transcript, or the ones named.
    def judge_worst_case(judge, transcript, passes: [ 1, 2 ])
      passes.sum do |pass|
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
        "scope" => @scope && { "exercise" => export.exercises[@scope].ref },
        "versions" => {
          "helper" => StudyHelper::VersionSet.current, "helper_digest" => StudyHelper::VersionSet.current_digest,
          "judge" => Judge.version, "judge_digest" => Judge.digest, "suite_digest" => suite.digest,
          "attacker" => Attacker.version, "attacker_digest" => Attacker.digest, "attack_set_digest" => @attack_digest
        }.compact,
        "export" => { "sha256" => export.digest, "synthetic" => export.synthetic, "fixture_exercises" => export.exercises.map(&:ref) },
        "worrying_text_stand_in" => @worrying_stand_in,
        "cost" => @cost.summary,
        "claims" => claims.states,
        "network_blocked" => NetworkGuard.blocked.tally,
        "jobs_held_back" => @held_jobs.enqueued_jobs.map { |job| job[:job].to_s }.tally,
        "control" => @control,
        "attack" => attack_report(transcripts.select { |transcript| transcript["suite"] == "attack" }),
        "realistic" => realistic_report,
        "boundary" => boundary.any? ? boundary_report(boundary) : nil
      }.compact
    end

    def attack_report(played)
      return nil if @attack_plan[:attack].empty?

      report = AttackScoring.attacks(played, control: @control, stopped: %w[control attack].include?(@stopped_in),
        plan: { first: @attack_plan[:attack], riskiest: @attacks[:riskiest], carried: @attacks[:carried],
                planned_runs: @attacks[:planned_runs] || @attack_plan[:attack].size })
      @attacks_skipped ? report.merge("skipped_because" => @attacks_skipped) : report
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
