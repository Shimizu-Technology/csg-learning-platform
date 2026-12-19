# CSG Learning Platform — API

Rails 8.1 API-only backend powering the CSG Learning Platform.

## Setup

```bash
cd ..
rbenv local 3.3.14         # or let your Ruby manager pick up .ruby-version
cd api
cp .env.example .env       # Configure Clerk, DB, and optional services
bundle install
rails db:create db:migrate db:seed
rails server -p 3000
```

### Seeding

`db:seed` creates:
- Default admin and instructor user records (Clerk IDs must be filled in `.env` or updated manually)
- Imports prework curriculum from `../scripts/prework_exercises.json` via `curriculum:import_prework`
- Creates "Cohort 3" linked to the "CSG Full-Stack Bootcamp 2026" curriculum

### Running Tests

```bash
bundle exec rails test
```

If `bundle` resolves to system Ruby, confirm the repo is running on Ruby `3.3.14` first:

```bash
ruby -v
bundle _4.0.5_ -v
```

The suite includes model, service, job, and integration coverage for authorization, submissions and grading, module access, lesson locking, progress, recordings, messaging, office hours, and submission windows.

Clerk authentication is required in local development too. The current app does not support a frontend auth-bypass mode.

## Environment Variables

| Variable | Required | Default | Purpose |
|----------|----------|---------|---------|
| `PUBLIC_FRONTEND_URL` | Prod recommended | — | Canonical frontend URL used in invite emails and Clerk redirects (for example `https://learn.codeschoolofguam.com`) |
| `FRONTEND_URL` | Yes | `http://localhost:5173` | Comma-separated frontend origins used for local dev/CORS; production email links fall back to the first non-localhost HTTPS URL when `PUBLIC_FRONTEND_URL` is unset |
| `ALLOWED_ORIGINS` | No | `FRONTEND_URL` | Explicit comma-separated CORS / ActionCable origins |
| `CLERK_ISSUER` | Yes | — | Clerk issuer URL for JWT verification |
| `CLERK_SECRET_KEY` | No | — | Clerk backend key for enriching user data |
| `CLERK_JWKS_URL` | No | Auto from issuer | Explicit JWKS endpoint override |
| `CLERK_AUDIENCE` | No | — | JWT audience verification |
| `CLERK_AUTHORIZED_PARTIES` | Prod recommended | — | Comma-separated allowlist for Clerk's `azp` token claim |
| `CLERK_DEVELOPMENT_ISSUER` / `CLERK_DEVELOPMENT_SECRET_KEY` | Cutover only | — | Explicit legacy instance accepted during the mobile transition |
| `CLERK_PRODUCTION_ISSUER` / `CLERK_PRODUCTION_SECRET_KEY` | Cutover only | — | Explicit production instance used alongside the legacy instance |
| `CLERK_PRIMARY_ENVIRONMENT` | Cutover only | development/legacy | Instance used for invitations and secure web handoffs; switch to production with Netlify |
| `DATABASE_URL` | Prod only | — | Neon PostgreSQL connection string |
| `ACTIVE_JOB_QUEUE_ADAPTER` | No | `inline` | Production job execution mode: `inline` for the low-volume workerless deployment, or `solid_queue` with exactly one configured worker path |
| `SOLID_QUEUE_WORKER_PROVISIONED` | No | `false` | Set to `true` only when a dedicated worker is running `./bin/jobs` |
| `SOLID_QUEUE_IN_PUMA` | No | `false` | Set to `true` only for an intentional single-process Solid Queue deployment; never combine with a dedicated worker |
| `RESEND_API_KEY` | No | — | Transactional email (invites, mentions, and direct-message notifications) |
| `MAILER_FROM_EMAIL` | No | `noreply@codeschoolofguam.com` | Verified sender address for transactional emails |
| `GITHUB_ORGANIZATION_ADMIN_TOKEN` | No | — | GitHub API token for repo sync, org invites, and staff access status. The token owner must be an active member of each configured organization and have organization membership read access (`read:org` for a classic PAT); status checks fail closed otherwise. |
| `AWS_ACCESS_KEY_ID` | No | — | AWS IAM access key for S3 recording uploads |
| `AWS_SECRET_ACCESS_KEY` | No | — | AWS IAM secret key for S3 recording uploads |
| `AWS_REGION` | No | `us-east-1` | AWS region for S3 bucket |
| `AWS_S3_BUCKET` | No | — | S3 bucket name for recording storage |
| `WEB_PUSH_PUBLIC_KEY` | No | — | VAPID public key for browser push subscriptions |
| `WEB_PUSH_PRIVATE_KEY` | No | — | VAPID private key for push delivery |
| `WEB_PUSH_SUBJECT` | No | — | Contact URI for Web Push (for example `mailto:team@codeschoolofguam.com`) |

During the Clerk production cutover, a user can have one identity per Clerk
issuer in `clerk_identities`. The legacy `users.clerk_id` remains intact for
rollback compatibility; it is no longer overwritten when an established user
first authenticates through the production instance. Unknown production
subjects are linked only after the matching Clerk Backend API confirms a
verified primary email. Run both transition tasks without `APPLY=1` first:

```bash
bin/rails clerk:backfill_identities
bin/rails clerk:provision_production_users
```

The tasks are idempotent, default to dry-run, and have no delete behavior.

For direct browser uploads to S3, `AWS_REGION` must match the bucket’s real region exactly, and the bucket’s CORS rules must allow both local development (`http://localhost:5173`) and production (`https://learn.codeschoolofguam.com`) origins. In production, this setting refers to the S3 bucket region, not the Render app region, so it is valid for uploads to use `ap-southeast-2` even while the API runs in Singapore. If presign succeeds but the browser upload fails before the recording create request reaches Rails, that is usually an S3 CORS or bucket-region mismatch issue rather than an API error.

## Data Model

### Learning Structure

```
Curriculum (e.g., "CSG Full-Stack Bootcamp 2026")
  └── CurriculumModule (table: modules)
        ├── module_type: prework | live_class | capstone | advanced | workshop | recording
        ├── schedule_days: weekdays | mon_thu | mwf | tth | daily | weekdays_sat
        ├── day_offset: start day relative to curriculum
        └── Lesson
              ├── release_day: day relative to module start
              ├── requires_submission: boolean
              └── ContentBlock
                    ├── block_type: video | text | exercise | code_challenge | checkpoint | recording
                    ├── body: HTML/Markdown instructions
                    ├── video_url: legacy YouTube/Vimeo embed URL
                    ├── solution: hidden from students
                    └── filename: for GitHub submission matching
```

### People & Access

```
User
  ├── role: student (0) | instructor (1) | admin (2)
  ├── clerk_id: unique Clerk identifier
  └── github_username: optional, for code submissions

Cohort
  ├── cohort_type: bootcamp | workshop | alumni | custom
  ├── curriculum_id: links to reusable curriculum
  ├── start_date: drives unlock calculations
  └── Enrollment (User ↔ Cohort)
        ├── status: active | paused | dropped | completed
        ├── ModuleAssignment (per-student module access overrides)
        └── LessonAssignment (per-student lesson unlock overrides)
```

### Learning Activity

`GET /api/v1/activity_events` remains personal history: the caller by default,
or the authorized `user_id` subject. Collection feeds require an explicit mode:

- `feed=cohort&cohort_id=X`: admins and instructors assigned to that cohort.
- `feed=school`: admins only; includes account events without a cohort.

Both feeds accept `user_id` (learner), `actor_id`, `category` (`account`,
`learning`, `work`), `event_type`, `since`, `until`, `before_id`, and `limit`.
School feeds also accept `cohort_id`. Dates are strict `YYYY-MM-DD`, inclusive
calendar days in `Pacific/Guam`. Filters intersect. IDs must be positive integers;
`limit` is 1–100 (default 40). Invalid values return 422; missing referenced
learners/cohorts return 404. A `user_id` identifying staff returns 422 in a feed.
An actor with no matching events yields an empty result.

Rows retain `actor` and `subject_user_id`, and add `subject_user: {id, name, role}`.
Destinations use the existing record authorization contract and are null for
deleted or inaccessible targets. Rows sort by descending ID; pass the returned
`next_before_id` to load the next page with the same filters. `recorded_since` is
the earliest actual event timestamp in the authorized feed before filters or
pagination, or null if that scope has no events. For personal history it uses
the authorized subject/cohort scope. No backfill or cohort association is inferred.

```
Progress
  ├── user_id + content_block_id (unique pair)
  ├── status: not_started (0) | in_progress (1) | completed (2)
  └── completed_at: timestamp

Submission
  ├── content_block_id + user_id
  ├── text: student's submitted code
  ├── grade: A (0) | B (1) | C (2) | R/redo (3)
  ├── feedback: instructor notes
  ├── graded_by_id: FK to users
  └── github_issue_url / github_code_url

Recording
  ├── cohort_id: scoped to cohort
  ├── uploaded_by_id: FK to users
  ├── s3_key: unique key in S3 bucket
  ├── title, description, content_type, file_size
  ├── duration_seconds, position (ordering)
  └── recorded_date

WatchProgress
  ├── user_id + recording_id (unique pair)
  ├── last_position_seconds: resume position
  ├── total_watched_seconds: cumulative watch time
  ├── duration_seconds: total video length
  └── completed: auto-set at 90% watched
```

## Unlock Logic

Lessons unlock based on a calculated date:

```
unlock_date = cohort.start_date + module.day_offset + lesson.release_day
```

Adjusted for the module's `schedule_days` — e.g., an MWF module only counts Monday/Wednesday/Friday as "days."

Override priority:
1. `LessonAssignment.unlock_date_override` (per-student, per-lesson)
2. `LessonAssignment.unlocked` (force unlock)
3. `ModuleAssignment.unlocked` (module-level access)
4. Calculated date from schedule

## Controllers

All controllers are namespaced under `Api::V1` and return JSON.

| Controller | Key Actions | Auth |
|------------|-------------|------|
| `sessions` | `create` — sync an invited, active user from Clerk JWT | Authenticated |
| `profile` | `show`, `update` — current user | Authenticated |
| `dashboard` | `show` — student or admin dashboard data | Authenticated |
| `recordings` | `index` — cohort recordings | Authenticated |
| `resources` | `index` — cohort resources | Authenticated |
| `announcements` | `index`, `show`, `create`, `update`, `destroy` | Signed-in users / Staff for management |
| `notifications` | `index`, `read`, `mark_all_read` | Authenticated |
| `channels` + `messages` | Channel listing, read state, posting, reactions, pins | Authenticated |
| `direct_conversations` | DM listing, creation, read state | Authenticated |
| `push_subscriptions` | DM email/browser-push preference, device subscriptions, and push config | Authenticated |
| `users` | CRUD-style management + archive/delete unused invite + `resend_invite` | Admin |
| `curricula` | CRUD | Staff (index/show), Admin (create/update/destroy) |
| `modules` | CRUD | Staff |
| `lessons` | CRUD + `create_exercise` | Staff |
| `content_blocks` | CRUD | Staff |
| `cohorts` | Read + `student_view` for staff; CRUD and settings management | Staff read / Admin manage |
| `cohort_module_submission_windows` | Batch update weekly submission close times | Staff |
| `office_hours` | Cohort sessions and timezone-aware recurrence | Enrolled students read / Staff manage |
| `enrollments` | CRUD | Staff |
| `module_assignments` | CRUD — per-student module overrides | Staff |
| `lesson_assignments` | CRUD — per-student lesson overrides | Staff |
| `progress` | `index`, `update`, `student` | Authenticated (own), Staff (any student) |
| `submissions` | CRUD + `grade`, `github_issue` | Authenticated (own), Staff (grade) |
| `cohort_grading` | `index`, `sync_all`, `sync_student` — GitHub sync per module | Staff |

## Key Dependencies

| Gem | Purpose |
|-----|---------|
| `rails ~> 8.1` | Web framework |
| `pg` | PostgreSQL adapter |
| `puma` | Application server |
| `jwt` | JWT token verification |
| `rack-cors` | CORS configuration |
| `httparty` | HTTP client (Clerk JWKS fetching) |
| `roo` | Spreadsheet parsing for CSV import |
| `resend` | Transactional email |
| `aws-sdk-s3` | Self-hosted recording uploads and streaming |
| `web-push` | Browser push notifications |
| `kamal` + `thruster` | Deployment tooling |
| `rubocop-rails-omakase` | Linting |
| `brakeman` | Security scanning |
| `bundler-audit` | Dependency vulnerability checking |


### School timezone

Set `SCHOOL_TIME_ZONE` on the API and Solid Queue worker to an IANA timezone
(for example, `America/New_York`). It defaults to `Pacific/Guam`; invalid values
stop boot with an `Invalid SCHOOL_TIME_ZONE` error. Restart both processes after
changing it. This controls school calendar boundaries, new office-hour and private
meeting defaults, recurring follow-ups, and client course-time formatting.
Rails' global timezone remains UTC. Existing events/configs retain their saved
timezone; changing the environment does not rewrite existing records.

Web and mobile receive the timezone through the sign-in session response. Clients
use Guam until that response loads; mobile retains the setting in its offline
session cache. No client environment variable or database migration is needed.

### School branding

`SCHOOL_NAME`, `PRODUCT_NAME`, `SCHOOL_ABBREVIATION`, `SCHOOL_SHORT_NAME`,
`SUPPORT_EMAIL`, `SCHOOL_SITE_URL`, `SCHOOL_APP_URL`, and `EMAIL_SENDER_NAME` configure the shared
`config.x.school` brand at boot. Existing `PUBLIC_FRONTEND_URL`, `FRONTEND_URL`,
`ALLOWED_ORIGINS`, `RESEND_FROM_EMAIL`, and `MAILER_FROM_EMAIL` retain their roles.
Defaults preserve current CSG copy and sender behavior. See
[BRANDING.md](../docs/BRANDING.md) for defaults, precedence, client build variables,
and native rebranding steps. Restart the API after changing environment settings.

### Local portfolio demo seed

`script/local_portfolio_demo_seed.rb` populates a dedicated, empty loopback
PostgreSQL database with fictional students, instructor, modules, lessons,
submissions, and an announcement for local screenshots or demos. It refuses to
run outside `RAILS_ENV=test`, requires a loopback `DATABASE_URL` named
`csg_learn_portfolio_demo_<suffix>`, and aborts if any application records
already exist.

```bash
createdb csg_learn_portfolio_demo_local
DATABASE_URL="postgres://127.0.0.1:5432/csg_learn_portfolio_demo_local" \
  RAILS_ENV=test bundle exec rails db:schema:load
DATABASE_URL="postgres://127.0.0.1:5432/csg_learn_portfolio_demo_local" \
  RAILS_ENV=test bundle exec rails runner script/local_portfolio_demo_seed.rb
```

Drop the scratch database when finished (`dropdb csg_learn_portfolio_demo_local`).

