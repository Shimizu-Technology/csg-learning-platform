# External TestFlight draft

**Group** — Actualize Pilot

**Feedback email** — support@shimizu-technology.com

## Beta description

Hafa Class brings lessons, class updates, and school conversations into one app. This pilot is for invited Actualize learners and staff. Sign in with the account provided by your school.

## What to Test

- Check that your school, cohort and role are correct after signing in. Try email and password and, where provisioned, Google.
- Open Today, browse a lesson, resume a replay, and check a submission's feedback.
- Follow a class update and try a message or reply in an approved pilot conversation. Check that a notification opens the expected screen.
- If you encounter a problem, include the screen, steps, iPhone model and iOS version. Omit student names and other private information from your feedback.

## Beta App Review notes

Use **Use email and password** with `[DEMO_ACCOUNT_EMAIL]` and `[DEMO_ACCOUNT_PASSWORD]`. The reviewer account is enrolled in the synthetic Harbor Demo School with sample lessons, messages and updates.

Hafa Class has no public sign-up screen. Google uses standard OAuth through Clerk. In the invitation-only configuration, school access is limited to verified emails that the school has already invited or provisioned, even if Google authentication succeeds. Account holders without a password can set one using **Use email and password → Forgot password?**. We request review under the existing education account exception in [App Review Guideline 4.8](https://developer.apple.com/app-store/review/guidelines/#login-services).

Open Today, a sample lesson and the seeded class conversation to review the main flows. Find deletion requests under **You → Privacy & safety → Request account deletion**.
