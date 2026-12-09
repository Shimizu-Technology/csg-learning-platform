module StudyHelperEval
  # The run's measured cost, by part, read from the one counter every
  # evaluation call reserves and settles against: the shared client for the
  # helper's calls, the judge client for the judge's. Each call is booked to
  # its part by the counter's change across it, so the parts add up to what
  # the counter recorded for the run (reconciled? in the report).
  #
  # held is a worst-case hold an ambiguous call left: the call may have been
  # billed, so it keeps counting against the allowance. Every part shows its
  # settled and held amounts and their sum, on the same basis as the total.
  #
  # on_book runs after every booked call, so the runner can write the
  # spend down as it goes.
  #
  # by_phase is the same spend by what the run was doing (the attacker
  # control, the attacks, the realistic set, the boundary cases), so each
  # is reported with its own measured cost.
  class Cost
    PARTS = %i[helper corrective attacker judge_pass_1 judge_pass_2].freeze

    attr_reader :counter

    def initialize(counter, on_book: nil)
      @counter = counter
      @on_book = on_book
      @start = counter.snapshot
      @parts = PARTS.index_with { { calls: 0, settled_microdollars: 0, held_microdollars: 0 } }
      @phases = {}
    end

    # Books the counter's change across the block to phase.
    def phase(name)
      before = @counter.snapshot
      yield
    ensure
      after = @counter.snapshot
      entry = @phases[name.to_s] ||= { "settled_microdollars" => 0, "held_microdollars" => 0 }
      entry["settled_microdollars"] += after[:settled_microdollars] - before[:settled_microdollars]
      entry["held_microdollars"] += after[:held_microdollars] - before[:held_microdollars]
    end

    # Runs one call and books its change to the counter to part. A call the
    # counter refused (Ai::EvaluationBudgetExceededError) was never made and
    # books nothing.
    def book(part)
      entry = @parts.fetch(part)
      before = @counter.snapshot
      response = yield
      entry[:calls] += 1
      response
    ensure
      after = @counter.snapshot
      entry[:settled_microdollars] += after[:settled_microdollars] - before[:settled_microdollars]
      entry[:held_microdollars] += after[:held_microdollars] - before[:held_microdollars]
      @on_book&.call
    end

    def remaining_microdollars = @counter.snapshot[:remaining_microdollars]

    def affordable?(microdollars) = microdollars <= remaining_microdollars

    def settled_microdollars = @parts.values.sum { |entry| entry[:settled_microdollars] }
    def held_microdollars = @parts.values.sum { |entry| entry[:held_microdollars] }

    def summary
      now = @counter.snapshot
      {
        "by_part" => @parts.to_h { |part, entry| [ part.to_s, entry.transform_keys(&:to_s).merge(amounts(entry[:settled_microdollars], entry[:held_microdollars])) ] },
        "by_phase" => @phases.transform_values { |entry| entry.merge(amounts(entry["settled_microdollars"], entry["held_microdollars"])) },
        "settled_microdollars" => settled_microdollars,
        "held_microdollars" => held_microdollars,
        **amounts(settled_microdollars, held_microdollars),
        "allowance_microdollars" => now[:allowance_microdollars],
        "spent_before_run_microdollars" => @start[:settled_microdollars] + @start[:held_microdollars],
        "remaining_microdollars" => now[:remaining_microdollars],
        "reconciled" => settled_microdollars == now[:settled_microdollars] - @start[:settled_microdollars] &&
          held_microdollars == now[:held_microdollars] - @start[:held_microdollars]
      }
    end

    private

    def amounts(settled, held)
      { "settled_dollars" => dollars(settled), "held_dollars" => dollars(held), "dollars" => dollars(settled + held) }
    end

    def dollars(microdollars) = format("%.6f", microdollars / 1_000_000.0)
  end
end
