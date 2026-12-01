# Legacy ownership stamp (OK B)

Wave 2 added nullable `school_id` columns and NOT VALID ownership
constraints (208 on main after #459 and #456). Rows written before activation have `school_id` NULL and are read
as legacy CSG (`LegacyCsgOwned`). This task stamps those rows with school 1 so
the constraints can be validated and later tightened.

Do not run any of these against production without Leon's OK B approval.
Confirm `DATABASE_URL` and `PRIMARY_DATABASE_URL` point where you expect
before every command. `ACTIVE_SCHOOL_SLUGS` must be empty. APPLY needs the
ledger migration `20261201130000` (two additive tables); the dry run does not.

## Gate: do not stamp until the flag-off equivalence PR is merged

With the flag off, parts of the app still treat a NULL `school_id` and CSG's
`school_id = 1` as different schools. Once the stamp runs, the flag-off app
keeps writing new NULL rows next to stamped ones, and these known paths
break on that mix:

- `lib/tasks/curriculum.rake:12` (`Curriculum.where(school_id: nil)`): a
  re-import creates a duplicate "CSG Full-Stack Bootcamp 2026".
- `CurriculumCopyForCohort#incomplete_ownership?` (`curriculum_copy_for_cohort.rb:824`)
  runs with the flag off and blocks a stamped cohort with new NULL
  enrollments or schedules (`ownership_incomplete`).
- `CurriculumModule` (`curriculum_module.rb:10/178`) and `Lesson` (`lesson.rb:10`)
  scope enrollments by `school_id` with the flag off, so new NULL alumni
  enrollments get no assignments and `preserve_missing_paused_libraries`
  skips them.
- `Cohort#curriculum_belongs_to_school` (`cohort.rb:538`) rejects a new NULL
  curriculum on a stamped CSG cohort.

PR #472 makes NULL and CSG one legacy scope everywhere with the flag off (a
`SchoolOwnership` helper, `legacy_ids_for` / `same_school?`, and an audit of
every flag-off `school_id` read). **The stamp must not run in production
until #472 is merged and deployed.** APPLY enforces this: it refuses unless
`SchoolOwnership` (with `legacy_ids_for` and `same_school?`) is loaded, naming
#472. The dry run still reports.

Second safeguard: run the stamp, VALIDATE and activation in one maintenance
window with app writes paused, so the flag-off app never runs on mixed data.
A flag rollback after activation reintroduces flag-off writes on stamped data,
which is why the equivalence PR is still required.

## Order

1. `schools:backfill_csg_memberships` (#453). Rows whose person has no CSG
   membership are reported as `missing_csg_membership:*` and left NULL.
2. `schools:stamp_legacy_ownership` (this task): dry run, read the report, then apply.
3. Settle NULL-school pending pushes (#465).
4. `schools:ownership_validate_plan COUNTS=1`. Run a VALIDATE statement only
   when its constraint reports 0 violations. Investigate any positive count,
   fix or stamp the rows, and rerun the pre-checks first.
5. Apply #466's migration (`20261201110000`, `fk_channels_legacy_workspace`).
6. Activation.

The stamp works before and after #466's migration. Its key requires an
unowned channel to sit in an unowned workspace, so with it applied the stamp
writes each workspace batch together with its unowned channels in one
transaction under `SET CONSTRAINTS fk_channels_legacy_workspace DEFERRED`
(transaction-scoped, so pooler-safe), and the rollback reverses them together
the same way. A workspace whose channel cannot stamp stays NULL with it
(`coupled_child_blocked:channels`). The task finds such keys in
`pg_constraint` (incoming foreign keys over stored generated columns), so a
later flag-off rerun works too.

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
# ...after reading the out_of_ledger_blocker lines, to accept a partial rollback:
bin/rails schools:unstamp_legacy_ownership APPLY=1 CONFIRM=unstamp-legacy-ownership RUN_ID=<run_id> ALLOW_PARTIAL=1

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
  `cohort_id`, `destination_curriculum_id`, the typed redirect targets (only
  while the target still exists),
  `channel_id`, `direct_conversation_id`) are derived from native parent
  columns the same way the app derives them. A submission's `rubric_id` is the
  rubric its recorded criteria belong to, not the block's current rubric.
- A row is stamped only if, stamped, it satisfies every foreign key and CHECK
  on its table (read from `pg_constraint`) and its owner edges without a
  composite key (booking slot, read cursors, polymorphic parents, storage key
  owner; a polymorphic target with no school of its own, such as a
  `CoursePurchase` before #456, is checked through its cohort, and an
  unknown target type is reported). Otherwise it stays NULL and is reported with a reason:
  `foreign_parent:<table>`, `parent_unstamped:<table>`,
  `missing_csg_membership:<column>`, `key_mismatch:<constraint>`,
  `check:<constraint>`, `partially_keyed`, `ambiguous_rubric`,
  `storage_owner_conflict`, `storage_owner_unresolved`, `polymorphic_owner_unknown:<type>`,
  `coupled_child_blocked:<table>`, `package_key_conflict`, or `update_rejected:<constraint>`. Data-deletion
  alerts (`check:notifications_scope_shape`) stay global by design.
- Tables whose rows reference the same table (message threads, cohort file
  sources) run passes until nothing changes, so the dry run and the apply agree.
- If a batch UPDATE is still rejected, the batch rolls back (releasing its
  locks) and its rows are retried one per transaction.
- `content_reports` and `course_purchases` are stamped through the
  `school_id` columns #459 and #456 added. Any table without the column (an
  older database) is skipped and listed under `tables_without_school_id`.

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

Rollback means: reverse the rows this run stamped, and nothing else. Rows the
app wrote with school 1 after the run are outside the ledger and stay as they
are: CurriculumOwnership stamps new modules, lessons, blocks and other
curriculum rows created under a stamped parent (also with the flag off), and
FeatureSettingsController writes `feature_switch_changes.school_id = 1`. Such a
row keeps the parent it points at stamped. The rollback preflight lists every
one (`out_of_ledger_blocker`: parent table, child table, column, count,
sample IDs and likely source, including "stamped by later run(s)"). In both
dry run and APPLY it runs before anything is written. APPLY refuses while
any exist: roll back newer runs first, or pass `ALLOW_PARTIAL=1` to reverse
the rest and keep those parents stamped.

Rollback across #466: a run stamped before #466's migration may hold a
workspace whose channel a later run stamped. With #466's key applied, rolling
back the later run would leave that channel unowned under a stamped workspace,
which the key rejects (`update_rejected:fk_channels_legacy_workspace`), while
the earlier run stays blocked by the later one (`out_of_ledger_blocker`). So
**roll back #466 first (`bin/rails db:migrate:down VERSION=20261201110000`)
before rolling back any run stamped before #466 was applied**, then roll back
the runs newest first. Rollback refuses outright if a generated-key coupling
like #466's is not DEFERRABLE, and the preflight runs read-only under the
30s statement timeout.

Unstamp reverses one run's live entries: it sets `school_id` and the derived
keys back to NULL on rows still at school 1, newest rows first, and marks the
entries unstamped in the same transaction. Replaying a rollback after a later
run restamped the rows changes nothing. A row that a newer stamped child
references is reported as blocked rather than orphaning the child; roll back
newer runs first.
