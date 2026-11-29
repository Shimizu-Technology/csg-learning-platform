# Schools and school memberships (Hafa Class wave 1)

This is the first, additive step toward several schools on one deployment
(see the reviewed multi-school architecture, Nov 29, 2026). It adds two tables
and a separate bootstrap command. **Nothing reads them yet.** Sign-in,
`users.role`, invites, cohorts, Clerk and every provider path are unchanged.

## Tables

| Table | Holds | Database rules |
| --- | --- | --- |
| `schools` | Immutable ID, stable URL slug, display name, IANA time zone | Unique slug; slug is lowercase words joined by single hyphens, 2–63 characters; name is not blank and at most 120 characters; time zone is not blank. `schools_csg_is_id_1`: ID 1 is `csg` and `csg` is ID 1, both ways. |
| `school_memberships` | One global person's role and state in one school | Foreign keys to `schools` and `users`; unique `(school_id, user_id)`; role is `student`, `instructor` or `admin`; state is `pending` (default), `active`, `paused` or `revoked`. |

`User` stays the global Clerk identity. A person can hold different roles in
different schools. A membership never changes `users.role`, which stays the
live CSG role until the scoped authorization slice moves request checks onto
memberships. A membership blocks hard deletion of a pending invite (the invite
is archived instead), and a school with memberships cannot be destroyed.

The model validates the time zone with TZInfo, so Rails-only names such as
`Eastern Time (US & Canada)` are rejected.

## CSG bootstrap (school 1)

The migration creates no rows. The CSG row comes from a separate command so the
data step is never an automatic part of a deploy:

```bash
cd api
bin/rails schools:bootstrap_csg                 # dry run: prints the plan, writes nothing
APPLY=1 bin/rails schools:bootstrap_csg         # non-production: creates the row
APPLY=1 CONFIRM=csg-school-1 RAILS_ENV=production bin/rails schools:bootstrap_csg   # production, after Leon's approval
```

It creates exactly one row: ID 1, name `SchoolBrand::DEFAULT_NAME` ("Code
School of Guam", not affected by `SCHOOL_NAME`), slug `csg`, time zone
`Pacific/Guam`. It reads and writes no users, roles or memberships. `DRY_RUN=1`
overrides `APPLY=1`. Output is JSON.

| Situation | Result |
| --- | --- |
| Clean database | `would_create` (dry run) or `created` |
| CSG row already present and matching | `already_present`, untouched |
| CSG row present with a different name or time zone | Refused (`attribute_drift`), nothing overwritten |
| Another school holds ID 1, or `csg` sits at another ID | Refused (`id_taken` / `slug_taken`); the check constraint normally makes this impossible |
| Migration or guard constraint missing | Refused (`schema_not_ready`) |
| Production without `CONFIRM=csg-school-1` | Refused before any query |

A refusal exits nonzero. The command takes a transaction-scoped advisory lock,
so two concurrent runs cannot both insert.

### IDs and the sequence

CSG's ID is assigned explicitly, never drawn from the sequence. After the
insert the command moves `schools_id_seq` so generated IDs start at 2. It never
moves the sequence backwards, so a concurrent insert that already drew a value
is safe. If a school were created through the sequence before the bootstrap
ran, it would draw ID 1 and the check constraint would reject it, so
provisioning another school fails closed until CSG exists. Code that needs CSG
should look it up as `School.csg` (ID 1), never by name.

## Production rollout

Render's build command is `bundle install && bundle exec rails db:prepare`, and
on the existing production database that applies pending migrations on every
deploy of `main`. **Merging this PR therefore creates both tables in production
on the next deploy.** That is a production schema change and needs Leon's
approval. What it does there:

- Creates two empty tables, their indexes, check constraints and two foreign keys.
- Adding the `school_memberships.user_id` foreign key briefly locks `users`. Each
  step runs under `SET LOCAL lock_timeout = '5s'`; a timeout fails the deploy,
  which is safe to retry.
- Migrations run on the pooled URL with advisory locks off unless
  `MIGRATION_DATABASE_URL` is configured (see DEPLOYMENT.md), so no other deploy
  or schema command may overlap.

Recommended order, all on a day Leon is available, in one approval batch:

1. Merge and deploy. Check `/health`, `/api/v1/ready` and a CSG sign-in.
2. Dry-run the bootstrap in the Render shell, check the JSON, then apply it with
   `CONFIRM=csg-school-1`. Rerun the dry run and expect `already_present` with
   `next_generated_id` 2.
3. Ship no code that reads `schools` or `school_memberships` until step 2 is
   done. Such code must fail closed when the CSG row is missing.

Membership backfill from `users.role` is deliberately **not** here. It depends on
the wave 0 route and role inventory and is a separate approved data step.

If Leon prefers to approve code and schema separately, split the next schema
change into an inert-code PR (models, task, tests) and a migration-only PR.

## Rollback

`db:migrate:down VERSION=20261129130000` drops both tables only while
`school_memberships` is empty and no school other than CSG exists; otherwise it
refuses. A dropped CSG row is recreated with the same bootstrap command after
re-adding the tables. No application code depends on the tables yet, so
rolling back the release does not require rolling back the schema.
