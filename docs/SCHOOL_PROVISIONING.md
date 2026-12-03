# Provision an inactive school

Run these commands from `api/` against a verified staging or disposable
database. Wave 2 provisions the school, community policy, and first admin
membership. The `schools.site_url` migration is reserved for a later
production approval batch. This runbook does not authorize a production run.

## Preview

Verify the targets of both `DATABASE_URL` and `PRIMARY_DATABASE_URL` before
running any command. Confirm the database has the provisioning schema. Keep
`ACTIVE_SCHOOL_SLUGS` unset until Leon approves activation.

For Actualize, replace every placeholder with a value confirmed by Jay.
`LOGO_URL` and `SITE_URL` are optional. Supply absolute HTTPS URLs without
credentials for every URL you set.

```sh
SLUG=actualize \
NAME='<school name from Jay>' \
SHORT_NAME='<short name from Jay>' \
TIME_ZONE=America/Chicago \
SUPPORT_EMAIL='<support email from Jay>' \
ACCENT_COLOR='<hex accent color from Jay>' \
POLICY_VERSION='<policy version from Jay>' \
PRIVACY_URL='<HTTPS privacy URL from Jay>' \
TERMS_URL='<HTTPS terms URL from Jay>' \
DELETION_URL='<HTTPS account-deletion URL from Jay>' \
ADMIN_EMAIL='<first admin email from Jay>' \
DRY_RUN=1 bin/rails schools:provision
```

Review the JSON for existing rows, planned inserts or updates, and checklist
results. The preview uses placeholders for generated IDs and the pending
account identifier. No network requests are made. Verify any logo URL
separately. Archived accounts and existing accounts without a school
membership are reported as conflicts. Verify an existing admin’s legacy CSG
access and backfill their membership before provisioning if needed.

## Apply and verify

After Leon approves the writes for the verified environment, replace
`DRY_RUN=1` with `APPLY=1 CONFIRM=provision-actualize` and run the same command.
An explicit `DRY_RUN=1` always wins. A retry leaves existing values unchanged.
To change existing brand or policy fields, include `UPDATE=1` and a
comma-separated list such as `UPDATE_FIELDS=NAME,PRIVACY_URL`, along with the
new values. Listing `LOGO_URL` or `SITE_URL` with an empty value clears it.
`ADMIN_EMAIL` identifies the account for this run. It cannot change the role
or state of an existing membership.

```sh
bin/rails 'schools:readiness[actualize]'
```

Confirm the brand, IANA time zone, policy version, three policy URLs, and admin
membership pass. A pending membership means the admin still needs to redeem
an invitation. The task creates the pending account and membership as needed.
After activation approval, arrange delivery through a school-bound invitation
flow. The application can issue a signed token with
`SchoolInvitation.issue(membership)`. The verified account redeems it on
`POST /api/v1/sessions` with `X-School-Slug` and `X-School-Invite`. Keep the
token private. Provisioning does not send an email or change the membership
to active.

Expect the per-school settings check to fail until the
`school_settings.school_id` migration ships and a school settings row
exists. The logo check is skipped. The `activation` check reports state
rather than pass/fail (`INACTIVE` with `"Inactive (expected before activation)"`
before activation, `ACTIVE` with `"Active (listed in ACTIVE_SCHOOL_SLUGS)"`
once listed, or `FAIL` on misconfiguration). Resolve the activation blockers
and get Leon's approval before setting `ACTIVE_SCHOOL_SLUGS`.
