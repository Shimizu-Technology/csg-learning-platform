# W4 video layouts · OK A runbook

The Rails API and web editor share one setting on the lesson. The `lessons.video_layout` column defaults to `stacked` and the API omits that default from lesson responses. Optional extras use block metadata. Placements are empty HTML markers in the body. The synthetic fixture lives in `fixtures/lesson-video-layout.json` with an opt-in builder in `api/db/seeds/lesson_video_layout_fixture.rb`.

## Apply after approval

1. Confirm the draft has passed both transaction pooler jobs and migration review. Check for long-running transactions on the primary before attempting the migration.
2. Use the Render API deployment's normal migration command and direct Neon connection. Apply migration `20261201000000` before rolling out the new API and web editor. The migration sets a 2-second lock timeout and a 30-second statement timeout. If it times out, verify the transaction rolled back and retry once the blocking transaction clears.
3. Verify the new column defaults to `stacked`. Open an existing lesson and verify it renders in order. Check the three layouts and completion using a disposable fixture environment. Lesson 221 and other production content are outside this rollout.
4. Native keeps its stacked layout. Ship the marker-suppression JS through the normal compatible OTA gate.

## Roll back

1. Stop layout edits and roll back the web bundle and API code first. Prefer retaining the additive column if only the application needs rollback. That retains any saved layout choices.
2. If the column must be removed, preserve saved layout values first. Use the normal direct production migration connection and explicitly run `RAILS_ENV=production bin/rails db:migrate:down VERSION=20261201000000`. Use the migration-bearing checkout for this command. This removes saved layout choices.
3. Verify the API and old stacked lesson page on the rollback version. Optional metadata and placement markers remain with the lesson content.
