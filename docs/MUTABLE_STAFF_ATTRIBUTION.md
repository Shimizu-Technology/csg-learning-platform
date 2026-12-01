# Mutable staff attribution in OK B

Migration `20261201140000` adds same-school membership foreign keys for grading,
audit reviews, grade suggestion decisions, help request owners, intervention
owners, recovery plan owners, extension grants, and private meeting hosts. The
keys use the existing unique index
`index_school_memberships_on_school_id_and_user_id`. The validated user keys and
their delete actions stay in place. School Directory revocation retains the
membership row, so the attribution survives staff departures. The application
still checks a staff member's eligibility when assigning an actor or host.

## Apply order

Keep `ACTIVE_SCHOOL_SLUGS` empty. Finish #453 and #467 before deploying a release
that automatically applies #470. Adding an FK with `NOT VALID` skips the
existing-row scan, but PostgreSQL enforces it for new writes immediately.

1. Run and reconcile the CSG membership backfill (#453).
   `CsgMembershipBackfill` creates the CSG mirror for legacy users without
   any memberships, including current instructors and admins. It preserves
   existing CSG mirrors and skips other-school-only users. Those users cannot
   take staff actions through flag-off CSG authentication. Reconcile the
   backfill's concurrent-write report and confirm every account has a membership
   before continuing.
2. Run the legacy ownership stamp (#467) and inspect its results. Run the
   precheck below against the tagged rows. Resolve nonzero counts before
   installing the constraints. A NULL actor or NULL `school_id` skips these
   keys under PostgreSQL's default `MATCH SIMPLE`.
3. Apply migration `20261201140000` (#470). It adds named, non-deferrable keys
   with transaction-local 2-second lock and 30-second statement timeouts.
4. Rerun the precheck. In OK B, run `schools:ownership_validate_plan COUNTS=1`
   and execute the planned `VALIDATE CONSTRAINT` statements for these keys
   when all checks return zero. Coordinate the final stamp and activation
   with the #467 runbook.

After the backfill, flag-off account creation writes the CSG membership in
`User#after_create`. Staff promotions update the backfilled membership in
`User#after_update` through `LegacyCsgMembership.sync!`. Both callbacks run
inside the user write's transaction. The backfill reconciliation covers
legacy rows created before the create hook saw the first CSG membership.
School provisioning intentionally bypasses the legacy hook for school-owned
accounts.

## Read-only precheck

Run with an approved connection after checking the database URL. The first
count must be zero across all account roles and states, including students,
pending invites, and archived users. Accounts with memberships only at other
schools are the exception to having a CSG membership. #453 skips them because
they already belong to another school and flag-off CSG authorization excludes
them. Every account must have at least one membership. The second query emits
only edges with violations and should return no rows.

```sql
BEGIN READ ONLY;

SELECT count(*) AS users_without_any_membership
FROM users u
WHERE NOT EXISTS (
  SELECT 1 FROM school_memberships m WHERE m.user_id = u.id
);

WITH edges (edge, school_id, actor_id) AS (
  SELECT 'submissions.graded_by_id', school_id, graded_by_id FROM submissions
  UNION ALL SELECT 'submission_audit_reviews.reviewed_by_id', school_id, reviewed_by_id FROM submission_audit_reviews
  UNION ALL SELECT 'submission_grade_suggestions.decided_by_id', school_id, decided_by_id FROM submission_grade_suggestions
  UNION ALL SELECT 'help_requests.owner_id', school_id, owner_id FROM help_requests
  UNION ALL SELECT 'interventions.owner_id', school_id, owner_id FROM interventions
  UNION ALL SELECT 'recovery_plans.owner_id', school_id, owner_id FROM recovery_plans
  UNION ALL SELECT 'learner_extensions.granted_by_id', school_id, granted_by_id FROM learner_extensions
  UNION ALL SELECT 'private_meeting_configs.instructor_id', school_id, instructor_id FROM private_meeting_configs
)
SELECT e.edge, count(*) AS would_be_violations
FROM edges e
WHERE e.school_id IS NOT NULL AND e.actor_id IS NOT NULL
  AND NOT EXISTS (
    SELECT 1 FROM school_memberships m
    WHERE m.school_id = e.school_id AND m.user_id = e.actor_id
  )
GROUP BY e.edge
ORDER BY e.edge;

ROLLBACK;
```

## Rollback

If rolling back to a flag-off release or data state where tagged writes can
come from staff with no CSG membership, remove these new keys before that
rollback. Use `bin/rails db:migrate:down VERSION=20261201140000` on the approved
migration connection. This removes only the composite keys. It leaves the user
FKs, attribution values, membership rows and ownership tags intact.
