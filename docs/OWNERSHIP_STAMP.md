# Legacy ownership stamp (OK B)

Wave 2 added nullable `school_id` columns and 205 NOT VALID ownership
constraints. Rows written before activation have `school_id` NULL and are read
as legacy CSG (`LegacyCsgOwned`). This task stamps those rows with school 1 so
the constraints can be validated and later tightened.

Do not run any of these against production without Leon's OK B approval.
Confirm `DATABASE_URL` and `PRIMARY_DATABASE_URL` point where you expect
before every command. `ACTIVE_SCHOOL_SLUGS` must be empty.

## Order

1. `schools:backfill_csg_memberships` (#453). Rows whose person has no CSG
   membership are reported as `missing_csg_membership:*` and left NULL.
2. `schools:stamp_legacy_ownership` (this task): dry run, read the report, then apply.
3. Settle NULL-school pending pushes (#465).
4. `schools:ownership_validate_plan COUNTS=1`, then the VALIDATE statements it prints.
5. Activation.

Rerun the stamp (it is idempotent) right before VALIDATE and again right
before activation: flag-off writes keep creating NULL rows until then.

## Commands

```sh
# Dry run (default). Read-only transactions; writes nothing.
bin/rails schools:stamp_legacy_ownership

# Apply. Keep the ledger: it is the only record of what this run stamped.
bin/rails schools:stamp_legacy_ownership APPLY=1 CONFIRM=stamp-legacy-ownership \
  LEDGER=/path/to/stamp-ledger.jsonl | tee stamp-output.jsonl

# Roll back exactly that run (dry run first).
bin/rails schools:unstamp_legacy_ownership LEDGER=/path/to/stamp-ledger.jsonl
bin/rails schools:unstamp_legacy_ownership APPLY=1 CONFIRM=unstamp-legacy-ownership LEDGER=/path/to/stamp-ledger.jsonl

# VALIDATE plan with pre-check counts (read-only).
bin/rails schools:ownership_validate_plan COUNTS=1
```

`DRY_RUN=1` wins over `APPLY=1`. `BATCH_SIZE` defaults to 1,000 (maximum 5,000).

## What it does

- Tables run parents before children (`LegacyOwnershipStamp::TABLES`). A test
  fails if an ownership foreign key points at a later table or if a nullable
  `school_id` table is missing from the list.
- Each batch is one transaction with `SET LOCAL lock_timeout '2s'` and
  `statement_timeout '30s'`, a transaction advisory lock against concurrent
  runs, and `FOR UPDATE` on the batch rows. No session state, so it works
  through PgBouncer transaction pooling.
- Only rows with `school_id IS NULL` are written, by plain `UPDATE`, so
  `updated_at` does not change. The checked keys (`curriculum_id`, `rubric_id`,
  `cohort_id`, `destination_curriculum_id`, `channel_id`,
  `direct_conversation_id`) are derived from native parent columns the same
  way the model callbacks derive them.
- A row is stamped only if, stamped, it satisfies every foreign key and CHECK
  on its table (read from `pg_constraint`). Otherwise it stays NULL and is
  reported with a reason: `foreign_parent:<table>` (the parent belongs to
  another school), `parent_unstamped:<table>`, `missing_csg_membership:<column>`,
  `key_mismatch:<constraint>`, `check:<constraint>`, `partially_keyed`, or
  `update_rejected:<constraint>`. Data-deletion alerts
  (`check:notifications_scope_shape`) stay global by design.
- `content_reports` and `course_purchases` are stamped once #459 and #456 add
  their columns; until then the run lists them under `tables_without_school_id`.

## Interruptions and the ledger

A lock or statement timeout rolls back only the current batch. Earlier batches
stay committed and in the ledger. Rerun to resume; a complete rerun stamps 0.

The ledger is JSON lines: a `run` header, then a `pending` line per batch
(table, keys, ID ranges), synced before the batch commits, and a `committed`
line after. Rollback reverses committed batches only and reports any pending
batch without a committed line. Every ledger line is also printed, so a lost
file can be rebuilt from the captured output:
`grep -E '"event":"(run|batch)"' stamp-output.jsonl > stamp-ledger.jsonl`.

Rollback sets `school_id` and the derived keys back to NULL on rows still at
school 1. A row that a newer stamped child references is reported as blocked
rather than orphaning the child.
