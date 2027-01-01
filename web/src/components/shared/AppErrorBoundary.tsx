import { useRouteError } from 'react-router-dom'
import { Component, useEffect, type ErrorInfo, type ReactNode } from 'react'
import { AlertTriangle, RefreshCw } from 'lucide-react'
import { useAuthContext } from '../../contexts/AuthContext'
import { allowsPostHogDestination, isPublicCsgPage } from '../../lib/posthogDestination'
import { type PostHogTask, reportDepartingViewerError, setPostHogDestinationAllowed, withPostHog } from '../../lib/posthogClient'
import { brand, hafaClassBrand, surfaceForPath } from '../../lib/brand'
import { pageTitle } from '../../lib/glossary'
import { ERROR_PAGE_NAME } from '../../lib/pageTitles'
import { Button } from '../ui/Button'

interface AppErrorBoundaryProps {
  children: ReactNode
  csgViewerId?: string
}

interface AppErrorBoundaryState {
  failed: boolean
}

/** The tab says the app failed, instead of keeping the title of the page that broke. */
function ErrorTitle() {
  useEffect(() => { document.title = pageTitle(ERROR_PAGE_NAME, errorBrand()) }, [])
  return null
}

/** Public routes fail in the host brand; signed-in ones in the school's. */
function errorBrand() {
  return typeof window !== 'undefined' && surfaceForPath(window.location.pathname) === 'public' ? hafaClassBrand : brand
}

export class AppErrorBoundary extends Component<AppErrorBoundaryProps, AppErrorBoundaryState> {
  state: AppErrorBoundaryState = { failed: false }

  static getDerivedStateFromError(): AppErrorBoundaryState {
    return { failed: true }
  }

  componentDidCatch(error: unknown, info: ErrorInfo) {
    // A failed route never mounts its pageview gate. Check the live URL
    // even when the previous screen was itself an error fallback.
    const { csgViewerId } = this.props
    const { href, pathname, search } = window.location
    const capture: PostHogTask = (posthog) => {
      posthog.captureException(error, {
        source: 'react_error_boundary',
        react_component_stack: info.componentStack,
      })
    }
    const destinationAllowed = allowsPostHogDestination(search)
    if (destinationAllowed && reportDepartingViewerError(capture)) return
    const allowed = destinationAllowed && (!!csgViewerId || isPublicCsgPage(pathname))
    setPostHogDestinationAllowed(allowed)
    if (!allowed) return

    const report = () => {
      if (window.location.href === href) withPostHog(capture, csgViewerId)
    }
    // Child boundaries run before AuthProvider's identity layout effect.
    // Wait only for this commit, and only for the same confirmed CSG user.
    if (csgViewerId) queueMicrotask(report)
    else report()
  }

  private reload = () => {
    window.location.reload()
  }

  render() {
    if (!this.state.failed) return this.props.children

    return (
      <main className="flex min-h-screen items-center justify-center bg-surface-page px-4 py-12 text-ink">
        <ErrorTitle />
        <section
          aria-labelledby="app-error-title"
          className="app-surface w-full max-w-lg p-6 sm:p-8"
        >
          <span className="flex h-12 w-12 items-center justify-center rounded-2xl bg-warning-soft text-warning-ink">
            <AlertTriangle aria-hidden="true" className="h-6 w-6" />
          </span>
          <p className="app-eyebrow mt-6">{errorBrand().productName}</p>
          <h1 id="app-error-title" className="mt-2 text-2xl font-bold tracking-tight">{ERROR_PAGE_NAME}</h1>
          <p className="mt-3 text-sm leading-6 text-ink-secondary">
            Your work is still safe. Reload the app to reconnect and continue.
          </p>
          <Button className="mt-6" fullWidth onClick={this.reload}>
            <RefreshCw aria-hidden="true" className="h-4 w-4" />
            Reload {errorBrand().productName}
          </Button>
        </section>
      </main>
    )
  }
}

function RethrowRouteError(): never { throw useRouteError() }

/** Delegate router-caught failures to the app's reporting and recovery boundary. */
export function RouteErrorBoundary() {
  const { isSignedIn, isLoading, schoolSlug, user } = useAuthContext()
  const csgViewerId = isSignedIn && !isLoading && schoolSlug === 'csg' && user ? String(user.id) : undefined
  return <AppErrorBoundary csgViewerId={csgViewerId}><RethrowRouteError /></AppErrorBoundary>
}
