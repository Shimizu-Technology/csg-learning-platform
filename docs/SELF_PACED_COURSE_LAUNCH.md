# Self-paced focused courses: launch controls

This branch prepares course purchase and enrollment. **It does not open sales.** `COURSE_CHECKOUT_ENABLED` defaults to off, new Clerk signups remain closed in production unless `OPEN_COURSE_SIGNUPS` is explicitly enabled, and each course has its own `public_checkout_enabled` switch. `OPEN_COURSE_SIGNUPS=true` independently permits verified new Clerk accounts to become local student accounts even while checkout is off; keep it disabled until the account and eligibility flow is approved. No Stripe live key, public price, or course purchase terms are committed here.

## Course setup

Use one curriculum for the core lessons. Give its guided and self-paced offers separate cohorts. Set the self-paced cohort's `course_delivery` to `self_paced`, assign a staff `support_instructor_id`, keep the cohort active, and publish the curriculum only after videos, captions, exercises, answers, and the beginner rehearsal are complete. Do not put guided meeting instructions in shared curriculum blocks; use a guided cohort resource or separate guided orientation.

For the Python pilot, the required sequence is fundamentals, an independently built and explained expense-summary project, then an optional agent-assisted monthly extension with diff and test review. Put the optional lesson after the final project in the shared curriculum and verify that learners cannot access a staff answer key early. The learner-facing saved review example contains no required-project solution. An AI subscription is not needed to pass the fundamentals project. Do not mark the optional lesson required or include it in the project rubric. The same ordering applies to later standard focused courses; AI Engineering and Agent Workflows have separate tool-access gates.

The self-paced cohort defaults to 12 months of lesson access from confirmed payment and six weeks of instructor messaging from the learner's first Dashboard or lesson open. The support deadline cannot exceed the lesson deadline. The self-paced workspace allows a direct conversation with its assigned instructor and hides group channels. The student cannot book private meetings. An instructor's target is two business days on published Guam support days. Staff should handle one active course question at a time; the current DM system does not enforce question-thread state or that response target.

Set `stripe_price_id` and `public_price_cents` only after the price is approved. The app checks the Stripe Price is active, one-time, USD, and matches the stored cents before opening Checkout. Write the course purchase terms in Cohort Settings → Course offering; saving updates the terms version automatically, and a CSG self-paced offering without purchase terms is not ready for checkout. `public_checkout_enabled` must be true for the course to appear in the catalog, but sales stay disabled unless the environment switch is also on.

Before Stripe Checkout opens for a CSG self-paced course, a signed-in buyer accepts the Community Guidelines (if not already accepted), reads the offering's current purchase terms, and ticks two unticked boxes confirming agreement to the terms and refund rule and confirming they are 18 or older. The server records the accepted version, exact text, SHA-256 digest, 18-or-older confirmation, and timestamp on the purchase. Open sessions with recorded acceptance resume on the terms already accepted even if staff later update the offering's terms; fresh attempts and expired sessions always require accepting the current version.

## Payment setup and activation gate

Use a separate Stripe sandbox for development and CI. Configure a restricted API key, a webhook signing secret, and `FRONTEND_URL`. Subscribe the webhook to `checkout.session.completed`, `checkout.session.expired`, `checkout.session.async_payment_succeeded`, `checkout.session.async_payment_failed`, `charge.refunded`, `charge.dispute.created`, and `charge.dispute.closed`. Give the restricted key read access to Disputes and Charges. Both dispute events check the current result in Stripe. A win or closed warning counts the payment as paid again unless it was refunded. Course access stays as it is for a payment that already counted; a payment disputed before it was confirmed gives access like any new payment. An open or lost dispute blocks another checkout. Ask the buyer to contact support. Keep `STRIPE_WEBHOOK_SECRET` and the restricted key available while any Checkout session or refund can still arrive, even if new sales are turned off. The return page is informational; a verified paid webhook or a paid session retrieved by the server when resuming checkout grants access. A full refund or dispute removes access only when no other payment covers the course. A partial refund leaves access unchanged. When more than one school can be active, set `PLATFORM_OWNER_USER_ID` too: payments without a known school are reported to that account, and Stripe retries the event until the report is saved.

Before setting `COURSE_CHECKOUT_ENABLED=true` in production, approve the adult-only learner eligibility flow, purchase terms, refund policy, support days, tax treatment and required registrations, geographic sales scope, price, and access period. The proposed youth offer needs guardian consent and safeguarding work first. No automatic Stripe Tax setting is enabled here. Do not activate checkout by setting environment flags alone.

Each attempt keeps its own request, accepted terms, session and payment outcome. In Purchases, expand Payment attempts to identify the payment that covers the period before refunding a duplicate. A separate checkout that collects an extra payment shows as paid and stops holding a seat. Staff get a refund prompt. The extra payment leaves enrollment and dates alone, including when staff removed access. Its receipt stays available to the buyer.

A full refund or dispute removes access unless another payment for the same period still stands. A new payment replacing a reversed payment can restore an unexpired enrollment on its original dates after the usual eligibility checks. A renewal after expiry starts a new period under the terms the buyer accepted, even if an earlier payment arrived after a fixed end date. If restoring that enrollment puts the course over its seat limit, staff get an over-capacity note.

School admins get a notice with the payment ID when a dispute opens and another if the school loses. A dispute and what follows from it, such as another payment taking over or a win, is recorded even if no admin can receive the notice, and the notice stays in Purchases. An open or lost dispute still ends access and blocks another checkout. When a dispute closes in the school's favor on a payment that already counted, the payment counts again and staff get a note. Only staff can restore access in that case. If another payment also covers that period, the extra one gets a refund prompt.

For an unmatched payment, a school admin can choose Check with Stripe, read each result, and add a note before marking the alert as checked. A payment that covered an earlier term can pass this check even when a different payment now covers access. The check records the result without changing access or moving money. Reload Purchases if a new alert arrives.

## Rollback

Keep the attempt tables on an application rollback. Pause new sales and keep the attempt-aware webhook serving until all attempts are settled. If the webhook must roll back too, defer delivery during the handoff and replay affected events through the attempt-aware handler before reopening. Older handlers cannot reconcile a missing session or distinguish duplicate refunds.

Checkouts for courses with a seat limit carry the attempt key in `client_reference_id`. Handlers from before this release reject those sessions. Before rolling the webhook back past this release, let every limited checkout settle, or replay its events on this version afterward.

Before the previous release serves the admin inbox, turn on maintenance mode so checkouts, webhooks and workers stop writing, and stop the new release. Do not run both releases at once while these notifications exist. Run `DELETE FROM notifications WHERE notifiable_type = 'CoursePaymentEvent';` in the application database. Verify `SELECT count(*) FROM notifications WHERE notifiable_type = 'CoursePaymentEvent';` returns zero. The previous release cannot load these notifications. Keep the payment events, attempts and audit entries. Resume event delivery only on an attempt-aware handler.

## Required rehearsal

The restricted key must be able to list Checkout Sessions. Before launch, prove this in the sandbox with a seat-limited self-paced course. Interrupt the response after Stripe creates a session. Confirm the seat opens at the saved expiry. Try again and verify Learn finds the original session by its attempt reference, including on a later page. Check both an unpaid expiry and a completed payment. Confirm an inconclusive lookup sends an alert to Purchases and points the buyer to support. When Stripe has no session with the reference, confirm staff can clear the alert with a note and the buyer can start a new checkout.

The Netlify deploy preview is a frontend preview, **not** a complete staging environment. During September 27 browser QA, its `/courses` request could not reach the new route because the API still ran production code and did not allow the preview origin. The preview also used a production Clerk key that rejected the Netlify hostname. The page now shows a retryable unavailable state rather than treating that failure as an empty catalog. Do not use the public preview to claim authenticated catalog or checkout QA. Set up an approved staging hostname with a matching Rails branch/database, its own allowed CORS origin, and a Clerk environment authorized for that hostname; use Stripe sandbox credentials there. Keep production auth and CORS limited to their intended domains.

In the sandbox, test a new verified Clerk account with no bootcamp enrollment; open Checkout; cancel before paying and continue the same open session; expire that session, deliver a signed `checkout.session.expired` event, and confirm continuing creates a fresh attempt; return before the paid webhook; send a signed paid event; confirm one enrollment and all module assignments; open the course; confirm the support deadline; ask the assigned instructor a question; confirm the cutoff prevents another message; confirm a self-paced student cannot book a meeting; try another course; retry a failed asynchronous payment; process a full refund and a dispute; and verify a paid webhook still fulfills when new checkout is off. Use separate accounts to confirm one learner cannot access another learner's course.

The catalog route is `/courses`. Once that path, adult purchase terms, Stripe sandbox, and learner rehearsal are verified, the CSG site can link to it. The guided December pilot uses its existing invitation and payment process; this branch does not change that sale.

## Snapshot constraint follow-up

The `course_purchase_terms_positive` and `enrollment_support_weeks_positive` check constraints are intentionally `NOT VALID`. They enforce positive values on new writes without scanning legacy rows during deployment; nullable snapshots allow old and new app processes to overlap. After legacy purchase and enrollment snapshots are backfilled and checked, validate both constraints in a follow-up migration with `validate_check_constraint`. Constraint validation alone does not backfill null snapshots.

## Public course pages and review times

An offering's public course address is `/courses/:slug`. The migration and new
cohorts use the public catalog title, transliterated to lowercase ASCII, such as
`python-fundamentals`. Collisions receive `-2`, `-3`, and so on. Cohorts without a
public title keep a NULL slug and stay out of the public catalog. The first save
with a public title assigns the address, including the wizard's later copy step.
Reserved names and titles without usable ASCII characters use `course-<id>`.
An address is assigned once; changing a public title keeps its address. The
migration backfills titled cohorts and leaves untitled cohorts NULL. Existing `/courses?offering_id=` links
continue to select the course. Unlisted, inactive, empty, or draft-curriculum
courses are unavailable through the public detail endpoint.

Edit title, description, image, outcomes, duration, prerequisites and a plain-text
preview in the existing cohort Settings → Course offering panel. These changes
do not toggle checkout. Lesson count and numbered syllabus sections derive from
active lessons with content in the cohort's selected modules. Only lesson titles
are exposed; module/curriculum names, bodies, answers and staff data stay private.

School settings set the typical response time, initially “usually reviewed within
2 days”. Cohort Settings can override it; clearing the override inherits the school
default. Self-paced exercises receive instructor review in the same Grading area
as live-program work, with a delivery-mode label. This display setting does not
change snapshotted purchase access/support terms or promise private meetings.

After purchase, Open course leads to that course's Today. Start here explains the
learning flow and agreed support window. Dismissing it saves once per enrollment,
across devices; merely opening Today does not dismiss it.
