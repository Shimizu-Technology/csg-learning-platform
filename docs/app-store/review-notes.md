# App Review notes draft

Hafa Class is an education app for learners and staff at participating schools. Each school provisions access and invites its learners and staff. Public sign-up is unavailable. An account without a school invitation or membership cannot access school content.

## Guideline 4.8 login services

The app requires an existing school-provisioned education account. Continue with Google authenticates the user's existing school account. Email and password are always available as a sign-in option. The mobile app provides no public registration. We are requesting review under the existing education account exception to Guideline 4.8. [Apple's login services guideline](https://developer.apple.com/app-store/review/guidelines/#login-services).

## Reviewer access and steps

- School account email — `[DEMO_ACCOUNT_EMAIL]`
- Password — `[DEMO_ACCOUNT_PASSWORD]`
- School and role — Harbor Demo School, learner
- Choose **Use email and password**. Open Today, a lesson, and a seeded class conversation to review learning and communications.
- To find account deletion, follow **Profile → Privacy & safety → Request account deletion**. Confirming creates a request for authorized staff and displays the request status.
- Export compliance is configured as `ITSAppUsesNonExemptEncryption=false` in [app.json](../../mobile/app.json).

Internal preparation note. The lead's plan was unavailable on this host, so the 4.8 wording above was drafted from the implementation brief. Before submission, compare the wording with the lead's draft and verify the release Clerk instance's invitation and password settings. Provide stable synthetic reviewer access through review metadata.
