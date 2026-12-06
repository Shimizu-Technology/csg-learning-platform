# Hafa Class demo for Actualize

This harness runs the Actualize workspace on the Mac mini for Jay’s demo. It follows [the v2 scene data list](../scene-data-needs.md) and reuses [the earlier synthetic walkthrough](../qa-evidence/rerun-181c0eb4/README.md) and the native QA fixture’s development Clerk checks. The app comes from main commit `37ab48ff81a1a1823f81575592fa844c89e5fb0c`. The recorder’s worktree, `/Users/agent/work/wt-jay-harness`, is on `demo/jay-harness-20261202` at `a953c5b45e337d3f607238d5abf40724148f2e4b`. The only tracked edits live under `scripts/qa/`. [Draft PR #490](https://github.com/Shimizu-Technology/csg-learning-platform/pull/490)

**Recording status.** Local browser QA used the offline sign-in. Development Clerk sign-in works with the key pair in `/Users/agent/work/.secrets/jay-dev-clerk.env` (never print or copy it). Native iOS tooling is unavailable on this host. Act 5 uses the 390×844 web walkthrough.

**Scene 4.1 invites (Dec 3).** `./up.sh --offline` now stubs the Clerk invitation and the invite mail send (`invite_stub.rb`), so Add student shows the production toast "Added … to cohort". The stub returns what the development Clerk call returned in the proof (`evidence/invite-proof-20261203/`): `success`, an `inv_` id, status `pending` and a ticket URL. To repeat the proof against the **development** instance:

```sh
LC_ALL=en_US.UTF-8 ./up.sh --clerk-env-file /Users/agent/work/.secrets/jay-dev-clerk.env --clerk-invites
node invite-proof.cjs invitee+clerk_test@example.com b-clerk-real
node revoke-invites.mjs --clerk-env-file /Users/agent/work/.secrets/jay-dev-clerk.env   # before down.sh
./down.sh
```

`--clerk-invites` gives the API the `sk_test_` key, lets only `api.clerk.com` through the QA HTTP guard, invites only `+clerk_test@example.com` addresses and logs each invitation id to `.qa-local/jay/clerk-invitations.jsonl` for `revoke-invites.mjs`. The harness has no Resend key, so the mail send is stubbed in both modes; production sends it. Add `--no-invite-mail-stub` to see the unstubbed result: the dispatch stops before Clerk ("RESEND_API_KEY not configured") and the toast says the invitation "needs to be retried".

**Scene 2.2 section timing (Dec 3).** `./up.sh --section3-start <seconds>` moves the start of video B's third Core section (default 53) and rebuilds the sort clip's captions to match, so the section's real-time stop can land on "stops at its end" for a given narration pace. The Chatterbox review cut used 56.

**Scene 3.1 meetings (Dec 3).** The seed starts course week 5 on the recording day, sets the meetings to five weeks and puts both open slots inside week 5 (Tue 10 AM and Thu 2 PM Central when both fit at least two days out, otherwise the first two weekdays). My meetings shows a single **Week 5** card. `node dec3-checks.cjs` checks this, Today's week line and the 4.5 gate on a fresh offline run.

## Start and stop

From the harness directory:

```sh
cd /Users/agent/work/hafa-demo-jay/harness
./up.sh --clerk-env-file /path/to/local-development-clerk.env
./down.sh
```

The private env file can contain `NATIVE_QA_CLERK_SECRET_KEY` and `NATIVE_QA_CLERK_PUBLISHABLE_KEY`, or export those variables before running `./up.sh`. Startup checks the development key prefixes, issuer domain, instance type, and matching signing keys before provisioning the test users. Open the URL printed by `up.sh`, choose sign-in, and use one of the listed synthetic addresses and the run password. `./copy-password.sh` copies the password to the clipboard without printing it. Use **424242** for a Clerk test-mail verification or password reset when prompted. Setup creates or reuses seven named synthetic development Clerk accounts and resets their run password. Those test accounts persist between runs. The local password file is removed on teardown.

For a local rehearsal without credentials, run `./up.sh --offline` and open the printed persona URLs. Warm each browser context off camera until Actualize branding appears. Use one context per persona. Start learner scenes from a fresh seed before Wren’s resubmission changes Today’s next lesson. On the test run, the deadline was Friday, December 11 at 11:59 PM Central. On the Dec 3 run (Central date December 2) the two slots were Friday, December 4 at 10 AM and Monday, December 7 at 2 PM, both in course week 5. For staff scenes, start fresh and record Grading, the instructor’s CSV, then the observer’s CSV on the same database. For the phone’s queued export message, start a separate fresh run with `--queue-only`. Restarting the harness restores the original scenes and recomputes meeting dates and deadlines from the Central date.

The web URL is `http://127.0.0.1:5177`, the API is `http://127.0.0.1:3317`, and the harness starts its own Homebrew PostgreSQL 17 instance on `127.0.0.1:55437`. It creates `csg_qa_demo_<yyyymmdd>` from the current schema. CSG is school 1 and the deployment default. The harness runs `schools:provision` for `actualize-demo` before starting the API with `ACTIVE_SCHOOL_SLUGS=csg,actualize-demo`. It applies the supplied logo from the local brand-assets directory, keeps the accent at `#0b98d8` and sets the school to `America/Chicago`. Rails uses a test job adapter, with the real learner export job run inline for the local ZIP in the default mode. `--queue-only` leaves that job queued. The Rails HTTP guard allows loopback only. The Clerk setup command connects to the validated development instance. The API receives no Clerk secret key.

The worktree has its web dependencies and Ruby gems are available on this host. If dependencies need reinstalling, run `bundle install` from the worktree’s `api/` and `npm ci` from its `web/`. The three silent synthetic clips are generated with ImageMagick and FFmpeg. Their durations are 40 seconds for video A, 60 seconds for video B, and 20 seconds for the extra. Video B has three Core sections and the last runs from 0:53 through 1:00. The media stream uses the activated Rails storage authorization path and reads local MP4s.

### Verification and privacy scan

```sh
# Run against a fresh up.sh session. The walkthrough books a meeting,
# grades Tamsin's work, and resubmits as Wren.
node verify.cjs

# The invite probe belongs on its own fresh run. It changes directory state.
node verify.cjs invite-probe

# On a fresh run started with --queue-only, verify the phone confirmation.
node verify.cjs phone-queue-export

# Take the dump before down.sh. Use a new, private destination.
./dump.sh /absolute/path/actualize-demo-data.sql
./down.sh
```

The dump helper uses `pg_dump --data-only --exclude-table-data=schools` against the running harness database and refuses to overwrite a file. A local smoke test verified that it included the users, omitted school rows, contained eight synthetic addresses and excluded the unseeded invitee. The recorder’s private denylist was unavailable on this Mac, so the final-video denylist scan remains a recording handoff item. Use the supplied [readiness checklist](../readiness-checklist.md) for the video, script, captions, and dump. Keep the dump private.

## Personas

| Persona | Development Clerk address | Use |
|---|---|---|
| Wren | `hafa-jay-wren+clerk_test@example.com` | Today, lesson recordings, redo, meetings, notifications, ZIP |
| Tamsin | `hafa-jay-tamsin+clerk_test@example.com` | Waiting in Grading, then receives the instructor’s feedback |
| Bram | `hafa-jay-bram+clerk_test@example.com` | Waiting in Grading |
| Odette | `hafa-jay-odette+clerk_test@example.com` | Waiting in Grading |
| Instructor 1 | `hafa-jay-instructor1+clerk_test@example.com` | Grading and cohort progress |
| Admin 1 | `hafa-jay-admin1+clerk_test@example.com` | School identity and Team |
| Observer 1 | `hafa-jay-observer1+clerk_test@example.com` | View-only school overview and roster |

Team has a separate seeded pending instructor membership for `instructor2@example.com`. The v2 scene uses `invitee@example.com`, which is absent from each fresh seed. Instructor 1 has no saved time zone. Wren’s saved zone is `America/Los_Angeles`.

## What the walkthrough covers

Playwright Chromium exercised Wren, Instructor 1, Admin 1 and Observer 1 at 1280×800 in separate browser contexts. It also opened Tamsin’s My work and exercised Wren’s phone-width journey with touch emulation. Wren’s browser used Pacific and staff and observer browsers used Central. All 16 cases passed on the draft PR head. The phone queue check passed in its own run. The invitation probe captured the expected failure in a separate fresh run. [Main run](evidence/verification.json) · [Phone queue](evidence/verification-phone-queue-export.json) · [Invite probe](evidence/verification-invite-probe.json)

| Feature | Evidence |
|---|---|
| Actualize logo, accent, Central time, sender and pending invite | [School identity](evidence/admin-school-identity.png) · [Team](evidence/admin-pending-invite.png) |
| **Sort a seedling list**, With the steps | [Watched first video](evidence/wren-with-the-steps-folded-watched.png) · [Step 1](evidence/wren-with-the-steps-1.png) · [Step 2](evidence/wren-with-the-steps-2.png) · [Optional extra](evidence/wren-optional-extra-folded.png). Wren starts with video A watched and video B expanded with two Core sections finished. |
| Section playback and persisted progress | [Desktop sections](evidence/wren-recording-core-optional.png) · [Phone sections](evidence/phone-sections.png) · [Saved watch state](evidence/phone-reopened-progress.png) |
| Pacific and Central deadlines, feedback and resubmission | [Today](evidence/wren-today-two-time-deadline.png) · [Lesson](evidence/wren-lesson-two-time-deadline.png) · [Redo](evidence/wren-redo-feedback.png) · [Attempt 2 after reload](evidence/wren-attempt-two-after-reload.png) |
| Meeting booking, Join meeting and Add to calendar | [Open slots](evidence/wren-open-meetings.png) · [Booked after reload](evidence/wren-booked-join-calendar.png). Playwright downloaded an ICS event. The join URL is fictional. |
| School-scoped inbox | [Three notifications](evidence/wren-school-notifications.png). The API response associates all three with `actualize-demo`. |
| Observer access | [View-only roster](evidence/observer-read-only.png) · [Grading and CSV](evidence/observer-grading-download.png) |
| Download my work | [ZIP ready](evidence/wren-work-archive.png). The real job writes the archive through a local disk adapter. Playwright saved and opened the ZIP, checked Wren’s assignment and feedback, and checked that classmates’ names were absent. |
| Grading queue, restored draft and learner-visible result | Rate both rubric rows **Meets** to save **Pass**. [Queue](evidence/instructor-grading-queue.png) · [Draft after reload](evidence/instructor-draft-after-reload.png) · [Tamsin’s feedback](evidence/tamsin-received-review.png) |
| Grades CSV and progress | [Cohort Learning](evidence/instructor-cohort-progress.png) · [Download control](evidence/instructor-csv-control.png). The school and cohort CSV switches are enabled locally. Both downloads included Tamsin’s Pass and feedback. Use the Learning tab for progress. [Instructor CSV](evidence/instructor-grade-progress.csv) · [Observer CSV](evidence/observer-grade-progress.csv) |
| Web Act 5 | Open **More → Wren → Profile and settings** for Download my work. [Today](evidence/phone-today.png) · [Reopened progress](evidence/phone-reopened-progress.png) · [Branded update](evidence/phone-branded-update.png) · [Queued archive](evidence/phone-work-archive-queued.png). Use “On a phone browser” in narration. |

## Activation recheck

The browser received HTTP 200 from `/api/v1/dashboard`, `/api/v1/content_blocks/6/video_stream?cohort_id=1`, and the lesson and cohort summary endpoints. The recording played the 60-second clip. Actualize’s lesson and cohort summaries rendered in their peek cards. [Learner lesson](evidence/wren-lesson-record-summary.png) · [Instructor cohort](evidence/instructor-cohort-record-summary.png)

## Scene 4.1 invite failure

Admin 1 opened Demo Cohort A → Students → Add student, entered `invitee@example.com`, and submitted with **Send invite email** still checked. The browser sent two requests with `X-School-Slug: actualize-demo`.

| Request | Result |
|---|---|
| `POST /api/v1/users` with `role: student` and `skip_invite: true` | `202 Accepted`, `{"message":"School invitation request received"}`. Rails created a pending school membership. |
| `POST /api/v1/cohorts/1/enrollments` with `user_id: 29` and `send_invite: true` | `403 Forbidden`, `{"error":"School integration is unavailable","code":"school_integration_unavailable"}`. Rails created zero cohort enrollments for the invitee. |

The UI displayed **Account found, but enrollment failed: School integration is unavailable**. The Rails log traces the rejection to `CohortSchoolBoundary#require_school_provider_binding!`, called from `EnrollmentsController#create` when `send_invite?` is true. The harness leaves this path intact. [Open form](evidence/admin-add-student-send-invite.png) · [UI result](evidence/admin-add-student-result.png) · [HTTP capture](evidence/invite-exchange.json) · [Rails log](evidence/invite-server.log)

## Native Act 5

This Mac has Xcode Command Line Tools only. `xcodebuild -version` requires full Xcode, and `xcrun simctl list devices booted` cannot find `simctl`. Neither an Expo dev client nor a simulator Release build can be installed and signed in here. `xcrun simctl io recordVideo` is therefore unavailable. The app uses a fingerprint-based Expo runtime. [Native fixture instructions](../../wt-jay-harness/docs/qa/native-signed-in-fixture.md)

The closing card belongs to the recording workflow and was outside this app walkthrough. The worktree and local harness files stay on disk for the recorder. The API, web server, Playwright browser, and PostgreSQL cluster are torn down after verification.

## Dec 3 re-walk additions

- `./up.sh --offline --observer-accepted` seeds Observer 1's current "Student records access" acknowledgement (#498), so scene 4.5 opens on School overview. Without the flag (the default) the observer meets the gate on first visit. `run.json` records `observer_accepted`.
- On this Mac mini, export `LC_ALL=en_US.UTF-8` before `up.sh`. Without it PostgreSQL 17 stops with "postmaster became multithreaded during startup".
- `node rewalk.cjs run1` (fresh default run) and `node rewalk.cjs run2` (fresh `--queue-only --observer-accepted` run) walk the v2 scenes in order and write labels, checks and screenshots to `evidence/rewalk-20261203/`. Results: [go-no-go.md](../go-no-go.md).
- Scene 4.1 now enrolls the invitee (#496), but this offline API has no Clerk or email backend, so the invite reports `failed` and the UI shows a retry toast. Record `4a-invite` on its own fresh run; the invitee otherwise becomes a fifth learner in 4.4 and 4.5.

## After a reboot or power cut (added Dec 3)

`run.json` now records the boot time. If the Mac restarted since `up.sh` ran, the recorded processes and database are gone. The mini lost power on Dec 2 at 19:51 and 20:09, and on Dec 3 at 01:12.

When that happens, `up.sh` and `down.sh` detect it. They release the old lifecycle claims and remove the stale `pgdata`, `storage` and `run.json`, and then `up.sh` builds a fresh stack. This path never kills anything that is still running. An old `run.json` with no boot stamp counts as stale only when none of its recorded processes is still the one the harness started.

## v3 live cohort (Dec 3)

`./up.sh --offline --live-cohort` adds Jay demo v3's live cohort on top of everything the v2 path seeds (`live_cohort.rb`; without the flag nothing changes):

- **Spring Cohort** in the same Actualize school, delivery `program` (the cohort page reads "Cohort · Live program"; Demo Cohort A reads "Cohort · Self-paced"). Its own curriculum, *Fictional Programming Basics*: Week 1 Variables, Week 2 Loops, Week 3 Arrays (this week), Week 4 Functions. The Cohorts list itself shows no delivery label.
- People: **Instructor 2** (the `instructor2@example.com` Team invitation, now joined, with lesson editing granted on this cohort) and learners **Mira, Jonah, Priya, Teo** (`@example.com`, Central). Mira, Jonah and Priya are current through week 2; Teo is two weeks behind. Observer 1 sees both cohorts; the records notice stays unaccepted unless `--observer-accepted`.
- Live classes: weekly **Tuesday and Thursday 6–8 PM Central** from week 1, kind `live_class`, link `https://zoom.example.com/j/0000000000`. No attendance data (there is no such feature).
- Recordings: *Week 1 class: Variables* and *Week 2 class: Loops*, published and linked to their lessons, three-minute synthetic class clips with burned-in section titles (`make-steps-clips.sh` makes `week-N-class-*.mp4` in `.qa-local`). Watch progress: Loops Mira 60%, Jonah done, Priya 20%, Teo none. The Arrays lesson's own video has three sections (Recap 0:00–0:40, **Live coding** 0:40–2:10 Core, Q&A 2:10–3:00).
- Upload works offline: Upload → Choose videos → `.qa-local/Week-3-class-Arrays.mp4` (`fixture.json` `upload_clip`; the same file as `week-3-class-arrays.mp4` on this Mac's case-insensitive disk, so the draft title reads "Week 3 class Arrays") → Attach to lessons → Publish immediately → Upload and publish. `server.rb` serves and accepts `week-N-class-*.mp4` keys locally under this flag only.
- Messages: the cohort channel with five messages over the last two days, a Mira ↔ Instructor 2 DM, a **pinned** "Project 1 due Friday" and an older "Welcome to week 3", and Mira's notification for the pinned one. 1:1 bookings use `https://zoom.example.com/j/1111111111` under this flag.
- Behind: `grade_progress_csv` is on for Spring Cohort too. Odette (Demo Cohort A) has a chosen pace with a missed milestone, so that cohort's CSV shows `Behind = Yes, 1`; self-paced learners without a pace leave the column blank.

Check a fresh run with `node verify.cjs live-cohort` (the same as `node rewalk-v3.cjs`): it walks every v3 scene in order as the video does and writes labels, checks and screenshots to `evidence/rewalk-v3-20261203/`. It changes data (resubmit, booking, upload, grade, observer notice), so record from a fresh run.

## v4 attendance (Dec 3)

`./up.sh --offline --live-cohort --attendance` adds attendance on top of the live cohort (`live_attendance.rb`; `--attendance` needs `--live-cohort`, and the v3 paths are unchanged without it). It needs main with W4-ATTEND (`9a62ef78` or later), whose `attendance_records` table comes in with the schema load.

- The Actualize school's `attendance` switch is on. "Notify observers of attendance escalations" (`attendance_notify_observers`) stays **off**, Leon's default. Spring Cohort is a `program` cohort, so it inherits attendance on; its threshold is set to 3 on the cohort.
- Spring Cohort's enrollments get `enrolled_at` before week 1, so they're on every class roster.
- Four past classes (Tue Nov 17, Thu Nov 19, Tue Nov 24, Thu Nov 26) are taken **through `AttendanceSession#save!`** as Instructor 2, the same path the app's Save uses, with its audit rows and escalation check. Jonah and Priya end at 2 absences each, Mira has one Late, and Teo one Excused. The most recent class (Tue Dec 1, or the latest past class when the run starts) is left untaken; `fixture.json` names it as `attendance_filmed`.
- Taking that class with Jonah Absent puts him at 3 of 3. The app then opens his attendance follow-up plan (owner: Instructor 2) and notifies staff. Jonah isn't notified.
- Retakes: `./reseed-attendance.sh` puts the filmed class back to untaken and removes Spring Cohort's attendance follow-up plans, so Jonah is at 2 again. It prints each learner's counts.
- `node verify.cjs attendance` (`rewalk-v4.cjs`) walks the v4 scenes on a fresh run: taking attendance, the roster flag, Support's follow-up plan, the staff notification, Jonah's empty inbox, the observer's read-only view and the CSV's five attendance columns. It takes attendance, so run it on a fresh run or after `./reseed-attendance.sh`.
