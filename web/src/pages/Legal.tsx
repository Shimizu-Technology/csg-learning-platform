import { mailtoHref } from '../lib/mailto'
import { useAuthContext } from '../contexts/AuthContext'
import { useStudentExperience } from '../lib/studentExperience'
import { HAFA_CLASS_DELETION_SUPPORT, hafaClassBrand, type Brand } from '../lib/brand'
import { legalContextForViewer, publishedPolicyUrl } from '../lib/legalBrand'
import { useSchoolBrand } from '../lib/schoolBrand'
import { Link } from 'react-router-dom'
import { Mail, ShieldCheck } from 'lucide-react'
import type { ReactNode } from 'react'
import { AnchorButton } from '../components/ui/Button'
import { PublicFooter, PublicHeader } from '../components/brand/PublicChrome'
import { AiFeatureDisclosureSection } from '../components/legal/AiFeatureDisclosureSection'

// Display only. The community-terms acceptance gate keys on CommunityPolicy::VERSION (API), not these dates,
// so changing a date here never asks existing users to accept again.
const updatedAt = 'August 17, 2026'
const privacyUpdatedAt = 'January 1, 2027'
function useLegalContext() {
  const viewer = useAuthContext()
  const school = useSchoolBrand()
  const context = legalContextForViewer(viewer, school)
  return { ...context, policy: context.nonCsgSchool ? viewer.user?.community_policy : undefined }
}

function LegalShell({ brand, eyebrow, title, intro, children, published, lastUpdated = updatedAt }: { brand: Readonly<Brand>; eyebrow: string; title: string; intro: string; children: ReactNode; published?: boolean; lastUpdated?: string }) {
  const { user, isSignedIn, isLoading } = useAuthContext()
  const { v2 } = useStudentExperience()
  const returnToToday = Boolean(!isLoading && isSignedIn && user && (user.is_staff || v2))
  return (
    <div className="flex min-h-svh flex-col bg-brand-cream text-ink">
      <PublicHeader
        displayBrand={brand}
        actions={
          <nav className="flex flex-wrap justify-end text-sm font-semibold text-ink-secondary" aria-label="Legal navigation">
            <Link className="inline-flex min-h-11 items-center rounded-md px-2 hover:text-ink sm:px-3" to="/privacy">Privacy</Link>
            <Link className="inline-flex min-h-11 items-center rounded-md px-2 hover:text-ink sm:px-3" to="/terms">Terms</Link>
            <Link className="inline-flex min-h-11 items-center rounded-md px-2 hover:text-ink sm:px-3" to="/account-deletion">Delete account</Link>
          </nav>
        }
      />
      <main className="safe-px mx-auto w-full max-w-4xl flex-1 py-10 lg:py-14">
        {returnToToday && <Link to="/dashboard" className="app-link mb-4 inline-flex min-h-11 items-center">Back to Today</Link>}
        {!isLoading && isSignedIn === false && <Link to="/" className="app-link mb-4 inline-flex min-h-11 items-center">Back to home</Link>}
        <header className="border-b border-brand-line pb-8">
          <p className="brand-eyebrow">{eyebrow}</p>
          <h1 className="mt-4 font-display text-4xl font-medium leading-tight tracking-[-0.02em] sm:text-5xl">{title}</h1>
          <p className="mt-5 max-w-2xl text-lg leading-8 text-ink-secondary">{intro}</p>
          {!published && <p className="mt-4 text-sm font-semibold tabular-nums text-ink-secondary">Effective and last updated {lastUpdated}</p>}
        </header>
        <article className="prose prose-tokens max-w-none py-9 prose-headings:font-bold prose-headings:tracking-tight prose-a:text-primary-ink">
          {children}
        </article>
        <p className="flex items-center gap-3 rounded-md border border-brand-line bg-surface-raised p-4 text-sm text-ink-secondary">
          <ShieldCheck className="h-5 w-5 shrink-0 text-ink-muted" aria-hidden="true" />
          <span>{brand.operatorName} operates {brand.productName}{brand !== hafaClassBrand && <> for {brand.schoolName}</>}.</span>
        </p>
      </main>
      <PublicFooter displayBrand={brand} />
    </div>
  )
}

function PublishedPolicy({ brand, eyebrow, title, href }: { brand: Readonly<Brand>; eyebrow: string; title: string; href: string }) {
  return (
    <LegalShell brand={brand} eyebrow={eyebrow} title={title} intro={`Read the policy published by ${brand.schoolName}.`} published>
      <AnchorButton href={href} shape="brand" className="not-prose no-underline">Read {brand.schoolShortName}’s {title.toLowerCase()}</AnchorButton>
    </LegalShell>
  )
}

export function PrivacyPolicyPage() {
  const { brand, policy, nonCsgSchool } = useLegalContext()
  const { schoolFeatures } = useAuthContext()
  const discloseOpenAI = nonCsgSchool && schoolFeatures?.voice_dictation
  const privacyEmail = brand.privacyEmail
  const href = publishedPolicyUrl(policy?.privacy_url)
  if (href) return <PublishedPolicy brand={brand} eyebrow="Privacy" title="Privacy policy" href={href} />
  return (
    <LegalShell brand={brand} eyebrow="Privacy" title="Privacy policy" lastUpdated={privacyUpdatedAt} intro={`This policy explains what ${brand.productName} handles, why it is needed for the classroom, and the choices available to students, instructors, and administrators.`}>
      <h2>Who operates {brand.productName}</h2>
      <p>{brand.operatorName} operates {brand.productName}{brand === hafaClassBrand ? ' for participating schools' : <>, on the web and in the {nonCsgSchool ? `${hafaClassBrand.productName} app` : `${brand.schoolName} mobile app`}, for {brand.schoolName}</>}. Privacy questions may be sent to <a href={mailtoHref(privacyEmail)}>{privacyEmail}</a>.</p>

      <h2>Information we handle</h2>
      <ul>
        <li><strong>Account and identity:</strong> name, email address, profile image, role, cohort, saved time zone, sign-in identifiers, and optional GitHub username.</li>
        <li><strong>Learning records:</strong> lesson progress, submissions, grades, instructor feedback, checks, meeting bookings, help requests, follow-up plans, and recording progress.</li>
        <li><strong>Communications:</strong> messages, reactions, attachments, reports, moderation decisions, notification preferences, school email preferences, and school cohort email history (recipient, approved email template and occasion, send times, and delivery outcome). When your school enables private calendar subscriptions, we also store a non-readable token digest for your private calendar link.</li>
        <li><strong>Device and diagnostics:</strong> push-notification tokens, app version, device identifiers used for notification registration, limited product analytics, and error diagnostics.</li>
        <li><strong>Approximate location:</strong> we may infer an approximate location (city or region) from your IP address for security and basic analytics.</li>
        <li><strong>Optional media:</strong> photos or files you deliberately select, and microphone audio only when you choose voice transcription. A voice draft is editable and is not automatically sent as a message.</li>
      </ul>

      <h2>How we use information</h2>
      <p>We use information to authenticate authorized learners and staff, deliver coursework, track progress, provide feedback and support, operate class communications, send required and optional school emails, provide private calendar subscriptions when enabled by your school, send requested notifications, moderate safety reports, secure the service, diagnose failures, and improve the learning experience.</p>
      <p>When your school enables cohort email, scheduled learner emails default to your saved valid time zone. If no valid time zone is saved, they use your school’s time zone. Your school may also choose to send a specific email on your school’s time zone. Replies to cohort emails go to your school’s support address.</p>

      <h2>Service providers and sharing</h2>
      <p>We do not sell personal information. Information is shared only as needed with service providers that help operate the platform, including Clerk for authentication; Netlify, Render, Neon, and Amazon Web Services for hosting and storage; Expo, Google Firebase, and Apple for mobile delivery and notifications; PostHog for configured product analytics and diagnostics; Resend for email; GitHub for connected coursework; and an approved transcription provider when voice transcription is enabled. Information may also be disclosed when legally required or necessary to protect students, staff, or the service.</p>
      <p>If you subscribe to a private calendar link in an external calendar app, that calendar provider fetches your eligible schedule events (effective due dates, live classes, office hours, and neutral “1:1 Meeting” bookings) with links back to the signed-in app. Feeds do not include grades, rosters, attendance, notes, learner names in private meetings, or direct meeting join links. Your calendar provider controls refresh timing and may keep events it already downloaded.</p>

      {discloseOpenAI && <p>When you use voice dictation, OpenAI processes your audio to create an editable draft.</p>}

      <p>Authorized school staff may use AI assistants to help read and draft replies or feedback on class messages, help requests and submissions. Staff review every reply and grade before it is sent.</p>

      <AiFeatureDisclosureSection />

      <h2>Shared recordings</h2>
      <p>When a school enables recording links, teachers can share individual videos. Anyone with the link can watch and forward it. Course staff see student names and web play counts as learning records. We count public plays separately without linking them to an account, even if you are signed in. We use temporary codes derived from network addresses to limit traffic. When we complete an account deletion, we remove the student’s name from play counts. Play records contain no IP addresses and are removed with the recording. Loading a YouTube player connects to YouTube, which processes information under its own privacy policy.</p>

      <h2>Security, retention, and deletion</h2>
      <p>Data is transmitted over encrypted connections and access is restricted by role. We retain active account and learning records for the educational program and retain limited records afterward when reasonably necessary for academic records, security, dispute resolution, legal obligations, or community safety. Retention may differ by record type.</p>
      <p>When your school uses cohort email, we keep named send records indefinitely as an audit history visible only to your school’s administrators. Each record stores the recipient, approved email template and occasion, send times, and delivery outcome. Short-lived replay data used to deliver a message is cleared once delivery settles or after the safe replay window.</p>
      <p>You may request deletion from <strong>You → Privacy &amp; safety → Request account deletion</strong> in the mobile app, from <strong>Profile and settings → Privacy &amp; safety → Request account deletion</strong> on the web, or through the <Link to="/account-deletion">account deletion page</Link>. We will verify the request and explain any information that must be retained. Deactivation alone is not treated as completion of a valid deletion request.</p>
      <p>While a deletion request is pending or being processed, we stop planning and sending new cohort emails to your account and immediately revoke your private calendar links across schools. When a verified deletion request completes, we immediately cancel your queued cohort emails and scrub your account link, name, email address, personalized content, and other identifying details from cohort email history and trigger records across schools. Only minimal non-identifying delivery keys and outcomes remain to prevent duplicate sends. Separate bounce and complaint suppression records for an email address can remain after deletion, so an address that bounced or complained is not emailed again.</p>
      <p>If a staff member is assigned to sign or confirm school cohort emails, their name and role assignment remain in place while a deletion request is pending or being processed so eligible learners still receive scheduled school mail. When the deletion request completes—or if their school membership is revoked—their signer assignment is removed and their name is scrubbed from stored email schedule and message records.</p>

      <h2>Your choices</h2>
      <p>You can control notification preferences, choose whether to share files or microphone audio, report content or users, block another user, and request account/data deletion. Device permissions can also be changed in Android or iOS settings.</p>
      <p><strong>School cohort emails:</strong> Required logistics emails cover essential access, joining, deadlines, completion at risk, and other core class operations. They cannot be turned off while you are eligible and explain why they were sent. Optional school emails cover encouragement and general news. You can turn optional school email on or off for your school at any time in the mobile app, on the web, or through the link at the bottom of any optional email. Until you set a choice for your school, learners inherit their account-wide reminder setting and staff start with optional school email on. Changing your choice for one school does not change your general reminder setting or another school’s setting.</p>
      <p><strong>Send time zone:</strong> You can update your saved time zone in your profile. A change applies to future unplanned cohort emails and does not move emails already planned for your account.</p>
      <p><strong>Private calendar links:</strong> When your school enables private calendar subscriptions, learners can create, replace, or revoke a private calendar link from <strong>You</strong> in the mobile app or <strong>Profile and settings</strong> on the web. Authorized staff can manage a cohort feed from the cohort schedule. Revoking or replacing a link stops future fetches immediately, though your calendar provider may keep events it already downloaded.</p>

      <h2>Younger learners</h2>
      <p>{brand.productName} is an enrollment-managed educational service and is not directed to children under 13. If a learner is under the age of majority, {brand === hafaClassBrand ? 'their school' : brand.schoolName} may coordinate appropriate enrollment and consent with the learner and their parent or guardian.</p>

      <h2>Changes</h2>
      <p>Material changes will be reflected by a new effective date. When changes affect community participation, users may be asked to accept the updated terms before sharing new content.</p>
    </LegalShell>
  )
}

export function TermsPage() {
  const { brand, policy } = useLegalContext()
  const privacyEmail = brand.privacyEmail
  const href = publishedPolicyUrl(policy?.terms_url)
  if (href) return <PublishedPolicy brand={brand} eyebrow="Community & service" title="Terms and community guidelines" href={href} />
  const schoolName = brand === hafaClassBrand ? 'your school' : brand.schoolName
  return (
    <LegalShell brand={brand} eyebrow="Community & service" title="Terms and community guidelines" intro={`${brand.productName} is a learning community. These terms keep classroom collaboration useful, respectful, and safe.`}>
      <h2>Authorized educational use</h2>
      <p>{brand.productName} is provided to invited {brand === hafaClassBrand ? 'school' : brand.schoolName} students, instructors, and administrators. Keep account access private, provide accurate information, and use the service for legitimate learning, teaching, support, and community activities.</p>

      <h2>Community expectations</h2>
      <p>Do not post or send harassment, bullying, threats, hate, sexual or exploitative content, spam, scams, malware, illegal material, another person’s private information, or content that infringes intellectual-property rights. Do not impersonate others, bypass access controls, disrupt the service, or use classroom information outside its intended context.</p>

      <h2>Your content</h2>
      <p>You retain ownership of content you create. You give {brand.operatorName} and {schoolName} the limited permission needed to store, display, transmit, review, and process that content to operate the classroom, provide feedback and support, maintain safety, and comply with law.</p>

      <h2>Reports, blocking, and moderation</h2>
      <p>Use the in-app actions to report a message or user and to block unwanted direct interaction. Reports are reviewed by authorized staff. We may remove content, restrict communication, preserve evidence, suspend access, or take other proportionate action. Blocking does not prevent staff from accessing information needed for instruction, safeguarding, or moderation, and essential updates from staff may still be delivered.</p>

      <h2>Learning records and availability</h2>
      <p>Coursework, feedback, and progress views support instruction but do not replace official decisions communicated by {schoolName}. We work to keep the service reliable, but availability may be interrupted for maintenance, security, or circumstances outside our control.</p>

      <h2>Third-party services</h2>
      <p>Some features connect to services such as Clerk, GitHub, YouTube, Apple, Google, and notification or transcription providers. Their own terms may also apply when you use those features.</p>

      <h2>Ending access</h2>
      <p>You may stop using the app or request account deletion. {brand === hafaClassBrand ? 'Your school' : brand.schoolName} may restrict or end access when enrollment ends, these terms are violated, or action is reasonably necessary to protect the community or service. Applicable learning, safety, and legal records may be retained as described in the Privacy Policy.</p>

      <h2>Contact</h2>
      <p>Questions or appeals can be sent to <a href={mailtoHref(privacyEmail)}>{privacyEmail}</a>.</p>
    </LegalShell>
  )
}

export function AccountDeletionPage() {
  const { brand, platformDeletion } = useLegalContext()
  const privacyEmail = platformDeletion ? hafaClassBrand.privacyEmail : brand.privacyEmail
  return (
    <LegalShell brand={brand} eyebrow="Account control" title="Request account and data deletion" intro={`You can ask us to delete your ${brand.productName} account and associated personal data without needing the app installed.`}>
      <h2>Request from the app</h2>
      <p>In the mobile app, open <strong>You → Privacy &amp; safety → Request account deletion</strong>. On the web, open your account menu and choose <strong>Profile and settings → Privacy &amp; safety → Request account deletion</strong>. This records a pending request for authorized staff to review.</p>

      <h2>Request by email</h2>
      <p>Email {platformDeletion ? HAFA_CLASS_DELETION_SUPPORT : 'us'} from the address connected to your {brand.schoolAbbreviation} account. Include the full name and email address on the account. Do not send a password, sign-in code, government ID, or other unnecessary sensitive information.</p>
      <p><AnchorButton variant="primary" size="lg" className="not-prose no-underline" href={mailtoHref(privacyEmail, `${brand.productName} account deletion request`)}><Mail className="h-4 w-4" aria-hidden="true" />Email a deletion request</AnchorButton></p>

      <h2>What happens next</h2>
      <p>{platformDeletion ? HAFA_CLASS_DELETION_SUPPORT : 'We'} will verify account ownership, confirm the scope, and process the request. Personal data associated with the account will be deleted unless a limited record must be retained for academic records, security, fraud prevention, dispute resolution, safeguarding, or another legal obligation. If retention is required, we will explain the category and reason.</p>
      <p>Submitting a request does not immediately delete or lock your account, and it does not delete another person’s messages or records.</p>
      <p id="account-deletion-pending-heading"><strong>While your request is pending or being processed:</strong></p>
      <ul aria-labelledby="account-deletion-pending-heading">
        <li>We stop planning and sending new school cohort emails to your account across schools, and skip any already-planned cohort emails for your account.</li>
        <li>We immediately revoke your private calendar links across schools and block new or replacement links. Your external calendar app controls refresh timing and may keep events it already downloaded.</li>
        <li>If you are a staff member assigned to sign or confirm school cohort emails, your signer role stays in place while the request is pending or being processed so eligible learners still receive scheduled school mail.</li>
      </ul>
      <p id="account-deletion-completed-heading"><strong>When your request is completed:</strong></p>
      <ul aria-labelledby="account-deletion-completed-heading">
        <li>We immediately cancel your queued cohort emails across schools.</li>
        <li>We immediately scrub your account link, name, email address, personalized content, and other identifying details from cohort email send history and trigger records across schools. Only minimal non-identifying delivery keys and outcomes remain to prevent duplicate sends. Separate bounce and complaint suppression records for an email address can remain after deletion, so an address that bounced or complained is not emailed again.</li>
        <li>If you were assigned to sign or confirm school cohort emails, your signer role is detached and your name is removed from stored email schedule and message records.</li>
        <li>Your private calendar links remain revoked.</li>
      </ul>
      <p id="account-deletion-declined-heading"><strong>If your request is declined:</strong></p>
      <ul aria-labelledby="account-deletion-declined-heading">
        <li>You become eligible for future cohort emails again, but emails skipped while the request was pending or processing are not sent afterward. You can still find missed class information in the app, such as in Updates and your cohort schedule.</li>
        <li>Previously revoked private calendar links stay invalid, though an eligible account can create a new link.</li>
      </ul>
    </LegalShell>
  )
}
