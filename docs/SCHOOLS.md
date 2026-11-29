# Schools and school memberships (Hafa Class wave 1)

This is the first, additive step toward several schools on one deployment
(see the reviewed multi-school architecture, Nov 29, 2026). It adds two tables
and a separate bootstrap command. **Nothing reads them yet.** Sign-in,
`users.role`, invites, cohorts, Clerk and every provider path are unchanged.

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
