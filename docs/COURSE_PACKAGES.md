# Import recording course packages

Admins can use **Content → Import course package** to preview a JSON file, confirm its lesson/block counts, and import an unassigned draft. Attach recordings through the existing lesson editor. Importing does not create enrollment, meetings, payment links or public course availability.

## Package contract

`POST /api/v1/course_packages/preview` validates without writing. `POST /api/v1/course_packages` imports within one transaction. Both require an admin. The browser sends `{ "package_base64": "<strict base64 of UTF-8 JSON>" }` so literal shell, SQL and HTML teaching code can pass through the production firewall as a file payload. The API checks encoded and decoded size, valid UTF-8, JSON object shape and the complete existing importer contract. Legacy `{ "package": <package object> }` requests remain supported; supplying both formats is rejected. Base64 is transport encoding, not encryption; authentication, TLS, log filtering and restricted staff fields remain required. Staff answer text belongs in each block’s `solution`, never its learner `body`. Existing student serializers omit solutions. Treat the source JSON as private staff material.

A schema-v1 package contains `key`, `revision`, `title`, `description`, `total_weeks` and `modules`. Each module has `key`, `title`, `description`, `total_days`, `schedule_days`, optional `module_type` (defaults to `workshop`; supports `prework`, `live_class`, `capstone`, `advanced`, `workshop`, `recording`) and `lessons`. Each lesson has `key`, `title`, `lesson_type`, `release_day`, `required` and `blocks`. Each block has `key`, `block_type`, optional `title`, `body`, `solution`, `filename`, `submission_type`, optional `study_helper` (for `exercise` or `code_challenge` blocks only: `not_set`, `hints_on`, or `no_ai_help`), optional `study_helper_final_project` (`true` only, on one `exercise` or `code_challenge` block), `rubric`, and (for `video` or `recording` blocks only) `video_segments`. Use stable keys; release days are zero-based module offsets and must fit the selected schedule.

Use `mon_thu` for Monday through Thursday. The first week uses offsets 0 through 3, and the second week starts at offset 7.

A project block can include `rubric: { title, description, criteria: [{ title, description }] }`. Criteria appear in the existing learner self-review and staff grading flow. Put public acceptance criteria there; keep private solutions in `solution`. Rubrics allow 1–12 criteria. Point weights can be stated in each criterion’s title/description; the importer does not invent numeric scoring rules or entitlements.

An `exercise` or `code_challenge` block can include `study_helper` (`not_set`, `hints_on`, or `no_ai_help`). Importing sets it when the existing block is `not_set`, or moves it to `no_ai_help` from any value. An import never moves a block away from `no_ai_help` (or from `hints_on` back to `not_set`), and preview lists any skipped changes in `skipped_study_helper_changes`. Omitting `study_helper` keeps the block’s current setting. `study_helper` is excluded from the draft edit fingerprint, so importing or updating it does not block a later package revision.

One `exercise` or `code_challenge` block can set `study_helper_final_project: true` to mark it as the course's final project for the AI study helper checks. The key is set-only: `false` is rejected, an import never clears a mark, and a block that omits the key keeps its mark. If the course already marks a different block (the platform owner marks blocks in the lesson editor), the import keeps that mark and skips the package's, and preview reports it in `skipped_final_project_mark`. The mark is excluded from the draft edit fingerprint, so marking a block does not block a later package revision.

A `video` or `recording` block can include `video_segments`: an ordered list of up to 40 timestamped sections matching `VideoSegmentSet` (v2), each `{ "label": string (≤120 chars), "start_seconds": integer ≥0, "end_seconds": integer > start_seconds, "required": boolean (defaults to true) }`. The importer saves them through the same `ContentBlock#author_video_sections` path the lesson editor uses, sorted chronologically by `start_seconds`. Section IDs are timestamp pairs (`start_seconds:end_seconds`), so re-importing unchanged ranges preserves existing learner section credit. Omitting `video_segments` on a revision keeps existing sections intact; passing an explicit empty list (`"video_segments": []`) clears them only when no learner progress references those ranges. Any revision that removes or alters a range with saved learner credit is rejected under block locks. Pre-upgrade draft snapshots that predate section tracking still accept revisions that omit `video_segments` (preserving staff-authored sections and upgrading the snapshot) while rejecting overwrites of those sections.

Limits: 2 MB JSON, 20 modules, 250 total lessons, 20 blocks per lesson, 100,000 characters per body/solution, up to 40 recording sections per video/recording block (label ≤120 characters). An empty `video` block is a recording placeholder. `video_segments` is the only allowed `video*` key; raw media URLs, S3 keys, and provider references remain rejected (attach media in the normal authenticated upload flow).

## Revisions and preservation

The package key identifies only a package-created curriculum. Legacy bootcamp and alumni curricula are separate. Reimporting identical JSON returns the existing ID without changing any records, including attached media and subsequent staff corrections.

Changed content requires a new revision. Updates are allowed only on an unassigned draft whose content and structure still match the last import. Removing package items, overwriting manual edits, or revising an active/assigned curriculum is rejected. Once staff edits or assigns the course, use the content editor or a deliberately new package key for a separate course version. Do not duplicate a key merely to bypass an enrollment safeguard.

Importer transactions lock the curriculum and its descendants. Detected concurrent database conflicts roll back and ask staff to preview again. Media is excluded from content snapshots, so attaching a recording does not prevent a safe draft content revision.

## Course preparation

1. Export the current private course package. Compare it with its learner instructions, exact recording script and private key.
2. Preview and import the unassigned draft. Check its orientation, nine lessons, twelve exercises, two checkpoints, project/rubric and optional extension. Verify empty recording slots rather than a fabricated video link.
3. Record from the numbered code states, upload the corresponding clip, and check captions, legibility and playback.
4. Before assignment, rehearse the delivered Hafa/local environment and Learn with a separate learner profile. Confirm submissions, feedback, messaging, course switching and the selected edition’s access.
5. Configure the real cohort calendar, instructor and guided booking capacity separately. A day-zero module anchor on November 30 makes day-one material available December 1; check actual dates before assigning a December course.
6. Keep admissions and checkout closed until recordings, learner QA, approved offer terms and payment-to-access rehearsal pass.

The web importer is admin-only. Mobile users can edit imported curricula through the existing content controls; package-file import is a web staff operation.

## Authoring in Markdown and converting to JSON

Authors can write and version a course in Git as plain Markdown + YAML files, then compile it into a deterministic schema-v1 JSON package for **Content → Import course package**.

### Repository layout

```text
my-course/
  course.yml
  modules/
    01-core/
      module.yml
      01-read-a-value.md
      02-exercise-1.md
      03-capstone.md
  solutions/
    exercise-1/
      practice.md
```

- `course.yml` (or `course.yaml`) defines `key`, `revision`, `title`, optional `description`, `total_weeks`, and optional default `module_type` (defaults to `workshop`).
- Module directories live under `modules/` (or at the repo root if `modules/` is absent), ordered lexicographically by directory name. Each contains `module.yml` (or `module.yaml`) with `key`, `title`, optional `description`, `total_days`, `schedule_days`, and optional `module_type`.
- Lesson `.md` files live directly in each module directory (ignoring `README.md`) or in a `lessons/` subdirectory, ordered lexicographically by filename.

### Lesson frontmatter and blocks

Every lesson starts with YAML frontmatter containing `key`, `title`, `lesson_type`, `release_day`, and `required`.

- **Single-block lesson:** omit `<!-- block ... -->` markers and write plain Markdown below frontmatter. Optional frontmatter keys `block_key` (defaults to `main`), `block_type` (inferred from `lesson_type`), `block_title`, `filename`, `submission_type`, `study_helper` and `study_helper_final_project` (for `exercise`/`code_challenge` blocks), `rubric`, `solution`, `solution_file`, and `video_segments` (for `video`/`recording` blocks) configure the single block.
- **Multi-block lesson:** split the Markdown body with `<!-- block ... -->` markers using `key=value` attributes, inline YAML, or multiline YAML comments. Complex metadata such as project `rubric` or structured `video_segments` definitions can live in frontmatter `blocks:` keyed by block key or inside a multiline `<!-- block ... -->` comment.

### Timestamped recording sections

Under any `video` or `recording` block (multi-block or single-block), authors can list timestamped sections as a plain Markdown bullet list, with optional intro or trailing prose in the same block:

```markdown
<!-- block key=recording type=recording title="Week 1: Routing" -->
Watch this session before starting the routing lab.

- 00:00–05:12 Intro to routes
- 05:12-14:30 Controller actions and params
- 14:30–21:05 Q&A tangent (optional)
- 1:02:10–1:15:00 Live debugging demo

After watching, complete the route-table exercise below.
```

- Start each line at column 0 with `- `, `* `, or `+ `, followed by `<start>–<end> <label>`. Indented continuation lines immediately following a section bullet (with no blank line) are joined onto that section's label with a single space.
- Range separators accept hyphen (`-`), en-dash (`–`), or em-dash (`—`), with or without surrounding spaces.
- Timestamps accept `mm:ss` (`0:00`, `05:12`, `90:00`) and `h:mm:ss` (`1:02:10`). Seconds (and minutes in `h:mm:ss`) must be two digits `00`–`59`.
- Sections are Core (`required: true`) by default. Append `(optional)` (case-insensitive) at the end of a line to mark it Optional (`required: false`).
- Ordinary prose, schedule bullets without a second timestamp (such as `- 10:30 - Lunch` or `- 10:30 — break`), clock ranges with an `am`/`pm` suffix (such as `- 1:00–2:00pm office hours` or `- 1:00–2:00 PM office hours`), homework bullets that lead with prose before mentioning a range (such as `- Rewatch 00:30–01:00 and write down the command.`), non-timestamp bullets (such as `- Budget and timing` or `10:30 is when we pause.`), and fenced code blocks (` ``` ` or `~~~`) stay literal block body text; section parsing starts at the first line outside a code fence with a full timestamp range (`<start>–<end>` without an `am`/`pm` suffix). Literal timestamp examples must use fenced code blocks (` ``` ` or `~~~`) or the block's `body:` field — 4-space indented code blocks are not distinguished from top-level section lines.
- Non-range prose, non-range bullets (including fenced code blocks nested inside an ordinary intro bullet), and top-level fenced code blocks **before** the first section stay as the block's `body` text while the sections import. **After** the section list, any non-range line, non-range bullet, or top-level fenced code block ends the section list and becomes trailing `body` text (preserving blank-line separation from intro prose when both are present). Fenced code blocks indented under a timestamped section item are rejected (move the code block outside the section list, or into the block's `body:`). When a block contains only the section list, `body` stays empty so the list is not duplicated as prose.
- All sections in a block must stay in one contiguous list: a full timestamp range appearing again **after** trailing prose or a trailing code fence is rejected with the lesson file path, line number, and section number.
- The converter emits `video_segments` in chronological order matching `VideoSegmentSet` v2 (`{ label, start_seconds, end_seconds, required }`).
- Validation is strict — no lines are silently dropped. Missing labels, labels over 120 characters, embedded NUL characters (in section labels or preserved body text), bad timestamps, malformed range bullets inside the section list (including typos such as `05:OO–10:OO`), fenced code blocks nested under timestamped section items, `end <= start`, more than 40 sections, nested/indented bullets, sections resumed after trailing prose, or `video_segments` on non-video/recording blocks fail with the lesson file path, line number, and section number.
- Structured YAML `video_segments:` metadata (`[{ label, start_seconds, end_seconds, required }]`) is also accepted on `video`/`recording` blocks (cannot be combined with an inline section list outside code fences on the same block). `start_seconds` and `end_seconds` in YAML must be plain non-negative decimal integers (not YAML sexagesimal clock strings like `05:12` or octal literals — use the Markdown bullet list syntax for clock times). Raw media URLs (including protocol-relative `//...`), managed S3 keys, and other `video*` keys remain rejected.

### Private staff solutions

Staff answers always land in `solution` and never appear in learner `body`. Supply a block's solution using **at most one** of the following sources (combining multiple sources for the same block is rejected):

1. An inline `<!-- solution -->` section at the end of the block (optionally closed with `<!-- endsolution -->`).
2. A `solution:` metadata attribute on the block (or on single-block lesson frontmatter).
3. A private file under `solutions/`: module-scoped `solutions/<module-key>/<lesson-key>/<block-key>.md` (or `solutions/<module-key>/<lesson-key>.md` for single-block lessons), or unscoped `solutions/<lesson-key>/<block-key>.md` / `solutions/<lesson-key>.md` when `lesson-key` is unique across the course.
4. An explicit relative `solution_file:` path on the block or lesson frontmatter (must stay inside the repository root and cannot point to a discovered lesson file).

### End-to-end example

`course.yml`:

```yaml
key: python-fundamentals
revision: "2026-10-04"
title: Python Fundamentals
description: Hands-on Python practice for beginners.
total_weeks: 3
```

`modules/01-core/module.yml`:

```yaml
key: core
title: Python Core
description: Learn variables, control flow, and functions.
total_days: 21
schedule_days: daily
```

`modules/01-core/01-read-a-value.md`:

```markdown
---
key: lesson-1
title: Read a value
lesson_type: video
release_day: 1
required: true
blocks:
  project:
    rubric:
      title: Mini-check rubric
      criteria:
        - title: Clear explanation
          description: Explains what the script prints and why.
---

<!-- block key=video type=video -->

<!-- block key=instructions type=text -->
Predict what the script prints, then run it locally.

<!-- block key=practice type=exercise filename=hello.py submission_type=text_submission -->
Explain why the output changes when you reassign `name`.

<!-- solution -->
Reassigning `name` before `print(name)` updates the value printed.

<!-- block key=project type=exercise submission_type=repo_url_submission -->
Push your script to a repository and submit the URL.
```

### Converting and verifying

```bash
# Convert to deterministic pretty-printed JSON
scripts/course-package-convert path/to/my-course -o python-fundamentals.json

# Validate without writing output, checking directly against CoursePackageImporter
scripts/course-package-convert path/to/my-course --dry-run --verify

# Or run via Rails rake task (always verifies against CoursePackageImporter)
cd api && bin/rails 'course_packages:convert_markdown[../path/to/my-course,../python-fundamentals.json]'
```

The converter enforces the exact schema-v1 limits (2 MB JSON, 20 modules, 250 lessons, 20 blocks/lesson, 100,000 chars per body/solution, 1–12 rubric criteria, up to 40 recording sections per video/recording block with labels ≤120 chars, valid `release_day` for `schedule_days`, no media URLs or S3 keys) and emits stable, byte-identical JSON for idempotent re-imports. Keep all answer-bearing source files private — including lesson Markdown containing inline `<!-- solution -->` markers or a `solution` metadata/frontmatter field, `solutions/` files, and the generated JSON — and treat them as private staff material.
