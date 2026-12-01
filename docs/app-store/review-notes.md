# App Review notes draft

Hafa Class is an education app for learners and staff at participating schools. Each school provisions access and invites its learners and staff. The app has no public sign-up screen. School content requires school-authorized access.

## Guideline 4.8 login services

Continue with Google uses the standard Google OAuth flow through Clerk. School access requires a verified email matching an account already invited or provisioned by the school. If Google completes authentication for an uninvited email, the app denies school access in the invitation-only configuration. Every provisioned account can use email and password. A user who signed up with Google and has no password can set one through **Use email and password → Forgot password?** using an email verification code. We request review under the existing education account exception to Guideline 4.8. [Apple's login services guideline](https://developer.apple.com/app-store/review/guidelines/#login-services).

## Reviewer access and steps

- School account email — `[DEMO_ACCOUNT_EMAIL]`
- Password — `[DEMO_ACCOUNT_PASSWORD]`
- School and role — Harbor Demo School, learner
- Choose **Use email and password**. Open Today, a lesson, and a seeded class conversation to review learning and communications.
- To find account deletion, follow **You → Privacy & safety → Request account deletion**. Confirming creates a request for authorized staff and displays the request status.
- Export compliance is configured as `ITSAppUsesNonExemptEncryption=false` in [app.json](../../mobile/app.json).

Internal preparation note. The lead's plan was unavailable on this host, so the 4.8 wording above was drafted from the implementation brief. Before submission, compare the wording with the lead's draft and verify that production open course sign-ups are disabled and confirm the release Clerk instance's OAuth transfer and password-reset behavior. The SDK attempts to transfer eligible OAuth sign-ins to sign-up. If Clerk permits that transfer, an uninvited user can create a Clerk identity before school access is denied. Confirm the 4.8 exception still applies to the release configuration. Provide stable synthetic reviewer access through review metadata.
