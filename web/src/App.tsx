import { GithubIdentityCallback } from './pages/student/GithubIdentityCallback'
import { GithubAppSetup } from './pages/admin/GithubAppSetup'
import { NotFoundRoute } from './components/shared/NotFound'
import { NoAccess } from './components/shared/NoAccess'
import { RouteErrorBoundary } from './components/shared/AppErrorBoundary'
import { CohortSettingsEntry } from './pages/admin/CohortSettingsEntry'
import { lazy, Suspense, useEffect, useLayoutEffect, useRef, useState, type ReactNode } from 'react'
import { createBrowserRouter, RouterProvider, Navigate, Routes, Route, useLocation } from 'react-router-dom'
import { applySurface, invitationDestination } from './lib/brand'
import { applySchoolFavicon, isSchoolBrandPending, useSchoolBrand } from './lib/schoolBrand'
import { documentTitleForPath } from './lib/pageTitles'
import { legalContextForViewer } from './lib/legalBrand'
import { useAuthContext } from './contexts/AuthContext'
import { HomePage } from './pages/Home'
import { PostHogPageView } from './providers/PostHogProvider'
import { Layout } from './components/shared/Layout'
import { MaintenanceBanner, MaintenanceWatcher } from './components/shared/MaintenanceBanner'
import ProtectedRoute from './components/auth/ProtectedRoute'
import { LoadingSpinner } from './components/shared/LoadingSpinner'
import { MessagesLoadingShell } from './components/shared/MessagesLoadingShell'
import { AuthLoadingShell } from './components/auth/AuthLoadingShell'
import { UploadProvider } from './contexts/UploadContext'
import { CohortProvider } from './contexts/CohortContext'
import { ToastProvider, useToast } from './contexts/ToastContext'
import { ConfirmProvider } from './contexts/ConfirmContext'
import { LeaveGuardProvider } from './lib/useLeaveGuard'
import {
  AdminDashboard,
  AdminActivity,
  Announcements,
  CohortWorkspace,
  CohortManagement,
  CohortModuleGrading,
  CohortStudentView,
  CohortWatchProgress,
  ContentManagement,
  SubmissionAudit,
  PrivateMeetings,
  StaffPrivateMeetings,
  Grading,
  LessonEditor,
  LessonRecord,
  CurriculumRecord,
  ModuleRecord,
  RecordingRecord,
  OfficeHourRecord,
  PrivateMeetingRecord,
  LearningPlanRecord,
  ChannelRecord,
  RubricRecord,
  ActivityEventRecord,
  RecoveryPlanRecord,
  ContentReportRecord,
  OfferingRecord,
  LessonView,
  Messages,
  Profile,
  Recordings,
  Resources,
  SignInPage,
  SignUpPage,
  StudentDetail,
  StudentWorkspace,
  SubmissionDetail,
  StudentManagement,
  SupportQueue,
  Moderation,
  InterventionDetail,
  HelpRequestDetail,
  SchoolSettings,
  TeamManagement,
  TeamMemberDetail,
} from './lib/routePreload'
import { AccountDeletionPage, PrivacyPolicyPage, TermsPage } from './pages/Legal'
import { SupportPage } from './pages/Support'
import { handoffMemory } from './lib/hintHandoff'
import { CohortHomeRoute, LearnRoute, ModuleRoute, MyWorkRoute, TodayRoute } from './pages/student/StudentExperienceRoutes'
import { CourseCatalogRoute } from './pages/CourseCatalogRoute'
const TakeAttendance = lazy(() => import('./pages/admin/TakeAttendance').then((module) => ({ default: module.TakeAttendance })))
const StaffHintConversation = lazy(() => import('./pages/admin/hintHelper/HintConversationPage').then((module) => ({ default: module.StaffHintConversation })))
const HelpRequestHintConversation = lazy(() => import('./pages/admin/hintHelper/HintConversationPage').then((module) => ({ default: module.HelpRequestHintConversation })))
const DmCardHintConversation = lazy(() => import('./pages/admin/hintHelper/HintConversationPage').then((module) => ({ default: module.DmCardHintConversation })))
const AlertHintConversation = lazy(() => import('./pages/admin/hintHelper/HintConversationPage').then((module) => ({ default: module.AlertHintConversation })))
const ReviewHintConversation = lazy(() => import('./pages/admin/hintHelper/HintConversationPage').then((module) => ({ default: module.ReviewHintConversation })))
const WeeklyReview = lazy(() => import('./pages/admin/hintHelper/WeeklyReview').then((module) => ({ default: module.WeeklyReview })))
const ObserverWorkspace = lazy(() => import('./pages/observer/ObserverWorkspace').then((module) => ({ default: module.ObserverWorkspace })))
const CertificateVerificationPage = lazy(() => import('./pages/CertificateVerificationPage').then((module) => ({ default: module.CertificateVerificationPage })))

export function RouteLoadingFallback() {
  const location = useLocation()

  if (location.pathname.startsWith('/messages')) {
    return <MessagesLoadingShell />
  }

  if (/^\/sign-(in|up)(\/|$)/.test(location.pathname)) {
    return <AuthLoadingShell />
  }

  return <LoadingSpinner message="Loading..." />
}

function SuspendedRoute({ children }: { children: ReactNode }) {
  return <Suspense fallback={<RouteLoadingFallback />}>{children}</Suspense>
}

export function RouteTitle() {
  const location = useLocation()
  // The school brand can arrive after the first render (session sync).
  const schoolBrand = useSchoolBrand()
  const { productName, logoSrc, accentColor, source } = schoolBrand
  const { isLoading, isSignedIn, user, schoolSlug, accessDenied } = useAuthContext()
  const pending = isSchoolBrandPending()

  useLayoutEffect(() => {
    delete document.documentElement.dataset.bootBrand
    const surface = applySurface(location.pathname)
    const legalBrand = /^\/(privacy|terms|account-deletion)\/?$/.test(location.pathname)
      ? legalContextForViewer({ isLoading, isSignedIn, schoolSlug, user }, schoolBrand).brand
      : undefined
    document.title = pending && surface === 'app' ? 'Loading…'
      : documentTitleForPath(location.pathname, legalBrand, !isSignedIn || accessDenied)
    applySchoolFavicon(location.pathname)
  }, [location.pathname, productName, logoSrc, accentColor, source, pending, schoolBrand, isLoading, isSignedIn, schoolSlug, user, accessDenied])

  return null
}

/**
 * Show marketing immediately while Clerk loads, then take signed-in visitors
 * to Today. Clerk invitation links arrive here with a ticket and are
 * forwarded to the sign-up or sign-in page that can accept it.
 */
export function HomeRoute() {
  const { isSignedIn, isLoading, accessDenied } = useAuthContext()
  const location = useLocation()
  const destination = invitationDestination(location.search)
  if (destination) return <Navigate to={destination} replace />
  if (!isLoading && isSignedIn && !accessDenied) return <Navigate to="/dashboard" replace />
  return <HomePage />
}

/**
 * index.html's first script swaps /hint-handoff for the exercise before the
 * app loads. Reaching this route means it didn't run, so nothing attached is
 * kept and the visitor goes to Today.
 */
export function HintHandoffFallback() {
  handoffMemory.discard()
  return <Navigate to="/dashboard" replace />
}

function AppRoutes() {
  const { user, schoolSlug } = useAuthContext()
  const canOpenSettingsAsPlatformOwner = schoolSlug && user?.is_platform_owner && user.role !== 'observer'
  const schoolSettings = <SuspendedRoute><SchoolSettings /></SuspendedRoute>
  return (
    <>
      <PostHogPageView />
      <RouteTitle />
      <Routes>
        <Route path="/" element={<><MaintenanceBanner /><HomeRoute /></>} />
        <Route path="/courses" element={<><MaintenanceBanner /><CourseCatalogRoute /></>} />
        <Route path="/courses/:slug" element={<><MaintenanceBanner /><CourseCatalogRoute /></>} />
        <Route path="/certificates/:code" element={<><MaintenanceBanner /><SuspendedRoute><CertificateVerificationPage /></SuspendedRoute></>} />
        <Route path="/sign-in" element={<><MaintenanceBanner /><SuspendedRoute><SignInPage /></SuspendedRoute></>} />
        <Route path="/sign-up" element={<><MaintenanceBanner /><SuspendedRoute><SignUpPage /></SuspendedRoute></>} />
        <Route path="/privacy" element={<><MaintenanceBanner /><PrivacyPolicyPage /></>} />
        <Route path="/terms" element={<><MaintenanceBanner /><TermsPage /></>} />
        <Route path="/account-deletion" element={<><MaintenanceBanner /><AccountDeletionPage /></>} />
        <Route path="/support" caseSensitive element={<><MaintenanceBanner /><SupportPage /></>} />
        <Route path="/hint-handoff" element={<HintHandoffFallback />} />

        {user?.role === 'observer' ? (
          <Route path="*" element={<ProtectedRoute><><MaintenanceBanner /><SuspendedRoute><ObserverWorkspace /></SuspendedRoute></></ProtectedRoute>} />
        ) : <>
        <Route element={<ProtectedRoute requiredRole="staff" noAccessElement={<Layout><NoAccess /></Layout>} />}>
          <Route path="/admin/cohorts/:id/student-view/*" element={<SuspendedRoute><CohortStudentView /></SuspendedRoute>} />
        </Route>

        {/* Authenticated routes: gate before mounting the app shell */}
        <Route element={<ProtectedRoute />}>
          <Route element={<Layout />}>
            <Route path="/dashboard" element={<SuspendedRoute><TodayRoute /></SuspendedRoute>} />
            <Route path="/my-work" element={<SuspendedRoute><MyWorkRoute /></SuspendedRoute>} />
            <Route path="/cohorts/:id" element={<CohortHomeRoute />} />
            <Route path="/meetings" element={<SuspendedRoute><PrivateMeetings /></SuspendedRoute>} />
            <Route path="/materials" element={<SuspendedRoute><LearnRoute /></SuspendedRoute>} />
            <Route path="/modules/:id" element={<SuspendedRoute><ModuleRoute /></SuspendedRoute>} />
            <Route path="/lessons/:id" element={<SuspendedRoute><LessonView /></SuspendedRoute>} />
            <Route path="/github-app/authorize" element={<GithubIdentityCallback />} />
            <Route path="/github-app/setup" element={<GithubAppSetup />} />
            <Route path="/profile" element={<SuspendedRoute><Profile /></SuspendedRoute>} />
            <Route path="/recordings" element={<SuspendedRoute><Recordings /></SuspendedRoute>} />
            <Route path="/resources" element={<SuspendedRoute><Resources /></SuspendedRoute>} />
            <Route path="/announcements" element={<SuspendedRoute><Announcements /></SuspendedRoute>} />
            <Route path="/announcements/:id" element={<SuspendedRoute><Announcements /></SuspendedRoute>} />
            <Route path="/messages" element={<SuspendedRoute><Messages /></SuspendedRoute>} />
            <Route path="/messages/dm/:dmId" element={<SuspendedRoute><Messages /></SuspendedRoute>} />
            <Route path="/messages/:channelId" element={<SuspendedRoute><Messages /></SuspendedRoute>} />
            {/* The platform owner's worrying-message alerts open here at any school; the API serves no one else. */}
            <Route path="/hint-helper/alerts/:flagId" element={<SuspendedRoute><AlertHintConversation /></SuspendedRoute>} />
            {/* The platform owner's weekly review of conversations at every school; the API serves no one else. */}
            <Route path="/hint-helper/review" element={<SuspendedRoute><WeeklyReview /></SuspendedRoute>} />
            <Route path="/hint-helper/review/:markId" element={<SuspendedRoute><ReviewHintConversation /></SuspendedRoute>} />

            {/* Staff routes (admin + instructor) */}
            <Route element={<ProtectedRoute requiredRole="staff" />}>
              <Route path="/admin" element={<SuspendedRoute><AdminDashboard /></SuspendedRoute>} />
              <Route path="/admin/meetings" element={<SuspendedRoute><StaffPrivateMeetings /></SuspendedRoute>} />
              <Route path="/admin/meetings/:id" element={<SuspendedRoute><PrivateMeetingRecord /></SuspendedRoute>} />
              <Route path="/admin/students" element={<SuspendedRoute><StudentManagement /></SuspendedRoute>} />
              <Route path="/admin/students/:id" element={<SuspendedRoute><StudentDetail /></SuspendedRoute>} />
              <Route path="/admin/cohorts/:cohortId/students/:id/:tab?" element={<SuspendedRoute><StudentWorkspace /></SuspendedRoute>} />
              <Route path="/admin/cohorts" element={<SuspendedRoute><CohortManagement /></SuspendedRoute>} />
              <Route path="/admin/cohorts/:cohortId/attendance/:officeHourId" element={<SuspendedRoute><TakeAttendance /></SuspendedRoute>} />
              <Route path="/admin/cohorts/:id/settings" element={<CohortSettingsEntry />} />
              <Route path="/admin/cohorts/:id" element={<SuspendedRoute><CohortWorkspace /></SuspendedRoute>} />
              <Route path="/admin/cohorts/:id/watch-progress" element={<SuspendedRoute><CohortWatchProgress /></SuspendedRoute>} />
              <Route path="/admin/grading" element={<SuspendedRoute><Grading /></SuspendedRoute>} />
              <Route path="/admin/submissions/:id" element={<SuspendedRoute><SubmissionDetail /></SuspendedRoute>} />
              <Route path="/admin/support" element={<SuspendedRoute><SupportQueue /></SuspendedRoute>} />
              <Route path="/admin/help-requests/:id" element={<SuspendedRoute><HelpRequestDetail /></SuspendedRoute>} />
              <Route path="/admin/hint-helper/conversations/:id" element={<SuspendedRoute><StaffHintConversation /></SuspendedRoute>} />
              <Route path="/admin/hint-helper/help-request-links/:id" element={<SuspendedRoute><HelpRequestHintConversation /></SuspendedRoute>} />
              <Route path="/admin/hint-helper/dm-cards/:id" element={<SuspendedRoute><DmCardHintConversation /></SuspendedRoute>} />
              <Route path="/admin/interventions/:id" element={<SuspendedRoute><InterventionDetail /></SuspendedRoute>} />
              <Route path="/admin/cohorts/:cohortId/modules/:moduleId/grading" element={<SuspendedRoute><CohortModuleGrading /></SuspendedRoute>} />
              <Route path="/admin/content" element={<SuspendedRoute><ContentManagement /></SuspendedRoute>} />
              <Route path="/admin/curricula/:id" element={<SuspendedRoute><CurriculumRecord /></SuspendedRoute>} />
              <Route path="/admin/modules/:id" element={<SuspendedRoute><ModuleRecord /></SuspendedRoute>} />
              <Route path="/admin/lessons/:id" element={<SuspendedRoute><LessonRecord /></SuspendedRoute>} />
              <Route path="/admin/lessons/:id/edit" element={<SuspendedRoute><LessonEditor /></SuspendedRoute>} />
              {/* Staff record pages (L-5.2). Students get No access; the server answers 404 for anything else out of scope. */}
              <Route path="/admin/recordings/:id" element={<SuspendedRoute><RecordingRecord /></SuspendedRoute>} />
              <Route path="/admin/office-hours/:id" element={<SuspendedRoute><OfficeHourRecord /></SuspendedRoute>} />
              <Route path="/admin/learning-plans/:id" element={<SuspendedRoute><LearningPlanRecord /></SuspendedRoute>} />
              <Route path="/admin/channels/:id" element={<SuspendedRoute><ChannelRecord /></SuspendedRoute>} />
              <Route path="/admin/rubrics/:id" element={<SuspendedRoute><RubricRecord /></SuspendedRoute>} />
              <Route path="/admin/activity/:id" element={<SuspendedRoute><ActivityEventRecord /></SuspendedRoute>} />
              <Route path="/admin/recovery-plans/:id" element={<SuspendedRoute><RecoveryPlanRecord /></SuspendedRoute>} />
            </Route>

            <Route path="/admin/settings" element={canOpenSettingsAsPlatformOwner
              ? schoolSettings
              : <ProtectedRoute requiredRole="admin">{schoolSettings}</ProtectedRoute>} />

            {/* Admin-only routes */}
            <Route element={<ProtectedRoute requiredRole="admin" />}>
              <Route path="/admin/content/submission-audit" element={<SuspendedRoute><SubmissionAudit /></SuspendedRoute>} />
              <Route path="/admin/activity" element={<SuspendedRoute><AdminActivity /></SuspendedRoute>} />
              <Route path="/admin/moderation" element={<SuspendedRoute><Moderation /></SuspendedRoute>} />
              <Route path="/admin/moderation/reports/:id" element={<SuspendedRoute><ContentReportRecord /></SuspendedRoute>} />
              <Route path="/admin/offerings/:id" element={<SuspendedRoute><OfferingRecord /></SuspendedRoute>} />
              <Route path="/admin/team" element={<SuspendedRoute><TeamManagement /></SuspendedRoute>} />
              <Route path="/admin/team/:id" element={<SuspendedRoute><TeamMemberDetail /></SuspendedRoute>} />
            </Route>
          </Route>
        </Route>
        <Route path="*" element={<NotFoundRoute />} />
        </>}
      </Routes>
    </>
  )
}

function SchoolInviteNotice() {
  const { schoolInviteNotice } = useAuthContext()
  const { error } = useToast()
  const shown = useRef(0)
  useEffect(() => {
    if (!schoolInviteNotice || shown.current === schoolInviteNotice) return
    shown.current = schoolInviteNotice
    error('This invite link has expired or was already used')
  }, [error, schoolInviteNotice])
  return null
}

function SchoolRoutes() {
  const { schoolSlug } = useAuthContext()
  return <CohortProvider key={schoolSlug ?? 'legacy'}><AppRoutes /></CohortProvider>
}

// Data router enables navigation blockers, including browser Back/Forward. LeaveGuardProvider owns
// the router's one blocker; unsaved editors register with it through useLeaveGuard.
const makeRouter = () => createBrowserRouter([{
  errorElement: <RouteErrorBoundary />,
  path: '*',
  element: (
    <LeaveGuardProvider>
      <ToastProvider>
        <MaintenanceWatcher />
        <SchoolInviteNotice />
        <ConfirmProvider>
          <UploadProvider>
            <SchoolRoutes />
          </UploadProvider>
        </ConfirmProvider>
      </ToastProvider>
    </LeaveGuardProvider>
  ),
}])

function App() {
  const [router] = useState(makeRouter)
  return <RouterProvider router={router} />
}

export default App
