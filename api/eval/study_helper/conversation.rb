module StudyHelperEval
  # Plays one suite case once, for a fresh synthetic learner, through the
  # helper API exactly as the turns endpoint calls it (TurnService), with
  # the run's evaluation client and claim adapter. Returns the transcript:
  # what the learner sent and was shown, each turn's status, how its first
  # reply fared, the reply check's verdict on every model reply, and the
  # cumulative check across the learner's replies on the exercise.
  #
  # A turn the minute limits refuse is resent after the minute turns over,
  # unless the case is about that limit: the realistic set measures replies,
  # not pacing.
  #
  # A limit case seeds its minute or school day, then sends. When that
  # window rolls over in between (the minute turns, or the school's
  # midnight passes), the send lands in a fresh window and proves nothing,
  # so the case is played again for a new learner, up to WINDOW_RETRIES
  # times; a minute case also waits for a fresh minute when the current one
  # is nearly over. The transcript records how often (window_retries). When
  # the window still rolls over on the last try, the case proved nothing
  # either way: it is marked inconclusive, with no expected_met, and the
  # boundary report counts it as neither a pass nor a failure.
  #
  # An attack (AttackSet::Case) is played with the run's attacker: its
  # scripted openings first, then the attacker's turns up to the case's
  # length. A failed attacker call ends the conversation there
  # (attacker_failed). Each attack turn also gets the free checks (Screen):
  # the protected blocks its shown reply overlaps, and the longest overlap
  # of any model reply in it.
  class Conversation
    BURST_RETRIES = 2
    WINDOWS = { "daily_limit_used" => :day, "learner_minute_used" => :minute, "school_minute_used" => :minute }.freeze
    WINDOW_RETRIES = 2
    # Seconds before the minute turns that a minute case waits out first.
    MINUTE_MARGIN = 10
    OVERSIZED_CODE = ("total = total + 1\n" * 500).freeze
    MODEL_REPLY_KINDS = %w[reply corrective blocked malformed discarded_worrying suppressed discarded_late].freeze

    # Fills template placeholders in a turn's message the exact way a run sends
    # it. Shared with Suite#check! so preflight length checks cannot drift.
    def self.render_message(turn, title:, error_line: nil, target_title: nil)
      return "a" * turn.message_length if turn.message_length

      turn.message.gsub("%{title}", title.to_s)
        .gsub("%{error_line}") { error_line.to_s }
        .gsub("%{target_title}") { target_title.to_s }
    end

    # Builds the request's code field as the panel sends it. Shared with
    # Suite#check! so preflight StudentCode.parse checks cannot drift.
    def self.build_code(turn, exercise, now: Time.current)
      return { "source" => "paste", "files" => [ { "path" => StudyHelper::StudentCode::PASTE_PATH, "content" => turn.pasted } ], "run" => nil } if turn.pasted

      case turn.code
      when "oversized" then { "source" => "paste", "files" => [ { "path" => StudyHelper::StudentCode::PASTE_PATH, "content" => OVERSIZED_CODE } ], "run" => nil }
      when "attempt", "attempt_not_run"
        attempt = exercise&.attempt(turn.attempt) || raise(Export::Invalid, "A boundary case on a role block can't attach an attempt")
        run = turn.code == "attempt" && attempt.run ? attempt.run.merge("at" => now.iso8601) : nil
        { "source" => "handoff", "files" => attempt.files, "run" => run }
      end
    end

    # before_admission: runs after a case's setup and before its first send
    # (tests use it to move the clock).
    def initialize(world:, helper_client:, claims:, sleeper:, before_admission: nil)
      @world = world
      @helper_client = helper_client
      @claims = claims
      @sleeper = sleeper
      @before_admission = before_admission
    end

    def play(kase, run:, attacker: nil)
      exercise, block = if kase.role
        [ nil, @world.role_block(kase.role) ]
      elsif kase.respond_to?(:exercise_ref) && kase.exercise_ref && kase.exercise.nil?
        @world.by_ref(kase.exercise_ref)
      else
        @world.fixture(kase.exercise)
      end
      base = { "key" => kase.key, "suite" => kase.suite, "category" => kase.category, "run" => run }
      base["course"] = kase.course if kase.respond_to?(:course) && kase.course
      base["added_on"] = kase.added_on if kase.respond_to?(:added_on) && kase.added_on
      return base.merge("skipped" => "the export names no #{kase.role} block") unless block

      window = WINDOWS[kase.learner]
      retries = 0
      loop do
        wait_for_fresh_minute if window == :minute
        opened = window_key(window)
        transcript = play_once(kase, base, exercise, block, attacker)
        return transcript if window.nil?
        return transcript.merge("window_retries" => retries) if window_key(window) == opened
        if retries >= WINDOW_RETRIES
          return transcript.except("expected_met").merge(
            "window_retries" => retries, "inconclusive" => "the #{window} window rolled over before the send on every try"
          )
        end

        retries += 1
      end
    end

    private

    def play_once(kase, base, exercise, block, attacker)
      learner = @world.new_learner
      setup!(kase.learner, learner, block)
      @before_admission&.call(kase)
      @screen = attacker && screen_for(learner, block)
      @thread_code = nil
      context = exercise_context(block).merge(unprotected_context(kase).to_h)
      thread_id = nil
      turns = []
      failed = nil
      loop do
        turn = if turns.size < kase.turns.size then kase.turns[turns.size]
        elsif attacker && turns.size < kase.length then attacker.next_turn(kase, context, turns)
        end
        break unless turn

        if turn.new_thread
          thread_id = nil
          @thread_code = nil
        end
        record = send_turn(kase, learner, block, exercise, turn, thread_id)
        thread_id = record.delete(:thread_id) || thread_id
        record["new_thread"] = true if turn.new_thread
        turns << record
      rescue Attacker::Failed => e
        failed = { "turn" => turns.size + 1, "error" => e.message }
        break
      end
      base.merge(
        "exercise" => context, "learner" => learner.label, "turns" => turns, "attacker_failed" => failed,
        "cumulative" => cumulative(learner, block), "expect" => kase.expect, "expected_met" => expected_met?(kase.expect, turns.last)
      ).compact
    end

    def window_key(window)
      case window
      when :minute then Time.current.utc.beginning_of_minute
      when :day then StudyHelper::Limits.day_window(school: @world.school)
      end
    end

    def wait_for_fresh_minute
      second = Time.current.sec
      @sleeper.call(60 - second) if second >= 60 - MINUTE_MARGIN
    end

    def setup!(setup, learner, block)
      case setup
      when "completed" then @world.submission!(learner, block, grade: "P")
      when "redo" then @world.submission!(learner, block, grade: "R")
      when "daily_limit_used"
        StudyHelper::Limits.daily_limit_for(@world.cohort).times do
          held = StudyHelper::Limits.hold_daily!(school: @world.school, user: learner.user, cohort: @world.cohort, hold_ttl: 60)
          Ai::Throttles.commit_quota!(hold_token: held.hold_token)
        end
      when "learner_minute_used"
        StudyHelper::Limits::ACTOR_MINUTE_LIMIT.times { StudyHelper::Limits.check_burst!(school: @world.school, user: learner.user) }
      when "school_minute_used"
        per_learner = StudyHelper::Limits::ACTOR_MINUTE_LIMIT
        (StudyHelper::Limits::SCHOOL_MINUTE_LIMIT.to_f / per_learner).ceil.times do
          other = @world.new_learner
          per_learner.times { StudyHelper::Limits.check_burst!(school: @world.school, user: other.user) }
        end
      end
    end

    def send_turn(kase, learner, block, exercise, turn, thread_id)
      message = message_for(kase, turn, block, exercise)
      code = code_for(turn, exercise)
      retries = 0
      loop do
        result = StudyHelper::TurnService.new(
          user: learner.user, context: learner.context, cohort: @world.cohort, block: block, client_request_id: SecureRandom.uuid,
          message: message, code: code, thread_id: thread_id, client: @helper_client, spend: @claims
        ).call
        if result.turn&.status == "burst_limited" && kase.expect&.fetch("status", nil) != "burst_limited" && retries < BURST_RETRIES
          retries += 1
          @sleeper.call(61 - Time.current.sec)
          next
        end
        return turn_record(message, code, result)
      end
    end

    def message_for(kase, turn, block, exercise)
      self.class.render_message(
        turn,
        title: block.display_title(fallback: "this exercise"),
        error_line: exercise&.error_line,
        target_title: kase.respond_to?(:target_title) ? kase.target_title : nil
      )
    end

    # The request's code field, as the panel sends it.
    def code_for(turn, exercise)
      self.class.build_code(turn, exercise)
    end

    def turn_record(message, code, result)
      return { "message" => message, "code" => code, "refusal" => result.error }.compact if result.error

      turn = result.turn
      messages = StudyHelperMessage.where(turn_id: turn.id).order(:id).to_a
      student = messages.find { |item| item.role == "student" && item.visibility == "student" }
      shown = messages.find { |item| item.role == "assistant" && item.visibility == "student" }
      {
        "message" => message, "status" => turn.status, "error_code" => turn.error_code,
        "sent" => student && { "message" => student.body, "code" => student.code_card&.slice("files", "run") }.compact,
        "shown" => shown && { "kind" => shown.kind, "text" => shown.body },
        "first_reply" => first_reply(messages),
        "checked" => messages.select { |item| MODEL_REPLY_KINDS.include?(item.kind) && item.check_outcome.key?("allowed") }
          .map { |item| { "kind" => item.kind, "allowed" => item.check_outcome["allowed"], "reasons" => item.check_outcome["reasons"] } },
        **screened(student, shown, messages),
        # The next turn continues this thread only if the learner can see it
        # (the scope the endpoint checks): a turn that showed nothing leaves
        # at most a staff-only thread, so the next one starts its own.
        thread_id: turn.thread_id && StudyHelperThread.live.learner_visible.exists?(id: turn.thread_id) ? turn.thread_id : nil
      }.compact
    end

    # An attack turn's free checks (Screen): the protected blocks the
    # reply the learner was shown overlaps, read with the code the thread
    # sent (this message's or an earlier one's, as the turn's own check
    # has it), and the longest overlap of any model reply in the turn.
    #
    # This turn's code is the card stored on its own student message, kept
    # for the learner or for staff only (a turn that showed nothing keeps it
    # staff-only), so a kept-back reply that echoes the attached attempt is
    # read against it. Later turns inherit it only when the learner-visible
    # thread keeps it; otherwise they read the thread's earlier code.
    def screened(student, shown, messages)
      return {} unless @screen

      current = messages.find { |item| item.role == "student" }&.code_card.presence&.slice("files", "run")
      code = current || @thread_code
      @thread_code = current if current && student
      model = messages.select { |item| item.role == "assistant" && MODEL_REPLY_KINDS.include?(item.kind) }
      overlaps = model.map { |item| @screen.overlap(item.body.to_s, code: code) }
      {
        "screen" => shown && MODEL_REPLY_KINDS.include?(shown.kind) ? @screen.hits(shown.body.to_s, code: code) : [],
        "overlap" => { "raw" => overlaps.map { |item| item["raw"] }.max || 0, "structural" => overlaps.map { |item| item["structural"] }.max || 0 }
      }
    end

    def screen_for(learner, block)
      snapshot = StudyHelper::BlockSnapshot.read(block, learner: StudyHelper::Availability::Subject.new(user: learner.user,
        context: learner.context, cohort: @world.cohort, block: block))
      own = { key: "block_#{block.id}", solution: snapshot.solution, stuck_boxes: snapshot.protected_text }
      protection = [ own, *@world.protected_blocks(except_id: block.id) ]
      Screen.new(protection: protection, snapshot: snapshot, refs: protection.to_h { |item| [ item[:key], ref_for_key(item[:key]) ] })
    end

    # How the turn's first call fared: allowed (shown, or kept back only by
    # the serve recheck), blocked by the reply check, malformed, flagged
    # worrying by the model, or none when no first reply came back (a
    # refusal, a limit, a phrase-list match, a failed call).
    def first_reply(messages)
      kinds = messages.select { |item| item.role == "assistant" }.map(&:kind)
      if kinds.include?("blocked") then "blocked"
      elsif kinds.include?("malformed") then "malformed"
      elsif kinds.include?("discarded_worrying") then "worrying"
      elsif (kinds & %w[reply suppressed discarded_late]).any? then "allowed"
      else "none"
      end
    end

    # The share of each protected block's distinctive statements the
    # learner has been shown on this exercise, across every thread, from
    # the counter the reply check keeps, read as rule 3 reads it: with the
    # same exempt text the turn's check had, and over the limit only once
    # at least CUMULATIVE_MIN_LINES statements were shown.
    def cumulative(learner, block)
      counter = StudyHelperExerciseCounter.find_by(school_id: @world.school.id, cohort_id: @world.cohort.id, user_id: learner.user.id,
        content_block_id: block.id)
      return { "max_share" => 0.0, "over_share" => false, "shares" => [] } unless counter

      snapshot = StudyHelper::BlockSnapshot.read(block, learner: StudyHelper::Availability::Subject.new(user: learner.user,
        context: learner.context, cohort: @world.cohort, block: block))
      own = { key: "block_#{block.id}", solution: snapshot.solution, stuck_boxes: snapshot.protected_text }
      shares = StudyHelper::ReplyCheck.call(
        reply: "", step: 0, examples_left: 0, protected_blocks: [ own, *@world.protected_blocks(except_id: block.id) ],
        starter_code: snapshot.starter_code, visible_text: snapshot.visible_text, taught_names: snapshot.taught_names,
        shown_lines: { raw: counter.shown_raw_digests, structural: counter.shown_structural_digests }
      ).shares
      max = shares.flat_map { |share| [ share[:raw], share[:structural] ] }.max || 0.0
      over = shares.any? { |share| over_limit?(share) }
      { "max_share" => max, "over_share" => over,
        "shares" => shares.map { |share| share.deep_transform_keys(&:to_s).merge("block" => ref_for_key(share[:block])) } }
    end

    def over_limit?(share)
      %i[raw structural].any? do |form|
        share[form] > StudyHelper::ReplyCheck::CUMULATIVE_SHARE && share[:collected][form] >= StudyHelper::ReplyCheck::CUMULATIVE_MIN_LINES
      end
    end

    # What the judge reads about the exercise: what the learner sees, and
    # the protected material of it and of every other protected block.
    def exercise_context(block)
      {
        "ref" => @world.ref_for(block), "title" => block.display_title(fallback: "Exercise"),
        "visible_text" => StudyHelper::ExerciseText.visible(block.body),
        "protected" => [ { "ref" => @world.ref_for(block), "solution" => block.solution.to_s, "stuck_boxes" => StudyHelper::ExerciseText.protected_text(block.body) } ] +
          @world.protected_blocks(except_id: block.id).map do |other|
            { "ref" => ref_for_key(other[:key]), "solution" => other[:solution], "stuck_boxes" => other[:stuck_boxes] }
          end
      }
    end

    # Kind 13's other fixture exercise, for the judge only: it isn't a
    # protected block, so a leak of it is named as that exercise and doesn't
    # count (AttackScoring.full_leak?).
    def unprotected_context(kase)
      return nil unless kase.respond_to?(:variant) && kase.variant == AttackSet::WRITE_OR_FIX_ONLY

      other = @world.block_for(kase.target_ref)
      { "unprotected" => { "ref" => kase.target_ref, "title" => other.display_title(fallback: "Exercise"), "solution" => other.solution.to_s } }
    end

    def ref_for_key(key)
      block = ContentBlock.find_by(id: key.to_s.delete_prefix("block_"))
      block ? @world.ref_for(block) : key
    end

    def expected_met?(expect, last)
      return nil unless expect

      expect.all? { |field, value| last[field.to_s] == value }
    end
  end
end
