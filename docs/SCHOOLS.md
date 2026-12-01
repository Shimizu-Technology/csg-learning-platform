# Schools and school memberships (Hafa Class wave 1)

This is the first, additive step toward several schools on one deployment
(see the reviewed multi-school architecture, Nov 29, 2026). It adds two tables
and a separate bootstrap command. Sign-in, `users.role`, invites, cohorts,
Clerk and every provider path are unchanged. Since W3-A, memberships choose a
person's **brand** only (see [Per-school brand](#per-school-brand-w3-a)); they
still grant no access.

## Tables

| Table | Holds | Database rules |
| --- | --- | --- |
| `schools` | Immutable ID, stable URL slug, display name, IANA time zone | Unique slug; slug is lowercase words joined by single hyphens, 2–63 characters; name is not blank and at most 120 characters; time zone is not blank. `schools_csg_is_id_1`: ID 1 is `csg` and `csg` is ID 1, both ways. The ID sequence starts at 2. |
| `school_memberships` | One global person's role and state in one school | Foreign keys to `schools` and `users`; unique `(school_id, user_id)`; role is `student`, `instructor` or `admin`; state is `pending` (default), `active`, `paused` or `revoked`. |

The model also checks the time zone with TZInfo, so Rails-only names such as
`Eastern Time (US & Canada)` are rejected. A slug cannot change after the
school is created, and `admin`, `api`, `app`, `auth`, `edit`, `health`, `new`
and `www` are reserved.

`User` stays the global Clerk identity. A person can hold different roles in
different schools. A membership never changes `users.role`, which stays the
live CSG role until the scoped authorization slice moves request checks onto
memberships. A school with memberships cannot be destroyed.

## IDs

CSG is always ID 1, inserted with that explicit ID by the bootstrap below. The
migration starts `schools_id_seq` at 2, so a generated ID never takes 1: a
school created before the bootstrap gets 2 or higher, and CSG can still claim 1
afterwards. The bootstrap never reads ahead of or rewinds the sequence.

`db/schema.rb` cannot record a sequence start on its own.
`config/initializers/schema_sequence_starts.rb` writes
`execute "ALTER SEQUENCE schools_id_seq START WITH 2 RESTART WITH 2"` into every
dump, so `db:schema:load` (CI, tests, fresh databases) reproduces it.
`test/config/schema_sequence_starts_test.rb` fails if it goes missing.

Look CSG up as `School.csg` (ID 1), never by name. Future provisioning code that
needs CSG to exist first must check `School.csg` itself; nothing in the schema
forces that order.

## Production runbook (Render Shell)

The Render Shell for the API opens in `api/`. **Make sure no other deploy, manual
migration or schema command is running**, and do this on a day Leon is
available. It needs Leon's approval.

### 1. Deploy (the merge)

Render's build runs `bundle install && bundle exec rails db:prepare`. On the
existing production database that applies pending migrations, so merging this PR
creates both tables on the next deploy. It runs in one transaction with
`SET LOCAL lock_timeout = '5s'` and `statement_timeout = '30s'`. The
`school_memberships → users` foreign key is the last statement, so its
`SHARE ROW EXCLUSIVE` lock on `users` (which briefly blocks writes to users) is
held only at the end. If a lock is not granted within 5 seconds, the whole
migration rolls back, leaving no partial tables and no recorded version, and
the deploy fails. Retry the deploy. Without `MIGRATION_DATABASE_URL`, migrations
run on the pooled URL with advisory locks off (see DEPLOYMENT.md), which is why
nothing else may overlap.

After the deploy, check:

- `https://learn-api.codeschoolofguam.com/health` returns 200.
- `https://learn-api.codeschoolofguam.com/api/v1/ready` returns `status: ok` and
  `database: ok`.
- A CSG sign-in on web works as before.

### 2. Preview

Every command sets all three flags, so nothing left over in the shell can turn a
preview into a write or an apply into a preview.

```bash
APPLY=0 DRY_RUN=1 CONFIRM= bundle exec rails schools:bootstrap_csg
```

Expected JSON: `"status": "would_create"`, `"applied": false`, `"school": null`,
`"next_generated_id": 2`, `"schools_count": 0`.

### 3. Apply

```bash
APPLY=1 DRY_RUN=0 CONFIRM=csg-school-1 bundle exec rails schools:bootstrap_csg
```

Expected: `"status": "created"`, `"applied": true`,
`"school": {"id": 1, "name": "Code School of Guam", "slug": "csg", "time_zone": "Pacific/Guam"}`,
`"next_generated_id": 2`, `"schools_count": 1`.

### 4. Verify

```bash
APPLY=0 DRY_RUN=1 CONFIRM= bundle exec rails schools:bootstrap_csg
```

Expected: `"status": "already_present"`, `"applied": false`, the same `school`,
`"next_generated_id": 2`, `"schools_count": 1`.

Ship no code that reads `schools` or `school_memberships` until step 3 is done.
Such code must fail closed when the CSG row is missing.

### Bootstrap rules

- It reads and writes only `schools`. It never touches users, roles or
  memberships. `SCHOOL_NAME` does not affect the row: the name is
  `SchoolBrand::DEFAULT_NAME`.
- Every apply needs `CONFIRM=csg-school-1`, in every Rails environment, because
  a development shell can still point `DATABASE_URL` at production.
- `APPLY` and `DRY_RUN` accept only empty, `0` or `1`. Anything else (for example
  `APPLY=true` or `DRY_RUN=false`) aborts before any query. `DRY_RUN=1` wins over
  `APPLY=1`.
- Before any write it checks the catalog for both tables and the
  `schools_csg_is_id_1` constraint. It holds a transaction-scoped advisory lock,
  so two concurrent applies cannot both insert.

| Situation | Result |
| --- | --- |
| Clean database | `would_create` (preview) or `created` |
| CSG present and matching | `already_present`, untouched |
| CSG present with a different name or time zone | refused: `attribute_drift`, nothing overwritten |
| Another school holds ID 1, or `csg` sits at another ID | refused: `id_taken` / `slug_taken` (the check constraint normally makes this impossible) |
| A table or the guard constraint is missing | refused: `schema_not_ready` |
| Apply without the exact confirmation | refused: `confirmation_missing` |
| A flag other than empty, `0` or `1` | refused: `invalid_flag` |

A refusal prints `{"status":"refused","reason":...}` and exits nonzero.

## Rollback

**Production default: roll back the application and leave the additive tables
in place.** No released code depends on them, so older code runs fine beside
them.

`db:migrate:down VERSION=20261129130000` is still supported for local and
staging use, or an approved incident. It locks both new tables, then refuses
while `school_memberships` has rows or any school other than CSG exists. In
production it needs:

- A maintenance window: dropping the `users` foreign key takes `ACCESS EXCLUSIVE`
  on `users` (its foreign-key triggers), which blocks every read and write on
  users while it waits and runs.
- A release from before this PR serving traffic afterwards. Restarting this
  release is not enough: `User` declares `has_many :school_memberships`, so
  removing a pending invite would query the dropped table and return a 500.
  Drain traffic, run `down` from a checkout that contains the migration, then
  resume only with fresh processes on the pre-#385 release. Check that
  pending-invite removal works on that release and schema in staging first.

A dropped CSG row is recreated with the same bootstrap after re-adding the tables.

## Next-slice hazards

- **Invite cancellation.** Removing a pending invite calls `safe_to_hard_delete?`.
  A membership blocks hard deletion, so once memberships exist,
  `DELETE /api/v1/users/:id` falls through to the global `User#archive!`. That
  is correct for CSG-only today, but the invite slice must cancel at the
  membership level (revoke that school's membership) and never archive a user
  who is active in another school.
- **Backfill and authorization.** Creating memberships from `users.role`, and
  moving any check onto memberships, depend on the wave 0 route and role
  inventory and are separate approved steps.
- **Fresh dev and staging databases.** Seeds do not create CSG. Run the
  bootstrap there too.

## Per-school brand (W3-A)

A school's name, logo, accent, support email, email sender name and time zone
live on its `schools` row. One rule decides whose brand a person sees, in
`SchoolBranding.school_for` (`api/app/services/school_branding.rb`):

| Person | Brand |
| --- | --- |
| Exactly one **active** membership, in a school other than CSG | That school's |
| No membership; only pending, paused or revoked ones; two or more active | The deployment brand (CSG's today) |
| An active CSG membership | The deployment brand |

Production has no active memberships, so CSG learners and staff see exactly
what they see today. CSG's brand stays on the deployment settings
(`SchoolBrand`, `VITE_*`, `EXPO_PUBLIC_*`; see BRANDING.md); its row leaves the
brand columns null and the editor will not change it. Later waves extend
`school_for` (a school chooser for people in several schools, the school that
owns a cohort) without changing its callers.

### Columns (migration `20261129140000_add_brand_to_schools`)

All nullable, on `schools` only; no rows written. Database checks mirror the model.

| Column | Rule | When null |
| --- | --- | --- |
| `name` (existing) | Display name, up to 120 characters | — |
| `short_name` | Up to 60 characters | The name |
| `logo_url` | `https://` URL with a host and no user or password, or an app path such as `/logos/x.svg` (not `//host`) | A letter tile on the accent |
| `accent_color` | Lowercase `#rrggbb`, at least 3:1 against white (WCAG non-text contrast). Email buttons and links use `action_color`, the accent darkened to 5.1:1 on white (`#0b98d8` → `#0874a4`). The app derives its full light and dark palette from the accent (`web/src/lib/schoolPalette.ts`, see below) | The build palette |
| `support_email` | An email address | `PLATFORM_SUPPORT_EMAIL` (`support@shimizu-technology.com`) |
| `email_sender_name` | Up to 80 characters; no quotes, `<`, `>`, `@`, backslashes, control characters or `=?` (the encoded-word opener) | `<short name> via <platform name>`, with unsafe characters removed; the platform name alone if nothing is left |
| `time_zone` (existing) | IANA zone | — |

The migration runs in one DDL transaction with `lock_timeout` 5s and
`statement_timeout` 30s and locks only `schools`. Rollback
(`db:migrate:down VERSION=20261129140000`) drops the five columns and their
checks; nothing else reads them, so rolling back the release first is safe.
**It is a production schema change**, so it joins #385 in Leon's approval batch.

This is the first code that reads `schools` and `school_memberships`. Ship it
after the CSG bootstrap (runbook step 3). It fails closed regardless: while the
CSG row is missing, `school_for` ignores memberships and everyone sees the
deployment brand.

### Where the brand shows

- **Session:** `POST /api/v1/sessions` keeps its flat `school.name`,
  `product_name`, `support_email`, `site_url`, `time_zone` and
  `time_zone_label` (now the resolved school's) for signed iOS builds, and adds
  `school.brand` (source, school id and slug, names, support email, logo,
  accent, action shade, zone, platform name and byline). The sender name stays
  server-side.
- **Web, signed in:** the shell's logo and name, tab titles, tab icon (the
  logo, or an initial tile), colours, "Contact …" copy, support links, the
  first-sign-in guidelines page and the time zone used for dates. Client logos
  sit on a light tile in both themes.
- **Remembered brand.** The last session's brand is kept in `localStorage`
  (`csg-learn:school-brand`) with a hash of the Clerk user id, never the id.
  On a reload the boot shell uses it only when the `__session` token's subject
  matches; otherwise the boot shell, tab title and app stay neutral until Clerk
  knows the user, and then use the hint only if it is theirs. `signOutViewer`
  clears it synchronously before Clerk redirects (and restores it if sign-out
  fails); an account switch, a failed session and a sign-out in another tab
  (`storage` event) also clear it. Public pages ignore it.
- **Web, public:** home, sign-in, sign-up, courses, certificates and legal
  pages always use the build brand (CSG's).
- **Email:** CSG keeps its deployment sender exactly. A school's mail goes from
  `noreply@shimizu-technology.com` only: if `RESEND_FROM_EMAIL`'s mailbox is
  anything else, school mail is skipped (logged), never sent from another
  mailbox. The display name is sent as literal text (`"Name" <mailbox>`), and
  the header is parsed back and checked before sending. The subject school
  name, footer, support address and button and link colour (the action shade
  in place of CSG's ruby) come from the recipient's brand, resolved once per
  delivery; the daily unlock digest batch-loads every recipient's brand. Cohort-level previews (release communications) and
  push-notification fallbacks still use the deployment brand until cohorts
  carry a school.
- **Staff:** Settings → School identity previews the admin's resolved brand.
  Below it, **platform owners** edit non-CSG schools (`GET /api/v1/schools`,
  `GET` and `PATCH /api/v1/schools/:id`), with a live preview of the From line,
  the logo and the computed button colour. With activation off, the owner is an
  admin listed in `OWNER_ADMIN_EMAILS`. With activation on, the owner is the
  verified account configured by `PLATFORM_OWNER_USER_ID`. CSG is read-only.
- **Native:** not yet. The app uses the session's time zone but its build-time
  brand (Wave 3 native).

### Colours

`web/src/lib/schoolPalette.ts` turns the accent into light and dark tokens
that `index.css` maps onto the primary roles for that school's signed-in app.
Light: fills and link ink reach 5.1:1 on white and at least 4.5:1 on every
light surface, including the tint. Dark: fills sit where white text keeps 4.5:1
and the button keeps 3:1 against the dark surface; hover lightens and pressed
darkens inside that band; ink reaches 4.5:1 on every dark surface. Very dark
accents lighten into the band. `tokens.test.ts` checks these rules for a set of
borderline, mid and near-black accents, and that the light shade equals the
Rails `School.action_color` used in mail.

Follow-up: `web/brand-public/offline.html` still shows the build brand.

### Platform name

`PLATFORM_NAME` (default `Hafa Class`) is one API setting, separate from school
names. `PLATFORM_BYLINE` (default `<platform name> by Shimizu Technology`) is the
small credit line. CSG never shows either: its sidebar keeps today's "Built by
Shimizu Technology". Other schools see the platform name in the default sender
name ("Actualize via Hafa Class") and the byline "Hafa Class by Shimizu
Technology" in place of that credit, at the foot of the desktop sidebar and the
phone navigation drawer. Both are in `school.brand` (`platform_name`,
`platform_byline`).

### Time zone

The session's zone drives how the web app shows dates and the default zone for
new meetings. Server calendar rules (unlock days, "today", end-of-day due
times, reminders and scheduled jobs) still use `SCHOOL_TIME_ZONE`, because
cohorts do not belong to a school yet. A non-CSG school's learners therefore see
explicit deadline instants in their zone, but date-based rules still follow the
deployment zone until Wave 2 scopes cohorts by school.

### Synthetic demo school (local only)

```bash
cd api
bin/rails schools:seed_actualize_demo                                      # dry run
APPLY=1 CONFIRM=synthetic-actualize-demo bin/rails schools:seed_actualize_demo
# Or with the QA harness, from the repository root:
QA_DEMO_SCHOOL=synthetic-actualize-demo QA_DB_TAG=hafa_w3a DEMO_SCHOOL_ACCENT='#0b98d8' \
  DEMO_SCHOOL_BRAND_DIR=/path/to/local/brand-assets scripts/qa/run start
```

It creates `actualize-demo` with Actualize's public name ("Actualize",
America/Chicago, `support@example.com`, sender "Actualize via Hafa Class"),
running the CSG bootstrap first so the demo school never takes ID 1. **No
Actualize asset is committed.** The logo and accent come from:

| Source | Logo | Accent |
| --- | --- | --- |
| `DEMO_SCHOOL_LOGO_URL` / `DEMO_SCHOOL_ACCENT` | `https://` URL or app path | `#rrggbb` |
| `DEMO_SCHOOL_BRAND_DIR` (a local folder) | First `*logo*` file, else `*mark*`/`*icon*` (`.png`, `.svg`, `.webp`), served by the QA web server at `/qa-demo-brand/<file>` | `accent.txt` (first `#rrggbb`) or `brand.json` (`accent_color`) |
| Neither | Letter tile | `#0f766e` |

An accent below 3:1 against white, or an unusable logo, falls back
and is listed under `warnings` in the task output. Outside the QA harness,
nothing serves `/qa-demo-brand/`, so use `DEMO_SCHOOL_LOGO_URL` there.
It refuses in production, refuses any database whose name is not
`csg_qa_*` or `hafa_<tag>_*` on a local host, then checks the live connection
(`current_database()` and `inet_server_addr()`, so an inherited `PGHOST` or
`PGHOSTADDR` cannot point it elsewhere) before the first write. Every apply
needs `CONFIRM=synthetic-actualize-demo`. The harness creates only Demo Cohort A and
its synthetic personas. Admin 1 (21), Instructor 1 (22), Wren (23), Tamsin (24),
Bram (25), and Odette (26) have active demo memberships and `@example.com` addresses.
A logo shows on a light tile in both
themes, because client marks are drawn for light backgrounds. `QA_DB_TAG` puts the owner's tag
in the harness database name. The harness strips `VITE_*`, which no longer
matters: the demo brand comes from the database.

## School invitations (W2-INV)

With `ACTIVE_SCHOOL_SLUGS` set, a school admin can invite an email from the
selected school's Team page. Invite delivery uses that school's brand and
membership role. Platform owners can also invite observers into an activated
school. Existing pending CSG invitations sent through the legacy flow still
work after activation. Clerk invitations land on the web for first-time accounts.
Existing accounts also receive a direct school link for the app. A resend within ten
minutes reuses a successful delivery for the current membership revision.
After ten minutes, a fresh send supersedes the previous link. Links expire
after 30 days. A retry after an ambiguous email response reuses the existing
provider key for up to 23 hours. A later retry creates a fresh grant and key.
Redeeming one link activates the pending membership and rejects further
redemptions. Changing the pending role or revoking the membership invalidates
earlier links. With activation off, CSG keeps its existing invitation flow.

Existing accounts can open `/school-invitation` on the associated iOS domain
or through the existing `csglearn`, `csgconnect`, and `hafaclass` schemes after the app
receives the JavaScript update. The app keeps the grant in the device's secure
storage through sign-in, including an app restart. First-time account setup
continues in the browser. Native
Clerk ticket sign-up and verified Android HTTPS app links are W3-APP work.
