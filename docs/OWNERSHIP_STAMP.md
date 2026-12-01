# Legacy ownership stamp (OK B)

Wave 2 added nullable `school_id` columns and 205 NOT VALID ownership
constraints. Rows written before activation have `school_id` NULL and are read
as legacy CSG (`LegacyCsgOwned`). This task stamps those rows with school 1 so
the constraints can be validated and later tightened.

Do not run any of these against production without Leon's OK B approval.
Confirm `DATABASE_URL` and `PRIMARY_DATABASE_URL` point where you expect
before every command. `ACTIVE_SCHOOL_SLUGS` must be empty. APPLY needs the
ledger migration `20261201130000` (two additive tables); the dry run does not.

## Order

1. `schools:backfill_csg_memberships` (#453). Rows whose person has no CSG
   membership are reported as `missing_csg_membership:*` and left NULL.
2. `schools:stamp_legacy_ownership` (this task): dry run, read the report, then apply.
3. Settle NULL-school pending pushes (#465).
4. `schools:ownership_validate_plan COUNTS=1`. Run a VALIDATE statement only
   when its constraint reports 0 violations. Investigate any positive count,
   fix or stamp the rows, and rerun the pre-checks first.
5. Activation.

Rerun the stamp (it is idempotent) right before VALIDATE and again right
before activation: flag-off writes keep creating NULL rows until then.

## Commands

```sh
# Dry run (default). Read-only transactions; writes nothing.
bin/rails schools:stamp_legacy_ownership

# Apply. Note the run_id in the summary line.
bin/rails schools:stamp_legacy_ownership APPLY=1 CONFIRM=stamp-legacy-ownership | tee stamp-output.jsonl

# Roll back exactly that run (dry run first).
bin/rails schools:unstamp_legacy_ownership RUN_ID=<run_id>
bin/rails schools:unstamp_legacy_ownership APPLY=1 CONFIRM=unstamp-legacy-ownership RUN_ID=<run_id>

# VALIDATE plan with pre-check counts (read-only).
bin/rails schools:ownership_validate_plan COUNTS=1
```

`DRY_RUN=1` wins over `APPLY=1`. `BATCH_SIZE` defaults to 1,000 (maximum 5,000).
Only one apply (stamp or unstamp) runs at a time. If one crashed and left its
run row `running`, the next apply refuses and names it; rerun with
`TAKEOVER_RUN=<run_id>` once you are sure that process is gone.

## What it does

- Tables run parents before children (`LegacyOwnershipStamp::TABLES`). A test
  fails if an ownership foreign key or owner edge points at a later table, or
  if a nullable `school_id` table is missing from the list.
- Each batch is one transaction with `SET LOCAL lock_timeout '2s'` and
  `statement_timeout '30s'` and `FOR UPDATE` on the batch rows. No session
  state, so it works through PgBouncer transaction pooling. APPLY refuses to
  run inside an open transaction.
- Only rows with `school_id IS NULL` are written, by plain `UPDATE`, so
  `updated_at` does not change. The checked keys (`curriculum_id`, `rubric_id`,
  `cohort_id`, `destination_curriculum_id`, the typed redirect targets,
  `channel_id`, `direct_conversation_id`) are derived from native parent
  columns the same way the app derives them. A submission's `rubric_id` is the
  rubric its recorded criteria belong to, not the block's current rubric.
- A row is stamped only if, stamped, it satisfies every foreign key and CHECK
  on its table (read from `pg_constraint`) and its owner edges without a
  composite key (booking slot, read cursors, polymorphic parents, storage key
  owner). Otherwise it stays NULL and is reported with a reason:
  `foreign_parent:<table>`, `parent_unstamped:<table>`,
  `missing_csg_membership:<column>`, `key_mismatch:<constraint>`,
  `check:<constraint>`, `partially_keyed`, `ambiguous_rubric`,
  `storage_owner_conflict`, or `update_rejected:<constraint>`. Data-deletion
  alerts (`check:notifications_scope_shape`) stay global by design.
- Tables whose rows reference the same table (message threads, cohort file
  sources) run passes until nothing changes, so the dry run and the apply agree.
- If a batch UPDATE is still rejected, the batch rolls back (releasing its
  locks) and its rows are retried one per transaction.
- `content_reports` and `course_purchases` are stamped once #459 and #456 add
  their columns; until then the run lists them under `tables_without_school_id`.

## Ledger and rollback

`ownership_stamp_entries` gets one row per stamped row, inserted in the same
transaction as the UPDATE. A committed stamp always has its record and a
rolled-back batch never does, whatever happens to the process.
`ownership_stamp_runs` records each apply and its status.

A lock or statement timeout rolls back only the current batch and marks the
run `interrupted`. Rerun to resume; a complete rerun stamps 0.

Each table's run covers rows up to the highest ID at the moment it starts;
rows inserted later wait for the next run. A NULL curriculum whose package
key a CSG curriculum already holds is reported (`package_key_conflict`).

Run rollback with app writes paused (maintenance window). Owner edges without
a composite key are checked when a row is reversed, but a flag-off write that
points a stamped child at that row a moment later is not blocked by the
database. The rollback dry run predicts direct owner-edge blockers, not
blockers several links away; the apply reports those.

Unstamp reverses one run's live entries: it sets `school_id` and the derived
keys back to NULL on rows still at school 1, newest rows first, and marks the
entries unstamped in the same transaction. Replaying a rollback after a later
run restamped the rows changes nothing. A row that a newer stamped child
references is reported as blocked rather than orphaning the child; roll back
newer runs first.
