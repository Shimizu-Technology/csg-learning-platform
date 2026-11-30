# Apple App Review sandbox

The sandbox gives App Store and external TestFlight reviewers one learner account in CSG (school 1) while `ACTIVE_SCHOOL_SLUGS` is empty. The release lead runs these commands only after Leon approves the plan and confirms the target database and Clerk instance. Run from `api/`.

## Plan and apply

```sh
bin/rails app_review_sandbox
DRY_RUN=1 bin/rails app_review_sandbox:apply
APPLY=1 CONFIRM=app-review-sandbox bin/rails app_review_sandbox:apply
bin/rails app_review_sandbox:verify
```

The first two commands are equivalent to `app_review_sandbox:plan`. `DRY_RUN=1` takes precedence over `APPLY=1`. Review the write list, existing rows and conflicts. References beginning with `@` stand for generated IDs or timestamps. Rails supplies routine record timestamps and database defaults. Set the same `REVIEWER_EMAIL` for all commands if it differs from `appreview@shimizu-technology.com`. The task refuses to take over a different account or overwrite changes to reserved rows. A second successful apply has an empty write list.

Apply creates one draft curriculum with two modules and four published lessons for the enrolled reviewer. The text, exercise and ungraded quiz are synthetic. The quiz uses a reading block because a native graded knowledge check requires a stored correct answer. The cohort is unlisted and self-paced with checkout, GitHub, class channels, peer space, learner nudges, announcements and the listed cohort features disabled. Self-paced enrollment is outside the daily unlock digest audience. There is no learner leaderboard. The single workspace has no channels or community memberships. The reviewer is an active CSG student with one enrollment and 24 months of access. The reviewer’s DM directory lists active CSG admins. Leon is the only current active admin. Admins are resolved when the directory is read and add no rows to the plan.

Verify returns a failure exit code if any check fails. It checks the seeded content and switches, enrollment and workspace isolation, the DM audience, and exclusion from school-wide announcements and other cohort rosters. Plan and verify stay local to the Rails database and do not contact Clerk. Avoid adding real learners, files or discussions to this cohort.

## Clerk password sign-in

After apply and verify, use the production Clerk environment configured by `CLERK_PRODUCTION_ISSUER` and `CLERK_PRODUCTION_SECRET_KEY`. Inject a unique password through the release environment's secret mechanism as `REVIEWER_PASSWORD`.

```sh
APPLY=1 CONFIRM=app-review-sandbox bin/rails app_review_sandbox:clerk_user
```

This uses the Clerk Backend API to create `App Reviewer` with the configured email and password, then attaches the verified subject to the local account. The task commits a two-minute provisioning lease before contacting Clerk. Removal refuses while that lease is active. If a prior request created the account but failed before attachment, retry with the same password. An existing verified email match must also carry the reviewer’s Rails user ID as Clerk's external ID. An already attached identity keeps its current password. Provider errors are reported without response bodies. Keep the password in the approved secret store and Apple’s review credential fields.

Before submission, the release lead should sign in to the actual review build with the supplied email and password from a fresh device/session. Confirm the flow completes without an email code, MFA, or access to anyone else's account. Open Learn and the sandbox outline, open a text lesson and the exercise, and confirm that the available DM recipients match the active CSG admins. Repeat after any Clerk sign-in configuration change that could affect reviewers.

## Reviewer notes

Enter the reviewer email and password in the sign-in credentials fields for App Review and external TestFlight.

> Sign in using the email and password provided in the review credentials. Open Learn and choose App Review Sandbox. The two modules contain sample reading lessons, a short text exercise and an ungraded quiz. You can read lessons, mark them complete and try the exercise with sample text. Class channels are disabled. The sandbox uses synthetic course material and has no purchase requirement.

## Removal and a future school move

```sh
APPLY=1 CONFIRM=remove-app-review-sandbox bin/rails app_review_sandbox:remove
```

Removal deletes the reserved sandbox cohort, workspace, enrollment, curriculum and their dependent sandbox records in one transaction. It archives the reviewer and deletes the CSG membership. The archived local user and identity mapping remain for recordkeeping and to block later API sign-ins with that identity. Removal also clears the reviewer’s submissions and progress, notifications for those submissions, reports on sandbox messages, and audit events for the sandbox cohort. Removal refuses conflicting keys or outside relationships. Reapplying after archival requires a reviewed reactivation. Plan again after removal to inspect the retained reviewer.

The task prints the separate Clerk deletion step and any recorded issuer and subject. In that Clerk instance, verify the subject's email and external ID against the removal output, then delete that one subject. If an earlier Clerk call failed before local attachment, look up the reviewer email and confirm its Rails external ID before deletion. The Rails removal command never calls Clerk.

`bin/rails 'app_review_sandbox:move_to_school[slug]'` refuses until the requested non-CSG school exists and is activated. It remains a placeholder after activation. The later move needs a reviewed plan for membership, owned curriculum and cohort records, and the reviewer's selected school.

## Staff visibility and totals

The sandbox appears in the admin cohort list, curriculum library as a draft, Users, and the active-cohort instructor dashboard when viewed as an admin. Its own roster counts one learner. Unfiltered CSG user, enrollment, or cohort totals can include it. Instructors without a sandbox assignment do not get it in their assigned-cohort list. Other cohort rosters retain their own counts.

A supported internal designation across the product would need an explicit persisted cohort attribute or a documented use of the reserved marker, rules for related accounts and content, and coordinated filtering in staff indexes, dashboard aggregates, reporting and exports. It would also need tests for both school activation modes. This task uses the existing curriculum status and unlisted setting and adds no migration.
