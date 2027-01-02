# CSG Learning Platform — API Reference

**Base URL:** `/api/v1/`
**Auth:** All endpoints require a valid Clerk JWT in the `Authorization: Bearer <token>` header unless noted otherwise.
**Content-Type:** `application/json`

---

## Health

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/up` | None | Rails health check (200 if app is running) |
| `GET` | `/health` | None | Database-free process health check used by Render: `{"status":"ok"}` |
| `GET` | `/api/v1/ready` | None | PostgreSQL and background-worker readiness with scheduler freshness |

On HTTP 200, `scheduler` contains `status` (`ok` or `stale`) and
`age_seconds` (a nonnegative integer or `null` when a successful checkpoint
age is unavailable). A stale scheduler leaves the HTTP status and
`checks.database` and `checks.queue` unchanged.

---

## Authentication

### `POST /api/v1/sessions`

Syncs an invited user record from the Clerk JWT. Production access is invite-only: the Clerk identity must already match an active CSG user by Clerk ID or email address.

**Request:** No body required — user info is extracted from the JWT.

Every authenticated request records activity in `users.last_seen_at`, at most once a minute per user (one conditional `UPDATE`, so concurrent requests write once). `POST /api/v1/presence`, the web app's heartbeat, always records the current time and broadcasts it on `PresenceChannel` to the staff who can see that user: admins, and the instructors assigned to one of the user's cohorts (`presence:cohort:<id>`; admins stream `presence:admins`). Students cannot subscribe. Streams are chosen when the subscription starts; changing a user's role, archiving or restoring them, or adding or removing a cohort assignment closes that user's cable connections, and the client reconnects with a fresh token so every channel re-authorizes. A connection is refused for an archived user. The payload is `{ event: "presence.updated", user_id, last_seen_at }`. Staff presence shows "online" for two minutes after `last_seen_at`.

**Response:**
```json
{
  "user": {
    "id": 1,
    "email": "student@example.com",
    "first_name": "Maya",
    "last_name": "Santos",
    "role": "student",
    "github_username": "mayasantos",
    "avatar_url": "https://...",
    "last_sign_in_at": "2026-04-07T10:00:00Z",
    "editor_preferences": { "mode": "markdown", "enter_sends": null }
  }
}
```

`editor_preferences` is the shared editor's mode (`rich` or `markdown`) and Enter-to-send choice. `null` means the person hasn't chosen on the account yet: the web app uses its default (Rich, Enter sends) or uploads a choice it remembered in that browser. See `docs/MARKDOWN.md`, Preferences.

### `PATCH /api/v1/editor_preferences`

Saves the signed-in person's editor preferences on their account. Send `mode` (`"rich"` or `"markdown"`), `enter_sends` (`true` or `false`), or both; a field that isn't sent keeps its value. Doesn't change `users.updated_at`.

With `"initialize": true`, each field is set only if the account has no value for it yet (one conditional `UPDATE … WHERE editor_mode IS NULL` per field). The web app uses it once, to upload a choice a browser remembered before preferences moved to the account, so a late upload never overwrites a choice saved on another device in between. Either way the response carries the account's current values, which the client adopts.

**Response:** `{ "editor_preferences": { "mode": "markdown", "enter_sends": false } }`. `422` for an unknown mode, a non-boolean `enter_sends` or `initialize`, or neither field.

**Access-denied response (`403`):**
```json
{
  "error": "This account does not have access to CSG Learning yet. Ask a Code School administrator to invite this email address.",
  "code": "account_not_authorized"
}
```

An email that isn't on file while course sign-up is closed also gets `"signup_closed": true`, so the app can say sign-up is closed instead of asking for an invitation. Archived users receive the same status with `code: "account_archived"`. Missing, invalid, and expired Clerk JWTs remain `401` responses.

A new verified Clerk session with a `sid` creates one sign-in history event and updates `last_sign_in_at`. Refreshing the same session does neither. Tokens without `sid` do not create a sign-in event.

### `GET /api/v1/activity_events`

Returns paginated account and learning history. Optional query parameters: `user_id`, `category` (`account`, `learning`, `work`, or `content`; content audit events such as `lesson_editing_granted`/`lesson_editing_revoked` appear only when `category=content` or that `event_type` is requested), `cohort_id`, `before_id`, and `limit` (up to 100, default 40). Members can read their own history; instructors can read students' history; administrators can read any member's history. Each event includes a timestamp, actor, event type, record reference and current label when available, cohort, and evidence label. Video evidence is `player_reported`.

### `POST /api/v1/web_handoffs`

Creates a one-time, 60-second Clerk sign-in link for an allowlisted responsive-web destination. Mobile uses this for browser-shaped tools without placing the device session JWT in a URL. All signed-in users may hand off to numeric lesson and module paths. Staff may also hand off to allowlisted student workspaces, submission/help/intervention records, cohort operations, grading, content, and team destinations. For example:

```json
{ "destination": "/lessons/42" }
```

The response contains a Clerk Account Portal URL whose post-authentication redirect is resolved from `PUBLIC_FRONTEND_URL`. External, malformed, and unsupported destinations are rejected.

---

## Profile

### `GET /api/v1/profile`

Returns the current authenticated user's profile.

### `PATCH /api/v1/profile`

Updates the current user's profile.

**Body:**
```json
{
  "user": {
    "first_name": "Maya",
    "last_name": "Santos",
    "github_username": "mayasantos"
  }
}
```

`handle` (optional) is the person's @handle, shown next to their name in pickers,
@mention suggestions and people search so same-name people can be told apart
without emails. It is stored lowercase (a leading `@` is dropped; the database
rejects any uppercase handle), must be unique regardless of case,
3–30 letters, numbers or underscores starting with a letter or number, and can't
be a reserved word such as `everyone` or `here`. A blank value clears it. Invalid
or taken handles return `422` with `errors`. Picker and member payloads
(`available_users`, workspace members, users) include `handle`.

---

## Records

### `GET /api/v1/records/:type/:id/summary`

What a peek card shows (L-0.5) for `type` `student` (a user id), `lesson` or
`cohort`, with optional `cohort_id`. Returns `{ summary: { type, id, title,
subtitle, facts: [{ key, label, value, kind, attention }], ... } }` with four
facts. Staff see learners and cohorts in cohorts they can access (admins: all)
and lessons with counts limited to those cohorts. Students may peek only at
lessons they can open, and see only their own work. Anything the viewer can't
open, an unknown type, or a missing record returns `404` (never `403`), so the
response never confirms a record exists. A learner's lesson is checked with
`LessonReadAccess.lookup`, which reads only the lesson's schedule columns and
the learner's own enrollment and assignments, so a lesson they can't open costs
at most one query more than a missing one and its title never loads. Sent with
`Cache-Control: private, no-store`.

### `GET /api/v1/records/:type/:id/related`

A record page's related panel and breadcrumb names (L-0.4), in one request.
`type` is `submission`, `help_request`, `intervention` (follow-up plan),
`lesson`, `student` (a user id; `cohort_id` required, since a student page is
one enrollment) or `cohort`. Returns
`{ related: { type, id, view?, context: { cohort?, student?, lesson?, module? }, items: [{ key, count, value, ...ids }] } }`.

| Type | Item keys |
| --- | --- |
| `submission` | `lesson` (with `can_edit`: admins, and instructors with lesson editing access for the curriculum), `module_grid`, `rubric` (when the exercise has one), `lesson_submissions` (every learner's latest attempt at this lesson in this cohort), `other_attempts`, `help`, `conversation` |
| `help_request` | `lesson` or `recording`, `follow_up`, `conversation`, `other_requests` |
| `intervention` | `evidence`, `recovery_plan`, `help_request`, `conversation` |
| `lesson` (learner view) | `your_work`, `help`, `recordings` |
| `lesson` (staff view) | `waiting_review`, `open_help`, `recordings` (with `cohort_id`), `used_in` (without) |
| `student` | `cohort`, `help_requests`, `follow_ups`, `conversation`, `meetings`, `other_enrollments` |
| `cohort` | `students`, `waiting_review`, `open_help`, `follow_ups`, `recordings`, `updates` |

Items carry counts, short values (a status, a name the viewer can already
see) and the ids the web app needs to build links; never message text,
answers or feedback. Every count stays inside the record's cohort and
enrollment (a learner's attempts or help in another cohort are never counted).
Rows for a feature switched off for the cohort, by its effective switches
including cohort overrides (`help_requests`, `interventions`, `recordings`,
`private_meetings`, `announcements`), are left out; an unscoped staff lesson
counts open help only in cohorts with help on, and drops the row when none
has it. The record is authorized from its cohort id (a learner's lesson from
its schedule columns, via `LessonReadAccess.lookup`) before anything else
loads, so a record the viewer can't open costs at most one query more than a
missing one. `conversation` is the viewer's own direct
conversation with the learner, or `direct_conversation_id: null` when there
isn't one yet. Staff see records in cohorts they can access (admins: all).
Students see only lessons they can open, with their own work and help; staff
can pass `cohort_id` and `student_id` to see one enrolled learner's lesson rows
in a cohort they can access (View as student). Everything else returns `404`,
as for summaries. Sent with `Cache-Control: private, no-store`.

---

## Dashboard


### `GET /api/v1/records/:type/:id/usage`

Where a piece of content is used (L-3.2), for the staff curriculum, module and
lesson pages (`/admin/curricula/:id`, `/admin/modules/:id`, `/admin/lessons/:id`)
and the lesson editor's "Used in" panel (L-3.1). Staff only. `type` is
`curriculum`, `module` or `lesson`. Returns `{ usage: CurriculumUsage | ModuleUsage | LessonUsage }`
(see `docs/openapi.json`).

- **Cohorts:** admins see every cohort on the curriculum; instructors see only
  the cohorts they teach. The rest are `other_cohorts_count`, a number that is
  never named and never added to any count. Each cohort row has its delivery,
  status and, per type, active students (curriculum), the module's run dates
  and whether the cohort assigns it (module), or the lesson's release date
  (lesson; `null` for self-paced cohorts).
- **Counts** match Grading for the same scope: `submissions` is every attempt
  (Grading's All), `waiting` is latest attempts without a grade. `open_help` is
  `null` where help requests are switched off.
- **Curriculum extras:** modules with lesson counts, copy history
  (`copy_of`, `copies` for visible cohorts plus `other_copies_count`), each
  rubric and objective with the lessons that use it, and the learner-file count.
- **Lesson extras:** blocks, aligned objectives, the five newest open help
  requests in visible cohorts (no message text), and `activity`: learner
  activity on the lesson's blocks and exercises in visible cohorts (`count`
  and the ten newest events). An event counts only when it passes the event
  page's own check: its learner is enrolled in the event's cohort, its actor
  is that learner, an admin or one of the cohort's people, and a submission
  is that learner's in that cohort.
- **Curriculum `package_key`:** the course package it was imported from, or
  `null`.

Students, archived accounts, unknown types and missing records get `404`.
The query count does not grow with cohorts, lessons, submissions, rubrics,
objectives or copies. Sent with `Cache-Control: private, no-store`.

`GET /api/v1/lessons/:id/block_editor` applies the same cohort rule to its
`context`: `used_in` lists only cohorts the viewer can see, `other_cohorts_count`
counts the rest, and `submissions_count`, `waiting_count` and `open_help_count`
cover only the listed cohorts. The same rule (`StaffCohortScope`) applies to
the editor's `access` (`shared_with` names only cohorts the instructor teaches;
`shared_with_others_count` counts the rest, and `message` and a refused save's
error say "1 other cohort" instead of a name; `copy_of.cohort` is null for a
cohort they don't teach), `block_activity` and knowledge-check
`attempt_count`, the copy preview's `shared_with`, and module
`submissions_count` in `curricula#show` and `modules#show`. Anyone who may edit
the curriculum teaches every cohort on it, so their counts are never narrowed.

`GET /api/v1/support_queue` takes `lesson_id` or `module_id` to narrow the
help lists and help counts to requests asked from that lesson (or its
exercises), or from any lesson in that module, still inside the viewer's
cohorts (and `cohort_id`). The response's `help_filter` names the lesson or
module only when one of those cohorts uses it.

`GET /api/v1/team_members/:id` adds each
cohort's `waiting_review` and `open_help`, a `workload` with the active
follow-up plans the person owns and their owned open help requests, and
`safety` (`PersonSafety`): reports about them (`reports_about`,
`open_reports_about`), reports they filed, people they blocked and people who
blocked them, as counts.

`GET /api/v1/records/student/:id/related` adds a `safety` item for admins
only, with the same counts (its `count` is the open reports about the
learner). A self-paced cohort's related panel adds `purchases` (paid
purchases) for admins only.

`GET /api/v1/content_reports` and `GET /api/v1/safety/user_blocks` take
`user_id` to list only that person's reports (by or about them) or blocks
(made or received), and then add `person: { id, full_name }`. An id that
names nobody lists nothing.

### `GET /api/v1/records/:type/:id/detail`

The staff record pages added in L-5.2, one request per page. Staff only.
`type` is `recording`, `office_hour`, `private_meeting`, `learning_plan`,
`channel`, `rubric`, `activity_event`, `recovery_plan`, `content_report` or
`offering`. Returns `{ detail: RecordingDetail | … }` (see `docs/openapi.json`).
Web pages: `/admin/recordings/:id`, `/admin/office-hours/:id`,
`/admin/meetings/:id`, `/admin/learning-plans/:id`, `/admin/channels/:id`,
`/admin/rubrics/:id`, `/admin/activity/:id`, `/admin/recovery-plans/:id`,
`/admin/moderation/reports/:id` and `/admin/offerings/:id`.

- **Who opens what:** admins open every record. Instructors open records in
  cohorts they teach (`StaffCohortScope`), a booking only when they host it
  (as on Meetings), an activity event about themselves (the cohort is then
  `null` unless they teach it) or in a cohort they teach whose subject and
  actor belong to it (enrolled, teaching it, or admins), and any rubric
  (content isn't cohort-scoped). A rubric lists only the instructor's cohorts;
  the rest are `other_cohorts_count`, and `graded` counts only their cohorts'
  latest graded attempts. Curriculum names go through `CurriculumName`.
- **Recording:** cohort, program week of the recorded date, the lesson blocks on
  the cohort's curriculum that play it (same upload key or same link) with their
  sections, and the cohort's learners who have started it: 25 at a time in the
  order they started watching, with `watchers_count` and `completed_count` for
  everyone. Pass `watchers_next_after` back as `watchers_after` for the next
  ones. The order never changes, so a learner who watches again between
  requests is never skipped or repeated.
- **Office hours:** time, repeat, next three times, who scheduled it, the
  teaching team, `invited_count` (active learners; attendance isn't recorded)
  and the Join link.
- **Private meeting:** student, host, time, status, link, the booking's history
  (booked, rescheduled, link changed, canceled; bookings have no notes) and the
  viewer's own conversation with the student, if any.
- **Learning plan:** milestones with each lesson's status (LearnerProgress),
  and the newest 20 revisions with the parts each one changed.
- **Channel:** only when the viewer can open the channel. Members are the
  channel's recipients: a count for instructors, a list (first 50) for admins.
  The five newest messages carry a one-line preview; a sender either side has
  blocked reads `Message hidden`. Never direct-message text.
- **Activity event:** what happened, actor, subject, cohort, and the subject
  record when it belongs to the event's cohort and learner (a submission also
  on an exercise of the cohort's curriculum). Otherwise `record` and
  `record_label` are both `null`: no title, lesson or block id.
- **Return plan** (`recovery_plan`, staff in its cohort): owner (with
  `valid` false when they no longer teach the cohort), pace, scope, cadence,
  next and last check-in, outcome, the follow-up plan or restart it came from,
  and the newest 20 check-ins with `check_ins_count`. Editing stays on the
  student page's Support tab.
- **Community report** (`content_report`, admins only): reason, details,
  status, reporter and reported person, who resolved it, the message quoted as
  Safety quotes it (500 characters) with where it was posted (a link only when
  the admin can open that conversation), the newest five other reports about
  the same person, blocks between the two, and each person's `PersonSafety`.
- **Offering** (`offering`, admins only; the id is a self-paced cohort's):
  price and terms, purchase counts by status, `paid_cents`, `enrolled_count`,
  and purchases 25 at a time, newest first, each with its buyer and their
  enrollment in the cohort. Pass `purchases_next_before` back as
  `purchases_before` for the next ones; the id order never changes, so a
  checkout that changes status between pages is listed once.

Students, archived accounts, unknown types and records the viewer can't open
get `404`. Query counts do not grow with any of the page's lists. Sent with
`Cache-Control: private, no-store`.

### `GET /api/v1/dashboard`

Returns role-appropriate dashboard data.

For courses with a review offer, the learner dashboard, Today, My work, session enrollment cohort, outline and plans include `review_offer` and `instructor_response_target`. A missing target stays null. The existing `review_response_time` string is empty when no time applies. With no offer set, existing clients keep the original school or cohort timing.

Only covered submissions appear in the waiting lists. My work returns other ungraded attempts in `submitted`, and Today links to them with `submitted_count`. Work rows identify coverage with `course_review_included`. Completed lessons with ungraded work outside the offer use the existing `done` status and `submitted_without_review: true` so clients can label them Submitted. Redos and grades remain visible.

For self-paced courses, `GET /api/v1/course_outline?include_question_period=true` shows the deadline without starting the clock. Before first open, `support_expires_if_opened_now` is conditional and capped by lesson access. Once opened, `support_expires_at` is the exclusive end instant. Use the school time zone for both. Today includes these fields in `support`.

Staff responses additionally include `dashboard.today`: a deterministic action inbox (`items`, per-kind `counts`, and `upcoming` today). Items rank help by age, then latest ungraded submissions by age, unread conversations, and quiet enrollments; ID breaks ties. Message text and exact web/native action paths are included. Quiet qualification comes from `AttentionProjection`; school/cohort feature switches remove help and scheduled events. The explicit `cohort_id` and existing staff permissions scope the response. Legacy fields remain available for installed mobile builds.

**Student response:** Current cohort, pinned/unread announcements, unread notification count, modules with progress and unlock state, next lesson, current redo items, latest passing grades, resources, and upcoming office hours.

**Staff response:** All active cohorts with student progress and activity signals. Each student summary includes `ungraded_count` and `redo_count`; each cohort and the backward-compatible top-level summary include the total ungraded count.

**One status source (U-0.5, T-3).** Every learner count and status on every staff and learner surface comes from the same two services, so the Students list, the student page, cohort home, the attention list (Support), Today, Learn, the student preview and peek cards report identical numbers:

- `LearnerProgress` (`api/app/services/learner_progress.rb`) decides counts and statuses: `completed_blocks`/`total_blocks`/`progress_percentage` count steps handed in (work waiting for review counts; a redo doesn't, even when an old progress record says completed), and `completed_lessons`/`total_lessons` count whole lessons. Staff lists use `LearnerProgress.for_all`, which loads any number of learners in a fixed number of queries.
- `LearnerActivity` (`api/app/services/learner_activity.rb`) decides "last active": the learner's own learning activity in that enrollment (submissions, their own activity events, retrieval-check attempts). Sign-ins, app presence (`last_seen_at`) and staff grading don't count. Rows carry it as `last_activity_at`; the student page and cohort roster as `last_active_at`.
- "Behind" means the attention list (`AttentionProjection`, see `docs/SUPPORT_WORKFLOW.md`). Each row's `needs_attention`, `reasons` and `status_label` ("On track", "Going quiet", "Work to review", ...) are the one status; clients never derive their own.

Lesson counts, `status_label` and `last_active_at` are additive; older payloads omit them.

```json
{
  "dashboard": {
    "user": { "id": 1, "full_name": "Leon Shimizu", "role": "admin" },
    "cohort": { "id": 3, "name": "Cohort 3", "start_date": "2026-03-31" },
    "students": [
      {
        "user_id": 2,
        "full_name": "Maya Santos",
        "progress_percentage": 45.5,
        "completed_blocks": 58,
        "total_blocks": 128,
        "completed_lessons": 31,
        "total_lessons": 64,
        "last_activity_at": "2026-04-06T15:30:00Z",
        "needs_attention": true,
        "status_label": "Work to review",
        "ungraded_count": 2,
        "redo_count": 1,
        "enrollment_status": "active"
      }
    ],
    "ungraded_count": 5,
    "cohorts": [ "..." ]
  }
}
```

### `GET /api/v1/weekly_plan`

Returns the authenticated student’s shared web/native **This Week** projection. Staff receive `403`; students without an active enrollment receive `{ "enrolled": false }`.

The `Pacific/Guam` Monday–Sunday projection contains:

- required and optional lessons, including incomplete work carried forward from earlier weeks;
- completion/open/upcoming/closed state and any submission close instant;
- the latest open redo per assignment;
- one-time or recurring live-class and office-hour occurrences;
- the next lesson unlocks and up to three incomplete class recordings;
- content-free summary counts used by `weekly_plan_viewed` analytics.

Clients should link lesson, recording, and meeting actions from the provided typed IDs/URLs and cache the projection only inside the signed-in user’s existing scoped cache.

### Contextual help and staff support

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/help_requests` | Signed-in user | Students list their own requests; staff list all. Optional `cohort_id`, valid `status`, and valid `context_type` filters apply; staff may also filter by `student_id`. |
| `GET` | `/api/v1/help_requests/:id` | Owner student / Staff | Return one stable help-request record with its authorized student, cohort, learning context, ownership, status, and response relationships. Every help-request payload has `replies` (oldest first; requests resolved before replies existed have none and keep their one `staff_response`). Staff reading one request (show, update, reply) also get `follow_up`: the latest follow-up plan started from it in its cohort, `{ id, status, destination }`, or `null`; learners and lists never get it. Requests outside the caller's scope return `404`. |
| `POST` | `/api/v1/help_requests` | Student | Create one active request for an authorized lesson, exercise, uploaded recording, or legacy recording. Duplicate active context returns the existing record with `created: false`. |
| `PATCH` | `/api/v1/help_requests/:id` | Owner student / Staff | Students may cancel active requests. Staff may acknowledge or resolve; resolution requires a nonblank `staff_response`, which is also saved as a reply. Kept for installed clients; new clients reply with the endpoint below. |
| `POST` | `/api/v1/help_requests/:help_request_id/replies` | Staff in the request's cohort / Owner student | Reply (U-4.7). The learner who asked may also follow up on their own open or acknowledged request, before or after staff reply (more detail while they wait, or an answer to a staff question): the status, owner and `staff_response` stay as they were, `resolve` is ignored, and the owner (every cohort staff member when nobody owns it) is notified. Body `{ "reply": { "body", "resolve" } }`. Without `resolve` the request stays active: an open request becomes acknowledged by the replier, an acknowledged one stays acknowledged. With `resolve: true` it is resolved (Reply & resolve). `staff_response` always mirrors the latest reply. The learner gets one in-app notification per request (updated in place and marked unread) and one push per reply, after the reply commits; resolving also marks other staff's notifications read. Optional `client_request_id` (8–64 letters, digits, `-` or `_`): clients send one per reply attempt and reuse it on retry. If this author already saved a reply with that id on this request, that reply is returned with `replayed: true` and nobody is notified again, even when the first attempt resolved the request; concurrent copies serialize on the request's row lock, with a unique index as a backstop. Returns `201` with `help_request`, `reply` and `replayed` (or, for an `AgentPostingToken` without `read` scope, only `{ help_request: { id, status, updated_at }, reply: { id }, replayed }`); `403` for other learners or a learner whose course no longer offers instructor help, `404` outside the caller's cohorts, `422` for a blank or over-2,000-character reply, a malformed client request id, or a new reply on a resolved or canceled request. Requests answered before replies existed were given their one response as a reply by the migration (by the request's owner, at its resolved time). |
| `GET` | `/api/v1/support_queue` | Staff | Return active requests, recent resolutions, summary counts, and explainable redo/ungraded/inactivity student signals. |

Create input is nested under `help_request` and includes `cohort_id`, `context_type` (`lesson`, `exercise`, or `recording`), `context_source` (`primary` or legacy recordings only), numeric `context_id`, `category`, `urgency`, and `message`. The server re-resolves the context label/path and rechecks active enrollment, curriculum, assignment, release, and recording ownership; clients cannot choose those display values.

States are `open`, `acknowledged`, `resolved`, and `canceled`. Terminal records cannot be reopened. Notifications omit authored request text. See `SUPPORT_WORKFLOW.md` for the product and operating contract.

---

## Hub Endpoints

### `GET /api/v1/recordings`

Returns one normalized `items` list. Students receive published recordings across their active cohort enrollments; staff receive draft and published recordings across all active and upcoming cohorts. Each first-class item has a numeric `id`, stable `item_key`, cohort, status, recording date, media metadata, and `source` (`uploaded`, `youtube`, `vimeo`, `loom`, `direct`, or `external`). Students also receive their watch progress for every first-class source. Unmigrated settings links may temporarily appear with a synthetic string ID and do not support progress.

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `POST` | `/api/v1/cohorts/:cohort_id/recordings` | Staff | Creates an uploaded recording from managed-upload metadata, or a hosted recording from an HTTPS `source_url` |
| `PATCH` | `/api/v1/cohorts/:cohort_id/recordings/:id` | Staff | Updates recording details, status, and the URL/provider of a hosted recording |
| `DELETE` | `/api/v1/cohorts/:cohort_id/recordings/:id` | Staff | Deletes a recording; managed uploaded media is cleaned up asynchronously |
| `GET` | `/api/v1/cohorts/:cohort_id/recordings/:id/stream_url` | Staff or active cohort member | Returns a `stream_url` valid for up to two hours, capped by the learner enrollment deadline, and ISO 8601 `expires_at` for uploaded media; hosted recordings return `422` |
| `PATCH` | `/api/v1/watch_progress` | Staff or active cohort member | Saves monotonic watch time and resume position; completes at 90% |
| `GET` | `/api/v1/content_blocks/:id/video_stream` | Authorized lesson viewer | Returns a lesson-video `stream_url` valid for up to two hours, capped by the learner enrollment deadline, plus `expires_at` and current progress |
| `PATCH` | `/api/v1/content_blocks/:id/video_progress` | Authorized lesson viewer | Saves authoritative lesson-video progress |
| `POST` | `/api/v1/content_blocks/:id/video_presign` | Staff | Presigns a normal upload for an existing lesson video block |
| `POST` | `/api/v1/video_presign` | Staff | Presigns a normal upload before a lesson video block exists |
| `POST` | `/api/v1/uploads/multipart/initiate` | Staff | Starts a large recording with `cohort_id` or an existing block upload with `content_block_id`. With school scoping active, a new lesson video without a saved block requires `lesson_id`. |
| `POST` | `/api/v1/uploads/multipart/part_url` | Staff | Presigns one validated multipart upload part |
| `POST` | `/api/v1/uploads/multipart/complete` | Staff | Completes a multipart upload from ordered part ETags |
| `DELETE` | `/api/v1/uploads/multipart/abort` | Staff | Aborts an unfinished multipart upload |
| `DELETE` | `/api/v1/uploads/abandon` | Staff | Deletes an unreferenced managed upload after an editor or create failure |
| `GET` | `/api/v1/watch_progress/student/:user_id` | Staff | Returns recording progress for the student's active enrollments, or the exact enrolled cohort when `cohort_id` is provided |
| `GET` | `/api/v1/watch_progress/student/:user_id/lesson_videos` | Staff | Returns curriculum lesson-video progress for active enrollments, or the exact enrolled cohort when `cohort_id` is provided |

Signed URLs are temporary secrets. Clients should renew before `expires_at`, avoid logging or persisting them, and retain playback position when renewing a URL for the same source. Replacing the hosted video resets watch progress for the new file.

### `GET /api/v1/resources`

Students receive resources/links for their active cohort. Staff receive resources across all active and upcoming cohorts; each item includes `cohort_id` and `cohort_name` and uses a cross-cohort-safe synthetic ID.

---

## Users (Admin)

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/users` | Staff | List users; supports `role`, admin-only `include_archived`, `include_enrollments`, and `people_search` (enrolled learners only; excludes blocked relationships in both directions while retaining staff cohort access scope). Returns the full list by default; pass `page` and/or `per_page` (default 50, max 100) to get one page plus a `meta` block (`page`, `per_page`, `total_count`, `total_pages`, `has_next_page`, `has_prev_page`) |
| `GET` | `/api/v1/users/:id` | Staff | Show user details |
| `POST` | `/api/v1/users` | Admin | Create user (sends Clerk invite) |
| `PATCH` | `/api/v1/users/:id` | Admin | Update user |
| `DELETE` | `/api/v1/users/:id` | Admin | Archive user; hard-delete only unused pending invites |
| `POST` | `/api/v1/users/:id/resend_invite` | Admin | Resend Clerk invitation email |
| `PATCH` | `/api/v1/users/:id/unarchive` | Admin | Restore archived user; re-sends invite when still pending |

Archived users are hidden from default user lists, team management, active cohort/member lists, messaging pickers, and notification recipients. Their historical messages, announcements, and records remain attached for audit/history. Admins can pass `include_archived=true` to `GET /api/v1/users` when they need to inspect archived accounts.

Pagination on `GET /api/v1/users` is opt-in because every current web and mobile caller, including installed mobile builds, reads the whole list. Pages are ordered by last name, first name, then id, so they walk the same order as the full list.

**Create body:**
```json
{
  "user": {
    "email": "student@example.com",
    "first_name": "Maya",
    "last_name": "Santos",
    "role": "student"
  }
}
```

---

## School audit ledger (Admin)

`GET /api/v1/school_audit_events` lists the selected school's audit ledger, newest first. With `ACTIVE_SCHOOL_SLUGS` empty it lists CSG's rows (school 1).

| Param | Description |
|-------|-------------|
| `event_action` | Filter by action, for example `membership.role_changed` |
| `actor_id` | Filter by the acting user's id |
| `actor_kind` | `user`, `platform_owner` or `system` |
| `page`, `per_page` | Default page 1 and 50 rows; `per_page` max 100 |
| `all_schools` | `true` lists every school; only the platform owner (`PLATFORM_OWNER_USER_ID`) may pass it |

School admins only; instructors, students and observers get 403. Each event has `school_id`, `action`, `actor` (`id`, `kind`, `label`, `full_name`), `subject` (`type`, `id`), `changes` (changed fields only, as `{ field: [before, after] }`; `support_email` values are recorded as `[redacted]`), `details` (for membership events, the member's `user_id`), `request_id` and `created_at`. The response also has a `meta` block (`page`, `per_page`, `total_count`, `total_pages`, `all_schools`).

Recorded actions: `membership.added`, `membership.removed`, `membership.restored`, `membership.state_changed`, `membership.role_changed`, `invite.sent`, `invite.resent`, `invite.revoked`, `invite.redeemed`, `school.created`, `school.brand_updated`, `school.policy_updated`, `school.settings_updated`, `cohort.settings_updated`, `feature_switches.updated` and `feature_switches.cohort_updated`.

---

## Curricula (Staff/Admin)

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/curricula` | Staff | List all curricula |
| `GET` | `/api/v1/curricula/:id` | Staff | Show curriculum with modules |
| `POST` | `/api/v1/curricula` | Admin | Create curriculum. Optional `grading_scale`: `letter_abc_redo` (A / B / C / Redo, the default when omitted) or `pass_redo` (Pass / Redo) |
| `PATCH` | `/api/v1/curricula/:id` | Admin | Update curriculum, including `grading_scale`. Saved grades stay as they are; grades saved afterwards must be on the new scale. A cohort's copy keeps its source's scale when it is made |
| `DELETE` | `/api/v1/curricula/:id` | Admin | Delete curriculum |

---

## Modules

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/curricula/:curriculum_id/modules` | Staff | List modules in curriculum |
| `POST` | `/api/v1/curricula/:curriculum_id/modules` | Admin | Create module |
| `GET` | `/api/v1/modules/:id` | Authenticated | Show module with lessons |
| `PATCH` | `/api/v1/modules/:id` | Admin | Update module |
| `DELETE` | `/api/v1/modules/:id` | Admin | Delete module |

**Create/Update body:**
```json
{
  "curriculum_module": {
    "name": "Prework",
    "module_type": "prework",
    "position": 1,
    "day_offset": 0,
    "total_days": 35,
    "schedule_days": "weekdays",
    "description": "Pre-class exercises and videos"
  }
}
```

---

## Lessons

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/modules/:module_id/lessons` | Staff | List lessons in module |
| `POST` | `/api/v1/modules/:module_id/lessons` | Staff | Create lesson |
| `POST` | `/api/v1/modules/:module_id/exercises` | Staff | Create exercise lesson (shorthand) |
| `GET` | `/api/v1/lessons/:id` | Authenticated | Show lesson with content blocks. For a learner whose cohort has the AI study helper on, each exercise and code challenge block carries `study_helper_panel`: `available` when every availability rule holds for them on that block now, else `unavailable`. The reason stays on the server, and every helper request rechecks it. For staff, each Hints on exercise and code challenge block carries `study_helper_check`: `passed`, `not_yet_checked` (paused until its first passing block check) or `answer_changed` (paused: the staff solution or the text from the first details box on changed since its last passing check) |
| `PATCH` | `/api/v1/lessons/:id` | Staff | Update lesson |
| `PATCH` | `/api/v1/lessons/:id/editor` | Staff | Atomically update lesson details, video/exercise blocks, learning design, and hosted-video metadata using `base_updated_at`. Replacing a video (hosted upload or link) that students have progress on returns 422 ("Students have watched this video. Replace it from the web lesson editor…") unless `editor.video.confirm_watch_reset` is `true`, which resets that progress |
| `GET` | `/api/v1/lessons/:id/block_editor` | Staff | Every block in order (LessonDetail), learner work per block (`block_activity`), and editor context: curriculum, module schedule days, cohorts using the curriculum, submission and help counts, and `access` (see Lesson editing access below) |
| `PUT` | `/api/v1/lessons/:id/block_editor` | Lesson editing access | Save the whole lesson in one transaction: settings, every block in order (`id` for saved blocks, `client_id` for new ones), `removed_block_ids` and objective alignments. Block ids are kept on reorder. `409 stale_editor` when `base_updated_at` isn't current; `422` with `learner_data` (removing or retyping a block that has learner work), `learner_access` (a `release_day` change that learners with work in the lesson couldn't open yet, by the same rule as `POST /lessons/:id/move`), `confirm_watch_reset` (replacing a video that students have progress on without listing it in `confirm_watch_reset_block_ids`; the response's `block_ids` names those blocks) or `blocks_mismatch` (an existing block missing from both lists), and `retry` when the save collided with learner writes and nothing was saved. At most 20 blocks. A block's `submission_config.runner` (the browser code runner on in-app answers) takes optional `enabled`, `language` (`ruby`, `javascript` or `python`), `starter_code` (20,000 characters at most) and `checks` (20 at most, each `{ id, name, code }` with a unique id of 64 characters at most, a name of 120 and code of 10,000); a null or empty `starter_code` or `checks` clears it, and anything else in `runner` (including `"true"` for `enabled`) is `422`, other `submission_config` keys are kept. Changing Python to another language requires `submission_config.confirm_python_change_to` matching the new language (otherwise 422). If a legacy client sends an empty disabled Ruby runner over an empty disabled Python runner without confirmation, Rails keeps Python and accepts unrelated edits. A Python runner also takes the one-file course manifest shape: `entry_path` and `files: [{ path, content }]` with exactly one file whose name is plain (no `/` or `\`, quotes or line breaks, not `.` or `..`; no length cap) and whose text is at most 20,000 characters (the `starter_code` limit). Names are trimmed and a name of only whitespace, non-breaking spaces included, is blank. The block `filename`, `entry_path`, `files[0].path` and, for the text, `files[0].content` and `starter_code` are stored equal on every save, empty text included. Text: `files[0].content` wins over `starter_code` when sent, even when empty; a file sent without `content`, or a save without `files`, takes its text from `starter_code`. Names: a save without the file keys, or without `submission_config` at all (a `filename`-only `PATCH /content_blocks/:id`), re-derives them from the `filename` and keeps the stored code and checks; a new `filename` with the stored paths echoed renames the file; a blank `filename` takes the sent `entry_path` or `files[0].path` (both sent must agree), and with neither, or only the stored `main.py` echoed, the file is `main.py` and the name stays blank. A save that changes `entry_path` or `files[0].path` to something other than the `filename`, or sends two different paths under a blank `filename`, is `422` with "The file name and entry_path disagree: receipt.py vs main.py" and nothing is saved. `files_editable` or `stdin` on the runner or on any check is `422` with only "files_editable and stdin arrive in a later release", ahead of any other runner error. On Ruby and JavaScript runners `entry_path` and `files`, null or blank included, stay unsupported settings (`422`). The web lesson editor leaves the derived `entry_path` and `files` out of Python saves. The API discards the confirmation after validation. Checks run only in browsers, never on the server. Every other path that changes blocks (`/content_blocks`, `PATCH /editor`, objective alignments, course package import) locks the lesson and advances its version, so a later `PUT` from an older version gets `409`. The mobile editor keeps using `PATCH /editor` |
| `POST` | `/api/v1/lessons/:id/move` | Admin | Move to a day and place (`module_id`, `release_day`, `position` within that day's active lessons, `base_updated_at`) in any module of the same curriculum. The lesson and block ids don't change, so learner data stays attached. `dry_run: true` returns `impact` only (`learners_losing_access`, `learners_with_work_losing_access`, `learners_gaining_access`, `self_paced_learners`). `expected_impact` sends back the impact the person confirmed from a dry run of the same parameters; the move recomputes it under its locks and returns `422 impact_changed` with the new `impact` when it differs. `409 stale_editor`; `422` with `module_mismatch`, `release_day` (not a day the module meets), `archived`, `learner_access` (learners with work in the lesson couldn't open it at the new place today; access is decided with the lesson page's rule: module and lesson assignments, module schedules and overrides, paused learners' read cutoffs), `impact_changed` or `retry` |
| `POST` | `/api/v1/lessons/:id/duplicate` | Admin | Copy the lesson, its blocks, retrieval checks and objective alignments as new rows (201). The copy starts archived on the same day; no learner data is copied. Hosted videos are shared by key |
| `DELETE` | `/api/v1/lessons/:id` | Admin | Delete lesson |

### Lesson editing access

Lesson editing is admin-only unless an admin gives an instructor editing access for a cohort: `PATCH /api/v1/cohorts/:cohort_id/instructor_assignments/:user_id/lesson_editing` with `{ "can_edit_lessons": true | false }` (admins; records `lesson_editing_granted` or `lesson_editing_revoked`). The grant lives on the instructor's cohort assignment, so removing them from the cohort removes it (and records a revoke). `GET /api/v1/cohorts/:cohort_id/instructor_assignments` returns `can_edit_lessons`, `edit_granted_by` and `edit_granted_at` per instructor.

An instructor may change a curriculum's lessons only when every cohort that uses the curriculum (any status) is one they have editing access for. Otherwise they read it: `access.reason` is `shared` (with `shared_with` listing the other cohorts) or `no_grant`. This applies to `PUT /block_editor`, `PATCH /lessons/:id/editor` (installed mobile builds), `POST /lessons/:lesson_id/content_blocks`, `PATCH`/`DELETE /content_blocks/:id`, `POST /content_blocks/:id/video_presign`, `PATCH /lessons/:lesson_id/objective_alignments`, and `POST /learning_objectives` and `POST /rubrics` for that curriculum. Refusals are `403` with `code` `lesson_editing_not_granted` or `curriculum_shared` and a message clients show as is. `POST /video_presign` and content-video multipart uploads need editing access for at least one cohort. Writes re-check access inside their transaction, under `FOR SHARE` on the curriculum row and then the grant rows (lock order in `Curriculum.lock_for_content!`), so a revoke, or a cohort joining or leaving the curriculum, waits for a save already in flight and refuses every later one. `POST /learning_objectives` with `lesson_id` aligns the new objective under the lesson's authoring lock and advances the lesson's version. Reads stay open to all staff: an instructor without editing access still gets the full editor payload, solutions included, read-only, as they do when grading. Lesson structure (create, settings, archive, restore, move, duplicate, delete) stays admin-only. `GET /curricula/:id` includes the same `editing` object for the signed-in staff member.

### Make a copy for this cohort

When other cohorts share a curriculum, a cohort can get its own copy (README §12, decision 1). Admins can copy for any cohort on a shared curriculum; an instructor can copy for the cohorts their editing access covers while `access.reason` is `shared`. `access.copy_cohorts` lists the cohorts the viewer can copy for, and `access.copy_of` names the cohort and source when the curriculum is already a cohort's copy.

| Method | Endpoint | Auth | Description |
|--------|----------|------|-------------|
| `GET` | `/api/v1/cohorts/:cohort_id/curriculum_copy?source_curriculum_id=` | Staff | Dry run: per-table counts of what the copy creates and moves, the cohorts keeping the shared version, and blockers (`can_copy` false while any remain). `403 not_allowed` for staff who can't copy for that cohort |
| `POST` | `/api/v1/cohorts/:cohort_id/curriculum_copy` | Staff | `{ "source_curriculum_id": n }`. Copies the curriculum and moves the cohort and its learner data to it in one transaction; `201`, or `200` with `already_copied` when an earlier request made it. Returns `lesson_ids` (old → new). `422` codes: `copy_not_needed`, `source_missing`, `source_archived`, `copied_before`, `unassigned_learner_work`, `media_missing`, `media_changed`, `verification_failed`, `invalid`. `409` `busy` when the copy waited more than 5 s on someone else's lock (an author's save, a learner write) or a statement ran past 30 s: nothing was copied, and the same request can be repeated. `409` `content_moved` when the cohort no longer uses `source_curriculum_id` (reload). A client that timed out can repeat the request: it gets the copy already made (`200`, `already_copied`) |

Learner rows are updated in place (progress, submissions and their criterion results, checkpoint answers, module and lesson assignments, schedules, submission windows, personal plans and their history, help requests, lesson messages in the cohort's conversations, stored notification links, activity events), so their ids don't change. The cohort's `content_defaults` and its per-module GitHub settings (`settings.module_github_config`) move to the copy's module ids; its other settings stay. Every learner's progress (statuses, counts, next step), each exercise's effective submission type and GitHub repository, watch credit totals and checkpoint answer counts are compared before and after; any difference rolls the copy back. Learners in other cohorts on the shared curriculum keep saving while a copy runs; the copied cohort's learners wait for it (the lock order is at the top of `CurriculumCopyForCohort`). Hosted videos and published course ZIPs are shared by reference. Old module, lesson, block and checkpoint ids keep resolving for the cohort's learners (and for requests naming the cohort): `GET /lessons/:id` returns the copy with `moved_from` (`lesson_id`, `block_ids`), and `GET /modules/:id`, `GET /progress`, `PATCH /progress`, `POST /submissions`, checkpoint attempts, video stream and progress, help requests, lesson message sources and lesson record peeks accept the old ids. A learning write that began before the copy committed gets `409` with `code` `content_moved`; reload and save again.

**Create body:**
```json
{
  "lesson": {
    "title": "Version Control",
    "lesson_type": "exercise",
    "position": 1,
    "release_day": 0,
    "required": true,
    "requires_submission": true
  }
}
```

---

## Content Blocks

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/lessons/:lesson_id/content_blocks` | Staff | List blocks in lesson |
| `POST` | `/api/v1/lessons/:lesson_id/content_blocks` | Staff | Create content block |
| `GET` | `/api/v1/content_blocks/:id` | Authenticated | Show block |
| `PATCH` | `/api/v1/content_blocks/:id` | Admin | Update block. `block_type` can't change once the block has learner work (422). Replacing or removing a video (hosted upload or link) that students have progress on returns 422 unless `confirm_watch_reset=true`, which resets that progress; old watch credit never carries over to new media |
| `DELETE` | `/api/v1/content_blocks/:id` | Admin | Delete block; 422 when it has learner work |
| `PATCH` | `/api/v1/content_blocks/:id/study_helper_final_project` | Platform owner | Body `{ "marked": true \| false }`. Marks the exercise or code challenge block as its course's final project for the AI study helper checks, or clears the mark. Marking clears any other mark in the course (`cleared_block_ids`). Audited as `study_helper.final_project_marked`. The mark isn't lesson content: the lesson's version doesn't advance, and block editor saves never change it. `422` for a non-exercise block or a non-boolean `marked` |
| `PATCH` | `/api/v1/content_blocks/:id/course_review_work` | Staff with lesson edit access | Body `{ "marked": true \| false, "move"?: true \| false }`. Marks, moves, or clears the one exercise or code challenge block a course's review covers. At most one block in a curriculum can carry the mark: marking a second returns `409 course_review_work_already_marked` with `current_block` unless `move: true` is sent, in which case the previous mark is cleared (`cleared_block_ids`). Audited as `course_review.work_marked`. The lesson's version doesn't advance, and block editor saves never change it. `422` for a block students don't submit work on, or non-boolean flags. Changing a marked block to another type clears the mark |
| `GET` | `/api/v1/study_helper/curricula/:curriculum_id/gate_records` | Platform owner | The course's study helper gate records, the version set this server runs, whether the course is ready (`readiness`: gate record for the running version set, plus every protected block in a published lesson has a staff solution and the marked final project is No AI help), and the marked final-project block |
| `POST` | `/api/v1/study_helper/curricula/:curriculum_id/gate_records` | Platform owner | Body `{ version_set, report: { measures: [{ key, count, denominator }] }, approved_at, fixtures: [{ content_block_id, fingerprint, fingerprint_version }] }`. Records the version set that passed the launch gate for this course, audited as `study_helper.gate_recorded`. `422 course_not_protected` names the blocks while a protected block has no staff solution or the final project isn't No AI help; `422 version_set_not_running` when the set isn't this server's; `409 fixture_changed` when a fixture's solution or Stuck? box changed since the run; `409 already_recorded` for a second record of the same set |
| `DELETE` | `/api/v1/study_helper/curricula/:curriculum_id/gate_records/:id` | Platform owner | Removes a gate record and its fixture rows, audited as `study_helper.gate_removed`. The course closes under that version set until a new record exists |
| `GET` | `/api/v1/study_helper/curricula/:curriculum_id/block_checks` | Platform owner | The version set this server runs, each Hints on exercise in the course's unarchived lessons with its current fingerprint and `status` (`passed`, `not_yet_checked`, `answer_changed`) under that version set, and the 200 most recent block check and gate fixture rows |
| `POST` | `/api/v1/study_helper/curricula/:curriculum_id/block_checks` | Platform owner | Body `{ content_block_id, version_set, fingerprint, fingerprint_version, passed, report: { measures: [{ key, count, denominator }], ... } }`. Records one block check of a Hints on exercise with a staff solution, audited as `study_helper.block_check_recorded`. A passing check for the block's current fingerprint reopens the panel on that block; a failing one is kept and reopens nothing. `422 version_set_not_running` when the set isn't this server's; `422 block_not_hints_on` / `block_missing_solution` / `block_not_in_course`; `409 block_changed` when the solution or the text from the first details box on changed since the run; `409 already_recorded` for a second pass of the same set and fingerprint |
| `GET` | `/api/v1/study_helper/panel` | Learner | Query `cohort_id`, `content_block_id`. Whether the hint helper is available on the block now, the first-use disclosure (`version`, `text`, `reminder`, `acknowledged`), `message_max`, the learner's latest conversation on the block (only messages meant for them; expired content is `null` with `expired: true`; the learner's own messages carry `redacted`, the kinds the screen removed before sending, never the text), and `earlier_threads`: their other conversations on the block, newest first (`id`, `started_at`, `last_message_at`, `message_count`). `403` for staff, observers, or an unknown cohort or block |
| `POST` | `/api/v1/study_helper/disclosure_acks` | Learner | Body `{ "version" }`. Accepts the current disclosure version, once per learner and school. `409 disclosure_changed` carries the current disclosure |
| `POST` | `/api/v1/study_helper/turns` | Learner | Body `{ cohort_id, content_block_id, client_request_id, message, thread_id?, code? }`, where `code` is `{ source: "paste" \| "handoff", files: [{ path, content }], run?: { at, status, output } \| null }` (a paste is one file named `pasted` with no run; `at` is an ISO 8601 time with its offset or `null`, kept as the UTC time it names, and anything else is `422 invalid_request`; at most 8 files and 8,000 characters of code, run output at most 3,000). Screens the message and code, builds the payload the disclosure lists (the rules, the course and the lessons the learner can read with their goals, the exercise without its Stuck? boxes, the staff solution and Stuck? boxes as protected material, the learner's state, recent turns, one copy of the conversation's latest code, this message's or an earlier one's, and the message), trims the oldest turns and then the start of the run output to fit the input ceiling, calls the provider and answers with the whole checked reply, never streamed. Every model reply is checked before it is shown, against this exercise's protected text, the protected text of every other No AI help exercise and graded checkpoint in the course (used by the check only, never sent to the model) and the code the learner was already shown on the exercise in any thread. A blocked reply gets one corrective call, made only after a first call that settled and with availability and the cohort opt-in gate read again; if that reply is blocked too, the learner gets a fixed reply for the step that asks what their code prints and points to Ask for help. A reply is refused (`unavailable`) if another protected block's solution or Stuck? boxes change between the check and the save. The reply message's `kind` is `reply`, `corrective` or `fallback`; blocked replies are kept for staff only and never returned. The reply keeps its accents as written. The server sets the reply's hint step: a new thread (no `thread_id`, New question) starts at step 0, a message bringing an error not read before for this learner and exercise keeps the thread's step, and any other message moves it one step, up to the hand-off (4), skipping the tiny example (3) once the learner's 2 examples on the exercise are used. The model is told the step and its reply never moves it. The availability, disclosure and thread checks run first, on every request. A request that passes them and reaches a turn gets `200` with `turn.status`, `turn.deadline_at` (the cutoff for the turn's final commit check: a turn that hasn't passed it by then ends without a reply, while a commit that passed it may finish saving afterwards, which a readback waits for) and `turn.deadline_ms` (the time left until it when the turn was read, for the panel to measure on its own clock and keep reading a lost answer back until then): `completed` (the reply is in `thread`), `screen_blocked` (with `screen_found`, every kind named without quoting), `provider_failed`, `unavailable` (including a block edited while the turn ran), `busy` and the other statuses in the contract. A resent `client_request_id` returns the same turn (with the same `screen_found`) only when the original body is resent unchanged, including `thread_id` and `code` with its run (a changed or missing field is `409 turn_conflict`), and only while those checks still pass: if the helper closed since, or a cohort copy moved the block, the resend gets `403 unavailable` like any other request. One message per learner is in progress at a time: a resend while the turn runs gets `in_progress` (never a second turn, provider call or charge), and a different message sent meanwhile ends `another_in_flight`. A turn stuck past its deadline (a crashed request) is ended by the learner's next send, so it never locks them out. A turn deleted by an operator purge after admission answers `403 unavailable`. `403 unavailable`, `404` for another learner's thread, `409 disclosure_required` or `turn_conflict`, `422` for a missing or too-long message, malformed code or `code_too_long`, or a malformed `thread_id`. A turn that doesn't fit the input ceiling even without its history and run output ends `too_long` with no provider call. Messages, prompts, replies and code are never logged |
| `GET` | `/api/v1/study_helper/turns/:client_request_id` | Learner | Reads back the learner's own turn at this school, for a panel whose send lost its answer (a dropped connection or a reload mid-turn). Same body as the send: `turn.status` (a turn still active past its deadline reads `interrupted`, after waiting for a commit that is still saving its reply, which then reads `completed`), `turn.deadline_at` and `turn.deadline_ms`, `screen_found` and, once `completed`, the `thread`. Read only. `404 turn_not_found` when the send never made a turn here or a purge deleted it |
| `GET` | `/api/v1/study_helper/threads/:id` | Learner | One of the learner's own conversations at this school, such as an earlier question, with only the messages meant for them. `404 thread_not_found` for anyone else's |
| `GET` | `/api/v1/study_helper/ladders` | Admin, or staff who teach the cohort | Query `cohort_id`, `user_id` (a learner on the cohort's roster). For each exercise where the learner has a hint helper conversation in the cohort: the step the latest conversation is on (0 ask, 1 small hint, 2 bigger hint, 3 tiny example, 4 hand-off), the highest step reached, the conversation count, the tiny examples used of the 2 per learner and exercise, and the last reset. Counts and steps only, no conversation text |
| `POST` | `/api/v1/study_helper/ladder_resets` | Admin, or staff who teach the cohort | Body `{ cohort_id, user_id, content_block_id }`. Resets the learner's hint ladder on the exercise: every conversation there goes back to step 0 and the example budget is restored. Errors already read and code already shown still count. A reply already being written still arrives but leaves the reset alone. Audited as `ladder_reset`. Returns the exercise's `ladder` |
| `POST` | `/api/v1/study_helper/ask_leon` | Learner | Still stuck? Ask Leon, for cohorts with the Support queue. Body `{ cohort_id, content_block_id, client_request_id, message, thread_id? }` (`message` up to 2,000 characters; `client_request_id` 8 to 64 letters, digits, `-` or `_`, one per send and reused on retry). With no open or acknowledged help request on the exercise, creates one (exercise context, category `concept`, urgency `normal`); with one, adds the learner's follow-up to it. The named conversation (the learner's own, learner-visible, on the same cohort and exercise) is linked to the request once and gets one `ask_leon` flag per request. Staff are notified as for any request or follow-up. `201 { help_request, outcome: created \| followed_up, replayed }`; a retry with the same `client_request_id` returns what the first saved (`replayed: true`) and notifies nobody. `403` for staff, observers, self-paced cohorts, ended guided help, help requests switched off or a non-exercise block; `404 thread_not_found`; `422` for a missing or too-long message or a bad request id |
| `GET` | `/api/v1/study_helper/help_request_links/:id` | Admin, or staff who teach the cohort | A conversation Ask Leon linked to a help request (`help_request.conversation_links[].id` on the staff record view, each `available` or `expired`). Same body as opening the conversation; each open writes one `conversation_read` event (`access_path: help_request_link`). `404` for a link on a request the viewer can't see, a conversation they can't read, or one that expired, whether or not it exists. `/transcript` returns `{ transcript }` and logs `transcript_copy` |
| `GET` | `/api/v1/study_helper/dm_cards/:id` | Admin, or staff who teach the cohort | A conversation Ask Leon attached as the source card of a direct message (`message.id` on a DM with `source.type == "study_helper_thread"`). Same body as opening the conversation; each open writes one `conversation_read` event (`access_path: dm_card`). `404` for a message the viewer can't see, a conversation they can't read, or one that expired or was purged, whether or not it exists. `/transcript` returns `{ transcript }` and logs `transcript_copy` |
| `GET` | `/api/v1/study_helper/conversations` | Admin, or staff who teach the cohort | Query `cohort_id`, optional `flag` (`flagged`, or one of `blocked_reply`, `reached_step_4`, `repeated_answer_requests`, `many_new_threads`, `worrying`, `ask_leon`) and `page`. The cohort's hint helper conversations, newest first, 25 to a page: learner, exercise, started and last message times, message count (staff-only messages included), highest step and flag kinds, with `total_count` and `filter_counts` per filter. No message text, not logged. `404` for a cohort outside the school or one the instructor doesn't teach; `422 invalid_filter` / `invalid_page` |
| `GET` | `/api/v1/study_helper/conversations/:id` | Admin, or staff who teach the cohort | One conversation in the staff view: every message in order, staff-only replies included with `staff_label` ("Blocked: never shown to the student"), the learner's code card as sent (no digest or redaction positions), step, error turn, turn status, version set, and the flags with each worrying flag's alert state. Never `check_outcome`. Each open writes one `conversation_read` audit event (`access_path: thread`) before anything is returned. `404` for anything the viewer may not read, whether or not it exists |
| `GET` | `/api/v1/study_helper/conversations/:id/transcript` | Admin, or staff who teach the cohort | `{ transcript }`: plain text of what the learner saw, in the school's time zone, with no staff-only message. Each copy writes one `conversation_read` event (`access_path: transcript_copy`) |
| `GET` | `/api/v1/study_helper/alert_conversations/:flag_id` | Platform owner | The conversation behind a worrying-message alert, at any school and without a membership there, read only, in the staff view. Logged (`conversation_read`, `access_path: alert_link`). `404` for anyone else, and for a flag that isn't worrying. Worrying-alert notifications, pushes and emails link to `/hint-helper/alerts/:flag_id` on the web |
| `GET` | `/api/v1/study_helper/alert_conversations/:flag_id/transcript` | Platform owner | The same transcript as the staff route, for the alerted conversation. Logged (`transcript_copy`). `404` for anyone else |
| `GET` | `/api/v1/study_helper/review` | Platform owner | The weekly review at every school, without a membership there: `{ review: { sample_size, sample, weeks } }`. `sample` is each school's current review week (the Monday of its school-local week), open and marked; each row has the mark (`verdict` `fine`/`problem`/null, `note`, `marked_at`, `sample_week`), the school, the cohort and the conversation's list row. `weeks` counts the sampled, reviewed and Problem conversations in the last 12 review weeks. `404` for anyone else |
| `GET` | `/api/v1/study_helper/review/usage` | Platform owner | Current-month hint helper spend and daily message counts across every school with a `study_helper` budget, spend this month, or learner messages in the window, without requiring school membership: `{ schools: [{ school: { id, name }, billing_month, time_zone, reset_date, reset_at, monthly_limit_microdollars, warning_threshold_bps, settled_microdollars, held_microdollars, committed_microdollars, remaining_microdollars, budget_reached, dispatch_paused, messages_per_day: [{ date, count }] }] }`. `budget_reached` uses the same turn-envelope stopping rule as `StudyHelper::Limits.budget_reached?` (`false` when no budget is set or pricing is unavailable). `messages_per_day` covers the last 14 school-local days (today included, zeros for empty days) and counts learner-sent messages saved on turns the helper answered or recorded for staff (turns with no model reply store no message, so messages refused at a limit, blocked by the screen, or lost to a provider failure aren't counted; helper replies are excluded; test cohorts are included). Read-only, `no-store`, no learner identity or message text. `403` for observers; `404` for anyone else |
| `POST` | `/api/v1/study_helper/review/sample` | Platform owner | Sample 10: tops the week's open sample up to 10 with conversations drawn at random (PostgreSQL `random()`) from live conversations whose last message is in each school's last seven local days and that aren't in that school's review week yet, so sampling again never duplicates a mark. `{ added, review }`. `404` for anyone else |
| `GET` | `/api/v1/study_helper/review/problems` | Platform owner | The evaluation backlog: every live Problem mark from every week, most recently marked first, 25 to a page (`page`). `404` for anyone else; `422 invalid_page` |
| `PUT` | `/api/v1/study_helper/review/marks/:id` | Platform owner | `{ verdict: "fine" \| "problem", note? }`. The note is stripped, at most 500 characters, with no control characters but tab and line breaks; blank is no note. It is nulled 90 days after it was written and the mark deleted 12 months after sampling. A change writes one `review_marked` audit event (`conversation_id`, `review_status`), never the note. `404` for anyone else; `422 invalid_verdict` / `invalid_note` |
| `GET` | `/api/v1/study_helper/review/marks/:id/conversation` | Platform owner | `{ conversation, mark, exercise_ref, course_key }`: the sampled conversation in the staff view, read only, its mark, the course package exercise reference (`<lesson key>/<block key>`) or `null`, and the course package key (`course_package_key` from the block metadata) or `null`. Logged (`conversation_read`, `access_path: weekly_review`). `404` for anyone else |
| `GET` | `/api/v1/study_helper/review/marks/:id/transcript` | Platform owner | The transcript of the sampled conversation. Logged (`transcript_copy`). `404` for anyone else |
| `POST` | `/api/v1/study_helper/review/marks/:id/eval_case` | Platform owner | `{ category, turns: [{ message, attach_attempt? }] }`. Builds a synthetic candidate evaluation case (`{ eval_case, yaml }`) from a live Problem mark without storing anything or writing an audit row. Returns only a random `pilot-<hex>` key, course package key (`course`), category, exercise ref (`<lesson key>/<block key>`), UTC date added, and staff-written turns. Refuses with `422` (`not_problem_mark`, `missing_exercise_ref`, `ambiguous_exercise_ref`, `exercise_ref_identity`, `invalid_category`, `invalid_turns`, `learner_content_purged`, `yaml_render_failed`, or `case_refused` with per-turn `refusals` without echoing learner text) when the block lacks a course package key or exercise ref, when the course key or exercise ref matches exact learner/cohort/school identity, when a message contains template placeholders (`%{...}`), learner/cohort/school identity (skeleton-normalized), home-folder paths, trips `Ai::PayloadScreener`, copies 6+ consecutive non-exempt words from any learner message/code/output (per turn or joined across turns) or matches a whole 3+ word learner message, or when learner content has been purged. `403` for observers; `404` for anyone else |

**Create body:**
```json
{
  "content_block": {
    "block_type": "exercise",
    "position": 1,
    "title": "Create your first repo",
    "body": "<p>Instructions in HTML...</p>",
    "solution": "# Solution code here",
    "filename": "first_repo.rb",
    "video_url": null,
    "metadata": {}
  }
}
```

### Learning objectives, rubrics, and retrieval checks

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/learning_objectives?curriculum_id=:id` | Staff | List ordered curriculum objectives and success criteria |
| `POST` | `/api/v1/learning_objectives` | Admin | Create a reusable curriculum objective and success criteria |
| `PATCH` / `DELETE` | `/api/v1/learning_objectives/:id` | Admin | Update or remove an unused objective |
| `PATCH` | `/api/v1/lessons/:lesson_id/objective_alignments` | Admin | Atomically replace the lesson's ordered objective alignments |
| `GET` | `/api/v1/rubrics?curriculum_id=:id` | Staff | List reusable curriculum rubrics and ordered criteria |
| `POST` | `/api/v1/rubrics` | Admin | Create a reusable curriculum rubric and ordered criteria |
| `PATCH` / `DELETE` | `/api/v1/rubrics/:id` | Admin | Update or remove a rubric while preserving submitted evidence |
| `POST` | `/api/v1/knowledge_checks/:knowledge_check_id/attempts` | Student | Record one answer and return immediate result/explanation evidence |

The atomic lesson editor accepts a `retrieval_check` object for its checkpoint. A check has 2–6 options, one server-held correct option, an explanation, and an optional objective from the same curriculum. Students do not receive the answer or explanation before an attempt. Correct attempts complete the checkpoint; the generic progress endpoint cannot bypass this evidence. Attempted checks are immutable, and enrollment restart snapshots and removes the student's attempts for that curriculum. Its optional `video` object accepts `s3_video_key`, `s3_video_content_type`, and `s3_video_size`; a new or replacement hosted key requires both exact metadata fields. MIME and size are revalidated before the managed object is attached. Replacing a video that students have progress on needs `confirm_watch_reset: true` and then resets that progress; without it the save returns 422.

---

## Communication

### Voice draft transcription

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `POST` | `/api/v1/transcriptions` | Any signed-in user | Create a temporary, reviewable text draft from M4A voice input |

The multipart request includes `audio`, `surface` (`message`, `thread`, `help_request`, or `grading_feedback`), and `cleanup=conservative`. M4A input is limited to 6 MB and five minutes; content type, file signature, and movie duration are verified. The response contains `raw_text`, `suggested_text`, verified `duration_seconds`, and `warnings`. Disabled, unconfigured, and provider-failure responses include the stable codes `voice_disabled`, `voice_not_configured`, and `voice_provider_error` respectively.

The endpoint is rate-limited per user, fails closed until the production feature flag is enabled, never sends or saves the draft, creates no transcript record, and does not retain uploaded audio. The destination's normal authorization and explicit Send/Resolve/Grade action remain authoritative.

### Feedback snippets

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` / `POST` | `/api/v1/feedback_snippets` | Staff | List active shared snippets or create one |
| `PATCH` / `DELETE` | `/api/v1/feedback_snippets/:id` | Owner or admin | Edit or deactivate a snippet |
| `POST` | `/api/v1/feedback_snippets/:id/use` | Staff | Record use of an active snippet |

Snippet text is always inserted into an editable feedback draft; it never grades, sends, or saves feedback automatically.

### Announcements

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/announcements` | Any signed-in user | List posted updates visible to the current user |
| `GET` | `/api/v1/announcements?scope=manage` | Staff | List the updates this staff member can manage; drafts only for their author and admins |
| `GET` | `/api/v1/announcements/:id` | Visible user / Staff | Show an update and mark its notification read for the current user |
| `POST` | `/api/v1/announcements` | Staff | Post an update or save a draft |
| `PATCH` | `/api/v1/announcements/:id` | Author or admin | Edit a draft, post it, or edit a posted update's title and body |
| `DELETE` | `/api/v1/announcements/:id` | Staff (drafts: author or admin) | Archive a posted update; delete a draft |

**Create body:**
```json
{
  "title": "Class recording is ready",
  "body": "Week 3 recording is posted in the recordings tab.",
  "audience": "cohort",
  "cohort_id": 3,
  "status": "published",
  "pinned": true,
  "send_push": true
}
```

`audience` may be `cohort`, `global`, or `staff`. `send_push` fans out to configured browser Web Push subscriptions and active Expo mobile device tokens for eligible recipients.

**Drafts, posting and edits (U-3.6):**

- `status` on create is `published` (the default, posts now) or `draft`. A draft notifies nobody and may have an empty `body`; it needs a title. Drafts are visible only to their author and admins: never to students, other staff, search, Today, cohort pages or the related panel's update count. For anyone else, `GET`, `PATCH` and `DELETE` on a draft return the same `404` (`{ "error": "Update not found" }`) as an id that doesn't exist.
- `client_request_id` on create (optional; 8-64 letters, digits, `-` or `_`, else `422`) makes the create safe to retry. A second create by the same author with the same id returns the update the first one made (`201`) and posts or notifies nothing. The web composer sends one id per update it writes, and keeps it when a save fails so trying again can't post twice.
- `PATCH` with `status: "published"` posts a draft. The row is locked while the status changes, so a double click or a retry finds it already posted, and the audience is notified exactly once. Every permission check (author or admin, the audience the row has now, and the audience requested) runs again under that lock, so a change another request made in the meantime, such as an admin moving the draft to another cohort, is checked too. Posting checks that the author can still post to the audience (instructors: their cohorts; admins: anywhere). `published_at` is the time it was posted.
- The in-app notifications are written in the same transaction as the post, from the locked row: the update is posted with every recipient's notification or, if writing them fails, stays a draft with none, and posting again tells everyone. An edit waiting on the lock then updates their text. Push is requested through `PushNotificationJob` and runs after the commit (#258); a push failure is logged and leaves the post and its notifications in place. Push is requested only by the request that posts, so each recipient is pushed at most once.
- Only the author (while they can still post to its audience) or an admin may `PATCH` an update, draft or posted. Others get `403`.
- After posting, `audience` and `cohort_id` can't change (`422`, "Audience can't change after an update is posted…") and `status` can't go back to `draft`. Changing the title or body sets `edited_at` and `edited_by` and updates the text of notifications already sent, without marking them unread or sending anything new. Pinning is not an edit.
- `published_at` is not accepted: updates post when they are posted, or when the scheduled tick posts a scheduled one (below).
- `DELETE` on a draft removes it (the response is its last state, `status: "draft"`); on a posted update it archives it. Both re-check, under the row lock, that the viewer can still manage the update's audience.
**Scheduled updates (U-3.6):**

- A scheduled update is a draft with `scheduled_for`. Create one with `status: "draft"` and `scheduled_for` (ISO 8601 with a UTC offset, in the future, within a year; a body is required). `scheduled_for` with `status: "published"` is `422`. The same audience check as posting applies (`403` for a cohort an instructor doesn't teach, or school-wide for an instructor). `send_push` is kept with the schedule (`scheduled_send_push`).
- Until it posts it follows the draft rules: only its author and admins see it, in Manage, detail and the cohort pages; students and other staff never do, in any list, detail, search, notification, Today, cohort home or push. For anyone else it is the same `404` as a missing id.
- `PATCH` on a draft: `scheduled_for` schedules or reschedules it (the person who sets it becomes `scheduled_by`), `scheduled_for: null` cancels the schedule (it stays a draft), and `status: "published"` posts it now and clears the schedule. Once it has posted, any `scheduled_for` returns `422` ("This update has already been posted, so its schedule can't change"), including a cancel that waited on the row lock while the tick posted it.
- `bundle exec rails scheduled:tick` (hourly, task `scheduled_updates`) posts every scheduled draft whose time has passed (and re-requests unsettled pushes, below): under the row lock it re-checks that the row is still a scheduled draft that is due, then posts it exactly as `PATCH status=published` does (in-app notifications in the transaction, push after commit). A rerun, an overlapping tick (the advisory lock), or a "Post now" racing it finds the update already posted and sends nothing. Before posting it checks that `scheduled_by` can still post to the audience; if not, the update goes back to an unscheduled draft and nobody is told. An update therefore sends at the first hourly run at or after its time, so clients say "Sends about" the next whole hour. Announcements send no email.
- **Push outbox.** Posting with `send_push` (from a request or the tick) sets `push_requested_at` in the same UPDATE that posts, so the intent is as durable as the post. `PushNotificationJob` claims each recipient's notification per provider under the update's row lock before sending (`web_push_attempted_notification_ids`, `expo_push_attempted_notification_ids`, as messages do) and sets `push_settled_at` once both providers have claimed everyone. If the process dies between the commit and the push, or part-way through it, the tick re-requests the push for posted updates still unsettled 5 minutes after the request, and the job sends only to recipients no claim covers yet: each recipient is pushed at most once per provider, by a re-request, a retry or two jobs at once. A claim taken just before a crash mid-send is not retried (at most once, as for messages). When a provider reports it never started some requests, their claims are released and `push_settled_at` is cleared under the same lock, even if another job had already settled the push, so the tick re-requests just those recipients. A push still unsettled after 24 hours is settled without sending. Updates posted before this change have no intent and are never re-pushed. These columns aren't in API responses.
- The tick posts everything due in batches of 100 until nothing is left. If its 5-minute budget runs out first, the task fails without advancing its hourly checkpoint, so the next run (even in the same hour) carries on. An update that fails to post rolls back, stays scheduled, and is not retried again in the same run.
- **Drafts and scheduled updates: not found, uniformly.** For staff, `GET`, `PATCH` (edit, post, reschedule, cancel) and `DELETE` on a draft or scheduled update they can't act on return the same `404` (`{ "error": "Update not found" }`) as a missing id. That covers another author's draft and any draft in a cohort they don't teach (StaffCohortScope), including when their assignment is removed mid-request. Posted and archived updates keep their existing answers (`403` for staff who can't see or change them), and learner reads keep the course-access `403` (expired, dropped or paused-past-expiry access).
- `GET /announcements?scope=manage&status=scheduled` lists scheduled drafts (`sort=scheduled_asc` puts the next to go out first); `status=draft` lists unscheduled drafts only.
- Responses carry `scheduled_for` (null unless it is a scheduled draft; after posting, `published_at` says when it went out), `scheduled_send_push` and `schedule_time_zone` (the school's zone, `Pacific/Guam` by default; cohorts have no zone of their own).

**Read counts (L-5.1):** `GET /announcements/:id` includes `read_summary` (`{ notified, read }`) for staff who manage a posted or archived update (admins; instructors on its cohort): how many people it was sent to and how many have opened it, from one aggregate query. It never lists who. It is null in lists, on drafts and for everyone else.

- Each update in a response carries `edited_at`, `edited_by` (`{ id, full_name }` or null), `can_edit` (whether the viewer may edit, post or delete it) and `can_archive` (whether the viewer may archive it: a posted update, for admins and staff on its cohort, including instructors who can't edit it). Schemas: `Announcement`, `AnnouncementsResponse`, `AnnouncementResponse` in `docs/openapi.json`.

### Notifications

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/notifications` | Any signed-in user | List current user's notifications and unread count |
| `PATCH` | `/api/v1/notifications/:id/read` | Owner | Mark one notification read |
| `PATCH` | `/api/v1/notifications/mark_all_read` | Any signed-in user | Mark all current-user notifications read |

### Cohort quiet window

School admins and instructors assigned to the cohort can read and update `/api/v1/cohorts/:cohort_id/quiet_window` when their school is active. The endpoint returns `quiet_window` and the school's IANA `time_zone`.

- `PATCH` accepts `{"quiet_window":{"days":[5],"start_time":"12:00","end_time":"23:59","ends_next_day":true}}`. Days run from 0 (Sunday) to 6 (Saturday). Pass `{"quiet_window":null}` to turn it off.
- `GET` also returns `warning`. Pass an ISO 8601 instant with an offset as `at` to check a deadline. Include `ends_at` to check a meeting interval, or pass `meeting_slot=true` with `repeat_weeks` to check private meeting slots using the cohort's configured duration.

### Learner reminders (W9.3)

Reminders arrive as ordinary `system` notifications whose `notifiable.type` is `LearnerNudge`, with email and push where allowed. They run only when the school `learner_nudges` switch and the cohort's own opt-in are both on. Rules: `api/app/services/learner_nudges.rb`.

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/nudge_preferences` | Any signed-in user | `{ "learner_nudges_enabled": true }` |
| `PATCH` | `/api/v1/nudge_preferences` | Any signed-in user | Body `{ "learner_nudges_enabled": false }` turns optional reminders (due soon, inactivity, help period ending) off; access-ending reminders are essential and still arrive. `422` unless the value is a JSON boolean |
| `GET` | `/api/v1/enrollments/:enrollment_id/nudges` | Staff who can see the cohort | `{ enabled, learner_opted_out, nudges: [...] }`, newest first, at most 100; each with `kind`, `threshold`, `essential`, `title`, `body`, `event_at`, `sent_at`, `email_status`, `push_status`, `read_at`. Others get `404` |

`GET /api/v1/profile` adds `learner_nudges_enabled: true` to an enrollment, and the staff `GET /api/v1/progress/student/:id` adds it to `enrollment`, only when that cohort sends reminders; otherwise the key is absent.

### Push Subscriptions

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/push_subscriptions/config` | Any signed-in user | Return message-notification preference plus Web Push configuration and the public VAPID key |
| `PATCH` | `/api/v1/push_subscriptions/preferences` | Any signed-in user | Enable or disable DM email and browser-push notifications globally; works without browser push support |
| `POST` | `/api/v1/push_subscriptions` | Any signed-in user | Store the current browser/device push subscription |
| `DELETE` | `/api/v1/push_subscriptions` | Any signed-in user | Remove a subscription endpoint for this user |

**Create body:**
```json
{
  "endpoint": "https://push.example/subscription",
  "keys": {
    "p256dh": "browser-public-key",
    "auth": "browser-auth-secret"
  }
}
```

**Preference body:**
```json
{
  "notifications_enabled": false
}
```

DM email notifications are enabled by default and are queued independently of browser-push support. Disabling the preference suppresses DM and mention emails; browser subscriptions remain device-specific. Each DM email uses the notification ID as a provider idempotency key, verifies that the provider returned a delivery ID, and retries typed delivery failures. Operational logs use internal user and notification IDs without recording recipient addresses or message bodies.

### Mobile Push Tokens

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `POST` | `/api/v1/mobile_push_tokens` | Any signed-in user | Register or refresh the current Expo device token |
| `DELETE` | `/api/v1/mobile_push_tokens` | Token owner | Remove the current Expo device token at sign-out |

**Register body:**
```json
{
  "token": "ExpoPushToken[device-token]",
  "platform": "ios",
  "device_id": "optional-installation-id",
  "app_version": "1.0.0"
}
```

`platform` must be `ios` or `android`. A token cannot be claimed by a different signed-in user. Tokens rejected by Expo as `DeviceNotRegistered` are marked inactive and can be reactivated by a later successful registration.

---

## Channels & Messages

### Channels

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/channels` | Any signed-in user | List channels visible to the current user with unread counts |
| `GET` | `/api/v1/channels/:id` | Channel member / Staff | Show a channel and a window of messages (agent keys also get `learners_can_access`: whether students can see the channel under the current class chat settings) |
| `POST` | `/api/v1/channels` | Staff | Create a cohort or staff-only channel |
| `PATCH` | `/api/v1/channels/:id` | Staff | Update channel metadata |
| `DELETE` | `/api/v1/channels/:id` | Staff | Archive a channel |
| `PATCH` | `/api/v1/channels/:id/read` | Channel member / Staff | Mark a channel read for the current user |

**Create body:**
```json
{
  "cohort_id": 3,
  "name": "Class Chat",
  "description": "General class discussion.",
  "visibility": "cohort"
}
```

`visibility` may be `cohort` or `staff_only`. A default `Class Chat` channel is created automatically for every cohort.

Channel and direct-conversation show endpoints accept `message_limit`, `around_message_id`, `before_message_id`, and `after_message_id`. Responses include chronological `messages`, `pinned_messages`, and a `meta` object with `oldest_message_id`, `newest_message_id`, `has_older`, and `has_newer`. This lets web and native clients open a search result in context and page backward without overlaps. Blank or legacy `undefined`/`null` anchors are treated as absent. Before/after cursors retain the timestamp and ID of soft-deleted messages within the authorized conversation or thread, while returned windows exclude deleted messages.

### Messages

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `POST` | `/api/v1/channels/:channel_id/messages` | Channel member / Staff | Post a message |
| `POST` | `/api/v1/direct_conversations/:direct_conversation_id/messages` | Conversation member | Post a direct or group message |
| `GET` | `/api/v1/messages/:id/destination` | Conversation member | Return only message, thread root, channel/DM, and workspace IDs |
| `GET` | `/api/v1/messages/:id/thread` | Conversation member | Bare requests preserve the installed-client contract: root plus all visible chronological replies. Opt into bounded windows with `window=1` or any `message_limit` (max 200), `around_message_id`, `before_message_id`, or `after_message_id` parameter. Windowed requests default to latest; a reply ID defaults to a window around that reply. Includes pagination `meta`. |
| `PATCH` | `/api/v1/messages/:id` | Author / Staff | Edit a message |
| `DELETE` | `/api/v1/messages/:id` | Author / Staff | Soft-delete a message |
| `PATCH` / `DELETE` | `/api/v1/messages/:id/pin` | Staff | Pin or unpin a message |
| `POST` / `DELETE` | `/api/v1/messages/:id/reactions` | Conversation member | Add or remove a reaction |

**Create body:**
```json
{
  "body": "Can someone share the Zoom link?",
  "parent_message_id": null,
  "client_message_id": "01990f7a-2068-7e9f-b884-6a8b4bb44dd0",
  "mention_user_ids": [42],
  "attachments": [],
  "send_push": true
}
```

`body` is limited to 5,000 characters. Clients must generate a distinct `client_message_id` for each send intent and reuse it for every retry of that message. The identifier is scoped to the author—not the conversation—and is limited to 100 characters; a longer value returns `422 Unprocessable Entity`. A first-time create returns `201 Created`. A matching replay returns `200 OK` with the original message, resumes any interrupted notification or realtime delivery, and does not repeat completed delivery work. The first accepted request's `send_push` value governs all replays.

`409 Conflict` is returned when an author reuses the identifier with a different body, parent message, mention set, attachment set, source, or conversation. Replaying an identifier whose message was subsequently deleted also returns `409 Conflict`; it does not recreate or expose the deleted message. Create, replay, message-list, and realtime ActionCable payloads include the value only for the authenticated author and omit it for other viewers. Older clients may omit it.

**Message source (direct messages only).** A top-level direct message can say what it's about with `"source_type"` (`lesson`, `submission`, `help_request`, `intervention`, or `study_helper_thread`) and `"source_id"`. An `intervention` (follow-up plan) can be attached only by staff who teach the cohort, to a conversation whose only learner is the plan's learner; learners always receive `source: null` for those messages, so a follow-up plan is never revealed to them, and staff get `{ "type": "intervention", "id", "title": <learner's name>, "lesson_id": null, "cohort_id", "learner_path": null }`. A `study_helper_thread` (hint helper conversation) can be attached to a direct message in the thread's cohort whose only learner is the thread's learner, by that learner (for a live, learner-visible thread) or by staff who can read the conversation under `ConversationAccess` rules; when the learner sends the message, the server raises a single `ask_leon` flag on the thread linked to the DM message (`dm_message_id`) inside the message transaction (unsent drafts link and flag nothing, and staff attaching a thread raises no flag). The author must be able to open the record, the record must belong to the conversation's cohort, and for a submission, help request, or hint helper conversation every learner in the conversation must be the learner it belongs to. A learner can attach only a lesson that `GET /api/v1/lessons/:id?cohort_id=` would open for them in the conversation's cohort (assigned and released); staff can attach any live lesson in the cohort's curriculum. Anything else returns `422` (an unknown type, a malformed id, a channel message or a thread reply, or a record the author or recipients can't reach). Every message payload includes `source`: `null`, or `{ "type", "id", "title", "lesson_id", "cohort_id", "learner_path" }`, where `learner_path` is the learner's own view of the record (staff clients link to the staff record from `type` and `id`, or `/admin/hint-helper/dm-cards/:message_id` for a `study_helper_thread`). A lesson the viewing learner can't open yet comes back as `{ "type": "lesson", "id": null, "title": "", "lesson_id": null, "cohort_id", "learner_path": null }`, shown as an unlinked "About a lesson"; it gains its title and link once the lesson opens for them. While schools are active, the card is decided for each reader in their own selected school, in conversation reads, search and every recipient's live update: a submission, help request or follow-up plan card shows exactly when the reader could open that record's detail page in their selected school (`GET /api/v1/submissions/:id`, `/help_requests/:id`, `/interventions/:id`, which share the rule), a `study_helper_thread` card shows only to the thread's learner (while learner-visible and unpurged) or staff with `ConversationAccess` read access (`GET /api/v1/study_helper/dm_cards/:id`), and a lesson card needs the lesson in that school; anyone else—and everyone once a `study_helper_thread` is expired or purged—gets `{ "type", "id": null, "title": "Shared item unavailable", "lesson_id": null, "cohort_id": null, "learner_path": null, "unavailable": true }` (follow-up plans stay `null` for anyone who can't open them). `unavailable` is absent otherwise. The source can't be changed after the message is sent.

Message deletion returns `503 Service Unavailable` with a retryable error when an in-flight delivery still owns the message after the bounded wait. The message is not deleted in that case, preventing a late create event from appearing after a successful deletion response.

An inline deployment also returns a retryable `503` after a committed create or replay with a `client_message_id` when notification or realtime delivery is incomplete. Clients must retry the same operation and reuse the original identifier; a Solid Queue deployment can acknowledge the committed write because its recurring recovery sweep owns the unfinished delivery.

If a create request omits `client_message_id`, an inline deployment cannot offer a duplicate-safe retry. It returns `202 Accepted` with `delivery_pending: true` and the committed `message`; clients must treat that message as sent and must not repeat the create request. A committed deletion whose final realtime delivery is incomplete also returns this success/pending response rather than create-specific retry guidance.

New API-created messages opt into delivery recovery. When Solid Queue is enabled, `MessageDeliveryRecoveryJob` sweeps up to 100 of the least-recently-attempted incomplete deliveries every minute. This bounded rotation prevents one failing message from blocking newer recovery work. Recovery does not expire incomplete delivery because there is not yet an operator-owned dead-letter queue; each failed attempt is logged and rotated behind untouched work. A recovered notification stage may enqueue another push job, while per-provider forwarding is checkpointed by notification ID so duplicate jobs do not duplicate provider attempts. Messages created before tracking shipped are excluded so deployment cannot replay historical notifications or broadcasts. Deployments using the low-volume inline adapter retain synchronous delivery and identical-request replay, but do not run recurring jobs.

Posting a message creates in-app `message` notifications for other visible channel recipients and can enqueue Web Push delivery when push is configured.

### Realtime Channel Messages

The API mounts ActionCable at `/cable`. The web client first exchanges its normal API auth for a short-lived cable token:

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `POST` | `/api/v1/cable_token` | Any signed-in user | Issue a short-lived, single-use ActionCable token |

Then it connects to `/cable?token=...` and subscribes to:

```json
{
  "channel": "ChannelMessagesChannel",
  "channel_id": 12
}
```

The server authorizes the subscription against the same channel visibility rules as the REST API. Broadcast payloads look like:

```json
{
  "event": "created",
  "channel_id": 12,
  "message": {
    "id": 44,
    "channel_id": 12,
    "body": "Can someone share the Zoom link?",
    "edited_at": null,
    "deleted_at": null,
    "created_at": "2026-04-20T10:00:00Z",
    "updated_at": "2026-04-20T10:00:00Z",
    "author": {
      "id": 2,
      "full_name": "Student One",
      "email": "student@example.com",
      "role": "student",
      "avatar_url": null
    }
  }
}
```

`event` may be `created`, `updated`, or `deleted`. The REST polling/refetch path remains as a fallback for reconnects and stale tabs.

---

## Cohorts

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/cohorts` | Staff | List all cohorts |
| `GET` | `/api/v1/cohorts/:id` | Staff | Show cohort with enrollments |
| `GET` | `/api/v1/cohorts/:id/github_access` | Staff | Current GitHub organization membership and invitation status by enrolled user ID |
| `GET` | `/api/v1/cohorts/:id/student_view` | Staff | Read-only preview of the cohort's student experience |
| `POST` | `/api/v1/cohorts` | Admin | Create cohort |
| `PATCH` | `/api/v1/cohorts/:id` | Admin | Update cohort |
| `DELETE` | `/api/v1/cohorts/:id` | Admin | Delete cohort |
| `PATCH` | `/api/v1/cohorts/:id/module_access` | Admin | Update module access settings. `409` `content_moved` when the cohort moved to its own copy of the curriculum while this waited (reload) |
| `PATCH` | `/api/v1/cohorts/:id/announcements` | Admin | Legacy JSON cohort notices; use `/announcements` for Phase 4 communication |
| `PATCH` | `/api/v1/cohorts/:id/class_resources` | Admin | Update cohort resources |

### Cohort email preview

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/cohorts/:cohort_id/email_preview` | School admin or assigned instructor | List eligible learners for a template or saved sequence entry |
| `POST` | `/api/v1/cohorts/:cohort_id/email_preview` | School admin or assigned instructor | Render one learner's email preview |

Use one `template_key` or `entry_key` as a query parameter for the picker and in the JSON preview request. The preview request also takes an integer `recipient_user_id`. A template key selects the current cohort version if one is available, then the current school version. A sequence entry selects its pinned version and saved variant overrides.

Both operations require a selected school with cohort email enabled. A missing or unavailable recipient returns `404` with code `not_eligible_for_email`. An invalid template selection or progress scope returns `422` before recipient lookup. Unresolved merge fields also return `422`. Pending invitees need a current, sent, unexpired invitation and must be in the template's student logistics audience. Their previews contain no progress.

The subject is escaped text. The body is escaped text with validated anchor markup. The plain-text `signature` contains the sender details to append at the end. Both `name` and `title` are `null` when the body ends with a sender sign-off, indicated by `{sender_name}` or `{sender_title}` on the last non-blank line. An unavailable sender detail is also `null`. Session links open the school-scoped learner dashboard. A template can use `{resource.<key>.link}` for a cohort resource approved for the learner's audience. The preview has no delivery side effects.

### Weekly submission windows

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `PATCH` | `/api/v1/cohorts/:cohort_id/modules/:module_id/submission_windows` | Staff | Atomically set or clear weekly close times. `409` `content_moved` when the cohort moved to its own copy of the curriculum while this waited (reload) |

Close times use ISO 8601 instants and must include `Z` or a numeric UTC offset. A `null` close time clears that week's window. Week numbers must exist in the selected module.

```json
{
  "submission_windows": [
    { "week_number": 1, "submissions_close_at": "2026-07-18T08:00:00Z" },
    { "week_number": 2, "submissions_close_at": null }
  ]
}
```

Closed windows prevent student submissions, resubmissions, redo updates, manual work completion, and GitHub sync for that week. Staff actions, lesson reading, and video progress remain available.

### Live schedule

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/cohorts/:cohort_id/office_hours` | Enrolled student or Staff | List active live-class/office-hour definitions and upcoming occurrences |
| `POST` | `/api/v1/cohorts/:cohort_id/office_hours` | Staff | Create a one-time or weekly live class or office-hours session |
| `PATCH` | `/api/v1/cohorts/:cohort_id/office_hours/:id` | Staff | Update a session |
| `DELETE` | `/api/v1/cohorts/:cohort_id/office_hours/:id` | Staff | Delete a session |

Offset-bearing ISO 8601 values are treated as absolute instants. Values from `datetime-local` inputs are interpreted as wall-clock times in the supplied IANA timezone. Nonexistent or ambiguous daylight-saving wall times are rejected.

```json
{
  "title": "Instructor Office Hours",
  "description": "Bring questions from the week.",
  "starts_at": "2026-07-18T18:00",
  "ends_at": "2026-07-18T19:00",
  "meeting_url": "https://meet.example.com/csg",
  "timezone": "Pacific/Guam",
  "recurrence": "weekly",
  "event_kind": "office_hours",
  "active": true
}
```

`event_kind` is `live_class` or `office_hours`; existing records default to `office_hours`.

---

## Interventions and Recovery Plans

All endpoints in this section are staff-only. Intervention notes and recovery check-ins are never included in student payloads.

| Method | Path | Description |
|--------|------|-------------|
| `GET` | `/api/v1/interventions` | List cases; filters: `enrollment_id`, `owner_id`, `status`, or `due=true` |
| `POST` | `/api/v1/interventions` | Create one owned case for an enrollment and active trigger |
| `GET` | `/api/v1/interventions/:id` | Show case, private notes, connected enrollment, help request, recovery-plan ID, and `evidence_links` |
| `PATCH` | `/api/v1/interventions/:id` | Update state, owner, action, severity, follow-up, outcome, or resolution |
| `POST` | `/api/v1/interventions/:id/notes` | Append an immutable staff-only note |
| `GET` | `/api/v1/recovery_plans` | List plans; filters: `enrollment_id`, `status`, or `due=true` |
| `POST` | `/api/v1/recovery_plans` | Create an extended-absence or manual recovery plan |
| `GET` | `/api/v1/recovery_plans/:id` | Show plan and private check-in history |
| `PATCH` | `/api/v1/recovery_plans/:id` | Update pace, scope, cadence, next check-in, status, or outcome |
| `POST` | `/api/v1/recovery_plans/:id/check_ins` | Append a check-in and schedule the next one |

The server builds `evidence_snapshot`; client-provided evidence is ignored. Show, create and update also return `evidence_links`: `{ key, id, label, destination }` for each snapshot id that still resolves inside the plan's enrollment and cohort (submissions in `submission_ids`, the source `help_request_id`, and for a help request the lesson or recording it was asked from, including legacy recordings as `legacy-<cohort>-<n>`), with `destination` a `RecordDestination`. Ids that don't resolve are left out, so clients show them as plain text. Snapshots contain only source record IDs, categories, counts, and timestamps. Message bodies, code, submission text, and private feedback are prohibited. Active cases require an owner and follow-up date. Resolved cases require a categorical outcome and resolution summary.

The daily `InterventionFollowUpJob` creates one owner notification per due date. Changing the follow-up date resets that notification claim. Resolving or canceling the case closes its notifications.

---

## Enrollments

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/cohorts/:cohort_id/enrollments` | Staff | List enrollments in cohort |
| `POST` | `/api/v1/cohorts/:cohort_id/enrollments` | Staff | Enroll user in cohort |
| `GET` | `/api/v1/enrollments/:id` | Staff | Show enrollment details |
| `PATCH` | `/api/v1/enrollments/:id` | Staff | Update enrollment status |
| `DELETE` | `/api/v1/enrollments/:id` | Staff | Remove enrollment |
| `POST` | `/api/v1/enrollments/:id/restart` | Admin | Audit and clear scoped learning state; requires exact email confirmation and atomically creates an owned intervention, weekly follow-up, and recovery plan |

---

## Module Assignments (Per-Student Overrides)

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/enrollments/:enrollment_id/module_assignments` | Staff | List module assignments |
| `POST` | `/api/v1/enrollments/:enrollment_id/module_assignments` | Staff | Create assignment |
| `GET` | `/api/v1/module_assignments/:id` | Staff | Show assignment |
| `PATCH` | `/api/v1/module_assignments/:id` | Staff | Update (unlock, set date override) |
| `DELETE` | `/api/v1/module_assignments/:id` | Staff | Delete assignment |

---

## Lesson Assignments (Per-Student Overrides)

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/enrollments/:enrollment_id/lesson_assignments` | Staff | List lesson assignments |
| `POST` | `/api/v1/enrollments/:enrollment_id/lesson_assignments` | Staff | Create assignment |
| `GET` | `/api/v1/lesson_assignments/:id` | Staff | Show assignment |
| `PATCH` | `/api/v1/lesson_assignments/:id` | Staff | Update (unlock, set date override) |
| `DELETE` | `/api/v1/lesson_assignments/:id` | Staff | Delete assignment |

---

## Progress

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/progress` | Authenticated | Current user's progress records |
| `PATCH` | `/api/v1/progress` | Authenticated | Mark a content block as completed |
| `GET` | `/api/v1/progress/student/:user_id` | Staff | View a student's active enrollment progress, or an exact current/historical enrollment with `cohort_id` |

The staff student response keeps operational fields scoped to the selected enrollment and includes `learning_evidence_scope`. It also carries the learner's `status` (label, `needs_attention`, reasons and the waiting-work, redo and open-help counts from the attention list), the server's `continue_lesson`, each lesson's `learner_status`, and `user.last_active_at` (see "One status source" under Dashboard). Progress and submissions are keyed to the selected enrollment and curriculum content. The scope reports `kind: "enrollment"` and `shared_across_enrollments: false`; another enrollment using the same curriculum keeps separate learning records.

**Update body:**
```json
{
  "content_block_id": 42,
  "status": "completed"
}
```

---

## Submissions

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/submissions` | Staff | List submissions (filterable by `cohort_id`, `user_id`, `module_id`, `ungraded`). Staff see only cohorts they can access. Each row carries the Grading queue's context: `cohort_name`, `module_position`, `course_delivery` and `week_number` (null for self-paced cohorts) |
| `GET` | `/api/v1/grading_queue` | Staff | One page of the Grading workbench's queue: `filter` (`ungraded` default, `redo`, `all`), `cohort_id`, `module_id`, `student_id`, `lesson_id`, `suggestion_outcome` (`suggest_b`, `suggest_pass`, `review_for_redo`, `no_suggestion`, `stale_evidence`; a suggestion whose grade is off the curriculum's current scale counts as `stale_evidence`), `sort` (`oldest` default, `newest`), `page`, `per_page` (50 default, 100 at most) and `focus_id` (serve the page holding that submission). Returns `submissions` (no answer text; optional `grade_suggestion` for opted-in cohorts; open one with `GET /submissions/:id`), `meta` (page, total), the items just outside the page (`previous`, `next`), the status `counts`, `modules` and `students` options with counts, `module_grids` and the `lesson` filter's title, all filtered and counted on the server. Inside a cohort, module and lesson ids from before its copy resolve to the copy's. A chosen filter's label (student name, module name, lesson title) comes only from records in the viewer's scope; an id outside it is answered like one that doesn't exist |
| `GET` | `/api/v1/submissions/:id` | Authenticated | Show submission, including `lesson_id`, `module_id`, `module_name`, `module_position`, `course_delivery` and `week_number` (plus optional staff-only `grade_suggestion` for opted-in cohorts, and staff-only `redo_posts_to_github`: whether saving a Redo opens or comments on a GitHub issue, so the review warns first; agent keys also get `redo_github_destination`, the repository or issue it would post to) |
| `POST` | `/api/v1/submissions` | Authenticated | Create submission. On a Python exercise (runner on, and its language is `python`, or, with no runner language, the file name or language hint names Python, as the lesson page resolves it) the server stores `runner_snapshot`: the file (the submitted `text` under the exercise's entry name), the authored checks, `checks_revision`, the engine (`pyodide-314.0.3`) and `loaded_checks`. The web lesson page sends the block's `runner_checks_revision` as `loaded_checks_revision`; `loaded_checks` is `same`, `different`, or `not_known` when nothing (or no revision) was sent, as from older phone builds. It never says the learner ran the checks. A sent `checks`, `files` or `runner_snapshot` is ignored |
| `PATCH` | `/api/v1/submissions/:id` | Staff | Update submission. A learner edit of an ungraded Python attempt rebuilds `runner_snapshot` the same way (code, file, entry name, language and checks together). An attempt that has a snapshot keeps being rebuilt while the exercise is still Python, also after its runner is turned off or its checks are deleted (`checks: []`); once the exercise is another language, the edit clears it. Staff can't change a snapshotted attempt's `text` or `notes`, or its `files` or `entry_path` (`422`, nothing saved), on graded and ungraded attempts and after the runner is turned off. Values equal to the stored ones (null and `""` differ) are not changes. Attempts without a snapshot keep today's staff edits; grades and feedback (`PATCH /submissions/:id/grade`) keep the snapshot. Observers read `runner_snapshot` without `checks`. Submissions without a snapshot leave the key out |
| `PATCH` | `/api/v1/submissions/:id/grade` | Staff | Grade a submission on its curriculum's `grading_scale` (also on every submission response): `P` (Pass) or `R` on `pass_redo`, `A`, `B`, `C` or `R` on `letter_abc_redo`; anything else is `422` ("Grade must be Pass or Redo." or "Grade must be A, B, C or R."). Pass counts as passing everywhere A, B and C do. Passing GitHub checks suggest `P` (`suggest_pass`) on Pass / Redo and `B` (`suggest_b`) on A / B / C / Redo (supports optional `suggestion_decision` and `suggestion_override_reason` to record accepted/overridden/dismissed grade suggestion decisions on opted-in cohorts). When called with an `AgentPostingToken` without `read` scope, returns only `{ submission: { id, grade, updated_at } }`. |
| `GET` | `/api/v1/submissions/batch_review` | Staff | Batch review: the ungraded latest attempts on one exercise in the viewer's scope (`cohort_id`, or every cohort they may see), oldest first, at most 50, with answer `text`, links, `updated_at` and any `grade_suggestion`. `exercises` lists the exercises with work waiting (inside optional `module_id` and `lesson_id`), most waiting first; `exercise` is `content_block_id` when given, otherwise the one with the most waiting, with `has_rubric`, `grading_scale` and `submission_config` (so the browser can run its checks). A block outside the viewer's curricula returns `exercise: null`; a `cohort_id` the viewer can't see answers `404` exactly like one that doesn't exist |
| `POST` | `/api/v1/submissions/batch_grade` | Staff | Approve up to 50 ungraded latest attempts with one passing grade: `grade` (`P` on Pass / Redo, `B` on A / B / C / Redo; anything else, Redo, A and C included, is `422` before any lock), optional `feedback`, and `items` of `{ submission_id, base_submission_updated_at, expected_content_block_id, expected_content_block_updated_at? }` (unique positive integers, ISO 8601 times, no other keys; the block id and version come from `batch_review`'s `exercise`). Locks curricula `FOR SHARE`, then enrollments, then submissions, each in ascending id order, and checks every item under those locks. Each item is graded exactly as `PATCH /grade` grades it (progress, activity, course completion, suggestion acceptance, GitHub issue delivery; notifications after commit) or listed in `skipped` with a `code` and `reason`: `not_found` (also outside the viewer's cohorts), `superseded`, `already_graded`, `stale`, `content_moved` (including a cohort copy that finished after the review loaded), `exercise_changed`, `learning_state_reset`, `off_scale` or `rubric`. `200` returns `{ graded, skipped }`; `422` when none could be graded, with `errors` and the same `skipped` |
| `GET` | `/api/v1/submissions/:id/github_issue` | Staff | Get linked GitHub issue |
| `POST` | `/api/v1/submissions/:id/retry_github_issue` | Staff | Retry a failed or pending durable GitHub issue delivery (`github_issue_delivery_v2` cohorts); returns `409` if already in progress |
| `POST` | `/api/v1/submissions/:id/evaluate_grade_suggestion` | Staff | Re-evaluate pure GitHub grade suggestion for a submission (`github_app` + `github_grade_suggestions` cohorts only); never writes `Submission.grade` |
| `GET` | `/api/v1/content_blocks/:id/check_policy` | Staff | Read active exercise check policy and version history for an exercise block |
| `PUT` | `/api/v1/content_blocks/:id/check_policy` | Admin / authorized editor | Create a new active exercise check policy version (deactivating the prior active version immutably) |
| `DELETE` | `/api/v1/content_blocks/:id/check_policy` | Admin / authorized editor | Deactivate the active exercise check policy without deleting historical policy rows |
| `GET` | `/api/v1/submissions/:id/github_checks` | Staff or submission owner | Read persisted check-run metadata for the submission's current commit |
| `POST` | `/api/v1/submissions/:id/github_checks` | Staff | Refresh current-commit check metadata from GitHub |

**Grade body:**
```json
{
  "grade": "A",
  "feedback": "Great work!",
  "base_submission_updated_at": "2026-09-06T10:44:12.123456Z"
}
```

`grade` must be a string on the submission's `grading_scale`: `A`, `B`, `C` or `R` on `letter_abc_redo`, `P` (Pass) or `R` on `pass_redo`. Anything else (including the enum's integers, or a grade from the other scale) returns `422` with “Grade must be A, B, C or R.” or “Grade must be Pass or Redo.” before anything is written. The scale is checked again under the curriculum's lock, so a scale change committed while the grade waited is honored. `base_submission_updated_at` is required and must be the exact `updated_at` value returned with the submission. The API returns `409 Conflict` with code `stale_submission` if the record changed before the grade was saved.

The shared web and native review panels send complete rubric evidence. When supplying `criterion_results`, include each current criterion exactly once:

```json
{
  "grade": "B",
  "feedback": "Check the empty input case.",
  "base_submission_updated_at": "2026-09-06T10:44:12.123456Z",
  "criterion_results": [
    { "rubric_criterion_id": 12, "rating": "meets", "feedback": "Required cases pass." },
    { "rubric_criterion_id": 13, "rating": "developing", "feedback": "Explain the names." }
  ]
}
```

Ratings are `exceeds`, `meets`, `developing`, or `redo`; criterion feedback is optional. Explicitly supplied null, empty (for a nonempty rubric), incomplete, duplicate or foreign criterion results return `422` with “Rate every rubric criterion before grading” and leave the grade, feedback, criterion evidence and progress unchanged. For compatibility with already-open legacy clients, omitting `criterion_results` saves the grade and overall feedback while leaving existing criterion evidence unchanged. A Redo (`grade: "R"`) needs written feedback, not ratings: without it (missing, empty, or only whitespace, including Unicode spaces such as NBSP and zero-width characters) the API returns `422` with “Write feedback before choosing Redo, so the student knows what to change.” before anything is written. It may omit `criterion_results`, send `[]`, or send any subset of the rubric's criteria (still no duplicates, foreign criteria or invalid ratings). Passing grades (A, B, C and Pass) keep the rule above. The shared web panel and native quick review block a passing grade until every criterion has a rating, and show that message beside the grade buttons. For a submission without a rubric, omit `criterion_results` or send `[]`. Only the latest attempt can be graded; a superseded attempt returns `409` with `latest_submission_id`. Clients should retain the draft on conflicts, explicitly reload/review the saved record before retrying a stale write, and offer the latest-attempt destination for superseded work.

Grade values: `A` (0), `B` (1), `C` (2), `R` (3 — redo required), `P` (4 — Pass, on Pass / Redo curricula). A, B, C and P all pass; R is the only grade that sends work back.

Creating a submission enqueues background creation of an in-app `submission` notification for non-archived instructors and admins, whose access is currently platform-wide. Grading enqueues the corresponding student notification. Jobs carry the originating event timestamp so stale or duplicate execution neither re-enqueues push nor resets an already-read notification; a later regrade remains a distinct event. Expo delivery deep-links staff to `/staff/submission/:id` and students to `/lesson/:lesson_id`; Web Push opens the equivalent web destination. Web and Expo fanout are isolated from one another. The existing message/email preference is not reused as a global opt-out for announcements or learning alerts.

GitHub check refresh requires `GITHUB_ORGANIZATION_ADMIN_TOKEN` and a saved GitHub repository URL plus commit SHA. The platform persists check names, lifecycle state, conclusion, app/workflow labels, timestamps, and HTTPS detail links. It intentionally does not persist check output, annotations, or log bodies. Old-commit records remain available for audit but are excluded from the current submission projection.

---

## Learning Insights

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/cohorts/:cohort_id/learning_insights` | Staff | Explainable objective evidence and curriculum revision/retry patterns for a cohort |

An optional `user_id` filters the projection to one learner and must identify an enrollment in the selected cohort. Evidence comes only from rubric criterion results, graded objective-aligned submissions, and the latest attempt for objective-linked knowledge checks. Completion, watch time, messages, student work/code, and private feedback are excluded. Every returned signal includes the IDs needed to open its learner, content, or exact submission source. The response also states its evidence rule and the guarantee that it never changes grades, access, or progress automatically.

---

## Cohort Grading & GitHub Sync

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/v1/cohorts/:id/modules/:module_id/submissions` | Staff | All submissions for a module in a cohort (the module grading grid). Each exercise and submission carries its `lesson_id`. Each learner's `statuses_without_attempt` maps exercise IDs to the same statuses used by the CSV and accounts for individual extensions. `github_auto_sync` says whether the hourly GitHub App reconciliation covers this cohort. A module ID from before the cohort's copy opens the copy's grid. |
| `GET` | `/api/v1/cohorts/:cohort_id/grade_progress.csv` | Admin or assigned instructor | Stream the cohort's grade and progress CSV. Both the school switch and the cohort's own `grade_progress_csv` setting must be On. Cohort detail and update report `grade_progress_csv_available` for the web Learning tab. |
| `POST` | `/api/v1/cohorts/:id/modules/:module_id/sync_github` | Staff | Sync all students' GitHub repos. Returns `synced`, `students_processed`, `errors` and `failed_students` (`user_id`, `full_name`, `errors`) naming each student the sync could not finish |
| `POST` | `/api/v1/cohorts/:id/modules/:module_id/sync_github/:user_id` | Staff | Sync one student's GitHub repo |

The CSV excludes archived learners by default. Admins can pass `include_former_learners=1` to include eligible archived enrollments. Their `Enrollment status` is `Archived` regardless of the underlying enrollment status. An assigned instructor who passes `1` receives HTTP 403. Omitting the parameter, sending an empty value, or sending `0` selects the default roster. Other values return HTTP 422. Both switches are required for either export.

Every grade CSV excludes learners with a pending, processing, or completed data deletion request. A declined request alone does not exclude a learner.

The CSV has one row per included learner per assigned completion step in published lessons, including manual work and other steps counted toward progress. Learners with no items have one row with blank item fields. Rows sort by learner name and then by module, lesson, and item position. Use `Enrollment ID` and `Item ID` as the item row key. Lesson and course totals repeat across item rows. Take one value per lesson or enrollment when aggregating. Filter by `Counts toward course progress` for courses with personal plans. `Lessons done` counts lessons with all steps handed in, including work waiting for review.

An available step that requires review and has neither an attempt nor recorded completion shows `Not submitted` while submissions are open and `Missed (submissions closed)` once the submission window closes. A step that now requires review and was previously marked complete without an attempt shows `Marked complete (no submission)` and still counts as handed in. Grades, feedback, and grading dates come from the saved learner-visible grade. `Behind` and `Weeks behind` come from the learner's pace. Both columns are blank for archived learners, learners whose access has expired, and learners without pace data.

The UTF-8 attachment reports spreadsheet-readable local dates in the configured school learning time zone. UTC columns use ISO 8601 to distinguish repeated local times at daylight-saving transitions. Text cells with formula prefixes receive a leading apostrophe. A complete file ends with `Total rows: N`, where N counts learner rows and excludes the header and trailer. Authorized requests record `grade_progress_exported` for the default roster or `grade_progress_exported_with_former_learners` for an opt-in export. Both activity events use `server_record` as evidence.

---

## Error Responses

JSON API errors use the following existing envelopes. They are described by
`components.responses` in `openapi.json`; `x-shared-error-responses` is the
status-to-contract inventory used by Rails request validation across `/api/v1/`.
These are shared contracts, not a claim that every operation can return every status.

| Status | JSON body | Meaning |
| --- | --- | --- |
| 401 | `{ "error": "Unauthorized" }` | Missing or invalid authentication |
| 403 | `{ "error": "Forbidden" }` | Role, enrollment, visibility, or account access denied |
| 404 | `{ "error": "Missing record" }` or `{ "errors": ["Missing record"] }` | Resource unavailable |
| 422 | `{ "error": "Invalid input" }` or `{ "errors": ["Validation failed"] }` | Invalid request or model validation |
| 429 | `{ "error": "Too many requests", "retry_after": 60 }` | Shared limiter; positive integer seconds, also sent in `Retry-After`, with `Cache-Control: no-store` |

`error` is a string; `errors` is an array of strings. The optional `code` on
single-error envelopes identifies access/feature failures. `feature` accompanies
`feature_disabled`; `community_policy` accompanies `community_terms_required`.
Submission validation can add `field_errors`, a field-to-string-array map.
Guaranteed keys are required in the schema; conditional keys describe their context.

Two existing variants are preserved without changing runtime behavior: the legacy
voice-specific 429 sends only `{ "error": "Too many voice requests. Wait a few
minutes and try again." }`, without retry metadata; local/test Rails exception
middleware can return a 404 with `status`, `error`, `exception`, and environment-
dependent `traces`. Clients should display the human error and use status/code for
recovery, rather than depending on diagnostic traces. Bodyless responses and HTML
middleware responses are outside the shared JSON error validation.

## Course packages

Admin-only `POST /api/v1/course_packages/preview` and `POST /api/v1/course_packages` accept `{ "package": <schema-v1 object> }` for reusable recording curricula. Preview writes nothing, and names the curriculum the package already updates (`curriculum`, or `null`) and the cohorts using it (`cohorts`, each with `on_sale`); import creates an unassigned draft or safely revises an untouched, unassigned draft. Private keys stay in block solutions; recordings use the existing upload flow. See [Course packages](COURSE_PACKAGES.md) for the schema, limits and revision rules.

## Protected curriculum learner ZIPs

Staff prepare a course-specific ZIP in a draft curriculum through Content → Learner ZIP files. Use Download ZIP beside a ready file to inspect the actual stored bundle before any cohort assignment; Abandon pending upload retries cleanup for interrupted files. This does not activate a course, create enrollments or change access terms. Admins can manage any curriculum; instructors need a cohort assignment for that curriculum. Native/older clients continue receiving link resources only; web Resources explicitly requests protected file metadata.

- `GET /api/v1/curricula/:id/resources`: authorized staff see ready and pending ZIP metadata, so interrupted uploads remain discoverable for cleanup. Currently active, unexpired matching-curriculum learners see only ready files. No object keys or signed download URLs are returned.
- `POST /api/v1/curricula/:id/resources`: staff, draft only. JSON `title`, ZIP `filename`, integer `file_size` (1–50 MiB). Returns server-owned pending resource ID and a bounded `application/zip` S3 POST. Send the ZIP using the returned fields.
- `POST /api/v1/curricula/:id/resources/:resource_id/complete`: staff, draft only. Checks staging object type and exact declared size, copies its matching ETag to a separate published object, then marks the resource ready. Repeated completion does not recopy a ready file. Failed/pending files never appear to learners.
- `DELETE /api/v1/curricula/:id/resources/:resource_id`: staff may abandon an unfinished upload; removes its staging/published orphan objects and pending row. Published resources cannot be abandoned.
- `POST /api/v1/curricula/:id/resources/:resource_id/download`: fresh authorization against active, unexpired enrollment in the matching curriculum, or admin/assigned instructor. Returns an S3 URL expiring within five minutes and no later than the selected enrollment's access expiry. Response is `no-store`; POST avoids offline GET-cache fallback. A downloaded local file remains the learner's copy; a previously issued URL may work until its short expiry.

Use the existing private S3 bucket and authenticated frontend CORS configuration. Do not make course objects public. Staging is isolated under `course_resource_uploads/`; published files use `course_resources/`. Configure a short staging-only object expiration policy operationally to clean interrupted/expired uploads or late PUTs; never apply it to published course files. No storage policy or credentials are changed by this feature. Actual deployed upload and enrolled/unenrolled download checks remain a release rehearsal, using a course-specific bundle and approved test accounts.

## Class files and student folders

Each cohort has shared class files and one private folder per enrolled student (Cohort workspace → Files, the student page's Files tab, and learner Resources). Uploads use the same two-phase S3 flow as learner ZIPs. Allowed: PDF, Word, Excel, PowerPoint, CSV, text, Markdown, ZIP, PNG, JPEG, WebP, MP3, M4A and MP4 up to 100 MB; HTML, SVG, scripts and executables are rejected by extension and MIME type. Downloads are short-lived, uncached and always served as attachments. Folders also hold links (`kind: "link"`) and Learn Docs (`kind: "doc"`, Markdown written and edited in the app), which need no storage, and uploaded files keep a version history. Every item reports `kind`, `external_url`, `link_provider`, `version_number`, `previewable`, `preview_mode`, `review_status` (`none`, `needs_review`, `reviewed`), `reviewed_by_name`, `reviewed_at`, `comment_count`, `doc_version`, `doc_updated_at` (microsecond ISO 8601, docs only), `doc_updated_by_name` and `can_edit_doc`. A paused learner sees `review_status: none` unless the item was reviewed before the pause. Student folders report `needs_review_count`.

- `GET /api/v1/cohorts/:cohort_id/files`: staff get `class_files` (including `staff_only` staged files) and `student_folders` for every active or paused student, even empty ones. Learners get `class_files` visible to students and `my_files` (their own folder), both limited to files available before any pause; never other students' files. `can_upload_personal` is true only while the learner's enrollment is active and unexpired.
- `POST /api/v1/cohorts/:cohort_id/files`: `filename`, `content_type`, integer `file_size`, optional `title`, `folder`, `description`, `visibility` (`students` or `staff_only`, staff only) and `student_id` (omit for a class file). Learners upload only to their own folder while active. Returns the pending file and a presigned POST. Uses the uploads rate limit; 503 without storage.
  With `kind: "link"` and `external_url` it saves a link instead and returns `201 { file }` ready, with or without storage. Only public `https://` addresses up to 2,048 characters are accepted: `http:`, `javascript:`, `data:` and `file:` links, credentials, percent-encoded or non-ASCII hosts, localhost and other single-label or local names, and private (RFC 1918), shared (CGNAT), loopback, link-local, reserved (including 6to4 relay) and non-global or special-purpose IPv6 addresses (2001::/23 except its globally reachable sub-allocations, 6to4, documentation) (IPv4-mapped ones unwrapped) get 422. Changing a link's address restarts its sharing time, so a paused learner never sees a destination changed after their pause. The server sets `link_provider` (`google_doc`, `google_sheet`, `google_slides`, `google_drive`, `figma`, `notion`, `canva`, `loom`, `github` or `web`). Learners add links to their own folder only while active.
- `POST /api/v1/cohorts/:cohort_id/files/:id/complete`: checks the staged object's type and size, copies it to the published key, marks it ready, and deletes staging after commit.
- `GET /api/v1/cohorts/:cohort_id/files/:id/download`: `{ url, expires_in, filename }`; the link never outlives course access. Optional `version_id` downloads an earlier version. Links return 422.
- `GET /api/v1/cohorts/:cohort_id/files/:id/preview`: same access, pause and expiry rules as download, and the same `version_id`. `preview_mode` is `pdf`, `image` (PNG, JPEG, WebP), `audio` (MP3, M4A) or `video` (MP4) with a short-lived inline `url` served with the allowlisted type; `markdown`, `text` or `csv` with up to 512 KB of UTF-8 `text` read by the API (`truncated` when longer), so no storage CORS is needed; or `download_only` (Office files, ZIP, or a text file whose previewed bytes hold null bytes or page markup) with metadata only. HTML, SVG, scripts and XML can't be stored, so nothing is ever served inline as a page.
- `GET /api/v1/cohorts/:cohort_id/files/:id/versions`: ready versions newest first, `current` marking the file's own. Empty until a second version exists. Paused learners see only versions published before their pause, and `current` marks the one they get by default.
- `POST /api/v1/cohorts/:cohort_id/files/:id/versions`: `filename`, `content_type`, integer `file_size`, optional `note` (300 characters). Staff on any published uploaded file; an active learner on a published file they uploaded to their own folder. Returns the pending `version` and a presigned POST; uses the uploads rate limit. History stays empty until the second version publishes.
- `POST /api/v1/cohorts/:cohort_id/files/:id/versions/:version_id/complete`: the same type, size, etag-bound signature and copy checks as `complete`; then, under the file's row lock (and, for a learner, a lock on their enrollment, so a pause that lands mid-publish returns 403 and abandons the version), archives the original upload as version 1 on the first publish, marks the version ready and points the file (`version_number`, `s3_key`, `filename`, `content_type`, `file_size`, `ready_at`) at it. Published versions are numbered 1..n without gaps, even when a later-started upload finishes first. A paused learner keeps reading the newest version published before the pause.
- `PATCH /api/v1/cohorts/:cohort_id/files/:id`: staff change `title`, `description`, `folder`, `visibility` ("Share with students" without re-uploading) and a link's `external_url`; learners edit `title`, `description`, `folder` and a link's `external_url` only on their own items while active. A new address is checked and reclassified.
- `PATCH /api/v1/cohorts/:cohort_id/files/rename_folder`: staff only. `{ from_folder, to_folder }` moves every class file and link in that folder in one statement and returns `{ updated_count, folder }`; student folders are unchanged. 422 for a blank source or a blank or over-80-character name.
- `DELETE /api/v1/cohorts/:cohort_id/files/:id`: staff delete any file; learners only their own uploads. The file and its versions are deleted in one transaction that also queues every stored key in `pending_s3_deletions`; after commit each key is deleted and its queue row cleared, and failures stay queued for the scheduled retry. Links have nothing stored.
- `POST /api/v1/cohorts/:cohort_id/files/:id/copy_to_students`: staff copy a ready class file, link or Learn Doc shared with students into every active student's folder (optional `folder`); staff-only items get 422. Each recipient's enrollment is locked and rechecked before their copy is inserted, so anyone paused, dropped or expired by then is skipped. Returns `copied_count` and `skipped_count`; students who already have a copy are skipped, enforced by a unique index. Links and docs copy without storage; each student gets the doc's current content as their own doc to edit.

### Learn Docs

A Learn Doc (`kind: "doc"`) is Markdown (GFM: headings, tables, task lists) kept on the `cohort_files` row, up to 200,000 characters, with a `doc_version` that every save, rename and restore advances. Null characters and page or script markup (`<script`, `<svg`, `<html`, `<!doctype html`) anywhere but code are refused (422). The check parses the Markdown (Commonmarker, GFM), so fenced, indented and inline code may show HTML, while raw HTML, escaped tags and entity-written tags may not. Docs need no storage and are ready (and shared, unless staged) as soon as they are created.

- `POST /api/v1/cohorts/:cohort_id/files` with `kind: "doc"`: `title` (defaults to "Untitled doc"), `doc_content`, optional `folder`, `description`, `visibility` (staff) and `student_id`. Staff create class docs or docs in any student's folder; active learners only in their own folder. A learner's enrollment is locked before the insert.
- `GET /api/v1/cohorts/:cohort_id/files/:id/doc`: `{ file, doc_content, doc_updated_at, doc_updated_by_name, can_edit_doc, revision_count }`, same access as `download`. A paused learner sees a doc only if it was shared before the pause, and then the newest state saved before the pause, read-only; its title in `index` is projected the same way.
- `PATCH /api/v1/cohorts/:cohort_id/files/:id/doc`: `doc_content`, `base_doc_version`, optional `title`, `summary` and `save_revision`. Staff edit any doc in the cohort; active learners edit docs in their own folder, including copies staff put there, whose `title` they can't change (it is ignored), nor rename or delete them. When `base_doc_version` is missing or the doc was saved since, nothing is saved and 409 returns `error` with the latest `{ file, doc_content, doc_version, doc_updated_at, … }`. An unchanged save is a no-op. Locks, in order: a learner writer's enrollment, the enrollments of everyone who can read the doc (its student, or the cohort's for a class doc), then the doc. A pause locks the enrollment before stamping `paused_at`, so it lands wholly before or after a save and a paused learner keeps exactly the state they had; a paused learner gets 403.
- `PATCH /api/v1/cohorts/:cohort_id/files/:id` renaming a doc is a doc save: it needs `base_doc_version` (409 otherwise), advances `doc_version` and keeps the old title and content as a revision.
- Revisions (`cohort_doc_revisions`) are states the doc really had, numbered 1..n under the doc's row lock and stamped with when the doc had them. The first edit keeps the original as revision 1 and the edit as revision 2. After that, the state being replaced is kept when another editor saves, when it has rested for 10 minutes, or when a learner who can read the doc paused after it was saved (so they keep exactly what they had); the new state is kept on a change of editor, when the newest revision is older than 10 minutes, and on every `save_revision: true` save or restore.
- `GET /api/v1/cohorts/:cohort_id/files/:id/revisions`: up to 100, newest first, without content; `GET …/revisions/:revision_id` adds `content`. Paused learners see only revisions saved before their pause (404 for later ones).
- `POST /api/v1/cohorts/:cohort_id/files/:id/revisions/:revision_id/restore`: `base_doc_version`; same permissions, locks and 409 as saving. The state it replaces is always kept as a revision first, then the revision's content (and title, for anyone who may rename the doc) becomes current and is recorded as a new revision ("Restored revision N").

### Review status and comments

Every student-visible item in a student's folder has a review status and a comment thread between that student and cohort staff. Class files and staff-only items have neither (422).

- `PATCH /api/v1/cohorts/:cohort_id/files/:id/review`: `{ review_status }`. An active learner sets `needs_review` or `none` on items in their own folder (403 for `reviewed`); staff set any status on any student's item. `reviewed` records `reviewed_by` and `reviewed_at`; other statuses clear them.
- `GET /api/v1/cohorts/:cohort_id/files/:id/comments`: oldest first, with `can_comment` and each comment's `can_delete`. Paused learners see only comments written before their pause.
- `POST /api/v1/cohorts/:cohort_id/files/:id/comments`: `{ body }`, up to 4,000 characters; the active learner whose folder it is, or staff. Shares the messages rate limit. `DELETE …/comments/:comment_id`: authors remove their own (while they can write); staff remove any.
- Learner writes (review changes, comments, doc saves and restores) lock the learner's enrollment before the file; paused, completed and expired learners get 403. With both locks held, review changes and comments recheck that the item is still a student-visible student-folder item (422) and the learner still active, deadline included (403).
- Learner reads of the file list, docs, revisions and comments run in one REPEATABLE READ snapshot that re-reads the enrollment first, so a pause committing mid-request never pairs active access with content saved after it.
- Notifications (`notification_type: "cohort_file"`, one per person per file, refreshed, marked unread and stamped with the event's time) go out after the write commits, and a delivery failure never undoes the write. Their text never holds a file title or comment ("New file comment", "File reviewed", "File ready for review"), and native clients don't keep them in the offline cache. A learner asking for review, uploading a new version of an item waiting for review, or commenting notifies cohort staff (`/admin/cohorts/:id?tab=files&student=:student_id&file=:id`); staff marking an item reviewed or commenting notifies the learner while they are active (`/resources?cohort_id=:id&file=:id`). Those links open the item; `destination` is null so clients follow the path. File notifications are listed only to people who can still open the file: staff of its cohort, or the learner whose student-visible item it is while enrolled, and for a paused learner only events from before the pause; deleting the file deletes them.

### Curriculum template files, imports and auto-copy

A curriculum keeps template files, links and Learn Docs (`curriculum_files`, same kinds, types and checks as cohort files) that every new cohort on it starts with. A cohort gets its own class copy of each ready template when it is created (uploads only while storage is configured; a storage failure never stops the cohort being created), so editing or deleting a template changes no cohort. Each class item names where it came from in `source_curriculum_file_id` or `source_cohort_file_id`, and partial unique indexes keep each template, and each other cohort's item, to one class copy per cohort.

- `GET /api/v1/curricula/:curriculum_id/files`: admins, and instructors teaching a cohort on the curriculum; learners get 403. `{ files, folders, storage_configured, can_manage }`.
- `POST /api/v1/curricula/:curriculum_id/files` (upload, presigned POST), `POST …/files/:id/complete`, `POST …/files/links`, `POST …/files/docs`, `PATCH …/files/:id`, `DELETE …/files/:id` (`pending_only` abandons an unfinished upload): admins on draft and active curricula (archived: 422). Writes hold the curriculum `FOR SHARE` first. `complete` checks size, type and etag-bound first bytes, copies to the published key with no transaction open, then publishes under the locks; an upload abandoned meanwhile has its copy removed (404), as does one whose curriculum was archived or deleted meanwhile (422, removed unless a pending row still names it). Deleting queues both keys in the same transaction. A doc's content or title change needs `base_doc_version` (409 with the latest doc).
- `GET …/files/:id/doc`, `GET …/files/:id/download`, `GET …/files/:id/preview`: admins and the curriculum's instructors.
- `auto_copy_to_students` (templates and class items shared with students): every active, unexpired learner gets their own copy in their folder, and so does every learner who enrolls or is made active again later (enrollment creation and reactivation from any path, after the enrollment commits; a storage problem never fails the enrollment). Refused (422, and by database check constraints) on `staff_only` items and student-folder items, unless it is being turned off. These copies use `source_file_id` like `copy_to_students`, so the existing one-copy-per-student index keeps both paths to one copy. `PATCH /api/v1/cohorts/:cohort_id/files/:id` with `auto_copy_to_students: true` copies to current learners at once and returns `auto_copied_count`.
- `POST /api/v1/cohorts/:cohort_id/files/import_curriculum`: staff. Imports the ready templates this cohort doesn't have yet, then auto-copies new auto-copy items. `{ imported_count, skipped_count, failed_count, auto_copied_count, files }`: `skipped_count` is items already here, `failed_count` uploads storage couldn't copy (or no storage), which another import retries.
- `POST /api/v1/cohorts/:cohort_id/files/copy_from_cohort`: staff with access to both cohorts (403 otherwise; the same cohort is 422). `{ source_cohort_id }` copies the source's ready class items, never its student folders. `{ copied_count, skipped_count, failed_count, auto_copied_count, files }`, counted the same way.
- Storage copies always run to a fresh key before any row lock or transaction; the row is then inserted in a short transaction (the learner's enrollment locked and rechecked, then the class item held `FOR SHARE` and rechecked: still ready, shared with students and, for an automatic copy, still auto-copy; or, for a class import, the cohort row held `FOR SHARE`). `Cohort#destroy` locks its row `FOR NO KEY UPDATE` first: that waits for imports but not for the `FOR KEY SHARE` a learner copy's insert takes, so a deletion and a copy that already holds an enrollment never deadlock. A skipped or failed insert deletes or queues the copied object.

### Folder ZIP downloads

`GET /api/v1/cohorts/:cohort_id/files/export_zip?scope=…` streams a folder as one ZIP (`application/zip`, `Content-Disposition: attachment`, `Cache-Control: private, no-store`, `X-Content-Type-Options: nosniff`) with its own rate limit (`exports`, 20 per 10 minutes). Learners may use only `scope=my_files`, as they can read it (a paused learner gets the versions and doc states from before the pause); staff use `scope=class` or `scope=student&student_id=` (an enrolled student, 422 otherwise). Optional `folder` narrows to one folder. Docs become `<folder>/<title>.md` (`# <title>` then the Markdown), a folder's links one `<folder>/Links.md` list, and uploads keep their filenames. Names are made ASCII and cleaned of slashes, `..`, control characters and leading dots; duplicates become `name (2).ext`. Without storage, uploads are left out with a `README.txt` note (503 when only uploads would be exported). 422 for an empty export, more than 100 items (at most 101 rows are read), or more than 100 MB (checked on stored sizes before any download, then on every byte written: uploads, docs, `Links.md` and the README). The archive is built in a temp file that is deleted once the response is sent or building fails.

Staging is under `cohort_file_uploads/`; published files use `cohort_files/cohort_<id>/shared/` or `.../student_<id>/`. Template uploads use `curriculum_file_uploads/curriculum_<id>/` and `curriculum_files/curriculum_<id>/`. The same staging-only expiration policy applies. Object deletions that fail after a file or cohort is deleted, or after a copy rolls back, are queued in `pending_s3_deletions` and retried hourly by the scheduled tick (`s3_cleanup_retries`) with backoff; expired pending uploads and pending versions are purged under the row lock, so a publish that commits first is kept, and both their staging and destination keys are queued in the deleting transaction and cleaned after it commits; a key stays queued until storage has actually deleted it, including while storage is not configured. Published versions are never purged; deleting a file (or its cohort) cleans every key its versions used.

## Enrollment access deadlines

Learner read access requires an active or completed enrollment whose snapshotted `access_expires_at` is unset or still in the future. An explicit `cohort_id` follows the same deadline as automatic cohort selection. Expired courses disappear from the learner cohort switcher, workspaces, recordings, and cohort announcements; selected-course dashboard, lesson, module, recording, workspace, and weekly-plan requests return `403`. Completed program enrollments without a deadline retain read-only history. Staff retain their existing role and cohort authorization.

New lesson-video and recording stream URLs expire no later than the enrollment's access deadline. Recording progress writes require an active, unexpired enrollment. These rules use the enrollment's agreed terms; changing cohort defaults does not rewrite existing deadlines.


## Self-paced course purchases

- `GET /api/v1/course_offerings` is public. Each listed offering supplies its ID, `checkout_available`, and for CSG self-paced offerings `purchase_terms_required`, `purchase_terms_version`, and `purchase_terms_text`; checkout remains subject to server readiness and school-wide sales controls.
- `POST /api/v1/course_checkouts` accepts `cohort_id` (plus `purchase_terms_version` and `confirmed_adult: true` when required for CSG self-paced offers) for a signed-in student. Return URLs retain the offering and purchase IDs. The server validates the selected offering before creating or resuming checkout and refuses with `422` (`code: "purchase_terms_required"`, with current `purchase_terms` when set) if a CSG self-paced fresh attempt or unaccepted open attempt lacks current terms acceptance or 18-or-older confirmation. An open session with recorded acceptance resumes on its accepted terms when called without a version or with the matching version, even if staff edit the terms text; sending a different `purchase_terms_version` against an already open accepted attempt returns `409` (`code: "checkout_already_open"`) without changing the open session or its acceptance.
- `GET /api/v1/course_checkouts` lists the current student's pending and expired purchases and purchases with unresolved payment alerts (`id`, `cohort_id`). An optional `payment_state` of `processing` or `needs_help` directs the student to the payment status page. The list and status response include `checkout_closed: true` when that student cannot resume. The list may also include `available_cohort_ids` for courses this student can buy even though public checkout is unavailable.
- CSG admins manage self-paced sales in Course offering. The cohort detail includes `course_sales` with the current `revision`, `test_student_email` and any `blocked_reason`. Send that revision as `sales_revision` on the cohort PATCH. Set `public_checkout_enabled` to true with the active student's exact `test_student_email` to test checkout. Send a null email to open sales to everyone after the test purchases are resolved. Set the switch to false to close sales and keep the current student selection. Existing buyers keep access.
- `GET /api/v1/course_checkouts/:id/status` accepts a purchase ID or Checkout Session ID. Student ownership is required; another account's ID returns 404. It reads local fulfillment records, never Stripe, and disables caching. Response: `{ status, can_resume, can_continue, purchase_id, cohort: { id, name, slug, unlisted }, enrollment_id }` plus optional `purchase_terms: { version, text }` when continuing or resuming a CSG self-paced checkout requires accepting the current terms. Status is `pending`, `processing`, `needs_help`, `starting`, `setup_failed`, `fulfilled`, `failed`, or `refunded`; only `fulfilled` supplies an enrollment with current read access. Expired, disputed, or paid-without-access records require recovery and report `failed`. A definitive failure before session creation reports `setup_failed` and is safe to retry. A session-less uncertain request reports `starting`: stop polling, offer explicit same-attempt resumption only when `can_resume`, otherwise show the optional ISO timestamp `retry_at` in Guam time and refresh status then. When `can_continue` is true, offer to check the last try before starting another checkout. If none apply, contact support. A completed payment awaiting confirmation reports `processing`. A payment requiring review or past its safe retry window reports `needs_help`. Neither offers another payment. A confirmed expiry that allows restarting a limited checkout includes `checkout_expired: true`. A failed bank payment includes `bank_failed: true`.
- `POST /api/v1/course_payment_events/:id/check` lets a school admin check the sessions and payments for an unmatched alert. It returns findings, a revision and whether the alert can be marked as checked.
- `POST /api/v1/course_payment_events/:id/resolve` takes that revision and a note. It checks Stripe again, records the admin and the findings, and returns the updated checkout state. A newer alert returns 409. An unresolved payment or missing note returns 422.
- Signed payment/expiry webhooks update local state even while new sales are disabled. Confirmation pages must never start another payment while status is pending or uncertain.
- Admin cohort responses include `offering_readiness` (active curriculum, price, verified price, assigned active support instructor, published lesson content within the selected modules, active cohort, and `purchase_terms_set` for CSG self-paced offers). Cohort updates accept display price, Stripe price ID, visibility, support instructor, access months, support weeks, and `purchase_terms_text` (whose version updates automatically when the text changes). Checkout visibility defaults off; readiness and global sales controls still gate actual checkout. Admins can create a self-paced cohort using New cohort → Delivery → Self-paced course; checkout visibility stays off while they configure the offering. Purchase terms and buyer acceptance (version, stored text, SHA-256 digest, 18-or-older confirmation, and timestamp) are recorded per fresh checkout attempt, including a retry after failure or confirmed expiry; open and paid attempts preserve their agreed terms. Null legacy terms are filled from current cohort defaults on first touch/fulfillment, without changing existing absolute entitlement dates.

### Legacy recording compatibility

The former `PATCH /api/v1/cohorts/:id/recordings` settings-list writer is retired. Raw `settings` payloads on cohort create/update are rejected with `422`; supported announcement, link, and module configuration editors keep their dedicated endpoints. Web and native recording managers use the first-class recording endpoints. Existing cohort-settings recordings remain readable through the legacy adapter; promoted entries are deduplicated by `legacy_key`, and `legacy_item_key` keeps old links working. Do not reorder or edit the stored legacy array: its ordinal positions form link identities. New recordings and edits belong in the first-class library. Cohort links remain cohort-scoped settings; course ZIP files belong to the reusable curriculum.

## Home-base digest integration

`GET /api/v1/home_base/digest` accepts only a dedicated admin-owned digest token in
`Authorization: Bearer <token>`, separate from Clerk. It returns `generated_at` plus
capped lists of unread DMs/mentions, pending help, latest submissions awaiting grading,
upcoming owned meetings, and due owned follow-ups. It never marks messages read.
Under school activation (`ACTIVE_SCHOOL_SLUGS`), it scopes through `SchoolContext` to
the requested `X-School-Slug` (if sent) or to the token owner's active `admin` schools
(keeping the primary school—CSG when present—at the top level and adding an optional
`schools` array when the owner administers multiple activated schools).
See [Home-base digest](HOME_BASE_DIGEST.md) for fields, token tasks, privacy, validation,
and the lead's post-merge activation steps.

## Assistant tokens

An admin can let their own assistant (for example `scripts/hafa` or a home-base agent)
read class queues, post messages or help replies, or grade submissions **as that admin**
without a Clerk session. The credential is an `AgentPostingToken`: prefix `csg_ap_`,
SHA-256 digest at rest, plaintext shown once, owned by an accepted, active admin, with
one or more explicit scopes from `read`, `messages:write` (default), and `grading:write`.
Only the allowlisted endpoints documented in [Agent CLI](AGENT_CLI.md) accept `csg_ap_`
tokens; every other Clerk-authenticated endpoint rejects `csg_ap_` with `401`, missing
scopes return `403` (`code: "forbidden_scope"`), and a home-base `csg_hb_` token cannot
use these routes. Write-only tokens (without `read`) receive minimal responses on
`POST /api/v1/help_requests/:help_request_id/replies` (`help_request.{id,status,updated_at}`,
`reply.{id}`, `replayed`) and `PATCH /api/v1/submissions/:id/grade`
(`submission.{id,grade,updated_at}`), while `POST /api/v1/agent/messages` always echoes
only the message just posted.

### `POST /api/v1/agent/messages`

| Header | Required | Notes |
|--------|----------|-------|
| `Authorization: Bearer csg_ap_...` | Yes | The only credential this endpoint accepts. |
| `Idempotency-Key` | Yes | 8–64 characters from `A-Z a-z 0-9 . _ : -`. Reuse it for every retry of one message. An `idempotency_key` query or body field also works. |

**Body** (send exactly one destination):

```json
{
  "direct_conversation_id": 12,
  "channel_id": null,
  "recipient_user_id": null,
  "workspace_id": null,
  "body": "**Reminder:** demo day is Friday.\n\n- bring your laptop",
  "thread_root_id": null,
  "mention_user_ids": [],
  "send_push": true
}
```

- `channel_id` and `direct_conversation_id` match the normal create endpoints.
  `recipient_user_id` resolves the owner's existing one-to-one conversation with that
  person (add `workspace_id` when there is more than one). The token never creates
  conversations.
- `body` uses the same Markdown pipeline and 5,000-character limit as messages sent
  from the app. `thread_root_id` posts a thread reply. Attachments are rejected.
- Authorization is the normal `can_post?` check for the owner, and the owner must
  have accepted the current Community Guidelines. Delivery runs through the shared
  create path, so realtime events, notifications, push and unread counts behave
  exactly like a message the owner typed.
- Responses: `201` created; `200` replay of the same key with the same content; `409`
  same key, different content; `401` missing, unknown, revoked or expired token,
  or an owner who is no longer an active admin; `403` destination not allowed or
  terms not accepted; `404` destination not found; `422` invalid input; `429` more
  than 30 posts per minute for this token. The response echoes only `id`, `channel_id`,
  `direct_conversation_id`, `thread_root_id`, `body`, `sent_via_label` and `created_at`.
- `503` means the message was saved but realtime or notification delivery is still
  pending (inline-job deployments only). Retry with the same `Idempotency-Key`: the
  retry finishes delivery and replays the message. A new key posts a second message.

```bash
curl -sS https://api.example.com/api/v1/agent/messages \
  -H "Authorization: Bearer csg_ap_REPLACE_WITH_YOUR_TOKEN" \
  -H "Content-Type: application/json" \
  -H "Idempotency-Key: $(uuidgen)" \
  -d '{"recipient_user_id": 42, "body": "Your **demo** is scheduled for 3 PM."}'
```

Each message stores `agent_posting_token_id` and a `sent_via_label` snapshot of the
token name. Message JSON and realtime payloads include `sent_via_label` (otherwise
`null`). The web shows a small "Sent via <label>" marker; the mobile renderer does
not show it yet.

### Managing tokens (admin, Clerk session)

| Method | Path | Description |
|--------|------|-------------|
| `GET` | `/api/v1/agent_posting_tokens` | List your own tokens (name, scopes, status, created, last used, expiry, revoked). |
| `POST` | `/api/v1/agent_posting_tokens` | `{ "name": "Home base", "expires_in_days": 90, "scopes": ["read", "messages:write"] }` (`expires_in_days` 1–365 or `null`; `scopes` defaults to `["messages:write"]` and accepts any non-empty subset of `read`, `messages:write`, `grading:write`). Returns the plaintext `token` once. Maximum 10 active tokens. |
| `PATCH` | `/api/v1/agent_posting_tokens/:id/revoke` | Revoke one of your tokens. Effective immediately. |

The web UI is under **Admin → School settings → Assistant tokens** (admins only).
Console fallback: `bin/rails "agent_posting:tokens:create[USER_ID,Home base,90,read messages:write]"` prints
the secret once (omitting the 4th argument defaults to `messages:write`);
`bin/rails "agent_posting:tokens:revoke[TOKEN_ID]"` revokes it.

**Security notes.** A token can only call the allowlisted endpoints covered by its
granted scopes (`read`, `messages:write`, `grading:write`; see [Agent CLI](AGENT_CLI.md))
and is pinned to its school. It cannot edit or delete messages, react, upload files, open
realtime connections, manage users or tokens, or call any off-allowlist endpoint. Anyone
holding it can act as the owner within those scopes, so keep it in the assistant's secret
store, grant only the scopes needed, give it an expiry, and revoke it from Settings if it
might have leaked. Owners who stop being active admins disable their tokens automatically.
The rate limit is held per API process (memory store): 120 reads/min, 30 messages/min, and 30 help replies and grades/min per
token, so with several processes the effective ceiling scales with process count.


### School timezone in the session bootstrap

`POST /api/v1/sessions` includes the school configuration alongside `user` and
`enrollments`:

```json
{
  "school": {
    "time_zone": "Pacific/Guam",
    "time_zone_label": "ChST"
  }
}
```

`time_zone` is the configured IANA identifier. `time_zone_label` is the short
label at API boot (Guam always uses `ChST`). For DST zones, format an instant
using its own date-specific short label. No separate public configuration read
is required: signed-out course offerings include their own response-target copy.

Private-meeting cohort payloads include `timezone`, the saved PrivateMeetingConfig zone. Existing configs retain their saved timezone when SCHOOL_TIME_ZONE changes; clients use this zone for week membership and boundaries, falling back to the school zone for older payloads.

### Session school configuration

`POST /api/v1/sessions` returns the following public `school` configuration beside
`user` and `enrollments` (all fields are strings):

```json
{
  "school": {
    "name": "Code School of Guam",
    "product_name": "CSG Learn",
    "support_email": "codeschoolofguam@gmail.com",
    "site_url": "https://codeschoolofguam.com/",
    "time_zone": "Pacific/Guam",
    "time_zone_label": "ChST"
  }
}
```

The four brand fields are additive. Older cached clients may lack them. See
[BRANDING.md](BRANDING.md) for environment variables and build-time client defaults.

## Feature settings (C-7, C-3, A-5)

Admin-only `GET/PATCH /api/v1/feature_settings` manages school defaults.
Admin-only `GET/PATCH /api/v1/cohorts/:cohort_id/feature_settings` manages overrides.
Responses contain `features` (resolved booleans), `defaults` (school values),
`overrides` (known cohort values), `cohort` (`{ id, name }` or null), and `public_catalog_mode`.

PATCH accepts a complete `features` map. Values are `true` (On), `false` (Off),
or `null`/omitted (Inherit). Unknown keys are ignored; nonboolean values for known keys return 422.
Every switch defaults On; cohort overrides take precedence. Other cohort
settings are preserved. Keys: `private_meetings`, `office_hours`, `recordings`,
`class_channels`, `knowledge_checks`, `help_requests`,
`github_sync`, `announcements`, `interventions`, `learning_plans`.
On retains existing role, delivery-mode, enrollment and publication restrictions.

School PATCH also accepts `public_catalog_mode`: `automatic` (default, show when
checkout-ready offerings exist), `always`, or `hidden`. Unauthenticated
`GET /api/v1/course_offerings` includes this mode; it controls link visibility,
not catalog access or checkout eligibility.

Session `school.features` supplies defaults. Session enrollment cohorts,
accessible cohorts, cohort details/home and dashboard cohorts supply resolved
features. Learner `capabilities.features` supplies the same resolution on
lesson/dashboard/weekly-plan payloads. `capabilities.live_support` identifies
whether the delivery mode supports live support.

Disabled learner office hours, recording reads/playback/progress, individual
help reads/writes, meeting booking/rescheduling, knowledge-check attempts and
GitHub-check reads return 403 with `code: "feature_disabled"` and `feature`.
Aggregate lists omit disabled cohort entries. Staff management remains available;
existing meeting cancellation is allowed. GitHub background imports honor Off.
Clients refresh session/cohort data to receive changes. No data is deleted.

Private calendar links pause with `calendar_subscriptions`: while it is Off,
feeds return 404 and holders cannot issue or replace a link, but
`DELETE /api/v1/calendar_subscription` (and the cohort staff equivalent) still
revokes the holder's own link. `GET` reports a paused link as
`{ available: false, active: true, paused: true, generation }`. While the
school switch is Off, school `GET/PATCH` responses include
`paused_calendar_links` (count of unrevoked links, omitted when zero). Turning
the switch back On while links are paused requires `paused_calendar_links:
"restore"` (old links work again) or `"revoke"` (every paused link in the school
is revoked in the same transaction, audited as
`calendar_subscriptions.paused_links_revoked` with the count); without it the
PATCH saves nothing and returns 409 `paused_calendar_links_choice_required`
with the count.

Every successful settings save atomically creates `FeatureSwitchChange` with
actor, optional cohort, before/after values and timestamps. Snapshots retain the
cohort id and name after deletion; a null association with a cohort snapshot
means a deleted cohort, not school scope. No audit UI is currently exposed.
The singleton is cached per request and created lazily in a savepoint. Reads
fall back to in-memory defaults if creation fails; the next request retries.
The additive migration uses transaction-local lock timeout.

Knowledge checks Off keeps lesson content visible and allows ordinary progress completion without answering the check. GitHub sync Off converts synced exercise submissions to text submissions: learners can paste code or a repository URL for review. Existing grading remains available. The Interventions switch hides the staff support queue case/follow-up UI only; it does not disable intervention APIs or delete records. Course community is deferred to AS-9 and has no switch here. Unknown stored keys are ignored.

## Generated transport types

`docs/openapi.json` is the hand-maintained OpenAPI 3.1 source for the migrated
notification, activity, help, recording, lesson, submission, progress, messaging,
workspace, session/profile, safety, push preference and feature settings responses.
It describes wire JSON, including role-dependent omissions and null values; client
view models and endpoints outside `paths` remain handwritten. Keeping a reviewed
schema avoids making Rails serializer implementation details the public contract.

To migrate an endpoint:

1. Inspect every successful response variant in its controller/serializer (student,
   staff, empty, populated, legacy and nullable cases). Add reusable schemas under
   `components.schemas`, then its method, path and success statuses under `paths`.
   Use required fields for guaranteed wire keys and optional fields for conditional
   keys. Keep objects closed except intentional arbitrary metadata/maps.
2. Add real request tests for each documented success status. All covered successful
   integration responses are checked automatically by `test/support/openapi_contract.rb`.
   `OPENAPI_COVERAGE=1 PARALLEL_WORKERS=1 bin/rails test` also fails if a documented
   response or component schema has no validated non-null instance. Request-only
   schemas have an explicit commented allowlist in the helper. Empty arrays and
   null branches do not exercise their referenced component. Shared JSON errors are
   validated across API requests, and all five statuses must be exercised too.
3. In `web/`, run `npm ci` and `npm run api:generate`. Commit both generated copies:
   `web/src/types/api.generated.ts` and `mobile/src/lib/api.generated.ts`. Replace
   handwritten transport definitions with aliases to `components['schemas'][...]`;
   keep package-local imports so Metro and Vite never import the other client.
4. Run `npm run api:check` in `web/` (also in CI). It generates fresh output in memory
   and compares **both** files byte-for-byte, catching stale or unequal twins.
   Run both clients' checks and exports after changing the contract.

Playback PATCH request schemas include the additive `watch_credit_version` marker
from #249; older clients may omit it. No payload changes are needed to regenerate.

### Voice dictation and class context

CSG defaults to on. Other schools default to off, and only the platform owner can
enable dictation for those schools. School admins can disable it. An assigned
instructor or school admin can disable learner dictation in a class through that
class's feature settings. Classes inherit the school's availability by default.

Learner transcription requests carry the cohort ID from the conversation or
learning activity. The API verifies the learner has access to that cohort and
applies its setting, even when the learner belongs to other cohorts. If a
request has no class context and any of the learner's accessible classes has
dictation off, the API refuses the request and clients hide the microphone.
School availability applies in every context. Scoped session enrollments include
`cohort.features.voice_dictation: false` for readable classes with an explicit
opt-out.
