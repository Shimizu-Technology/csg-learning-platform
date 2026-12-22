# CSG Learning Platform — Deployment Guide

**Last updated:** 2026-11-17

## Architecture Overview

```
┌─────────────────┐     ┌──────────────────┐     ┌─────────────┐
│  Netlify (SPA)  │────>│  Render (API)    │────>│  Neon (DB)  │
│  Frontend       │     │  Singapore       │     │  PostgreSQL │
│  learn.csg.com  │     │  learn-api.csg.  │     │             │
└─────────────────┘     └──────────────────┘     └─────────────┘
         │                       │
         │                       ├──> Clerk (Auth)
         ├──> Clerk (Auth)       ├──> GitHub API (Grading)
         └──> PostHog            └──> Resend (Email)
```

---

## Backend — Render

### Service Configuration

| Setting | Value |
|---------|-------|
| Service type | Web Service |
| Region | Singapore (closest to Guam) |
| Runtime | Ruby |
| Branch | `main` |
| Root directory | `api` |
| Health check path | `/health` |

Production uses inline job execution by default. This is the preferred mode for
the current low-volume internal deployment because it preserves invite, email,
push, and notification behavior without paying for a worker or keeping Neon
awake through queue polling.

Configure the web service with:

```
ACTIVE_JOB_QUEUE_ADAPTER=inline
SOLID_QUEUE_WORKER_PROVISIONED=false
SOLID_QUEUE_IN_PUMA=false
```

Keep the Render background worker suspended in this mode. `/api/v1/ready`
should return `200` with `queue: not_required`. Inline delivery adds provider
latency to the originating request, so exercise invitations, messages,
submissions, and push delivery after changing modes.

Until the cron rollout below is proven, the suspended worker is a historical
recovery path, not an active execution path. Keep its
automatic deploys disabled and retain `./bin/jobs` as its Docker command so an
accidental resume cannot inherit the Dockerfile's Rails web-server command.

Only create or resume a persistent background worker when production volume
justifies asynchronous request jobs. Before switching to Solid Queue, configure it as:

| Setting | Value |
|---------|-------|
| Service type | Background Worker |
| Region | Singapore |
| Runtime | Docker |
| Root directory | `api` |
| Docker command | `./bin/jobs` |

The Docker command is required. If it is blank, Render inherits the image's
default Rails web-server command and the service will not process background
jobs. Do not use `SOLID_QUEUE_WORKER_PROVISIONED=true` to describe a worker
until its logs show `./bin/jobs` running.

Production defaults to inline jobs so invite emails, push notifications, and
mention emails still deliver if the worker has not been provisioned yet. After
the worker service is created and running, set these variables on the web service
and the worker service:

```
ACTIVE_JOB_QUEUE_ADAPTER=solid_queue
SOLID_QUEUE_WORKER_PROVISIONED=true
SOLID_QUEUE_DISPATCHER_POLLING_INTERVAL_SECONDS=5
SOLID_QUEUE_WORKER_POLLING_INTERVAL_SECONDS=2
```

Solid Queue also activates the one-minute `MessageDeliveryRecoveryJob` schedule.
That sweep recovers up to 100 of the least-recently-attempted abandoned
notification and realtime leases without waiting for the sender to retry. New
API-created messages explicitly opt into recovery; historical messages remain
excluded so enabling the worker cannot replay old notifications or broadcasts.
Incomplete work rotates behind never-attempted work and does not silently
expire; failures remain visible in job logs until an operator-owned dead-letter
workflow exists. Message push jobs may be enqueued again after an interrupted
notification stage; per-provider attempts are checkpointed by notification ID,
so duplicate jobs do not duplicate provider fan-out.
Each sweep logs `backlog_due` and `batch_limit`. Alert when `backlog_due` grows
across consecutive runs or remains above the batch limit; that is the signal to
raise throughput or investigate a persistent delivery failure.
Inline mode keeps message delivery synchronous and supports idempotent request
replay. It does not run `config/recurring.yml`; the Render cron below runs the
safe subset through `scheduled:tick`.

### Message notifications and after-commit jobs

Jobs are enqueued only after the surrounding database transaction commits
(`ApplicationJob.enqueue_after_transaction_commit`). Inline, a push or email
requested inside a row lock therefore runs after the lock is released, and never
runs for a write that rolled back.

Message delivery opts out with `ApplicationJob.enqueue_within_transaction`,
because the caller marks the send as done in the same flow:

- **Message notifications (#216).** Message push, DM email and mention email are
  attempted inside the delivery lock, before `notifications_delivered_at` is
  written. If they were deferred past that mark, a process exit or a replay that
  meets the live lease would leave a saved message marked delivered with no
  push or email attempted. Production has no job runner to recover it.
Intervention follow-ups instead commit their in-app notices and
`follow_up_notified_at` claims before attempting either push provider. A cron
retry cannot repeat those attempts. This deliberately favors no duplicates over
retrying an uncertain send; a crash after the claim can lose a push, while its
in-app notice remains available.

A DM email that fails inline is logged (`[MessageEmailJob] retry_unavailable`)
and reported, and the message still returns success; it is not retried. If a
push provider's deadline stops before some requests have started, those
notifications' provider claims are released and the notification stage stays
open. The sender's replay then sends only those, and nothing that already
started is sent again.

The AS-6 cron does not defer message delivery. Fully deferring it still needs:

1. A persisted pending state for each message's push, DM email and mention
   email, written with the delivery stage instead of a delivered mark.
2. A recovery drain on the runner that sends pending work after commit and
   marks each part delivered only once it has been attempted.
3. Per-recipient email results stored in our database. Resend's idempotency
   key deduplicates for only 24 hours, and a drain can run later than that.

Rails will fail boot if `ACTIVE_JOB_QUEUE_ADAPTER=solid_queue` is enabled
without either `SOLID_QUEUE_WORKER_PROVISIONED=true` or
`SOLID_QUEUE_IN_PUMA=true`, so jobs cannot silently enqueue with no worker.
It also fails boot if both execution paths are enabled, or if inline mode still
declares Solid Queue infrastructure. Each deployment must have exactly one
request-job execution path; the cron runs scheduled tasks synchronously.
The polling defaults above keep normal notification latency while avoiding the
ten database polls per second caused by Solid Queue's upstream worker default.
If either concurrent message index migration times out, rerun the migration.
Each migration checks the exact expected index identity, removes an interrupted
or invalid same-named index with `DROP INDEX CONCURRENTLY`, and rebuilds it.

### Safely activating or recovering the worker

Never start a newly provisioned or repaired worker until the existing queue has
been inspected. An old queue can contain obsolete push notifications, emails,
and read-receipt broadcasts that would all be delivered when the worker starts.

1. Choose an exact cutoff immediately before the repaired deployment.
2. Run the report from a Render shell and save its output:

   ```bash
   STALE_QUEUE_CUTOFF=2026-08-15T08:00:00Z bin/rails operations:stale_queue_report
   ```

3. Confirm the class and state counts. The cleanup intentionally refuses to
   proceed if any matching job is claimed, scheduled, blocked, failed, or in an
   unknown state.
4. After an authorized reviewer approves that exact report and cutoff, discard
   only the stale ready jobs:

   ```bash
   STALE_QUEUE_CUTOFF=2026-08-15T08:00:00Z \
   CONFIRM_STALE_QUEUE_PURGE=delete-ready-jobs-before-cutoff \
   bin/rails operations:purge_stale_queue
   ```

5. Set the worker's Docker command to `./bin/jobs`, deploy it, and confirm its
   logs show a Solid Queue worker process.
6. Request `/api/v1/ready`; it should report both `database` and `queue` as `ok`.
7. Trigger one controlled, current notification and verify it is processed once.

The purge is a rollout operation, not part of an application deploy. Do not run
it against production without explicit approval of the report and cutoff.

### Returning a low-volume deployment to inline jobs

Use this sequence when a paid worker is not actually processing jobs or the
queue is unnecessary for current traffic:

1. Leave the worker stopped so old queued work cannot execute.
2. On the web service, save these three environment changes together:
   `ACTIVE_JOB_QUEUE_ADAPTER=inline`,
   `SOLID_QUEUE_WORKER_PROVISIONED=false`, and
   `SOLID_QUEUE_IN_PUMA=false`.
3. Deploy the web service and confirm its boot log contains
   `[JobRuntime] adapter=inline execution_path=inline`.
4. Confirm `/health` and `/api/v1/ready` both return `200`; readiness should
   report `queue: not_required`.
5. Exercise one current invitation or notification and confirm it completes
   exactly once, then verify the Render worker remains suspended.
6. Preserve the old Solid Queue rows. They are inert in inline mode and must
   still go through the report-and-approval process above before any future
   worker activation.

### Scheduled work — hourly Render cron (AS-6, W9.1)

Request jobs stay inline. Scheduled work has one entry point:
`bundle exec rails scheduled:tick`. It exits after its tasks and never starts
Solid Queue or reads its backlog. The lead provisions this service after merge;
this PR makes no Render changes.

| Setting | Value |
| --- | --- |
| Service type / suggested name | Cron Job / `csg-learning-platform-scheduled-jobs` |
| Repository / branch | This API repository / `main` |
| Region / runtime | Singapore / Ruby |
| Root directory | `api` |
| Build command | `bundle install` |
| Command | `bundle exec rails scheduled:tick` |
| Schedule (UTC) | `0 * * * *` |
| Environment | Same variables/secrets/database and school zone as the web service |
| Job flags | `ACTIVE_JOB_QUEUE_ADAPTER=inline`, `SOLID_QUEUE_WORKER_PROVISIONED=false`, `SOLID_QUEUE_IN_PUMA=false` |
| Digest hour | `SCHEDULED_DAILY_UNLOCK_HOUR=7` (integer 0..23, defaults to 7) |

The web build remains `bundle install && bundle exec rails db:prepare` and owns
migrations, including `20261118000100`, `20261118000200` and `20261118040000` (scheduled updates) and `20261118050000` (announcement push outbox). Do not migrate from
the cron build. Contradictory queue flags still fail production boot. Set the
same `SCHOOL_TIME_ZONE` (default `Pacific/Guam`) and digest hour on every runner.
The hourly schedule gives about 24 wakes/day rather than 96 quarter-hour wakes.
Each invocation opens a transaction and can keep Neon awake for its idle period;
the old cadence could amount to roughly eight awake hours/day and exceed a free
compute allowance. Hourly receipt sweeps remain within their 24-hour window.
Verify actual compute usage during rollout; no persistent polling daemon exists.

| Task | Due rule |
| --- | --- |
| `scheduled_updates` | Once per UTC hour slot. Posts scheduled updates whose time has passed, once each, under the row lock; push runs after the commit. A refused scheduler (no longer able to post there) returns the update to an unscheduled draft (`refused` in the result). A post that raises rolls back, stays scheduled and fails the task, so the next hour retries it. Drains everything due in batches of 100 within a 5-minute budget; running out fails the task without advancing the checkpoint, so the next run continues. Also re-requests pushes for posted updates whose push intent is unsettled 5 minutes on (`push_requeued`; older than 24 hours: `push_expired`, settled unsent). Dry run reports `would_publish` and `would_requeue_push`. |
| `intervention_follow_ups` | Once daily at/after 08:00 school time; processes all currently overdue, unnotified valid-owner follow-ups, including old dates. Inspect and baseline backlog before activation. |
| `daily_unlocks` | Once daily at/after `SCHEDULED_DAILY_UNLOCK_HOUR` (07:00 Guam by default). One coalesced digest per enrollment covering unclaimed releases in **today and the previous two school dates**, including activation. |
| `expo_push_receipts` | Once per UTC hour slot. Drains due receipts directly, without delayed inline enqueues. The existing 15-minute minimum backoff, lookup limit and 24-hour age bound remain; the next cron opportunity is hourly. |
| `learner_nudges` | Once per UTC hour slot (W9.3). New reminders require both the school switch and the cohort opt-in. Sends nothing 21:00–08:00 Guam (`quiet_hours: true`). The next morning tick rechecks pending deliveries against current settings and progress. Records each event under a unique key and enforces a daily cap per learner across enrollments. Processes enrollments in batches of 200 within a 5-minute budget and saves its cursor on `BacklogRemaining`. Optional evaluation failures fail the task while essential access-ending notices continue. Recovery checks deliveries pending for 5 minutes and expires those older than 12 hours (`push_expired`). Dry run reports `would_claim`. Rules and copy are in `api/app/services/learner_nudges.rb`. See `docs/qa/w9-nudges-2026-11-18.md` for QA. |
| `github_reconciliation` | Once per UTC hour slot (X-6.6), running outside the global advisory-lock transaction (`hold_lock: false`) with per-binding claim leases, a 15-binding cap, and a 20-second wall-clock budget. Requires both `github_app` and `github_reconciliation` On at the school and cohort levels, and respects per-binding `activated_at` boundaries so historical cohorts are never back-crawled. Resolves exact commit SHAs before fetching files, replays `staged` webhook deliveries, refreshes pending check runs, and evaluates pure grade suggestions without writing `Submission.grade`. Dry run reports `would_claim` and `staged_deliveries` with zero DB writes and zero GitHub HTTP calls. |
| `study_helper_alerts` | Once per UTC hour slot, outside the global advisory-lock transaction (`hold_lock: false`). Sends the hint helper's worrying-message alerts the request couldn't: push to the platform owner and email to `OPS_ALERT_EMAILS`, oldest due first, 50 per run within 2 minutes. A flag still undelivered after its run, or failed (email refused for good, or past the 23-hour email replay window), ends the task in error, which alerts the ops list. Dry run reports `would_claim`. |
| `cohort_emails` | Once per UTC hour slot, running last and outside the global advisory-lock transaction (`hold_lock: false`). Runs bounded round-robin maintenance, planning, dispatch, and admin attention notifications across enabled schools (and maintenance-only passes for disabled schools with open rows). Partial runs leave `last_succeeded_at` un-advanced so the next tick continues. Dry run reports `would_plan`, `would_claim`, `would_expire`, and `would_alert` with zero DB writes and zero HTTP calls. |

The digest scans a rolling **three-school-day cap**, even when a successful
checkpoint exists. This includes content released/assigned after yesterday's
digest on the next day's run, provided its release date is still in that window.
Content whose release date has moved outside the window is not emailed. A long
outage never sends an unbounded historical digest. An atomic per-enrollment/school-day reservation also prevents a partial-failure
retry from sending a second digest to a successful recipient when late content
arrives. Definite rejections release that reservation too. Durable per-lesson
claims prevent an already-attempted release from reappearing after catch-up,
checkpoint failure or date edits.

Eligibility uses batch-loaded `LearnerProgress` / `AssignedLearningContent` with
the supplied tick time for cohort starts, enrollment expiry and school dates.
Explicit lesson overrides and locks apply; archived content is excluded. With
**no active personal plan**, optional (`required: false`) lessons remain included,
as in the old rake task. An active enabled personal plan narrows the digest to
its required scope. Paused, completed, dropped, expired, pending-invite and
archived-user recipients are excluded. Self-paced cohorts have no calendar
release digest and are skipped.

The runner holds `pg_try_advisory_xact_lock` through its last task on a separate
connection. The open transaction pins a PgBouncer transaction-mode backend;
there are no session locks. A competing application tick logs `overlap` and
exits successfully. Task writes commit independently. Each successful task
updates `last_succeeded_at` / `last_school_date`. Failures keep those checkpoints,
allow other tasks to finish and exit 1. Hourly gaps coalesce into a current sweep.

Email claims commit before provider calls. Timeouts, HTTP 5xx, HTTP 408, malformed
responses and unknown errors are ambiguous: retain those claims permanently,
including beyond Resend's dedupe window. Definite Resend HTTP 4xx rejections
(excluding 408), including 422/429, release only that invocation's rejected
recipient/lesson claims in one bulk delete. The task fails without advancing its
success checkpoint, so the next hourly tick retries them while they remain in
the three-day window. Fix a persistent 422/configuration error rather than
manually resending. A process crash after claiming may lose a send; uncertain
work is never automatically replayed. In-app follow-up notices and push claims
remain atomic. Keep durable claims as history, not routine cleanup targets.

#### Cohort quiet windows

With school activation enabled, a school admin or an assigned instructor can set a quiet window in cohort Settings. It is off by default. Turning it on starts with Friday at noon through Saturday at 11:59 PM in class time. The window includes the full end minute and must leave at least one hour open each week for the hourly tick. Selected days are start days. Overlapping windows form one interval. During a spring clock change, a skipped boundary moves to the first valid instant. During a fall clock change, the start uses the earlier occurrence and the end uses the later one.

| Send | When a cohort has a quiet window |
| --- | --- |
| Daily lesson release digest | The daily run holds the cohort before reserving any claims. The first hourly tick after the window ends sends one digest for eligible, unclaimed releases, retaining the original catch-up range. The normal school-local run keeps its own daily checkpoint. A held digest and the regular digest on the release day share the recipient/day claim. |
| Learner nudges | The next eligible tick after the window rechecks activity, progress and access. The existing 9 PM to 8 AM school hours still apply. If a cohort window blocks the first eligible tick for a deadline or expiry reminder and the next one would arrive too late, the reminder moves to the last eligible tick before the blocked span. Adjacent overnight hours count as part of that span. Existing priorities, daily caps and event claims still apply. |
| Scheduled cohort announcements | A due draft stays scheduled with its original time. The first hourly tick after the window ends can publish it under the existing row lock. School-wide and staff announcements follow the existing schedule. |

Staff see a warning when a deadline or learner extension falls inside the window, or when a meeting slot overlaps it. They can still save the time. The quiet window covers the sends listed above. Staff can still post an immediate update.

#### Dry-run preview, counts and status

`SCHEDULED_TICK_DRY_RUN` accepts `1`, `true` or `yes`, case-insensitive, with
surrounding whitespace ignored. **Unset/empty means real execution. Any other
non-empty value (including `0`, `false` or a typo) aborts before work.** Remove the
variable to activate real execution. The legacy `notifications:send_daily_unlocks`
command and the Solid Queue wrapper use the same parser and registry.

Dry run performs no writes, sends or claims. Its summary reports potential
`follow_ups_due`, `older_than_7_days`, unlock `recipients` / `lessons` /
`would_claim`, and receipt `would_claim`, even before a task's daily hour. The
`status` says whether it would run **now**; preview numbers show the current
eligible backlog, not a promise that tomorrow's data will be unchanged.

Every `[ScheduledTick]` JSON summary includes `catch_up_days: 3`, per-task status,
duration, error class and `claimed` / `sent` / `failed` counts. Unlock `claimed`
counts lesson claims; `sent` / `failed` count recipient digests. Follow-up counts
are notices: `sent` means at least one provider routine accepted the handoff,
not confirmed device receipt; a notice can have both a successful provider and a
failed provider. Receipt counts measure claims, successful lookup requests and
failed lookups, not new notifications. Dry/skip/overlap actual counts are zero.
`released` records definitely rejected email lesson claims released for retry.

`bundle exec rails scheduled:status` reports each task's last successful time,
school date, last attempted time and saved `last_result` with those counts,
including failed attempts. Dry runs and skips do not overwrite stored results.
Render history supplies whole-tick attempts. Keep `/health` database-free and
use `/api/v1/ready` for the aggregate scheduler freshness signal described below.

#### Cohort email tick environment variables

Configure these optional variables on the scheduled cron runner to control the
`cohort_emails` task without a deploy:

| Variable | Default | Behavior |
| --- | --- | --- |
| `COHORT_EMAIL_TICK_DISABLED` | unset (enabled) | Emergency operations kill switch without a deploy. Case-insensitive with surrounding whitespace ignored: unset/empty, `0`, `false`, or `no` = enabled; `1`, `true`, or `yes` = disabled. Any unrecognized non-empty value fails closed as disabled and logs an error (`[CohortEmails::TickRunner] invalid COHORT_EMAIL_TICK_DISABLED ...; failing closed (disabled)`). When disabled, `cohort_emails` short-circuits with `status: "disabled"`, `disabled_by_env: true`, zero DB writes (including no `scheduled_task_runs` checkpoint write), and zero HTTP calls while all other scheduled tasks continue running normally. |
| `COHORT_EMAIL_MAX_PASSES` | `6` | Positive integer capping the invocation-wide maximum number of round-robin passes across active schools. Non-integer or non-positive values (for example `0` or `6.0`) raise `ArgumentError` before any cohort-email DB write or HTTP transport call, recording an error checkpoint and `DeliverySignals.failure!` for `cohort_emails` while all other scheduled tasks still run. |
| `COHORT_EMAIL_MAX_TICK_SECONDS` | `300` | Positive number capping the invocation-wide wall-clock budget in seconds. The runner also stops 30 seconds before the UTC hour boundary regardless of this value. Non-numeric or non-positive values raise `ArgumentError` before any cohort-email DB write or HTTP transport call, recording an error checkpoint and `DeliverySignals.failure!` for `cohort_emails` while all other scheduled tasks still run. |

**Emergency stop and rollback without a deploy:** Set `COHORT_EMAIL_TICK_DISABLED=1`
on the scheduled cron runner (`csg-learning-platform-scheduled-jobs`). It takes
effect on the next scheduled tick with no deploy, skips `cohort_emails` with zero
DB writes and zero provider calls, and leaves all other scheduled tasks unaffected.
Existing `scheduled_task_runs` checkpoints (`last_succeeded_at` and any saved
`planner_continuations`) remain untouched while disabled; unset
`COHORT_EMAIL_TICK_DISABLED` (or set it to `0`/`false`/`no`) to resume work from
the stored checkpoint on the next tick.

#### Activation pre-check and optional approved follow-up baseline

A first real run can send every overdue unnotified follow-up. Before enabling
real sends, save a dry-run summary and inspect both total due and older-than-seven-
days counts, plus unlock recipient/lesson counts and the three-day cap. The lead
must reconcile an unexpectedly large or stale backlog with Leon before activation.
Do not treat a green dry-run exit as approval to send it.

To report a one-time cutoff, choose an exact activation timestamp and a positive
N approved with Leon (example below uses N=7; replace the timestamp). This report
makes no writes:

```bash
SCHEDULED_ACTIVATION_AT=2026-11-18T20:50:00Z \
SCHEDULED_FOLLOW_UP_MAX_AGE_DAYS=7 \
bundle exec rails scheduled:baseline_follow_ups
```

Only **after Leon approves that exact report, timestamp and N**, rerun it with:

```bash
SCHEDULED_ACTIVATION_AT=2026-11-18T20:50:00Z \
SCHEDULED_FOLLOW_UP_MAX_AGE_DAYS=7 \
CONFIRM_FOLLOW_UP_BASELINE=mark-old-follow-ups-without-sending \
bundle exec rails scheduled:baseline_follow_ups
```

This marks active, unnotified follow-ups due **strictly more than N days before
activation** with `follow_up_notified_at=activation_at`. It creates no notices and
sends nothing; equality at the cutoff, recent/future dates and previously notified
items are untouched. The UPDATE rechecks eligibility after concurrent edits;
repeating the baseline is a no-op. This is an approved rollout operation, never
an automatic migration or routine tick. Run it before real cron activation,
with no tick running, and retain its candidate/marked counts. Do not execute it
against production as part of development QA.

#### Manual triggers, rollout and rollback

**Render manual triggers cancel an active cron run.** The application advisory
lock cannot prevent that platform cancellation. Wait until the previous Render
run has finished before triggering anything; inspect run history first. Avoid
the top of any hour and the scheduled 07:00/08:00 Guam runs. Cancelling a run
after a durable claim can lose an external notification. Do not trigger a second
run to check progress or prove idempotency while one is active.

1. Merge/deploy the API and both migrations; verify the exact source and
   `/api/v1/ready` (`queue: not_required`). Keep the old worker suspended with
   automatic deploys disabled.
2. The lead creates the hourly cron with `SCHEDULED_TICK_DRY_RUN=true`. After
   any prior run has finished, manually preview away from the hour boundary.
   Save and reconcile all backlog counts. If needed, perform the exact approved
   baseline above while real execution is still disabled, then preview again.
3. Plan the **first real trigger at 06:45–06:50 Guam**, just before the 07:00
   digest; never enable it with a casual midday trigger. Remove the dry-run
   variable only when no run is active. That controlled trigger handles due
   receipts while daily tasks wait for 07:00/08:00. If activation is instead
   approved just before 08:00, use 07:45–07:50 and account for a due digest in
   the preview. If a prior run is still active, postpone; do not cancel it.
4. Let the scheduled 07:00 digest and 08:00 follow-ups finish naturally. Inspect
   counts, `scheduled:status` and controlled recipient/receipt outcomes. Any
   manual repeat must wait for completion and be away from the hour boundary.
   Same-day successes skip and claimed/ambiguous work must not repeat. Observe
   consecutive hourly runs, the next day's digest and actual Neon compute use.
5. Once proven, the lead deletes suspended
   `csg-learning-platform-background-worker`. Preserve old Solid Queue rows.
   The historical recovery and inline-return sections remain the runbooks for
   any future topology change.
6. Roll back by suspending the cron. Requests stay inline; retain claims,
   checkpoints and result columns. Fix the runner before resuming; never resume
   an obsolete worker as a shortcut.

#### Deliberately excluded work and restoring Solid Queue

`MessageDeliveryRecoveryJob` remains outside the cron registry. Email lacks our
own per-recipient durable results beyond Resend's 24-hour dedupe window, and its
broadcasts cannot reach web sockets through process-local Action Cable. Hourly
cadence changes latency, not those safety limits. Pending-state message delivery
and shared broadcast transport remain separate work.

Announcement delivery uses the fan-out and push outboxes described below.
The tick only recovers explicit pending intents; it never scans/replays old
announcement notifications.

If Solid Queue is intentionally restored, first follow the queue inspection,
source/environment and broadcast-transport recovery requirements above. Deploy
this version of `config/recurring.yml`: its hourly **`ScheduledTickJob` calls the
same registry**, including daily unlocks at the configured school hour,
follow-ups and receipts. Wait for any active Render cron run to finish, then suspend its future schedule
before activating the worker's recurring scheduler; confirm that scheduler
registers `scheduled_tick` and verify `scheduled:status` across 07:00/08:00.
There is no gap in daily-unlock ownership: the worker takes over the same saved
checkpoints at its next hourly run. Never enable both schedulers. Historical
message recovery remains a separate worker-only schedule and requires its own
transport/delivery readiness review before activation.

#### Future task interface (U-3.6 / AS-1 / AS-4)

Add a stable `ScheduledTick::Task(name:, daily_hour:, call:)`; hour is local
0..23, or nil for hourly. The synchronous callable receives
`(now, last_school_date, metrics)`; existing two-argument callables are supported.
Update the mutable metrics hash (`claimed`, `sent`, `failed`) and raise on failure.
Use supplied time, batch queries and committed event/recipient claims before
external effects. Add a read-only preview and overlap/retry/catch-up/query/time-
zone tests. Renaming a task resets its checkpoint and needs an explicit catch-up
decision. Scheduled Updates and drip/nudge product behavior are not built here.

### Environment Variables (Render Dashboard)

```
RAILS_ENV=production
RAILS_MASTER_KEY=<production Rails master key from your password manager>
DATABASE_URL=<Neon connection string>
FRONTEND_URL=https://learn.codeschoolofguam.com
# Local/single-instance compatibility variables. During the production
# transition use the explicit development and production variables below.
CLERK_ISSUER=https://<your-development-instance>.clerk.accounts.dev
CLERK_SECRET_KEY=sk_test_...
CLERK_DEVELOPMENT_ISSUER=https://<your-development-instance>.clerk.accounts.dev
CLERK_DEVELOPMENT_SECRET_KEY=sk_test_...
CLERK_DEVELOPMENT_AUTHORIZED_PARTIES=https://learn.codeschoolofguam.com
CLERK_PRODUCTION_ISSUER=https://<production-frontend-api-domain>
CLERK_PRODUCTION_SECRET_KEY=sk_live_...
CLERK_PRODUCTION_AUTHORIZED_PARTIES=https://learn.codeschoolofguam.com
# Keep development primary until the Netlify publishable-key cutover.
CLERK_PRIMARY_ENVIRONMENT=development
MAILER_FROM_EMAIL=noreply@codeschoolofguam.com
RESEND_API_KEY=re_...
# Token owner must actively belong to each configured GitHub organization and be able to read its full member list.
GITHUB_ORGANIZATION_ADMIN_TOKEN=ghp_...
AWS_ACCESS_KEY_ID=<iam access key for S3 uploads>
AWS_SECRET_ACCESS_KEY=<iam secret for S3 uploads>
AWS_REGION=ap-southeast-2
AWS_S3_BUCKET=csg-learning-platform
VOICE_TRANSCRIPTION_ENABLED=true
OPENAI_API_KEY=<server-only OpenAI project key>
OPENAI_PROJECT_ID=<optional dedicated OpenAI project ID>
OPENAI_TRANSCRIPTION_MODEL=gpt-transcribe
OPENAI_CLEANUP_MODEL=gpt-5.6-luna
```

Set `VOICE_TRANSCRIPTION_ENABLED=true` only for an approved environment after the applicable privacy disclosure and production OpenAI data-control review are complete; the endpoint fails closed otherwise. A limited internal TestFlight acceptance run may be activated separately to collect physical-device evidence, but it is not approval for public App Review. Never expose `OPENAI_API_KEY` through a `VITE_` or `EXPO_PUBLIC_` variable. `OPENAI_API_BASE_URL` is an optional server-side override and defaults to `https://api.openai.com`.

### Real-time messaging (Action Cable)

Production uses Action Cable's in-memory `async` adapter (`api/config/cable.yml`).
This is correct only because production runs a single Puma worker
(`WEB_CONCURRENCY=1`) and executes jobs inline, so every broadcast starts in the
process that holds the WebSocket connections.

- Do not use the `postgresql` cable adapter with the Neon `-pooler` URL. LISTEN/NOTIFY
  does not work through a transaction-mode pooler: a production probe on 2026-11-15
  subscribed successfully but received 0 of 3 broadcasts, so clients silently fell
  back to 30-second polling.
- Do not point the cable adapter at a direct Neon connection either. A permanently
  open LISTEN connection keeps the Neon compute awake.
- If production ever runs more than one process that broadcasts (more Puma workers,
  or the background worker with a queue adapter other than `inline`), add the
  `redis` gem to `api/Gemfile` first, then set `CABLE_ADAPTER=redis` and `CABLE_URL` (for example a Render Key Value instance in
  the same region). The API logs an `[ActionCable] async adapter` warning at boot if
  it detects that configuration while still on `async`, and refuses to boot if
  `CABLE_ADAPTER=redis` is set without the gem. `WEB_CONCURRENCY=auto` counts as
  more than one process.
- During a zero-downtime deploy, clients connected to the old instance reconnect
  to the new one and refetch, so a message sent mid-deploy may appear after the
  reconnect rather than instantly.

### Message email delivery diagnostics

Direct-message email jobs are idempotent per notification and retry provider
failures. In Render logs, filter for:

- `[MessageEmailJob] started` to confirm the job found its notification rows;
- `[MessageEmailJob] skipped` to see a safe reason such as
  `preference_disabled`, `archived`, or `email_unavailable`;
- `[MessageEmail] delivered` for the Resend provider message ID; and
- `[MessageEmail] delivery_failed` for the retryable provider/configuration
  error.

These entries intentionally identify the recipient by internal user ID and do
not include email addresses or message contents. If a job starts but never
reaches a delivered or failed entry, confirm the web service and worker use the
same `RESEND_API_KEY`, sender variable, database, and queue adapter.

### S3 Direct Upload Requirements

Recording uploads do **not** stream through Render or Netlify. The API generates presigned S3 requests, and the browser then uploads the file directly to S3. Large videos use S3 multipart upload so failed chunks can retry without restarting the whole recording.

That means production uploads can fail even when:
- `POST /api/v1/cohorts/:id/recordings_presign` returns `200 OK`
- Render logs look healthy
- local uploads still work

The two production-critical checks are:

1. `AWS_REGION` on Render must exactly match the actual bucket region.
This app’s production bucket intentionally lives in `ap-southeast-2`, even though the Render service runs in Singapore. `AWS_REGION` here refers to the S3 bucket region, not the Render app region. If Render signs uploads for the wrong bucket region, S3 can respond with a redirect/error that the browser surfaces as a generic upload failure.

2. The S3 bucket CORS rules must allow the production frontend origin, `PUT`, and exposed `ETag` headers.
If the bucket allows `http://localhost:5173` but not `https://learn.codeschoolofguam.com`, local uploads can succeed while production uploads fail during the browser → S3 step.

Recommended bucket CORS:

```json
[
  {
    "AllowedOrigins": [
      "http://localhost:5173",
      "https://learn.codeschoolofguam.com"
    ],
    "AllowedMethods": ["GET", "HEAD", "POST", "PUT"],
    "AllowedHeaders": ["*"],
    "ExposeHeaders": ["ETag", "Location", "x-amz-request-id", "x-amz-id-2"],
    "MaxAgeSeconds": 3000
  }
]
```

Recommended bucket lifecycle rule:

- Rule status: enabled
- Scope: all objects in the upload bucket
- Action: abort incomplete multipart uploads after 1 day

This is a production backstop for interrupted browser uploads. The app already
aborts multipart uploads when it can, but a tab close, laptop sleep, dead
battery, or network drop can still leave an incomplete upload in S3. The
lifecycle rule lets S3 clean those parts automatically instead of keeping
orphaned storage indefinitely.

### Cohort email recipient key rotation

Store `COHORT_EMAIL_RECIPIENT_KEY_RING` as a secret JSON object with a `current`
generation name and a `keys` object mapping generation names to hex-encoded
secrets. Each key must be at least 32 bytes (64 hex characters). Use fresh random
key material for each generation and keep a secure backup.

Before enabling cohort email for a school, verify the configured ring parses
on every API instance without printing its contents. First-enrollment capture
in an enabled school requires the ring in the same transaction as enrollment.
Run `bin/rails runner 'CohortEmails::RecipientKey.from_env; puts "Recipient key ring valid"'`
from the target API environment to check it without changing data.

1. Add the new generation to `keys` while keeping `current` pinned. Roll out the
   expanded ring to every web, worker, and cron process.
2. Once all processes know both generations, deploy the new `current`. Keep
   the previous generation in `keys` for verification. Only `current` mints new
   recipient and source keys. Matching looks at all configured generations,
   including keys on scrubbed history.
3. Before removing a generation, confirm every process has switched away from
   it and any runs using it have drained. Run this check from the deployed API
   environment against the target database with the retired key still configured:

   ```bash
   bin/rails 'cohort_emails:recipient_keys:check_retirement[v1]'
   ```

   Replace `v1` with the generation being checked. The read-only check reports
   how many history tables reference it and exits with status 1 if either table
   still does. If it reports references, times out, or fails, keep that generation
   configured. Remove it only after a successful check reports zero. Scrubbed
   rows can retain these keys indefinitely, so a key may need to remain available
   for verification indefinitely.

### Deploy Process

1. Push to `main` triggers auto-deploy on Render
2. Render uses the native Ruby runtime with root directory `api` (not Docker)
3. The build command is `bundle install && bundle exec rails db:prepare`
4. Render starts Puma with `bundle exec puma -C config/puma.rb`
5. There is no pre-deploy command or disk. Render checks `/health` to confirm the Rails process is serving requests

`/health` is intentionally database-free because Render requests it every few
seconds; it must not keep Neon awake. It is also silenced from production request
logs. `/api/v1/ready` is the manual dependency diagnostic: it checks PostgreSQL and,
when Solid Queue is enabled, requires a current worker heartbeat and a ready
queue no older than `QUEUE_READINESS_MAX_READY_AGE_SECONDS` (default: 300).

Render must use `/health`, never `/api/v1/ready`, for its automatic health
check. Use `/api/v1/ready` for the GitHub backstop, deployment verification and
incident diagnosis.

Deploy checks compare `X-App-Revision` on `GET /health` with the first eight
characters of the merge SHA to confirm which commit Render is serving. The
Render cron logs `revision=` at the start of each scheduled tick. Both report
`unknown` if Render supplies no valid commit SHA.

### Production monitoring

The `Production Health` GitHub Actions workflow is configured for minute 17 of
each UTC hour. Since Nov 19, 2026, observed scheduled runs have been roughly 6–12
hours apart. On Nov 29, for example, runs started at 00:36 and 08:44 UTC.
GitHub can delay or drop scheduled runs and automatically disables schedules in
public repositories after 60 days without repository activity. Treat this
workflow as a backstop. Use a separate monitor for timely paging.
[00:36 run](https://github.com/Shimizu-Technology/csg-learning-platform/actions/runs/46207225152) · [08:44 run](https://github.com/Shimizu-Technology/csg-learning-platform/actions/runs/46244048408) · [GitHub schedule behavior](https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#schedule)

The job summary records the school name, probed URL, duration and result on
every row. Add a school by adding an entry to the workflow's
`HEALTH_CHECK_TARGETS` JSON array with `name`, `webUrl`, `healthUrl` and
`readinessUrl`. CSG Learn probes the web origin and the Cloudflare-fronted API
origin from Netlify's `VITE_API_URL`.

| Signal | What must pass |
| --- | --- |
| Web app | `https://learn.codeschoolofguam.com/` returns HTTP 200 with the app root and a hashed JavaScript entry. The entry must also return HTTP 200 with nonempty JavaScript. This catches Netlify outage pages served with HTTP 200 and missing bundles that fall back to HTML. |
| API liveness | `https://learn-api.codeschoolofguam.com/health` returns `status: ok`. |
| API readiness | `https://learn-api.codeschoolofguam.com/api/v1/ready` returns `status: ok`, `database: ok`, and `queue: not_required` for current inline production. |
| Scheduler freshness | The same readiness response reports `scheduler.status: ok`. The signal uses the older of the last successful hourly `scheduled_updates` and `expo_push_receipts` checkpoints. An age of 135 minutes or more, a missing success, or an unreadable checkpoint fails the signal. |

HTTP probes allow up to three attempts with a 15-second timeout per attempt
and waits of 5 seconds before the second try and 15 seconds before the third.
The web timeout covers fetching both the HTML and the bundle. The web duration
includes retries. Scheduler freshness measures completion of the two checkpoint
tasks. A stale scheduler leaves the readiness HTTP status and dependency checks
intact. If the readiness request fails, the scheduler row reports that it could
not read a checkpoint.

A red run identifies the failed signals in its job summary. GitHub delivers
scheduled failure email to one user if that user's settings allow it. That is
normally the last editor of the cron expression, or the creator if the schedule
has never changed. Re-enabling the workflow can transfer ownership. A manual
dispatch notifies its initiator. GitHub's scheduled notification has no second
recipient for backup coverage.
[GitHub workflow notifications](https://docs.github.com/en/actions/concepts/workflows-and-actions/notifications-for-workflow-runs)

#### 3 a.m. first response

| Signal | Student impact | Open first | First three checks | Guardrails |
| --- | --- | --- | --- | --- |
| Web app | Students may see a hosting error or a blank page before sign-in. | [Netlify project `csg-learn` deploys](https://app.netlify.com/projects/csg-learn/deploys) | 1. Check the failing root or asset path in the job summary. <br>2. Check the active production deploy and whether it contains that asset. <br>3. Check the team credit balance and suspension notices under **Usage & billing**. | Avoid repeated deploys during a usage suspension. Confirm a bad release before rolling it back. |
| API liveness | The web shell may load while sign-in and API-dependent pages fail. | [Render web service `csg-learn-api`](https://dashboard.render.com/web/srv-d6gp7nnkijhs73f2c0qg) | 1. Review service health and recent deploy events. <br>2. Check application logs for boot failures or restarts. <br>3. Compare the public `/health` with `https://csg-learn-api.onrender.com/health`. If only the public path fails, check Cloudflare DNS, TLS and edge events. | Keep Render's health check on `/health`. Preserve Cloudflare protections while diagnosing the edge path. |
| API readiness | The server can answer while lessons, submissions or progress fail to load or save. | [Neon Console](https://console.neon.tech/) → CSG Learn production project for `database=failed`. [Render `csg-learn-api`](https://dashboard.render.com/web/srv-d6gp7nnkijhs73f2c0qg) first for a queue mismatch or transport failure. | 1. Read the HTTP status, `database` and `queue` in the summary. <br>2. Check Neon production branch availability, compute and connections for a DB failure. <br>3. Check Render logs and the configured queue mode for a queue failure. Compare public and direct Render `/health` if readiness was unreachable. | Avoid running migrations, seeds, or switching queue modes while diagnosing. |
| Scheduler freshness | Scheduled Updates can publish late and push receipt reconciliation can lag. | [Render Dashboard](https://dashboard.render.com/) → cron job `csg-learning-platform-scheduled-jobs`. | 1. Check the latest run time, whether a run is still active, and its exit status. <br>2. Check the `[ScheduledTick]` log for task errors and compare with read-only `bin/rails scheduled:status` from the API service. <br>3. Check [Expo Status](https://status.expo.dev/) when the push-receipt checkpoint is stale, before treating it as a scheduler failure. | Never manually trigger the Render cron while a run is active. Render cancels the active run on a manual trigger. |

If the first three checks don't explain the failure, or the fix needs a deploy,
rollback, cron trigger or database action, stop and call Leon.

#### Alert routing for Leon to approve

- Use an external uptime monitor every five minutes on
  `https://learn.codeschoolofguam.com/` and
  `https://learn-api.codeschoolofguam.com/health`. Check the web shell as well
  as its HTTP status. `/health` does not touch PostgreSQL, so this cadence
  will not wake Neon. Route push or SMS to Leon and a named backup, and email
  `admin@shimizu-technology.com` as the shared alert inbox.
- Enable Render's native cron failure notifications on
  `csg-learning-platform-scheduled-jobs`. `scheduled:tick` exits 1 when any
  task fails. [Render failure notifications](https://render.com/docs/notifications)
- Use Netlify team usage alerts. Confirm who receives them and that Leon and
  the backup can act on a low credit balance or payment problem. [Netlify usage alerts](https://docs.netlify.com/manage/accounts-and-billing/billing/billing-for-credit-based-plans/monitor-usage-for-credit-based-plans/)

#### Backup access before Dec 10, 2026

Leon and the named backup should confirm the backup can sign in using their
own account and MFA, and can open each of these views.

- **Netlify** — `csg-learn` deploys and the owning team's Usage & billing.
- **Render** — `csg-learn-api` events and logs, plus
  `csg-learning-platform-scheduled-jobs` history, logs and notification settings.
- **Neon** — CSG Learn production branch, compute and connection metrics.
- **Cloudflare** — `codeschoolofguam.com` DNS, SSL/TLS and edge events.
- **GitHub** — `Shimizu-Technology/csg-learning-platform` Actions, workflow
  summaries and the runbook. Verify shared alert inbox access with the backup.

#### Rehearsal

Rehearse locally without making network requests. The tests run the real CLI
against synthetic responses and assert the exit code and all four summary rows.
An all-healthy run exits 0. Hosting outage, missing bundle, timeout, API and
stale or missing checkpoint cases exit 1.

```bash
node --test scripts/production-health-check.test.mjs
```

After the API deploy exposes the scheduler field, dispatch a live verification
from the default branch. A probe that runs during the rollout can report the
field as missing until Render has deployed the API change.

```bash
gh workflow run production-health.yml --ref main
```

### Manual Deploy

```bash
# From the Render dashboard:
# Settings > Manual Deploy > Deploy latest commit
```

### Database Migrations

Production uses the native Ruby build command
`bundle install && bundle exec rails db:prepare`. Web-service migration settings
are unchanged; cron setup is separate. The migration Rake prerequisite runs before Rails loads
its database configuration, including for manual commands. `bin/migrate` and the
future Docker entrypoint call the same guarded `db:prepare` path.

- With a valid `MIGRATION_DATABASE_URL`, migrations use that direct connection
  with advisory locks enabled. Before any schema work, the guard requires the
  same database, user and endpoint as `DATABASE_URL`, stripping the Neon host's
  `-pooler` suffix. Wrong endpoints/databases/users, malformed URLs, pooled
  overrides and direct secrets explicitly disabling locks fail with redacted
  errors. Connection identity query overrides are rejected too.
- Without the secret, a recognized pooled `DATABASE_URL` runs migrations
  with advisory locks disabled **only in that migration process**, with a loud
  warning on stderr. This fallback assumes exactly one migration instance:
  never overlap deploys or manual schema commands. It does not serialize them.
- A direct runtime URL keeps migration advisory locks enabled. Puma keeps the
  original runtime URL and lock configuration; production prepared statements
  remain disabled. No migration opt-out variable exists.

Pooler detection uses `-pooler`/`pgbouncer` hosts or the case-insensitive
`pgbouncer=true` URL marker. It cannot identify a proxy behind a custom alias.
Use Neon's actual connection URLs. The guard covers prepare, migrate (including
status/up/down/redo/reset), rollback, forward, schema load, setup and reset,
including generated per-database tasks. Destructive parent tasks are guarded
before their drop prerequisites.

**Optional upgrade to serialized migrations:**

1. Neon → production project → Connect: select the API's existing branch,
   compute, database and role. Turn **Connection pooling off** and copy the
   direct URL, retaining SSL parameters. Its host must have no `-pooler`.
2. Render → API web service → Environment: add the URL as secret
   `MIGRATION_DATABASE_URL`. Keep `DATABASE_URL` pooled. Remove identity query
   overrides or `advisory_locks=false` from the direct URL. Never paste either
   URL into logs, PRs, screenshots or shell history.
3. Save/deploy. Keep the existing build and start commands, no pre-deploy
   command, and region Singapore. The existing build command automatically
   selects the direct secret; no other setting change is needed. Verify
   `/health` and `/api/v1/ready` after deployment.

**Emergency commands from Render Shell** (working directory `api`):

```bash
# With the configured, matching MIGRATION_DATABASE_URL: locks stay enabled.
RAILS_ENV=production bundle exec rails db:migrate:status
RAILS_ENV=production bundle exec rails db:rollback STEP=1
RAILS_ENV=production bundle exec rails db:migrate

# Without the secret: pooled fallback, with the stderr warning.
# First ensure no deploy or other migration command is running.
env -u MIGRATION_DATABASE_URL RAILS_ENV=production bundle exec rails db:migrate:status
env -u MIGRATION_DATABASE_URL RAILS_ENV=production bundle exec rails db:rollback STEP=1
env -u MIGRATION_DATABASE_URL RAILS_ENV=production bundle exec rails db:migrate
```

An invalid configured secret deliberately blocks commands; correct it rather
than ignoring an endpoint mismatch. Commands never need URL values in history.
On an existing initialized production database, Rails 8.1 `db:prepare` only
applies pending migrations; it does **not** run seeds. A new/uninitialized DB
can load the schema and seed, which is why identity validation precedes it.

Rules for future migration PRs:

- Prefer the matching direct migration secret. Until it is configured, enforce
  the single-migration-instance assumption operationally.
- Keep `SET LOCAL lock_timeout` inside transactional migrations. A timeout is a
  retryable deployment failure; do not remove the lock timeout to force DDL.
- Use `disable_ddl_transaction!` for concurrent indexes; clean up an interrupted
  invalid index by exact identity before retrying. Session-level settings needed
  outside a transaction must be restored in `ensure` on the direct connection.
- Keep migrations compatible with the previous live release during rollout.
  Do not run seeds, customer-data repairs or destructive backfills automatically.
- The `schools` / `school_memberships` migration creates empty tables only. The
  CSG school row comes from the separate `schools:bootstrap_csg` command after
  Leon's approval; see `docs/SCHOOLS.md`.


### Hafa Class OK B channel ownership cutover

Keep `ACTIVE_SCHOOL_SLUGS` empty throughout this sequence. Before scheduling
the cutover, use an approved production SQL session to check workspace ownership
in a read-only transaction.

```sql
BEGIN READ ONLY;
SELECT COUNT(*) AS owned_workspaces FROM workspaces WHERE school_id IS NOT NULL;
COMMIT;
```

Normal flag-off CSG workspace creation and the default production seed path
leave workspace ownership NULL. The opt-in App Review sandbox writes CSG
ownership explicitly, and a pre-provisioned non-CSG cohort can get an owned
workspace with activation off. The query establishes the live count.

Hold automatic deploys that include #466 until its step below. The Render build
runs `db:prepare` before the replacement Puma is serving. When owned workspaces
exist, old Puma processes can submit NULL-school inserts that the new constraint
rejects and return HTTP 500. A zero count is only a snapshot, and the stamp
step creates owned workspaces. Pause and drain channel writers before stamping
and keep them paused through the #466 migration and Puma replacement. This
includes any jobs or operator tasks that create channels.

1. Run the CSG membership backfill from #453.
2. Stamp legacy ownership with #467.
3. Settle pending NULL-school pushes with #465.
4. Run the ownership validation plan and validate the existing constraints
   with zero violations.
5. Release #466 and apply migration `20261201110000`. Check that all channel
   writers use the release that stamps on save. Run the query below, require
   zero violators, then validate the new foreign key.
6. Enable the approved school slugs and resume channel writes.

```sql
SELECT COUNT(*) AS violators
FROM channels c
JOIN workspaces w ON w.id = c.workspace_id
WHERE c.school_id IS NULL AND w.school_id IS NOT NULL;

ALTER TABLE channels VALIDATE CONSTRAINT fk_channels_legacy_workspace;
```

If the stamp has to run again after #466 is installed, defer
`fk_channels_legacy_workspace` in the transaction that stamps the workspace
and its channels. Stamp the workspace first and set the constraint back to
`IMMEDIATE` before committing. The migration rewrites both tables and builds
a workspace index. It uses a 2-second lock timeout and 30-second statement
timeout. Measure production-sized rewrite timing before the cutover.

### Rails Console (Production)

Open the Shell for `csg-learn-api`. Its configured service root is `api`.
If the shell opens at the repository root, `cd api` first. Confirm the Rails
launcher is present before starting the console.

```bash
pwd
test -x bin/rails && bundle exec rails console
```

---

## Frontend — Netlify

### Site Configuration

| Setting | Value |
|---------|-------|
| Configuration file | `/netlify.toml` (repository root) |
| Build command | `npm run build` |
| Publish directory | `dist` (relative to the `web` base) |
| Base directory | `web` |
| Node version | `20.19.5` (pinned in `netlify.toml`) |
| npm version | `11.6.2` (pinned in `netlify.toml`) |

The checked-in configuration is authoritative. Keep the Netlify dashboard build
settings aligned as an emergency reference, but make build, publish, runtime,
header, and caching changes in the root `netlify.toml` so deploy behavior is
reviewed and reproducible.

The ignore command runs `web/scripts/netlify-ignore-build.sh`. The build watches
`web/` (including its lockfile), the root Netlify configuration and Node version
pins, and `api/config/record_destination_aliases.json`, which the web app imports.
A valid comparison with no changes to those paths skips the build. Missing,
unavailable, or identical cached and current commits allow the build to run.

### Environment Variables (Netlify Dashboard)

```
VITE_API_URL=https://learn-api.codeschoolofguam.com
VITE_CLERK_PUBLISHABLE_KEY=pk_live_...
VITE_PUBLIC_POSTHOG_KEY=phc_...
VITE_PUBLIC_POSTHOG_HOST=https://us.i.posthog.com
```

Production EAS builds should set the matching `EXPO_PUBLIC_POSTHOG_KEY` and `EXPO_PUBLIC_POSTHOG_HOST` values for the `csg-learning-platform` project. Native development and demo builds intentionally remain analytics-free.

### Clerk production cutover

Do not replace the development Clerk keys atomically. Existing mobile builds
continue minting development-instance tokens until students install the new
build, while the production website mints production-instance tokens.

1. Deploy the additive `clerk_identities` migration and dual-issuer backend.
2. Run `bin/rails clerk:backfill_identities` and inspect the dry-run. Apply only
   after the counts match the established Clerk roster:
   `APPLY=1 bin/rails clerk:backfill_identities`.
3. Create the Clerk production instance by cloning development settings. Before
   exposing it, set access mode to Restricted, configure the production domain,
   add custom Google OAuth credentials, and register native applications.
4. Configure both explicit issuer/secret pairs on Render, with
   `CLERK_PRIMARY_ENVIRONMENT=development`. Keep the current single-instance
   variables during the rollback window.
5. Run `bin/rails clerk:provision_production_users` and verify that only active,
   non-pending, non-archived Rails users are listed. Apply with
   `APPLY=1 bin/rails clerk:provision_production_users`. This creates verified
   email-only production user shells and identity aliases; it never deletes a
   Clerk or Rails user.
6. Test a Netlify deploy preview and an internal physical-device build using
   the production publishable key. Confirm admin, instructor, student, archived,
   unauthorized, push, and mobile-to-web handoff behavior.
7. Release the production-key mobile build before changing Netlify production.
   Keep both issuers accepted until legacy mobile traffic reaches zero. Before
   the web cutover, rerun the production provisioner in dry-run and apply mode
   so users invited during the rollout window are included; stop if any result
   is `conflict` or `failed`.
8. In the same controlled cutover window, switch Render's
   `CLERK_PRIMARY_ENVIRONMENT` to `production`, switch Netlify production to
   `pk_live_...`, redeploy both, and verify handoffs before announcing success.
   Monitor API 401/403 rates and `[ClerkAuth] legacy_development_session` log
   entries.
9. Retire the development issuer only after an announced mobile upgrade cutoff.
   Keep identity rows through the rollback and audit window.

Rollback is additive: restore Netlify's development publishable key and set
`CLERK_PRIMARY_ENVIRONMENT=development` while the backend continues accepting
both issuers. Do not delete production users, development users, or identity
aliases during rollback.

### SPA Routing

`web/public/_redirects` is the single source of truth for routing. It redirects
the exact production Netlify hostname to the custom domain, serves SEO and PWA
files directly, and then applies the SPA fallback:

```text
https://csg-learn.netlify.app/* https://learn.codeschoolofguam.com/:splat 301!
/robots.txt    /robots.txt    200
/sitemap.xml   /sitemap.xml   200
/manifest.json /manifest.json 200
/sw.js         /sw.js         200
/*             /index.html    200
```

The exact-host canonical redirect does not match deploy-preview or branch
subdomains. Keep specific file rules above the catch-all.

The root `netlify.toml` also applies conservative browser security headers and
one-year immutable browser caching to fingerprinted `/assets/*` files. HTML and
`sw.js` retain Netlify's revalidation behavior so releases and service-worker
updates are not pinned in browsers.

### Custom Domain

DNS for `learn.codeschoolofguam.com` should point to Netlify (CNAME or Netlify DNS).

### Deploy Process

**A merge to `main` does not publish the web app.** Since Dec 8, 2026, the
Netlify site `csg-learn` has `build_settings.stop_builds: true`, so Netlify
builds nothing from Git, and `prevent_non_git_prod_deploys: false` so a CLI
publish is accepted. Render still deploys the API and cron from `main` on its
own. Production deploys are limited, so each one is deliberate.

Publishing the web app is a deliberate step:

- Only the lane's merge owner (the lead or the named merge owner) publishes.
  Workers never publish.
- Publish at most once per ChST day, batching the day's web merges, and only
  after the API post-deploy checks for the same merge pass (Render live on the
  commit, `/health` and `/api/v1/ready` 200), because the new web build may call
  new API routes.
- Build the exact `main` commit in a new detached worktree, then upload it
  with the pinned CLI (`27.17.0` fails with "Project not found"). Set
  `NETLIFY_SITE_ID` to the `csg-learn` site's ID from Netlify (Site
  configuration → General); it is not kept in this repo. Set `LIVE` to the
  commit named in the current production deploy's message (Netlify →
  Deploys), so the script refuses a commit older than what is live; a
  rollback goes through Netlify → Deploys instead. Run the steps as a script,
  not pasted into a shell, so any failed step stops it before the upload:

```bash
#!/usr/bin/env bash
set -euo pipefail
SHA=<full 40-character main commit>
LIVE=<commit named in the current production deploy's message>
: "${NETLIFY_SITE_ID:?set NETLIFY_SITE_ID to the csg-learn site ID}"
export NETLIFY_SITE_ID
NL="npx --yes netlify-cli@27.16.2"
DIR="/tmp/csg-learn-publish-${SHA:0:9}"
git fetch origin main
git merge-base --is-ancestor "$SHA" origin/main
if ! git merge-base --is-ancestor "$LIVE" "$SHA"; then
  echo "$SHA is older than the live deploy $LIVE; roll back in Netlify instead" >&2
  exit 1
fi
if [ -e "$DIR" ]; then
  echo "$DIR exists from an earlier attempt; run: git worktree remove --force $DIR" >&2
  exit 1
fi
git worktree add --detach "$DIR" "$SHA"
cd "$DIR"
(cd web && npm ci)
$NL build --context production
$NL deploy --prod --no-build --dir web/dist --message "$SHA"
```

- Run `deploy --prod` once. Never retry it in a loop or use it to test; a
  failed upload is investigated before any second attempt.
- Check that the live entry `assets/index-*.js` matches the local build and
  that `/`, `/sign-in` and `/privacy` return 200. Then remove the publish
  worktree with `git worktree remove "$DIR"`.
- The lead's release log (`release-status.md`, "Web publishing (manual)") holds
  the shared publish lock and each publish record.

The ignore command above still applies if Git builds are ever turned back on.
Rollback: publish the last good deploy in Netlify → Deploys.

Validate a configuration change before merging:

```bash
cd web
npm run check
npm run test:e2e
cd ..
netlify build --dry --offline --context deploy-preview
netlify build --offline --context deploy-preview
```

In the deploy log, confirm the config path is `/opt/build/repo/netlify.toml`,
the current directory is `/opt/build/repo/web`, and the build uses Node
`20.19.5` with npm `11.6.2`.

---

## Database — Neon

### Connection

The `DATABASE_URL` follows this format:
```
postgresql://user:password@ep-xxx-yyy.us-east-2.aws.neon.tech/dbname?sslmode=require
```

### Branching

Neon supports database branching for testing migrations before production:
1. Create a branch in Neon dashboard
2. Use the branch connection string locally
3. Test migrations
4. Merge to main branch

### Backups

Neon provides point-in-time recovery. Check the Neon dashboard for backup settings.

---

## DNS Configuration

| Domain | Points to | Type |
|--------|-----------|------|
| `learn.codeschoolofguam.com` | Netlify | CNAME |
| `learn-api.codeschoolofguam.com` | Render | CNAME |

---

### Hafa Class OK B channel ownership cutover

Verify the approved releases and migrations, including #465 migration
`20261201120000`. Keep `ACTIVE_SCHOOL_SLUGS` empty. Pause application writes
and push-producing work, then drain in-flight writers. Apply this sequence in
one maintenance window:

1. Run the #453 CSG membership backfill.
2. Run the #467 ownership stamp. It stamps source ownership and leaves pending,
   unsettled push notifications with a NULL school ID, reporting them as
   `pending_push_unsettled`. Follow #467's deployment prerequisites before
   applying the stamp.
3. Run #465 settlement from `api/`. Review `bin/rails schools:settle_legacy_pushes`
   in dry-run mode, then apply with
   `DRY_RUN=0 APPLY=1 CONFIRM=settle-legacy-pushes bin/rails schools:settle_legacy_pushes`.
   Save the outcome counts and confirm a repeat dry run finds zero unsettled
   candidates. Batches use a 5-second lock timeout and a 60-second statement
   timeout. If a batch times out, earlier committed batches remain applied and
   the task can be rerun.
4. Run the #467 ownership stamp again. Confirm it reports no
   `pending_push_unsettled` rows.
5. Run #467's `schools:ownership_validate` task in dry-run mode, then apply with
   `APPLY=1 CONFIRM=validate-ownership` to validate existing ownership constraints.
6. Deploy #466 and apply channel ownership migration `20261201110000` while
   writers remain paused.
7. Run ownership validation again for the #466 constraint.
8. Activate the approved school slugs and resume writes and push processing on
   the reviewed releases.

For schema rollback, check applied versions and work newest-first. For these
PRs, the descending version order is #467 `20261201130000`, #465
`20261201120000`, then #466 `20261201110000`. Use the ownership stamp's separate
rollback procedure for stamped data.

### CSG school readiness configuration

`schools:bootstrap_csg` leaves CSG's (`id = 1`, `slug = csg`) database brand
columns as `NULL` and does not create a `school_community_policies` row, so
`bin/rails 'schools:readiness[csg]'` reports `FAIL` for `brand_fields` and
`policy_version_and_urls`. Use `schools:configure_csg_readiness` (from `api/`)
to populate those fields from CSG's deployment brand (`SchoolBrand.current`) and
policy constants (`CommunityPolicy`) with zero user-visible change:

- `schools` (`id = 1`, `slug = csg`): `short_name` (`SchoolBrand.current.short_name`,
  default `"Code School"`), `accent_color` (`"#9c292b"`), `support_email`
  (`SchoolBrand.current.support_email`), `site_url` (`SchoolBrand.current.site_url`),
  and `logo_url` (`NULL`).
- `school_community_policies` (`school_id = 1`): `version` (`CommunityPolicy::VERSION`),
  `privacy_url` (`CommunityPolicy::PRIVACY_URL`), `terms_url` (`CommunityPolicy::TERMS_URL`),
  and `deletion_url` (`CommunityPolicy::DELETION_URL`).

Because `SchoolBranding.for_school` returns the deployment brand for CSG and the
policy version matches `CommunityPolicy::VERSION` (preserving
`csg_legacy_carry_forward?`), existing web/mobile payloads and user policy
acceptance are unchanged both before and after activating `csg`.

1. **Dry run (default, writes nothing):**

   ```bash
   APPLY=0 DRY_RUN=1 CONFIRM= bundle exec rails schools:configure_csg_readiness
   ```

   Confirm the printed `before` → `after` values match expectations and that
   `readiness.brand_fields.status` and `readiness.policy_version_and_urls.status`
   both report `"PASS"`.

2. **Apply (single transaction, `SET LOCAL` timeouts, audited as system):**

   ```bash
   APPLY=1 DRY_RUN=0 CONFIRM=csg-readiness-write bundle exec rails schools:configure_csg_readiness
   ```

   An explicit `DRY_RUN=0` is required to write; `APPLY=1` with `DRY_RUN` unset
   or empty stays a dry-run preview. Re-running the command is a no-op
   (`"status": "already_configured"`). Any pre-existing non-`NULL` field with a
   different value is refused unless `OVERWRITE=1` is passed, except an existing
   `school_community_policies.version` mismatch, which is always refused
   (`"reason": "policy_version_conflict"`) even with `OVERWRITE=1` so existing
   learners are never re-gated.

3. **Verify readiness:**

   ```bash
   bundle exec rails 'schools:readiness[csg]'
   ```

   `activation` reports state (`ACTIVE` with `"Active (listed in ACTIVE_SCHOOL_SLUGS)"`
   when `csg` is listed in `ACTIVE_SCHOOL_SLUGS`, `INACTIVE` with
   `"Inactive (expected before activation)"` when unlisted, or `FAIL` on
   misconfiguration).

4. **Rollback (if needed):**

   Preview with `ROLLBACK=1 DRY_RUN=1 bundle exec rails schools:configure_csg_readiness`,
   then apply:

   ```bash
   ROLLBACK=1 CONFIRM=csg-readiness-rollback bundle exec rails schools:configure_csg_readiness
   ```

   Rollback resets only the `schools` fields whose unbroken task-write history
   originated from `NULL` (and whose values were not modified outside the task)
   and deletes the `school_community_policies` row only if this task created it
   and nothing outside the task modified it. Externally created or modified rows
   and fields are left untouched, and any previously non-`NULL` `logo_url`
   cleared by `OVERWRITE=1` is reported under `untouched` as `"not_restorable"`
   because audit events redact URLs.

## Key Rotation Deploy Checklist

- [ ] Before deploying removal of a recipient key generation, confirm all writers
  have switched away from it and follow the [retirement check](#cohort-email-recipient-key-rotation).

## Post-Deploy Checklist

After first deployment or major changes:

- [ ] Verify health check: `curl https://learn-api.codeschoolofguam.com/health`
- [ ] Verify dependencies once: `curl https://learn-api.codeschoolofguam.com/api/v1/ready`
- [ ] Verify the scheduled cron summary and `bin/rails scheduled:status`; keep the worker suspended until the cron is proven and the lead deletes it
- [ ] If Solid Queue is intentionally restored, deploy the hourly `ScheduledTickJob` recurring registry (including daily unlocks), suspend/wait for the cron, then confirm `./bin/jobs`, scheduler registration and `/api/v1/ready` (`queue: ok`)
- [ ] Verify frontend loads: `https://learn.codeschoolofguam.com`
- [ ] Verify Clerk auth works (sign in with test account)
- [ ] Run seed data if needed: `bin/rails db:seed` via Render Shell
- [ ] Check PostHog is receiving events
- [ ] Confirm custom events match `docs/ANALYTICS_EVENT_CONTRACT.md`, contain no authored content, and report under the `csg-learning-platform` project
- [ ] Verify CORS is working (frontend can call API)
- [ ] Test student and admin flows end-to-end

---

## Troubleshooting

### API returns 500

1. Check Render logs for stack trace
2. Verify `DATABASE_URL` is correct and Neon is accessible
3. Verify `RAILS_MASTER_KEY` matches the production value in your password manager
4. Check if migrations need to run

### Frontend shows blank page

1. Check browser console for errors
2. Verify `VITE_API_URL` points to correct API
3. Verify `VITE_CLERK_PUBLISHABLE_KEY` is set
4. Check Netlify deploy logs for build errors

### CORS errors

1. Verify `FRONTEND_URL` on Render matches the actual frontend URL exactly
2. Check for trailing slashes (should not have one)
3. Verify the API's `rack-cors` configuration

### S3 upload fails after presign succeeds

Symptom pattern:
- Render logs show `POST /api/v1/cohorts/:id/recordings_presign` returning `200 OK`
- the browser upload then fails with a generic network / upload error
- no follow-up `POST /api/v1/cohorts/:id/recordings` appears in Render logs

That points to the browser → S3 hop, not Rails.

Check these in order:
1. `AWS_REGION` on Render exactly matches the bucket’s actual AWS region.
2. `AWS_S3_BUCKET` is the expected bucket.
3. The bucket CORS config includes `https://learn.codeschoolofguam.com`.
4. The bucket CORS config still includes `http://localhost:5173` for local testing.
5. The bucket CORS config allows `PUT` and exposes `ETag`; multipart uploads need both.
6. Browser devtools for the failed S3 request: if the request never gets an HTTP status and fails as a network error, that usually means CORS or region mismatch rather than an API bug.

### Clerk auth not working

1. Verify the token `iss` exactly matches either `CLERK_DEVELOPMENT_ISSUER` or
   `CLERK_PRODUCTION_ISSUER` during the transition.
2. Verify the corresponding secret and JWKS/domain configuration belong to the
   same Clerk instance.
3. Verify the token `azp` is present in that environment's authorized-party
   allowlist.
4. Check for an `identity_conflict` response before changing any user record.
5. Verify Google OAuth, native redirect allowlists, and session settings have
   not changed.

### Database connection issues

1. Check Neon dashboard for service status
2. Verify `DATABASE_URL` SSL settings (`sslmode=require`)
3. Check if Neon compute has auto-suspended (free tier) — first request may be slow


### Self-paced checkout cutover (PR #200)

Keep the existing sales controls off during this deploy. Apply migrations
`20261022030000` and `20261022040000` before serving the updated API. They add
nullable purchase/enrollment snapshots and a nullable JSON checkout-attempt
record. Snapshot constraints use `NOT VALID`, avoiding a scan of existing rows;
there is no purchase or enrollment bulk UPDATE. DDL still needs short table
locks, so use the usual migration lock timeout/retry policy.

Old processes may insert rows with null snapshots after migration. Updated code
fills missing purchase terms from the cohort's current defaults at fulfillment
or first write and saves them; enrollment support catches up on first touch.
Existing access, first-open, and support dates stay unchanged. Historical terms
that were never recorded cannot be reconstructed. Do not add NOT NULL constraints
or remove compatibility handling while old writers or legacy rows may remain.
If an earlier revision of the snapshot migration already ran, do not rerun it:
the compatibility code handles any later null rows.

Finish draining all old API processes before enabling checkout or resuming new
attempts. Old checkout code does not understand the durable attempt record.
Enabling sales is a separate operator decision; this PR changes no sales flags.

A new attempt commits its exact session request and idempotency key before the
Stripe call. Definitive pre-request setup failures are retryable. Lost responses
remain uncertain and can replay only the same stored request/key for 23 hours.
Older uncertain attempts, including legacy pending rows with no session or saved
request, need staff reconciliation in Stripe before any replacement attempt.
Never clear them based only on elapsed time or a network error. This deployment
does not perform reconciliation or call Stripe.

### Paid checkout needs attention

When school activation is on, a paid checkout with a school or membership
conflict keeps its paid status and records a reason in
`course_purchases.terms_snapshot["fulfillment_attention"]`. Look for the
**Paid checkout needs attention** alert and use the purchase ID in the message.
The purchase school's admins receive the alert. If ownership cannot be resolved,
the alert goes to the configured platform owner.

The offering's **Purchases** panel (`/admin/offerings/:cohort_id`) displays
**Needs attention** from `checkout_state` when the offering record is available.
The offering record endpoint is still gated under activation in slice 9. Use
the alert's purchase ID to have an authorized operator inspect the stored
purchase and reason when the panel is unavailable.

1. Verify the recorded payment, buyer, and intended school and cohort. Resolve
   ownership or membership conflicts through the school admin process before
   granting access.
2. Enroll or restore the buyer in the correct cohort. Apply the access and
   support terms recorded on the purchase and verify that the buyer can open
   the course.
3. Have an authorized operator remove only the `fulfillment_attention` key
   from that purchase's `terms_snapshot`. Preserve the payment, Stripe IDs,
   and other purchase terms. Check that the purchase now reports fulfilled
   for the buyer.

While the marker is present, the buyer cannot start another checkout for the
same offering under activation. Replaying the Stripe webhook returns success
without retrying enrollment.

### Shared Resend webhook provenance

Invitations, lesson unlocks and redo notifications include the fixed, non-personal
`application=csg_learn` tag. Message emails use their persisted send identity as
described below. Resend includes tags in signed webhook callbacks, allowing sibling
apps on the shared account to distinguish CSG Learn notifications. Consumers must
still verify signatures and prefer a genuine exact delivery-ID match. Untagged
historical callbacks require evidence-based review. This does not isolate account
access or replace provider permissions.

Provider contract: [Resend email tags](https://resend.com/changelog/tags-for-batch-and-scheduled-emails).

Message and notification rows persist an immutable `email_application` marker.
The additive migration has no default or backfill. Marker creation is disabled
unless `EMAIL_APPLICATION_PROVENANCE_ENABLED=true` exactly; omitted, false or
other values create nil markers. Readers **always** honor a saved marker,
regardless of the creation flag. Nil rows retain their original omitted tags and
provider keys forever. Do not rotate keys, backfill markers or blindly resend to
work around provider conflicts.

Perform the first rollout in two stages. The release owner records source,
deployment and runtime evidence for each stage:

1. Deploy the HafaPass signed-provenance consumer before activating CSG tags.
   Apply the additive migration before starting the new CSG binary. Keep
   `EMAIL_APPLICATION_PROVENANCE_ENABLED` absent or false on every producer.
   Deploy this marker-aware compatibility release to **all** web instances and
   any worker, recovery, task or other email execution path. During this stage,
   old and new execution create untagged message identities, preserving the
   request body under their existing provider keys.
2. Confirm the compatibility deployment is live, old web requests/processes have
   drained, and no old worker or one-off email execution remains. Record active
   instance source and job topology; a green build alone is insufficient. A
   suspended worker must stay suspended or be upgraded before it can run.
   Only then set `EMAIL_APPLICATION_PROVENANCE_ENABLED=true` and deploy the
   **same marker-aware source**. During this second rollout both disabled and
   enabled instances honor saved markers, so they can safely read each other's
   new and legacy rows. Verify the flag and current source on the running
   execution paths without sending a customer email for a deployment check.

Once any marked identity exists, rollback/roll-forward builds must retain these
columns and marker-aware reads. Disabling the creation flag safely stops new
markers; it does not remove tags from existing identities. Reverting to a binary
that ignores saved markers can change a retry payload and cause a provider
idempotency conflict. Do not activate the flag in the initial compatibility
rollout or resume a suspended old worker after activation.

## CI: transaction-pooler compatibility

CI runs the full API suite three times: once in the direct PostgreSQL 16 job, and
twice in `API / transaction pooler`, with prepared statements off in one job
and on in the other. The pooler jobs install Ubuntu's PgBouncer and use the
checked-in `.github/pgbouncer/pgbouncer.ini`: transaction mode, round-robin
backend selection, and a six-connection server pool (two warm backends). Database creation and schema
load use port 5432 directly; only tests use port 16432. This keeps CI fixture preparation away from the transaction pooler. The production-task subprocess tests use their own disposable local databases. Production prefers the optional matching direct migration secret; without it, the guarded build command uses the warned single-instance fallback described above.

The pooled job uses `PARALLEL_WORKERS=1` to prevent Rails from creating/loading
parallel test databases through PgBouncer. It runs every API test, including the
message-delivery locking tests, without excluding pooler failures. Six slots accommodate two concurrent deliveries with separate work and lock
connections plus test observers; two slots starve those tests. The direct
job retains its existing parallel execution. Each job's Actions duration and
the pooled test command's `time` output provide timing evidence.

The pooled URL also sets `statement_limit=100000`. By default Rails keeps 1,000
prepared statements per connection, then drops the oldest with a raw `DEALLOCATE`
on PostgreSQL 16. PgBouncer renames statements, so that command fails and aborts
the open test transaction. With random test order, this broke unrelated tests in
some runs. Production is not affected, because it doesn't use prepared statements.

Production explicitly sets `prepared_statements: false` (R-7). Neon documents
protocol-level support since PgBouncer 1.22 and a non-configurable tracking limit
of 1000 in its [connection pooling docs](https://neon.com/docs/connect/connection-pooling#neon-pgbouncer-configuration)
and [1.22 announcement](https://neon.com/blog/pgbouncer-the-one-with-prepared-statements).
These sources establish support, not the exact binary currently serving our
endpoint. SQL-level `PREPARE` remains unsupported. We choose the conservative
disablement despite protocol support: enabling it against local PgBouncer 1.24.1
with tracking at 1000 exposed aborted transactions in migration round-trip tests
that drop/recreate columns, even with client cache resets. Keeping statements
off avoids that plan-cache hazard during schema evolution and also works with
older transaction poolers. Rails safely interpolates quoted literals when prepared statements are disabled; PostgreSQL logs can therefore contain literal values.

Each CI pooler URL sets prepared statements explicitly: off in one job, to match
production, and on in the other. A runtime assertion
checks the live adapter, and production config tests check the resolved production
policy with the migration secret present and absent. Thus changing only the
production YAML or only the pooled test URL fails CI. The full pooled suite
runs without exclusions. Rails' per-process pool remains `RAILS_MAX_THREADS`
or 5, covering Puma's default three request threads; inline jobs execute on
those threads. Reassess capacity before changing job topology. See the PR's
local read-query benchmark and its limits; no production benchmark or endpoint
inspection is performed by this change.

To reproduce on a machine with PostgreSQL, PgBouncer, and the API gems installed
(no production credentials or databases):

1. Create a disposable local test database using the direct URL:
   ```bash
   cd api
   RAILS_ENV=test DATABASE_URL=postgres://postgres:postgres@127.0.0.1:5432/csg_learning_platform_test bin/rails db:create db:schema:load
   ```
2. From `api/`, start `pgbouncer ../.github/pgbouncer/pgbouncer.ini` in another
   terminal. Adjust the config's database name, backend credentials, and log/PID
   paths for your disposable database. The trust authentication and loopback
   listener are for local/CI use only.
3. Run the suite:
   ```bash
   RAILS_ENV=test PARALLEL_WORKERS=1 DATABASE_URL='postgres://postgres:postgres@127.0.0.1:16432/csg_learning_platform_test?prepared_statements=false' bin/rails test
   ```
4. Stop the exact PgBouncer process you started and drop the disposable database.

All workflows default to `contents: read`; unspecified token permissions are
disabled. Action references are pinned to full commit SHAs with tag comments.
Playwright remains gated on the `VITE_CLERK_PUBLISHABLE_KEY` repository variable:
the repository currently has no such variable, and the public accessibility
suite renders Clerk-backed sign-in/invitation routes. Enabling it without a
usable Clerk test instance would not establish reliable browser acceptance.
The later QA harness work should supply deterministic auth fixtures before
making these checks unconditional. Coverage artifacts are deferred.

Concurrency-test observers must identify a backend inside an open transaction.
A PID read before starting a request can belong to a different backend by the
time the request waits on a lock. Cohort and enrollment-restart tests follow
the live `pg_locks` blocking graph from their pinned holder transaction instead,
including requests queued behind another waiter. Do not enumerate waiters from
`pg_stat_activity` inside that transaction: PostgreSQL caches its activity
snapshot, which can omit worker backends connected after the first poll. Rails
`uncached` only bypasses the Rails query cache, not this server-side snapshot.
The tests deliberately prime the activity snapshot before starting workers and
retain the lock-order and saved-outcome assertions. Polling uses a monotonic
60-second deadline with lock diagnostics rather than interrupting SQL with
`Timeout.timeout`.

## Delivery signals and send holds (W5-SIGNALS, W5-SEND-BUDGET)

Every school's outbound sends and delivery failures are counted in
`delivery_counters`, a Postgres table that each increment updates with one
atomic `INSERT ... ON CONFLICT DO UPDATE ... RETURNING`. It needs no Redis, no
session state and no advisory lock, so it is safe behind Neon's transaction
pooler and across Puma workers. Every counter, budget, hold and alert write
runs in its own savepoint and fails open. A counter failure, such as a lock or
statement timeout, never aborts the request's own transaction, such as an
update being posted. The hourly tick task
`delivery_counter_retention` deletes windows older than 8 days in batches of
5,000.

### Failure signals and alerts

Failures are counted per school and per hour. At or over its threshold, a
failure requests a `school_delivery_alerts` row. The insert is unique per
school, kind and fixed 6-hour UTC window (00:00, 06:00, 12:00, 18:00), so
concurrent processes raise one alert per window. An outage still failing in a
later window alerts again. A new alert sends an in-app notice to the school's
admins and an email to `OPS_ALERT_EMAILS`. Each send hold alerts once.

| Channel | Counted when | Alert at (per hour) |
| --- | --- | --- |
| `email` | A Resend send raises, or a scoped redo email is rejected or transient | 10 |
| `push` | A provider attempt fails: it raises in `PushNotificationJob`, Expo answers with an error or an unreadable body, a request times out, the network fails, or a web push request fails or never finishes. One per school with a request in the failed batch, per attempt. The provider service owns the count, and the job counts only errors a service raises. Retries are unchanged | 5 |
| `message_fanout` | A message's notification or broadcast stage fails (lease contention and push deadlines excluded) | 3 |
| `scheduled_task` | A tick task ends in error (per school for school tasks, otherwise the platform) | 1 |
| `github` | A GitHub issue delivery fails or is rescheduled | 5 |

- In-app notices go to admins only for schools in `ACTIVE_SCHOOL_SLUGS`. While
  the flag is off, CSG admins see no new notifications. The alert row, the
  `[DeliveryAlert]` and `[DeliverySignal]` log lines and the ops email still
  record it.
- Platform alerts (school `NULL`) go only to the ops list.
- Set `OPS_ALERT_EMAILS=admin@shimizu-technology.com` on Render. Leon sets
  this with the OK B batch. When it is empty, alerts are logged as `[OpsAlert]`
  and not emailed.
- The hint helper's worrying-message alert email goes to the same
  `OPS_ALERT_EMAILS` list (with a push and an in-app notice to
  `PLATFORM_OWNER_USER_ID`). It names the learner and course, never what they
  wrote, and skips the school's email budget and send hold. When the list is
  empty the alert ends `failed` on the next tick, and the in-app notice and push
  still go out.

### Send budgets and the spam hold

Each school has a daily budget per channel. Days are UTC days (00:00 UTC, which
is 10:00 in Guam), not school-local days. The defaults are set from CSG's
current send patterns, so real use stays far below them:

| Channel | Counted | CSG's heaviest plausible day | Default limit |
| --- | --- | --- | --- |
| `email` | Each discretionary `NotificationEmailService` email: daily unlocks (one per learner per day), learner nudges, DM emails (one per DM per recipient) and mentions | about 500-1,000 | 5,000 |
| `push` | Each notification pushed by `PushNotificationJob`, counted once even though web push and Expo both send it (channel messages go to every member) | about 12,000 (300 messages to a 40-person cohort) | 50,000 |
| `announcements` | Each update posted, now or on schedule | a few per week | 100 |

Override a limit per school slug with `SCHOOL_SEND_BUDGETS`, for example
`{"csg":{"email":8000}}`.

**Exempt mail.** Mail addressed to one person about account access or an
academic action is never budgeted or held. It still honours recipient
suppression, and it is already rate limited on its own path:

- invite emails (`UserInviteEmailService`, school invitations). A suppressed
  address is skipped, and the roster shows the inviter why in
  `invite_last_error`, as "Invite not sent" with the reason. The reason stays
  until a send succeeds, even across a failed resend. **This is new behaviour
  for flag-off CSG invites:** an invite to an address already suppressed for a
  hard bounce or a spam complaint is now skipped, with the reason shown,
  instead of sent,
- sign-in and password email (sent by Clerk, outside this app),
- grade, redo and feedback emails (`send_redo_notification`, and the grade
  intent's `send_scoped_redo_notification`, which therefore never records a
  failure because of a hold).

Grade feedback pushes to the learner are academic actions too, so they are
never held or charged, whether they go through the grade intent or
`PushNotificationJob`. New-submission alerts to staff are not exempt: a held
school's alerts are dropped.
Intervention follow-up pushes go to the providers directly and are not
counted either. Once the flag is on, a platform notice with no school (a data
deletion request to platform admins) is not any school's push: it is never
held or charged. While the flag is off, school-less rows are CSG's.

A school's sending is held (`school_send_holds`, at most one active hold) when:

- a budget is exceeded. The check reads today's count, and the count is
  written after the send's transaction ends. Two concurrent sends can both
  take the last slot; the increment that takes the total over the budget
  trips the hold right then, so a burst overshoots by at most its own size.
  Or
- over the trailing 7 days (or since the last reputation release), with at
  least 50 accepted emails:
  - complaints reach at least 3 and 0.3% of sends, or
  - permanent bounces reach at least 10 and 4% of sends.

  This is checked whenever the Resend webhook stores a new bounce or complaint
(`resend_mail_events.reputation_checked_at` records the check). If the
event arrives before its accepted send is recorded, or the check fails, the
hourly `school_mail_acceptance_recovery` task evaluates it after it records
deferred acceptances. Events with no send of ours (the Resend account is
shared) are marked checked once they are older than the 7-day window.

While a hold is active:

- that school's discretionary emails (daily unlocks, reminders, DM and mention
  emails) are skipped like a suppressed recipient; exempt mail still goes,
- its pushes are dropped (the notification stays claimed), and
- posting an update returns 422 with the reason. A scheduled update returns to
  its author's drafts with "Not sent: sending is paused for this school."

Paused sends are dropped, not queued. Other schools are not affected. A
hold only pauses sends while the school is enforced. If a school has a hold
while enforcement is off, the Sending tab shows "Pause not enforced" and says
sends continue, and an admin can still clear it.

**Enforcement follows the activation flag.** Only schools in
`ACTIVE_SCHOOL_SLUGS` are held. Every other school, including CSG while the
flag is off, runs in shadow mode. Its sends are counted and a would-be hold
is logged as `[SendBudget] would_hold`, but nothing is refused. Before adding
CSG to `ACTIVE_SCHOOL_SLUGS`, search the logs for `would_hold` and run the
canary below to compare CSG's real daily use with the limits.

**New direct conversations.** A sender may start 20 new DMs per hour in one
school (staff: 120). Reopening an existing conversation is free. Over the
limit, the API returns 429 with `Retry-After`. The same shadow rule applies,
logged as `[NewDirectConversationLimit] would_refuse`. The process-local
`ApiRateLimits` store is unchanged. It is still only correct with one Puma
worker.

### Operator runbook

**See a school's state.** Staff open **School settings → Sending**
(`/admin/settings?tab=sending`). It shows the active hold and its reason,
today's use against each limit, this hour's failures and recent pauses and
alerts. `GET /api/v1/school_sending` returns the same data.

**Release a hold.** First find out why it tripped: the reason, `detail` and the
`[SendBudget] hold_tripped` log line. A school admin presses **Resume sending**
(an optional note is kept), or calls `POST /api/v1/school_sending/release` with
`hold_id` and `note`. The release names the hold the admin was looking at. If
another admin already resumed sending, or a newer hold replaced it, the API
returns 409 with the current state, and the page reloads it. An operator
without a school admin account runs this from the Render shell:

```bash
SCHOOL=<slug> HOLD_ID=<id> NOTE="why it is safe" bin/rails delivery:release_hold
```

Releasing a budget hold restarts that channel's count for the day. Releasing a
reputation hold restarts the complaint and bounce window at the release.
Released holds stay as history. For a repeated budget hold, raise the school's
limit with `SCHOOL_SEND_BUDGETS` rather than releasing it again and again.

**Run the canary.** This is read-only. Its queries run in a `READ ONLY`
transaction, and it sends nothing.

```bash
bin/rails delivery:canary              # every school
SCHOOL=<slug> bin/rails delivery:canary
```

It prints one JSON line per check, then a summary. It exits 1 if any check
fails. The checks cover:

- Resend key, links, the school's sender, and the bounce webhook secret
- web push keys and member devices
- admins and the ops list for alerts
- the hold, budget use and this hour's failures
- the freshness of platform and school tick tasks

Staging can run it after every deploy.

**Rollback.** Roll the schema back while the migration file is still deployed,
then revert the source:

1. Stop the feature's writers. Pause the Render cron
   `csg-learning-platform-scheduled-jobs` and wait for any active run to
   finish. Do steps 2-4 together. Between steps 3 and 4, sends keep working:
   each counter write fails open and logs `[SendBudget] check_failed`. Only the
   Sending tab errors.
2. Remove the alert notices:
   `Notification.where(notifiable_type: "SchoolDeliveryAlert").delete_all`.
3. Roll back this migration only, with the current release still deployed:

   ```bash
   bin/rails db:migrate:down VERSION=20261201150000
   ```

   This drops `school_send_holds`, `school_delivery_alerts`,
   `delivery_counters`, and `resend_mail_events.reputation_checked_at`.
4. Deploy the reverted source right away, then resume the cron.

To disable enforcement without a deploy, remove the school from
`ACTIVE_SCHOOL_SLUGS` (that also turns off its other school-scoped behaviour)
or raise its limits with `SCHOOL_SEND_BUDGETS`.

## API rate limiting and HTTPS (R-4)

Rails 8.1 built-in `rate_limit` uses atomic cache increments without extra
middleware or dependencies. Limits share buckets across controllers and use
local user IDs after authentication. They never trust unverified JWT claims.
Unauthenticated catalog requests and session bootstrap use `request.remote_ip`.
There is no IP catch-all on authenticated traffic: learners on campus share NAT.

| Requests | Key | Allowance | Window |
| --- | --- | ---: | --- |
| All authenticated application requests | User ID | 1,200 | 1 minute |
| Session bootstrap (`POST /api/v1/sessions`, before JWT verification) | Client IP | 600 | 1 minute |
| Public course offerings | Client IP | 300 | 1 minute |
| Channel/DM message creation and starting a DM | User ID, shared across these actions | 120 | 1 minute |
| Help request creation | User ID | 30 | 10 minutes |
| File/video/recording presign and multipart initiation | User ID, shared uploads bucket | 180 | 1 minute |
| Curriculum ZIP upload creation (`POST /api/v1/curricula/:curriculum_id/resources`) | User ID, same shared uploads bucket | 180 | 1 minute |
| User invitation, resend invite, enrollment creation | User ID, shared across these actions | 180 | 10 minutes |
| Checkout creation (already authenticated in this API) | User ID | 30 | 10 minutes |
| Message search (also used by command palette) | User ID | 900 | 1 minute |
| Existing assistant posting token limit (in addition to user limits) | Token ID | 30 | 1 minute |
| Stripe checkout webhook | Signature verification only | No general limiter | — |

Multipart part URL signing uses only the general 1,200/min user limit: web and installed mobile clients sign each 16 MiB part with concurrency three plus retries, so a shared 180/min cap can interrupt fast multi-GB uploads.

A limit permits N requests and rejects N+1 with HTTP 429,
`{ "error": "Too many requests", "retry_after": N }`, `Retry-After: N`, and
`Cache-Control: no-store`. Here N in the response is seconds, conservatively the
full window (60 or 600), not the request allowance. A blocked request does not
extend the counter's expiry. Other buckets can still have remaining allowance.

The separate 16 MiB `ApiRateLimits::STORE` is a process-local memory store, like
production's current application cache. This is acceptable for the current one
Puma process. Counters reset on restart/deploy and may be evicted under memory
pressure; this is application abuse protection, not an edge DDoS defense. Before
adding workers/instances, replace that one store definition with a shared atomic
increment-capable store and its connection configuration. Do not use the
transaction-pooled Neon database for request counters. No Redis/env change is
needed for this release.

Client sizing was checked against web video saves every 10 seconds
(`VideoPlayer.tsx`), web fallback message refresh every 30 seconds
(`useMessagesRealtime.ts`), native inbox polling every 60 seconds (`_layout.tsx`),
and event-driven unread refresh with a 300 ms debounce (`unread.ts`). The palette
uses a 220 ms search debounce and message search 250 ms. Even continuously
changing searches in three tabs fit the shared 900/min search allowance. The
lesson editor saves explicitly; composer draft autosaves are local storage, not
API calls. No tight limit is applied to progress, lesson edits, grading, polling,
or ActionCable frames. A synthetic replay adds three video saves every 10s,
three sets of notification/message/presence refreshes every 30s, six navigation
reads every 10s, and 60 grades plus detail/list refreshes in the first ten minutes.
It stays below every bucket over thirty minutes.

Web's API client retries transient GET failures with bounded delay and returns
structured errors; native's client retries a GET once then raises `ApiError`,
which existing query/error surfaces handle. A write receives the API's friendly
error without an automatic duplicate write. Neither client crashes on a 429.
They do not yet honor the server's full `Retry-After` duration; generous limits
protect installed TestFlight builds from normal-use throttling. No client code
changed. Device UI behavior was inspected in source, not executed on TestFlight.
The interest form is an external school form, not a route in this API. There is
no GitHub webhook route here; outbound GitHub checks are ordinary authenticated
requests. The separate read-only Home Base token digest is outside these
application controllers and remains unchanged.

### Transport and Render rollout

Render [terminates TLS at its edge](https://render.com/docs/tls); Rails receives
the proxy hop and uses `assume_ssl = true` with `force_ssl = true`. HSTS is one
year, with neither `includeSubDomains` nor preload (this API must not impose
policy on unrelated domains). `ProductionTransport::SSL_OPTIONS` excludes both
`/health` and `/up` from redirects. Render's configured path is **`/health`** per
this runbook, not the database-aware readiness endpoint. Tests exercise the
actual AssumeSSL + SSL middleware stack, forwarded HTTPS/HSTS, secure cookies,
internal HTTP hops, and health exemptions with SSL alone as well.

Production traffic follows client → Cloudflare → Render → Rails. The lead
verified `/health`, one Render instance, `WEB_CONCURRENCY=1`, and Cloudflare
edge addresses in Rails logs on 2026-11-15. `ProductionTransport.trusted_proxies`
retains Rails' loopback/private defaults for the Render hop and adds the published
Cloudflare IPv4/IPv6 ranges from `api/lib/cloudflare_ip_ranges.rb`. That file
records the source, fetch date, etag, and refresh policy. Missing new ranges fall
back to shared edge keying; remove retired ranges promptly to avoid trusting
former proxies. `TRUSTED_PROXY_CIDRS` appends comma-separated **verified proxy**
CIDRs; malformed entries fail boot. Never trust `0.0.0.0/0`, `::/0`, or public
outbound service ranges.

RemoteIp strips trusted hops from the right of X-Forwarded-For, choosing the
nearest remaining client address. Tests cover Cloudflare IPv4/IPv6, multiple
Cloudflare hops, forged leftmost entries (including a forged Cloudflare IP), and
non-Cloudflare peers. Residual: traffic from Cloudflare Workers may carry
attacker-chosen X-Forwarded-For. If that becomes relevant, key the limiter on
`CF-Connecting-IP` when the peer is in a Cloudflare range, after verifying the
actual Render/Cloudflare header and peer behavior.

After deployment:

- Run `curl -i https://learn-api.codeschoolofguam.com/health -H 'X-Forwarded-For: 203.0.113.77'`.
  Render's request log must show the caller's real public IP, neither the forged
  address nor a Cloudflare range. `/health` is silenced in Rails application logs;
  use Render request logs or a temporarily enabled controlled request log.
- Verify HTTPS `/health` and `/api/v1/ready` return 200 and HTTPS API responses
  include HSTS `max-age=31556952` without `includeSubDomains` or preload.
- Verify `http://learn-api.codeschoolofguam.com/health` redirects at the edge;
  the internal Rails health endpoint remains exempt from SSL redirects.
- If logs still show Cloudflare IPs, set `RATE_LIMIT_PUBLIC_BUCKETS=off` and
  redeploy while investigating the chain. This disables only the session
  bootstrap and catalog IP buckets; authenticated user limits stay active.
  The switch defaults to `on`; restore it after verifying real client IPs.

No production dashboard/env change is performed by this PR. Replace the
process-local limiter store before increasing Puma processes or instances.

### Private calendar feed rollout

Set `CALENDAR_FEED_ORIGIN` to the canonical HTTPS origin that serves
`/api/v1/calendar/feed.ics` directly. Link creation is unavailable until this
origin is configured. Each activated school opts in through
`features.calendar_subscriptions`. Turning the switch off pauses links: feeds
stop refreshing and nobody can create or replace a link, but holders can still
revoke their own. Turning it back on while links are paused asks the platform
owner to restore them (still-eligible links resume) or revoke them all (people
re-subscribe); the server refuses the change without that choice. Revoked links
stay invalid.

Before enabling a school, use a disposable fixture token to verify that
Cloudflare, Render, log streams, tracing and analytics omit the query credential
and that the route bypasses shared caches. Confirm the HTTPS feed responds
directly and that no redirect contains a credential. Rails removes the query
before its own request logging. Render can record requested URLs independently
of Rails. [Render request logs](https://render.com/docs/logging#http-request-logs)

Check real provider refreshes against the initial limits of 120 requests per
minute per trusted client IP and 12 per minute per digest. These counters use
the existing process-local limiter store.

### Announcement fan-out outbox (R-2)

Migration `20261118150000` adds a nullable fan-out intent, completion time,
recipient snapshot and cursor. Existing publications have no intent and are
never fanned out by the new recovery path. Its DDL uses explicit transactions
with `SET LOCAL lock_timeout`, including through the transaction pooler.

Posting records the active recipient IDs and intent in the publication
transaction. Up to 50 recipients retain the atomic inline path. Larger audiences
use `AnnouncementFanoutJob` with its own in-process async adapter, even when the
ordinary adapter is inline. The request creates no Notification rows for those
audiences. No worker service or queue database is needed. The async enqueue is
only an optimization: after five minutes, the hourly tick recovers unfinished
intents on its own process after releasing its transaction locks. A lost web
process can therefore delay notifications until the next eligible tick.

Fan-out inserts at most 100 recipients per transaction under the announcement
row lock, advancing the cursor in the same commit. The unique source/user index
preserves existing notifications and read state on retries. The stored audience
is fixed at publication; deleted or archived accounts are skipped during delivery.
Edits serialize with inserts and update existing notification copy. Archive stops
remaining batches and push; deletion removes notification rows. Push cannot send
or settle before fan-out finishes, and retains the existing per-provider claims.
The existing 24-hour push expiry still applies after fan-out is complete.

Message delivery deliberately retains its in-lock timing and checkpoints.
Deferring it needs separate durable recovery semantics; R-2 does not change it.

Fan-out recovery failures are logged per callback and back off for one hour;
they do not cancel other callbacks in the same tick. The existing intent timestamp
also records that retry timing. Push expiry after 24 hours is independent of
fan-out completion, so a poisoned fan-out cannot retain an alert indefinitely.
Settled fan-outs clear their stored recipient IDs. Archived updates stay archived;
post a new update rather than restoring an interrupted archived publication.

### GitHub App connections (X-6 slice 2)

Leave `github_app` Off until the App and a disposable repository have been
verified. App access requires **both** School Features → GitHub App access On
and the cohort's feature override explicitly On. Inherit leaves the cohort Off.
Existing cohorts continue using `GITHUB_ORGANIZATION_ADMIN_TOKEN`.

Configure these API environment variables, or the equivalent Rails credentials:

| ENV name | Rails credentials key |
| --- | --- |
| `GITHUB_APP_ID` | `github_app.id` |
| `GITHUB_APP_SLUG` | `github_app.slug` |
| `GITHUB_APP_PRIVATE_KEY` | `github_app.private_key` |
| `GITHUB_APP_CLIENT_ID` | `github_app.client_id` |
| `GITHUB_APP_CLIENT_SECRET` | `github_app.client_secret` |
| `GITHUB_APP_USER_CALLBACK_URL` (optional override) | `github_app.user_callback_url` |

The private key may contain literal newlines or escaped `\n`. Keep it in the
secret store. Installation tokens are minted with RS256 JWTs and cached in
process memory for at most five minutes, with a one-minute expiry margin. A 401
invalidates the cached token and retries once. No key or token is stored in a row
or sent to the browser. Rails `SECRET_KEY_BASE` must be stable for the signed
15-minute setup state to survive API requests.

Register the App for installation on **any account**, including learners'
personal GitHub accounts. Request repository **Contents: read**, **Checks: read**,
and **Metadata: read** (automatic). Prefer selected repositories. Set the App's
Setup URL to `https://learn.codeschoolofguam.com/github-app/setup` (replace the
origin for a separate pilot). This is an authenticated web callback, not a
webhook. Register **User authorization callback URL** separately as
`https://learn.codeschoolofguam.com/github-app/authorize`. The default callback
uses `FRONTEND_URL` plus `/github-app/authorize`; the optional override must use
HTTPS (HTTP loopback is allowed outside production). Keep automatic user
authorization during installation disabled: installation setup and user
identity authorization use separate state purposes. Clerk remains Learn login;
GitHub authorization proves repository ownership. No additional user or
organization-membership permission is required.

In cohort Settings, prepare the installation, open GitHub,
and confirm the callback. Connection generations prevent late failures from
undoing a newer reconnect or successful repository verification. An admin can also confirm an installation ID manually
using that same prepared state. Reconnect through the same flow after revoked
access. A learner's personal installation may require the learner to grant
access on GitHub and share the installation ID with the admin.

The learner first selects **Connect GitHub** in Profile, authorizes their own
account on GitHub, and confirms the returned identity. The server uses a
10-minute authenticated encrypted state bound to the Learn user, enrollment,
client and callback, a one-use nonce, and S256 PKCE. Each preparation also
records a new authorization generation; an in-flight completion cannot replace
a later preparation or completed connection. Preparations from before the
generation migration must be started again. OAuth access/refresh tokens
are used only in memory to read `/user`. Learn then attempts to revoke that user
token with `DELETE /applications/{client_id}/token`, using the existing client
credentials. Revocation is best-effort: a provider failure does not fail identity
connection, and tokens/errors are never logged. A rejected or expired code asks
the learner to Connect again because the one-use state has been consumed. Only
the verified numeric user ID,
login and timestamp are saved; no token or OAuth secret is stored or returned.
Verified IDs are unique across Learn users; duplicate legacy usernames are
untouched. Verified usernames require Reconnect GitHub to change, which resets
binding verification. Case-only username differences are no-ops. Learner
self-edits to a different verified username return 422. Admin edits/re-adds and
archive imports preserve the proven username, identity and bindings, skip a
conflicting username, and warn while applying other valid fields. This avoids
letting stale or manually entered metadata silently unlink a proven identity.
Admin API responses include optional `warnings`, displayed in the staff UI;
archive reports include `students.warnings`, including in dry runs. An OAuth
reconnect remains the only way to change a proven identity. App-enabled users
without proof cannot verify or sync.
Unverified Off cohorts still trust the self-entered username, as before.

In student Access (admin), or Profile (learner), save `owner/repository` as an
enrollment default or a module override, then Verify. Binding saves serialize with cohort copies and return `content_moved` if the
copy moved the enrollment while the request was in flight. Reload, choose the
current module and retry. A module binding takes
precedence even while pending/failed; it never silently falls back to a different
repository. Verification checks installation access, the numeric repository ID,
and ownership by the OAuth-proven GitHub user ID. The personal installation's
account ID and repository owner's ID must both equal that ID. Learners see only
their own personal installations. **Forks and organization-owned repositories
are refused**; this slice has no staff approval override. Changed identity,
renames/transfers and removed access require explicit re-verification/rebinding.
Old submission URLs are not backfilled. Source reads compare GraphQL `fullDatabaseId`
with the numeric binding and do not follow renames. Manual source sync and check refresh use
the App only for these opted-in cohorts; issue delivery and organization
invitations retain their existing paths in this slice.

### Signed GitHub webhooks (X-6 slice 5)

Leave `github_webhooks` Off until the App webhook secret and a disposable
repository have been verified. Webhook processing requires **both** `github_app`
and `github_webhooks` On at the school level AND explicitly On for the cohort.
Inherit leaves the cohort Off; signed deliveries for Off cohorts (including
Cohort 3) still record a bounded `github_webhook_deliveries` receipt marked
`ignored` (pruned by retention), while the cohort's check runs, installations,
and repository bindings remain untouched.

Configure the webhook signing secret in the API secret store (never enter it
into Learn):

| ENV name | Fallback / Rails credentials key |
| --- | --- |
| `GITHUB_WEBHOOK_SECRET` | `GITHUB_APP_WEBHOOK_SECRET` or `github_app.webhook_secret` |

Point the GitHub App webhook URL to `https://<api-host>/api/v1/webhooks/github`
with content type `application/json`. Subscribe manually to the `check_run` and
`push` events in the GitHub App settings; `installation` and
`installation_repositories` events are delivered automatically by GitHub Apps.
The endpoint is mounted
as a pre-controller Rack boundary that enforces the public rate limit, caps raw
reads at 1 MiB (`413`), and authenticates strictly via raw-body HMAC-SHA256
(`X-Hub-Signature-256`) with no Clerk JWT before any JSON parsing or Rails
parameter logging occurs. Unsigned requests return `401` (or `503` if the secret
is unconfigured), and receipt performs zero external GitHub HTTP calls.
Supported events (`check_run`, `push`, `installation`, and
`installation_repositories`) are persisted in `github_webhook_deliveries` by
unique `X-GitHub-Delivery` before returning `200`; unmatched or
provenance-ambiguous events are stored as `staged` for reconciliation. Valid
signed `ping` (and other unsupported) events return `200` with
`status: "ignored"` without inserting a `github_webhook_deliveries` row.

**Redelivery and failed-delivery recovery:** GitHub does **not** automatically
retry `503`/5xx webhook deliveries, and GitHub only supports manual webhook
redelivery for **3 days** (local 14-day retention of `failed` receipts does not
extend GitHub's 3-day redelivery window; no GitHub event replay exists past 3
days).
- **Failures before durable persistence** (for example, a database outage or an
  unconfigured secret returning `503`): within GitHub's 3-day window, redeliver
  the failed event manually from the GitHub App settings (**Advanced → Recent
  Deliveries**) or via GitHub's `POST /app/hook/deliveries/{delivery_id}/attempts`
  REST API once the issue is resolved.
- **Persisted `pending` or `failed` receipts** (written to
  `github_webhook_deliveries` before a local processing error): within GitHub's
  3-day window, redelivering the same `X-GitHub-Delivery` via GitHub manual
  redelivery resumes local processing idempotently.
- **Persisted `staged` receipts (and recovery past GitHub's 3-day window)**:
  redelivering an already `staged` delivery returns its stored `"staged"` status
  without re-running local attachment. Automatic `staged` replay and hourly
  GitHub reconciliation arrive in the follow-up reconciliation slice (X-6.6);
  until then (and for any check data missed past GitHub's 3-day redelivery
  window), operators can use manual **Refresh checks** in the grading workbench
  to fetch current check runs directly from GitHub (separate from webhook event
  replay).

**Bounded retention:** `ScheduledTick`'s `github_webhook_retention` task
performs bounded pruning only (up to 1,000 rows per tick), removing settled
`processed` and `ignored` receipts after 30 days and unconsumed `staged`,
`failed`, or abandoned `pending` receipts after 14 days (also callable manually
via `GithubWebhookDelivery.prune_expired!`).

**Remaining deferred permissions:** add **Issues: write** for the feedback
slice. **Actions: read** is deferred until workflow-run provenance requires it;
repository contents write and organization-membership administration are
unnecessary.

Provider contract references: [user token revocation](https://docs.github.com/en/rest/apps/oauth-applications#delete-an-app-token),
[GitHub user authorization and PKCE](https://docs.github.com/en/enterprise-cloud@latest/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-user-access-token-for-a-github-app),
[GitHub App JWTs](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/generating-a-json-web-token-jwt-for-a-github-app),
[installation tokens and repository restrictions](https://docs.github.com/en/rest/apps/apps#create-an-installation-access-token-for-an-app),
[check-run reads](https://docs.github.com/en/rest/checks/runs#list-check-runs-for-a-git-reference),
and [GraphQL repository identity](https://docs.github.com/en/graphql/reference/repos#repository).
Real App installation, personal/private-repository access and token revocation
still require a disposable staging integration pass before rollout. The local
QA harness simulates the client boundary and blocks external HTTP.

GitHub connection and binding status bypass the offline response cache. A failed
refresh shows an error and preserves the last confirmed state; a saved pending
binding remains visible even if its follow-up refresh fails. Reconnect guidance
appears only when an active enrollment actually offers that control.

## Learner work downloads

Learners can request a ZIP in Profile on web and native. Access-ending reminders for activated non-CSG schools link to the web Profile. The selected school's Notifications list shows when the archive is ready. The ZIP includes a JSON manifest, a completion CSV, and files the learner uploaded to their private cohort folder, including their published versions.

Learners with active, paused, or completed enrollments can export until 14 days after the enrollment's access deadline by default. Set the integer `learner_work_export_window_days` in the school's `SchoolSetting.features` JSON to choose 0–30 days. Use the CSG singleton setting when school activation is off. A value of 0 ends export access at the enrollment deadline. This setting affects downloads only. Dropped enrollments and revoked school memberships lose access immediately.

The private S3 prefix `learner-work-exports/` needs object read, write, and delete permissions, and the hourly tick needs permission to list that prefix. Keep the prefix private and expire objects under it via the bucket's lifecycle policy if the deployment uses a versioned bucket or can run without its hourly tick. The tick recovers at most one stranded request per run with a 30-second export deadline and deletes archives after 24 hours. The download endpoint checks current enrollment access before signing a link for up to five minutes. Each learner can request two archives per hour. The job uses Solid Queue when enabled and uses one background thread per web process on the inline deployment. Export jobs serialize per process. They load and authorize records in a short database checkout, release the connection before ZIP creation or S3 I/O, and check out again to publish the result. No schema migration is required.

## Writer-pause (maintenance) mode

Writer-pause mode freezes database writes for non-owner users while keeping read endpoints, `/health`, `/api/v1/ready`, and `/api/v1/maintenance` online. It is backed by the singleton `platform_maintenance_states` row (`id = 1`) with a 5-second process-local cache (`MaintenanceMode::CACHE_TTL_SECONDS`). Only a pre-migration missing table (`PG::UndefinedTable`) falls back to OFF; on any other database read error, the API fails closed with a 1-second retry TTL — a cached ON state stays ON, and a cold worker (empty cache) or cached OFF state returns conservative writes-paused (`active: true, unknown: true` on `GET /api/v1/maintenance`, never 500) so mid-window deploys or cross-process enables cannot fail open when the database is unreadable.

### Operator runbook (suspend cron → on → verify → off → resume cron)

Run these commands from a Render shell on `csg-learn-api` (or against the target `DATABASE_URL`).

1. **Suspend the hourly Render cron and wait for any in-flight run to finish:**
   In Render Dashboard → `csg-learning-platform-scheduled-jobs`, suspend the schedule **before** enabling writer-pause mode. Check the cron job's live run history and logs to confirm no `ScheduledTick` run is still in flight, and wait for any active run to finish before starting data work. Because `bundle exec rails scheduled:tick` checks `MaintenanceMode.status.enabled?` once at startup, suspending first prevents a run that started just before `maintenance:on` from writing concurrently during the window. The startup check remains a safety net that exits `0` with `[ScheduledTick] skipped_during_maintenance` without taking advisory locks, sending unlocks, or replaying GitHub deliveries if a tick is triggered after `maintenance:on`.

2. **Enable writer-pause mode:**

   ```bash
   REASON="OK B production migration" \
   DURATION_MINUTES=90 \
   RETRY_AFTER=300 \
   OPERATOR=leon \
   bundle exec rails maintenance:on
   ```

   Pass either `DURATION_MINUTES` or an explicit ISO-8601 `ENDS_AT` (not both). Re-running `maintenance:on` is idempotent and preserves `enabled_at`. Within 5 seconds, Puma refuses non-owner writes (`POST`, `PATCH`, `PUT`, `DELETE`) with `503 Service Unavailable`, `Retry-After`, `Cache-Control: no-store`, `X-Maintenance-Mode: true`, and `{ "error": "maintenance", ... }`, while GET endpoints serve read-only responses without writing `last_seen_at`, `joined_at`, `first_opened_at`, notification `read_at`, `HomeBaseToken#last_used_at`, missing cohort workspaces, legacy paused libraries, or `SchoolAccessAudit` rows (skipped observer audits are logged with `[MaintenanceMode] observer_access_audit_skipped`). Authorized platform-owner writes still capture legacy paused libraries before schedule or lesson edits.

3. **Verify the window before starting data work:**
   - Re-confirm no `ScheduledTick` run is in flight in Render Dashboard → `csg-learning-platform-scheduled-jobs`.
   - Run `bundle exec rails maintenance:status` and confirm `status=ON`, `enabled: true`, and the expected `ends_at` / `updated_by`.
   - Confirm `GET /api/v1/maintenance` returns `200` with `"active": true`, and `/health` and `/api/v1/ready` stay `200`.
   - Confirm a non-owner write returns `503` with `"error": "maintenance"` and `Retry-After`.
   - Confirm the configured platform owner (`PLATFORM_OWNER_USER_ID`, or `OWNER_ADMIN_EMAILS` fallback before school activation) can still authenticate and write for operator verification.
   - Perform the planned maintenance / data migration work.

4. **Disable writer-pause mode:**

   ```bash
   OPERATOR=leon bundle exec rails maintenance:off
   ```

   Re-running `maintenance:off` is idempotent. Confirm `bundle exec rails maintenance:status` shows `status=OFF` and `GET /api/v1/maintenance` returns `"active": false`. Non-owner writes resume within 5 seconds, and web/mobile clients clear the banner and reconnect realtime / retry deferred push registration automatically.

5. **Resume the hourly Render cron:**
   In Render Dashboard → `csg-learning-platform-scheduled-jobs`, resume the hourly schedule so `scheduled:tick` picks up any due unlocks, scheduled announcements, and staged GitHub deliveries.

### Webhook behavior during maintenance

- **Stripe (`/api/v1/course_checkout_webhooks`)**: verifies the Stripe signature first, then returns `503` with `Retry-After` so Stripe retries automatically after maintenance ends without dropping events.
- **Resend (`/api/v1/webhooks/resend`)**: verifies the Svix signature first, then returns `503` with `Retry-After` so Svix retries automatically without writing `resend_mail_events`.
- **GitHub (`/api/v1/webhooks/github`)**: GitHub does not automatically retry `503` deliveries. Verified supported events are written only to the unscoped `github_webhook_deliveries` intake table without mutating domain tables:
  - Deliveries for repositories/installations with **no eligible binding** (or unsupported actions) are marked `ignored` immediately with `processed_at` set, matching live processing so they do not stay `staged` forever.
  - Deliveries with an eligible binding/installation are stored as `staged` (`processed_at: nil`) and **replayed asynchronously, not immediately or exactly-once**: replay runs through `GithubReconciliationService` on the hourly `scheduled:tick` cadence plus per-binding backoff (`15m`–`4h`), capped at **15 bindings per run** and **50 staged deliveries per binding**, so check-run attachments can lag an hour or more after maintenance ends.
  - Staged `installation` and `installation_repositories` revocation deliveries are settled as `ignored` during reconciliation once a live GitHub check succeeds after `received_at` (or settled alongside binding failure if access was genuinely revoked).
