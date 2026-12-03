# Native signed-in QA fixture (iOS simulator gate, Part D)

Part D of the iOS simulator gate needs a signed-in app without real accounts.
`scripts/qa/native-fixture` provides that: a local Rails API on its own
`csg_qa_native_<tag>` database, seeded with synthetic personas, and linked to
test users in the **development** Clerk instance. The app is pointed at it only
through `EXPO_PUBLIC_*` values at bundle time. `app.json`, plugins, native
config and dependencies stay unchanged, so the iOS fingerprint stays
`4860bf0db6d9aa28a41c92732fee15afec9b2730` (build 62).

## What you need

- This repository with API gems installed (`cd api && bundle install`), a local
  PostgreSQL server, Node, and Xcode with an iOS simulator.
- The development Clerk instance's keys: a secret key (`sk_test_…`) and a
  publishable key (`pk_test_…`). Export `NATIVE_QA_CLERK_SECRET_KEY` and
  `NATIVE_QA_CLERK_PUBLISHABLE_KEY`, or pass `--clerk-env-file <file>` (it also
  reads `CLERK_DEVELOPMENT_SECRET_KEY`, `CLERK_SECRET_KEY`,
  `EXPO_PUBLIC_CLERK_PUBLISHABLE_KEY` and `VITE_CLERK_PUBLISHABLE_KEY`). The
  secret key is never printed or written to disk.
- On that Clerk instance: email and password sign-in on, test mode on (the
  default for development instances) and the Native API enabled.

The script refuses `sk_live_`/`pk_live_` keys, a publishable key whose Frontend
API is not `*.clerk.accounts.dev`, and any instance whose `GET /v1/instance`
does not report `environment_type: development`. It also refuses a secret key
from a different instance than the publishable key: `GET /v1/instance` does not
report the Frontend API host, so it checks that the Backend API JWKS and the
issuer's public JWKS share a signing key. `verify` repeats these checks before
minting any session. Every subprocess runs without inherited libpq `PG*`
variables (`PGHOSTADDR`, `PGSERVICE`, `PGHOST`, …), which could otherwise send a
`localhost` URL to another server. Before every database command it checks that
`DATABASE_URL` and `PRIMARY_DATABASE_URL` both name the owned
`csg_qa_native_<tag>` database, and it refuses `csg_learning_development` (and legacy `api_development`).

## Personas

The app offers Google or email and password. Every persona signs in with
**email and password**: the email below and the run password. `up` generates one
password per run, sets it on all five development Clerk users, and stores it
only in `.qa-local/native/clerk.json` (mode 0600, ignored by Git). It is never
printed. `up` and `status` show this command to copy it:

```sh
python3 -c 'import json; print(json.load(open(".qa-local/native/clerk.json"))["password"], end="")' | pbcopy
```

Paste it into the password field: with Simulator's Edit > Automatically Sync
Pasteboard on (the default), long-press the field and tap Paste. If the password is ever
rejected, the Reset password path still works for these test-mode addresses:
the reset code is **424242** and no email is sent.

| Persona | Email | Rails user | Memberships | Part D use |
|---|---|---|---|---|
| learner | `hafa-native-learner+clerk_test@example.com` | 3 | CSG student; QA Program cohort | Sign-in, Today, lesson, submission, DMs, Profile, sign-out |
| instructor | `hafa-native-instructor+clerk_test@example.com` | 2 | CSG instructor, assigned to all three QA cohorts | Presence; DM partner of the learner |
| admin | `hafa-native-admin+clerk_test@example.com` | 1 | CSG admin | Presence on the admin stream |
| dual | `hafa-native-dual+clerk_test@example.com` | 9 | CSG instructor (QA Program) and `actualize-demo` admin (America/Chicago) | School switch and presence in both schools |
| observer | `hafa-native-observer+clerk_test@example.com` | 10 | `actualize-demo` observer only | #437 read-only view, `--schools on` only. Observers exist only in activated schools, so with `--schools off` sign-in is refused (`403 account_not_authorized`). |

The learner has three text submissions (graded A, graded Redo, waiting for
review), a DM from themself to the instructor that starts "Practice question",
the `qa-class` channel, an announcement and office hours. The Clerk users are
created once and reused (matched by email, `external_id` kept on the Rails user
ID). Each `up` links them to the fresh database through `clerk_identities`.
`actualize-demo` has its own small class for the observer to read: "Actualize
Demo Cohort" with one Rails-only synthetic learner, one lesson and a graded
submission.

## Commands (MacBook)

From the repository root:

```sh
# Start the local PostgreSQL server first (agent-postgres start on the Mac mini).
export NATIVE_QA_CLERK_SECRET_KEY=…        # development instance only
export NATIVE_QA_CLERK_PUBLISHABLE_KEY=pk_test_…
scripts/qa/native-fixture up --port 3310 --tag partd
scripts/qa/native-fixture verify           # headless: sessions, schools, presence
```

`up` prints the database, API URL, PID and the exact Metro environment. Use
any free port; 3310 is only an example. `--schools off` (the default) matches
production, where `ACTIVE_SCHOOL_SLUGS` is empty. Switch modes without
reseeding:

```sh
scripts/qa/native-fixture restart --schools on    # ACTIVE_SCHOOL_SLUGS=csg,actualize-demo
scripts/qa/native-fixture restart --schools off
scripts/qa/native-fixture status                  # state plus the Metro env line
```

### Point the app at the fixture

The values below are only read at bundle time. `EXPO_NO_DOTENV=1` keeps a local
`mobile/.env` (production URLs, analytics keys) out of the bundle.

(a) Development client, then Metro (recommended):

```sh
cd mobile && npm ci
EXPO_NO_DOTENV=1 EXPO_PUBLIC_API_URL=http://127.0.0.1:3310 \
  EXPO_PUBLIC_CLERK_PUBLISHABLE_KEY=pk_test_… EXPO_PUBLIC_DEMO_MODE=false \
  npx expo run:ios --device "<simulator name>"
# Later sessions reuse the installed dev client:
EXPO_NO_DOTENV=1 EXPO_PUBLIC_API_URL=http://127.0.0.1:3310 \
  EXPO_PUBLIC_CLERK_PUBLISHABLE_KEY=pk_test_… EXPO_PUBLIC_DEMO_MODE=false \
  npx expo start --dev-client --localhost --clear
```

(b) Simulator Release build (JavaScript embedded, no Metro):

```sh
cd mobile
EXPO_NO_DOTENV=1 EXPO_PUBLIC_API_URL=http://127.0.0.1:3310 \
  EXPO_PUBLIC_CLERK_PUBLISHABLE_KEY=pk_test_… EXPO_PUBLIC_DEMO_MODE=false \
  npx expo run:ios --configuration Release --device "<simulator name>"
```

Plain `http://127.0.0.1` relies on the generated project allowing local
networking under App Transport Security. If requests fail with an ATS error in
the Release build, use (a).

`expo run:ios` regenerates the ignored `mobile/ios/` folder and changes no
tracked file. After the run, confirm:

```sh
git status --short mobile                                   # empty
cd mobile && EXPO_NO_DOTENV=1 npx expo-updates fingerprint:generate --platform ios | node -pe 'JSON.parse(require("fs").readFileSync(0)).hash'
# 4860bf0db6d9aa28a41c92732fee15afec9b2730
```

## Part D steps and expected results

Watch the API log in another terminal:

```sh
tail -f .qa-local/native/api.log | grep -E 'PresenceChannel|StaffPresenceChannel|Completed [45]'
```

With `--schools off`:

| Step | Persona | Expected |
|---|---|---|
| D1 Sign-in | learner | Email and this run's password (Reset password with code 424242 as the fallback), lands on Today for QA Program. Log: `POST "/api/v1/sessions"` then `Completed 200`. |
| D2 Today | learner | QA Program work (QA Lab lessons) with no error banner. |
| D3 Lesson | learner | Open a "QA Lab 1.x" lesson: Markdown, a code block, a video placeholder, exercises and the knowledge check render. |
| D4 Submission | learner | The seeded submissions show (graded A, Redo, waiting). Submitting a text exercise logs `Completed 201` (or 200) and shows as waiting for review. |
| D5 DMs | learner | Messages shows the DM with Native Instructor starting "Practice question". A reply appears at once. |
| D6 Profile | learner | Native Learner, `hafa-native-learner+clerk_test@example.com`, CSG. |
| D7 Sign-out | learner | Returns to sign-in. Signing in again works. |
| D8 Presence | instructor | Open Messages. Log: `PresenceChannel is transmitting the subscription confirmation` and `PresenceChannel is streaming from presence:cohort:1` (also `:2`, `:3`). |
| D9 Presence | admin | Admins also use `PresenceChannel`; it streams the admin stream. Log: `PresenceChannel is streaming from presence:admins`. |
| D10 No stale channel | all | There is no `StaffPresenceChannel` class. The log never shows `Subscription class not found: "StaffPresenceChannel"` (the build-62 rejection). |
| D10b Observer refused | observer | Sign-in is refused (flag off). Log: `Completed 403`. |

Then `scripts/qa/native-fixture restart --schools on`, kill and reopen the app:

| Step | Persona | Expected |
|---|---|---|
| D11 School picker | dual | After sign-in the app asks for a school and lists CSG and Actualize. |
| D12 CSG | dual | Choose CSG: CSG branding and staff Today. Log: `PresenceChannel is transmitting the subscription confirmation`. |
| D13 Switch | dual | Switch to Actualize: its branding and Central time. This persona has not accepted Actualize's community guidelines (`accepted=false` in the session), so the app's acceptance prompt should appear; its links are synthetic `example.com` pages. Log: `PresenceChannel is streaming from school:2:presence:admins`. |
| D14 Switch back | dual | Back to CSG without signing out; no `Completed 403` other than the expected `school_selection_required` before the first choice. |
| D15 Single school | learner | Signs in straight to CSG with no picker. |
| D16 Observer | observer | Signs in to Actualize with the read-only School overview: "Actualize Demo Cohort", its learner, progress and the graded submission. No DM composer, posting or presence. The app never calls `POST /api/v1/cable_token` successfully (log: `Completed 403` with `observer_read_only` if it tries), and the log shows no `PresenceChannel` line for this sign-in. |

Under `--schools on`, CSG rows keep `school_id` empty, as production does
before its ownership backfill, so CSG cohort lists, enrollments and cohort
presence streams are empty in that mode. Run the CSG parity steps with
`--schools off`.

## App Store screenshot data (`--harbor-demo`)

`up --schools on --harbor-demo` also loads `scripts/qa/harbor-demo-screenshots-seed.rb`,
the synthetic data behind `docs/app-store/screenshots.md`: the fictional Harbor Demo
School (slug `harbor-demo`, teal accent) and its Web Foundations cohort. The learner
persona becomes Ava Rivera, an active member of Harbor Demo School only, so sign-in
lands on its brand without a school picker. Instructor Kai Tan and the classmates are
Rails-only. The seed covers the six shots: Today, "Build an accessible form", a redo
with feedback on the newsletter form, the "Web Foundations" thread, the pinned office
hours update and recordings with watch progress. `ACTIVE_SCHOOL_SLUGS` gains
`harbor-demo` in this mode. The school's zone is US Central (`America/Chicago`,
override with `HARBOR_DEMO_TIME_ZONE`), and dates are relative to that zone's day when
you run `up`. Run the capture simulator in the same zone and capture on the same
day, because message times and the greeting use device time. Before 9:00 in that zone
the timeline moves back a day, so the "this morning" posts are never in the future.

`--harbor-demo` requires `--schools on`, and `up` refuses it otherwise. Running the
seed again is a no-op once Harbor Demo School exists. For fresh dates, run `down` and
`up`. The seed refuses libpq `PG*` overrides before and after Rails loads `api/.env`,
and checks that the live connection is a loopback `csg_qa_native_*` database before
writing anything. It also treats S3 as unconfigured while it runs, because the
recording keys are synthetic.

## Teardown

```sh
scripts/qa/native-fixture down                       # stop the API, drop the database
scripts/qa/native-fixture down --delete-clerk-users  # also delete the five development Clerk users
```

Stop Metro with Ctrl-C and shut down only the simulator you booted.

## Headless checks without Clerk

`scripts/qa/native-fixture up --offline-clerk` uses a synthetic issuer
(`https://native-qa.clerk.invalid`) and a throwaway RSA key in `.qa-local/native/`.
`verify` then signs RS256 tokens for the same personas, so the API's real JWT
verification, identity lookup, school selection and Cable path all run. The
app cannot sign in against this issuer.

## How it works

- `native-fixture` reuses `scripts/qa/run` (database guards, process
  identities, ports), loads `schema`, `seed.rb`, then
  `native-fixture-seed.rb`, and runs `native-server.rb`.
- `native-server.rb` keeps `boot.rb`'s guards (test mode, loopback database,
  loopback-only HTTP). Rails cannot fetch Clerk's JWKS through that guard, so
  the launcher fetches the public JWKS once and the server serves it from
  memory for the development issuer only. It also turns on the in-process Cable
  adapter and logs to `.qa-local/native/api.log`.
- `native-fixture-clerk.mjs` handles keys, Clerk users, JWKS and `verify`
  (`verify` with real Clerk mints a session token per persona through the
  development-only `POST /v1/sessions` and revokes it afterwards).
