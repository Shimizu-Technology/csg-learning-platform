# W4 video layouts · OK A runbook

The Rails API and web editor share one setting on the lesson. The `lessons.video_layout` column defaults to `stacked` and the API omits that default from lesson responses. Optional extras use block metadata. Placements are empty HTML markers in the body. The synthetic fixture lives in `fixtures/lesson-video-layout.json` with an opt-in builder in `api/db/seeds/lesson_video_layout_fixture.rb`.

## Apply after approval

1. Confirm the draft has passed both transaction pooler jobs and migration review. Check for long-running transactions on the primary before attempting the migration.
2. Use the Render API deployment's normal migration command and direct Neon connection. Apply migration `20261201050000` before rolling out the new API and web editor. The migration sets a 2-second lock timeout and a 30-second statement timeout. If it times out, verify the transaction rolled back and retry once the blocking transaction clears.
3. Verify the new column defaults to `stacked`. Open an existing lesson and verify it renders in order. Check the three layouts and completion using a disposable fixture environment. Lesson 221 and other production content are outside this rollout.
4. Native keeps its stacked layout. Ship the marker-suppression JS through the normal compatible OTA gate.

## Roll back

1. Stop layout edits and roll back the web bundle and API code first. Prefer retaining the additive column if only the application needs rollback. That retains any saved layout choices.
2. If the column must be removed, preserve saved layout values first. Use the normal direct production migration connection and explicitly run `RAILS_ENV=production bin/rails db:migrate:down VERSION=20261201050000`. Use the migration-bearing checkout for this command. This removes saved layout choices.
3. Verify the API and old stacked lesson page on the rollback version. Optional metadata and placement markers remain with the lesson content.

## "Show under:" placement (W4-VIDLAYOUT-2)

With the "With the steps" layout and two or more videos, each required video block in the lesson editor has a **Show under** dropdown. Its options are **Top of the lesson** and every h2 and h3 heading in the lesson's text, exercise and code challenge blocks, grouped by block. Markdown (`##`, `###`, setext) and HTML (`<h2>`, `<h3>`) bodies both work. Optional extras have no dropdown because they play in the optional section.

Choosing a heading removes the video's markers from every body, then writes the existing `<div data-lesson-video="ID"></div>` marker after the heading's **section intro**:

- The section intro is the first element after the heading, inside the same parent, that is not a heading, a placement marker or a comment. Comments and whitespace are skipped without moving the marker past them.
- The dropdown shows the heading that owns the marker by the same rule: a heading inside another heading's intro (for example an h3 in a wrapper `<div>`) doesn't own a marker placed after that whole intro.
- Markers already after the intro stay first, so a second video under the same heading plays after the first.
- If the heading is followed by another heading, bare text, or the end of its parent, there is no intro and the marker goes directly after the heading (and any markers already there).
- In an HTML body the edit is `"\n" + marker`. Clearing removes exactly that, so place, move and clear leave the rest of the body byte-identical.
- In a Markdown body the marker is its own HTML block with blank lines around it, so it renders and shows as a chip in the editor. Clearing removes the marker and the blank line before it, which is byte-identical when blocks are separated by a blank line. Exception: two blocks on consecutive lines (`## A` then `## B` on the next line) keep one blank line between them after clearing. The Markdown means the same; an editor-written marker in that spot looks identical, and removing its blank line could join two paragraphs.
- Markers inside code, scripts, textareas and comments, including Markdown code examples split by blank lines, are examples. They are never offered, moved or removed, and headings inside them aren't offered. A Markdown intro that opens such an example runs until it closes.

**Top of the lesson** removes the markers, so the video plays above the text as an unplaced part. A recognized marker before a block's first heading shows as "Where it is in the text now". In Markdown, a marker is recognized only when it is alone in its block, with a blank line above and below it. A marker written by hand on the line directly above text forms one HTML block with that text, so it isn't a placement: it doesn't play there, Show under doesn't see it, and clearing leaves it alone. Nothing new is stored. Chips, the Insert video picker, copy and duplicate remapping work as before. The logic is in `web/src/lib/lessonVideoShowUnder.ts`.
