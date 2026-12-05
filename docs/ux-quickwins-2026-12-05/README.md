# Hafa Class usability quick wins — before/after screenshots (PR #643)

Captured in Chromium against the local loopback synthetic QA fixture (`scripts/qa/run` + `scripts/qa/where-used-fixtures.rb`). No real learner, cohort, or production data is pictured.

- **Before:** `origin/main` (`ff05a1ab`)
- **After:** `feat/ux-quick-wins` (`b5fb8301`)

## 1. Phone student header: Submitted work action (390×844)

Adds a **Submitted work** link beside **Grade next** on narrow screens (`<1024px`) so staff can open the student's Work tab for the same cohort without opening the section menu. Also renames the adjacent follow-up button to **Start staff follow-up**.

| Before | After |
| --- | --- |
| ![Before: phone student header without Submitted work](01-phone-submitted-work-before.png) | ![After: phone student header with Submitted work and Start staff follow-up](01-phone-submitted-work-after.png) |

## 2. Work rows lead with lesson title and hide redundant filter-clear link (390×844)

Leads each submission row with the numbered lesson title (`5 · QA Lab 1.3.1`), moves the exercise and attempt below it (`Practice · Attempt 1`), and hides the **All submitted work** link unless a filter is active.

| Before | After |
| --- | --- |
| ![Before: Work rows leading with Practice and showing redundant All submitted work link](02-work-lesson-title-before.png) | ![After: Work rows leading with numbered lesson titles without redundant link](02-work-lesson-title-after.png) |

## 3. Student Overview: View or edit personal learning plan (390×844)

Adds a **View or edit personal learning plan** link under **Learning at a glance** that jumps straight to `/learning#learning-plan` and focuses the personal plan section.

| Before | After |
| --- | --- |
| ![Before: Learning at a glance without personal learning plan link](03-overview-learning-plan-link-before.png) | ![After: Learning at a glance with View or edit personal learning plan link](03-overview-learning-plan-link-after.png) |

## 4. Learner Today: Updated by your instructor date (1280×800)

Replaces "Agreed with your instructor on …" with **Updated by your instructor on Sat, Dec 5.** after a staff plan save.

| Before | After |
| --- | --- |
| ![Before: Learner Today catch-up plan saying Agreed with your instructor](04-learner-today-plan-updated-before.png) | ![After: Learner Today catch-up plan saying Updated by your instructor](04-learner-today-plan-updated-after.png) |

## 5. Submission review: single rubric reminder naming the missing criterion (390×844)

States the rubric requirement above the grade choices, disables **Save grade** until every criterion is rated, and shows one button beside Save (**Rate Explain your approach**) that scrolls to and focuses the first unrated criterion.

| Before | After |
| --- | --- |
| ![Before: generic 1 rubric item left beside active Save grade](05-rubric-single-reminder-before.png) | ![After: Rate Explain your approach beside disabled Save grade](05-rubric-single-reminder-after.png) |

## 6. Staff Today: plain-text unread message preview (1280×800)

Formats unread message previews on staff Today with the shared plain-text formatter so Markdown syntax and code fences (`**Practice question** ```ruby puts 5 ``` `) render as readable text (**Practice question puts 5**), with a **Code snippet** fallback for code-only messages.

| Before | After |
| --- | --- |
| ![Before: Staff Today unread message showing raw Markdown and code fence](06-staff-today-plain-preview-before.png) | ![After: Staff Today unread message showing plain text preview](06-staff-today-plain-preview-after.png) |

## 7. Learn: redo next item labeled Review feedback and retry (1280×800)

Labels the sticky next-step bar **Review feedback and retry** instead of **Continue** when the learner's next item is a redo, keeping the existing exercise anchor link.

| Before | After |
| --- | --- |
| ![Before: Learn sticky bar labeled Continue for a redo lesson](07-learn-redo-label-before.png) | ![After: Learn sticky bar labeled Review feedback and retry](07-learn-redo-label-after.png) |

## 8. Phone lesson editor: Shared by N cohorts disclosure (390×844)

Collapses the multi-cohort warning into a compact **Shared by 2 cohorts** disclosure directly above the blocks at 390px that expands to show the affected cohorts and **Make a copy for one cohort**.

| Before | After |
| --- | --- |
| ![Before: tall multi-cohort banner at 390px](08-phone-lesson-editor-shared-before.png) | ![After: compact Shared by 2 cohorts disclosure above blocks at 390px](08-phone-lesson-editor-shared-after.png) |
