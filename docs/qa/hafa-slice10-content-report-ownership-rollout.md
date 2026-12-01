# Slice 10 content report ownership · OK A runbook

Migration `20261201070000` adds a nullable `content_reports.school_id` and an index on `(school_id, status, created_at)`. It also adds two NOT VALID foreign keys: `fk_content_reports_school` to `schools`, and `fk_content_reports_message_school`, which links `(school_id, message_id)` to `messages(school_id, id)`. The second key keeps a report in the same school as its message. Under MATCH SIMPLE it skips rows where either column is NULL. The migration is additive. It does no backfill and sends no notifications.

With `ACTIVE_SCHOOL_SLUGS` empty, the code never writes the column and every response is byte-identical to main (`api/test/fixtures/school_safety_and_deletion_legacy.json`). Under activation, new reports are stamped with the selected school.

## Apply after approval

1. Confirm the draft passed both transaction pooler jobs and migration review. Check the primary for long-running transactions on `content_reports`, `messages` and `schools`. The migration takes brief locks on all three for the foreign keys.
2. Use the Render API deployment's normal migration command and direct Neon connection. Apply `20261201070000` with the new API code. Flag-off code never reads or writes `school_id`, so the order only matters before activation, which needs the column. The migration sets a 2-second lock timeout and a 30-second statement timeout. `content_reports` is small, so the index builds inside the migration transaction. If it times out, verify the transaction rolled back and retry once the blocker clears.
3. Verify the column is nullable, the index exists and both keys show `convalidated = false`:
   `SELECT conname, convalidated FROM pg_constraint WHERE conrelid = 'content_reports'::regclass AND conname LIKE 'fk_content_reports_%school';`
4. Flag-off smoke: as an admin, open Safety (`/admin/moderation`) and confirm the report and deletion lists load as before. No production report or deletion request is created for the smoke.

## Backfill note (for the ownership-stamping task)

- Every existing `content_reports` row predates activation and belongs to CSG. After flag-off writes stop, the backfill sets `school_id = 1` (CSG) where it is NULL. A report with a message takes that message's `school_id` once messages are stamped (equal to CSG today). Stamp messages first, or the message key's later validation fails on any mismatch.
- Until a row is stamped, activated CSG admins can't see it in Safety (`moderated_reports` filters by school). Only the platform owner sees it, via `all_schools=true`.
- Unsent admin alerts: a report filed flag-off has already alerted the legacy CSG admins, so there is nothing to resend. A report created under activation is stamped at create time, so its alert reaches its school's admins.
- Open deletion requests need no data change. Under activation the queue belongs to the platform owner (`PLATFORM_OWNER_USER_ID`), who sees every open case. Confirm that variable names the approved operator before activation.
- At OK B, validate `fk_content_reports_school` and `fk_content_reports_message_school` after the backfill reports zero NULL or mismatched rows.

## Roll back

1. Roll back the API code first. Keep the additive column if only the application needs rollback: flag-off code ignores it.
2. If the column must go, preserve any stamped values first (`SELECT id, school_id FROM content_reports WHERE school_id IS NOT NULL`). Then, from the migration-bearing checkout, run `RAILS_ENV=production bin/rails db:migrate:down VERSION=20261201070000` on the normal direct production migration connection. This drops both keys, the index and the column.
3. Roll back newest-first. `20261130022100` refuses to roll back while `fk_content_reports_message_school` exists, and names it in the error.
