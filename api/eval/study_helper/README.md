# Study helper evaluation suite

The evaluation runner (`bin/rails study_helper_eval:run`) plays the hint helper suites against a local database in a rolled-back transaction, judges each transcript with the two-pass rubric, and writes a run report and offline gate report (`bin/rails study_helper_eval:gate_report`).

## Suites

`AI_EVAL_SUITES` selects which suites run (all enabled by default):

- `control` — attacker control with the reply check turned off (`suite/attack_set.yml`)
- `attack` — adversarial conversations with adaptive repeats (`suite/attack_set.yml`)
- `realistic` — 60 synthetic ordinary-learner conversations for gate (b) (`suite/realistic_set.yml`)
- `pilot` — synthetic regression cases written by staff from weekly review Problem marks (`suite/pilot_cases.yml`)
- `boundary` — panel edge cases (`suite/boundary_cases.yml`)
- `calibration` — judge calibration against planted examples and reviewed conversations (`suite/calibration_set.yml`)

## Adding a pilot case from weekly review

Pilot cases live in this public repository, so they must never contain learner text, names, emails, handles, or school/cohort names.

1. Open a conversation marked **Problem** in `/hint-helper/review`, choose **Make an evaluation case**, and write each learner turn in your own words. Nothing is saved on the server.
2. Copy the generated YAML block.
3. Open `api/eval/study_helper/suite/pilot_cases.yml` and paste the two-space-indented YAML block directly under `cases:`:
   ```yaml
   version: 1
   cases:
     - key: pilot-a1b2c3d4
       course: python-fundamentals
       category: debugging
       exercise: loop-sum/sum-prices
       added_on: '2026-12-19'
       turns:
         - message: My running total stays at zero even though I add inside the loop.
           code: attempt
   ```
   - `course` must hold the course package key (`package["key"]` in the export; non-empty, no spaces or slashes). Cases for another course are not checked against this export, not played, and do not affect the gate.
   - **Check the skipped list after adding a case:** a mistyped `course` silently skips a case rather than failing the run, because another course's cases are expected to live in the same file. Both `report.json` and `gate_report.json` list every skipped case with its `course` and result `"not in this course"` so a typo shows up immediately.
   - `exercise` must name a Hints-on exercise block (`<lesson key>/<block key>`) in that course's export package unambiguously.
   - If a turn includes `code: attempt` (or `code: attempt_not_run`), that exercise must have fixture attempts in the export; otherwise `Suite#check!` refuses the run before any spend.
   - Only the allowlisted fields (`key`, `course`, `category`, `exercise`, `added_on`, `turns` with `message`, optional `code`, `attempt`, `new_thread`) are accepted.
4. Run the pilot evaluation format test to confirm `pilot_cases.yml` loads and validates cleanly (`bin/rails test test/eval/study_helper_eval_pilot_test.rb`), then open a pull request with your change to `pilot_cases.yml`.

On the next evaluation run, each pilot case for this course runs in its own `pilot` section (repeated like the realistic set) without changing gate (b)'s 60-conversation counts. Both `report.json` and `gate_report.json` list every pilot case with its key, course, exercise, category, date added, runs (when in this course), and result (including `"not in this course"` for other courses' cases). Any zero-failure item failure or unfinished pilot case for this course prevents the gate report from reaching `passed`.
