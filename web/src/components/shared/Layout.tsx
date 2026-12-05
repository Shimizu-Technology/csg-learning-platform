import { conversationAttentionCount, subscribeUnreadRefresh, unreadRefreshVersion } from '../../lib/unread'
import { ConversationSummaryFreshness } from '../../lib/conversationSummaryFreshness'
import { useCallback, useEffect, useRef, useState } from 'react'
import { Link, matchPath, Outlet, useLocation } from 'react-router-dom'
import { ReturnOrigin } from '../../contexts/PreviewNavigationContext'
import { originLabel } from '../../lib/recordOrigin'
import { usePageFade } from '../../lib/motion'
import { X, PanelLeftClose, PanelLeftOpen, Search, Ellipsis, Bell } from 'lucide-react'
import { useAuthContext } from '../../contexts/AuthContext'
import { useSchoolBrand } from '../../lib/schoolBrand'
import { studentExperienceOn } from '../../lib/studentExperience'
import { SchoolMark } from '../brand/SchoolMark'
import { PlatformByline } from '../brand/PlatformByline'
import { useCohortContext } from '../../contexts/CohortContext'
import { api } from '../../lib/api'
import { lockBodyScroll } from '../../lib/bodyScrollLock'
import { afterPushCheckPaint, refreshExistingPushSubscription, pushSupported, webPushPreferenceEnabled } from '../../lib/pushNotifications'
import { subscribeToUserMessages } from '../../lib/realtime'
import { isVisiblePage } from '../../lib/backgroundActivity'
import { isAlumniOnlyEnrollment } from '../../lib/enrollments'
import { preloadPrimaryRoutes, preloadRoute } from '../../lib/routePreload'
import type { ChannelMessageEvent, ChannelSummary, DirectConversationSummary } from '../../types/api'
import { CommandPalette } from './CommandPalette'
import { CohortSwitcher } from './CohortSwitcher'
import { AccountMenu } from './AccountMenu'
import { MaintenanceBanner } from './MaintenanceBanner'
import { getMaintenanceState, useMaintenanceMode } from '../../lib/maintenance'
import { IconButton } from '../ui/Button'
import { useKeyboardAwareViewport } from '../../lib/visualViewport'
import { shellNavigation } from '../../lib/shellNavigation'

function mobileHeaderTitle(pathname: string, search: string): string | null {
  const normalized = pathname.replace(/\/+$/, '') || '/'
  if (normalized === '/resources') return 'Resources'
  if (normalized === '/my-work') return 'My work'
  if (normalized === '/profile') return 'Profile'
  if (normalized === '/meetings') return 'Meetings'
  if (normalized === '/admin/settings') return 'Settings'
  if (normalized === '/admin/content/submission-audit') return 'Submission audit'
  if (/^\/messages\/dm\/\d+$/.test(normalized)) return 'Messages'
  return originLabel(`${pathname}${search}`) || null
}

interface LayoutProps {
  children?: React.ReactNode
}

export function Layout({ children }: LayoutProps) {
  const brand = useSchoolBrand()
  const [sidebarOpen, setSidebarOpen] = useState(false)
  const [commandPaletteOpen, setCommandPaletteOpen] = useState(false)
  const menuButtonRef = useRef<HTMLButtonElement>(null)
  const closeButtonRef = useRef<HTMLButtonElement>(null)
  const restoreMenuButtonFocusRef = useRef(false)
  const [collapsed, setCollapsed] = useState(() => {
    try { return localStorage.getItem('sidebar-collapsed') === 'true' } catch { return false }
  })
  const lastPresenceUpdateAtRef = useRef(0)
  const location = useLocation()
  const mainRef = useRef<HTMLElement>(null)
  // Page changes fade the main content in (160ms); the nav stays still.
  usePageFade(mainRef, location.pathname)
  const isMessagesRoute = location.pathname.startsWith('/messages')
  /** The inbox list itself, which carries its own workspace switcher; a phone conversation view hides that list. */
  const isMessagesListRoute = /^\/messages\/?$/.test(location.pathname)
  const isStaffWorkspaceRoute = /^\/admin\/cohorts\/[1-9]\d*(?:\/|$)/.test(location.pathname)
  const isStaffGradingRoute = /^\/admin\/(?:grading|submissions)(?:\/|$)/.test(location.pathname)
  // Messages pins its composer; staff forms and grading bars hide pinned chrome while iOS pans the visual viewport.
  useKeyboardAwareViewport(isMessagesRoute || isStaffWorkspaceRoute || isStaffGradingRoute)
  const { user, enrollments, isLoading, schoolFeatures, schools, schoolSlug } = useAuthContext()
  const maintenance = useMaintenanceMode()
  const activeSchoolName = (schools?.length ?? 0) > 1 ? schools?.find((school) => school.slug === schoolSlug)?.name ?? brand.schoolName : null
  const activeSchoolPill = (standalone = false) => activeSchoolName && (
    <span title={activeSchoolName} className="inline-block min-w-0 max-w-full truncate rounded-lg border border-primary-soft-line bg-primary-soft px-1.5 py-1 text-center text-xs font-semibold text-primary-soft-ink">
      {standalone && <span className="sr-only">Active school: </span>}
      {activeSchoolName}
    </span>
  )
  const { selectedCohort, cohorts } = useCohortContext()
  const showMobileSchoolName = brand.source === 'school' &&
    (!selectedCohort || studentExperienceOn(selectedCohort.capabilities?.features || selectedCohort.features))
  const [unreadCount, setUnreadCount] = useState(0)
  // Unread announcement notices alone: with none, the badged Updates link opens Notifications.
  const [announcementUnreadCount, setAnnouncementUnreadCount] = useState(0)
  const [messageUnreadCount, setMessageUnreadCount] = useState(0)
  const summaryFreshness = useRef(new ConversationSummaryFreshness()).current
  const channelSummariesRef = useRef(new Map<number, ChannelSummary>())
  const directConversationSummariesRef = useRef(new Map<number, DirectConversationSummary>())
  const isStaff = user?.is_staff
  const isFullAdmin = user?.is_admin
  const closeCommandPalette = useCallback(() => setCommandPaletteOpen(false), [])

  useEffect(() => {
    const openSearch = (event: KeyboardEvent) => {
      if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'k') { event.preventDefault(); setCommandPaletteOpen(true) }
    }
    window.addEventListener('keydown', openSearch)
    return () => window.removeEventListener('keydown', openSearch)
  }, [])

  useEffect(() => {
    setSidebarOpen(false)
  }, [location.pathname])

  const closeMobileSidebar = useCallback((restoreFocus = true) => {
    restoreMenuButtonFocusRef.current = restoreFocus
    setSidebarOpen(false)
  }, [])

  useEffect(() => {
    if (!sidebarOpen) return

    const releaseScrollLock = lockBodyScroll()
    closeButtonRef.current?.focus()

    const handleEscape = (event: KeyboardEvent) => {
      if (event.key !== 'Escape') return
      if (document.querySelector('[data-app-modal]')) return
      closeMobileSidebar()
    }

    document.addEventListener('keydown', handleEscape)
    return () => {
      releaseScrollLock()
      document.removeEventListener('keydown', handleEscape)
    }
  }, [closeMobileSidebar, sidebarOpen])

  useEffect(() => {
    if (sidebarOpen || !restoreMenuButtonFocusRef.current) return

    const focusFrame = requestAnimationFrame(() => {
      restoreMenuButtonFocusRef.current = false
      menuButtonRef.current?.focus()
    })

    return () => cancelAnimationFrame(focusFrame)
  }, [sidebarOpen])

  const syncMessageUnreadCount = () => {
    const channelUnread = Array.from(channelSummariesRef.current.values()).reduce((sum, summary) => sum + conversationAttentionCount(summary), 0)
    const dmUnread = Array.from(directConversationSummariesRef.current.values()).reduce((sum, summary) => sum + conversationAttentionCount(summary), 0)
    setMessageUnreadCount(channelUnread + dmUnread)
  }

  useEffect(() => {
    if (!user) return

    let active = true
    let generation = 0
    const refresh = (isCurrent?: () => boolean) => {
      const request = ++generation
      const version = unreadRefreshVersion()
      const started = summaryFreshness.startRequest()
      const current = () => active && request === generation && version === unreadRefreshVersion() && (!isCurrent || isCurrent())
      Promise.all([api.getNotifications({ per_page: 1 }), api.getNotifications({ per_page: 1, notification_type: 'announcement' })]).then(([all, announcements]) => {
        if (!current()) return
        if (all.data) setUnreadCount(all.data.unread_count)
        if (announcements.data) setAnnouncementUnreadCount(announcements.data.unread_count)
      })
      Promise.all([api.getChannels(), api.getDirectConversations()]).then(([channelRes, dmRes]) => {
        if (!active || request !== generation) return
        if (channelRes.data) channelSummariesRef.current = new Map(summaryFreshness.reconcileList('channel', [...channelSummariesRef.current.values()], channelRes.data.channels, started).map((summary) => [summary.id, summary]))
        if (dmRes.data) directConversationSummariesRef.current = new Map(summaryFreshness.reconcileList('dm', [...directConversationSummariesRef.current.values()], dmRes.data.direct_conversations, started).map((summary) => [summary.id, summary]))
        summaryFreshness.completeRequest(started)
        syncMessageUnreadCount()
      })
    }
    refresh()
    const unsubscribe = subscribeUnreadRefresh(refresh)
    return () => { active = false; unsubscribe() }
  }, [user, location.pathname, summaryFreshness])

  useEffect(() => {
    if (!user || !pushSupported() || Notification.permission !== 'granted') return

    return afterPushCheckPaint(async (signal) => {
      try {
        const config = await api.getPushConfig()
        if (signal.aborted) return

        const publicKey = config.data?.public_key || import.meta.env.VITE_WEB_PUSH_PUBLIC_KEY
        if (!config.data?.configured || !publicKey || !webPushPreferenceEnabled(config.data)) return

        await refreshExistingPushSubscription(publicKey, signal)
      } catch (error) {
        if (!signal.aborted) console.warn('Push subscription refresh failed:', error)
      }
    })
  }, [user])

  useEffect(() => {
    if (!user) return

    let active = true
    let unsubscribe: (() => void) | null = null

    const updateChannelUnread = (channel: ChannelSummary) => {
      summaryFreshness.recordRealtime('channel', channel.id)
      channelSummariesRef.current.set(channel.id, channel)
      syncMessageUnreadCount()
    }

    const updateDirectConversationUnread = (conversation: DirectConversationSummary) => {
      summaryFreshness.recordRealtime('dm', conversation.id)
      directConversationSummariesRef.current.set(conversation.id, conversation)
      syncMessageUnreadCount()
    }

    subscribeToUserMessages((payload) => {
      if (!active) return

      const event = payload as ChannelMessageEvent
      if (event.channel) updateChannelUnread(event.channel)
      if (event.direct_conversation) updateDirectConversationUnread(event.direct_conversation)
    }).then((cleanup) => {
      if (active) unsubscribe = cleanup
      else cleanup()
    })

    return () => {
      active = false
      unsubscribe?.()
    }
  }, [user, summaryFreshness])

  useEffect(() => {
    if (maintenance.active) {
      lastPresenceUpdateAtRef.current = 0
      return
    }
    if (!user) return

    const updatePresence = () => {
      if (getMaintenanceState().active) return
      const now = Date.now()
      if (now - lastPresenceUpdateAtRef.current < 5_000) return

      lastPresenceUpdateAtRef.current = now
      void api.updatePresence()
    }

    if (isVisiblePage(document.visibilityState)) updatePresence()
    const intervalId = globalThis.setInterval(() => {
      if (isVisiblePage(document.visibilityState)) updatePresence()
    }, 60_000)

    const updatePresenceWhenVisible = () => {
      if (isVisiblePage(document.visibilityState)) updatePresence()
    }

    window.addEventListener('focus', updatePresenceWhenVisible)
    document.addEventListener('visibilitychange', updatePresenceWhenVisible)

    return () => {
      globalThis.clearInterval(intervalId)
      window.removeEventListener('focus', updatePresenceWhenVisible)
      document.removeEventListener('visibilitychange', updatePresenceWhenVisible)
    }
  }, [maintenance.active, user])

  const toggleCollapsed = () => {
    const next = !collapsed
    setCollapsed(next)
    try {
      localStorage.setItem('sidebar-collapsed', String(next))
    } catch {
      // Ignore unavailable storage in private browsing or locked-down WebViews.
    }
  }

  const { primary, more, admin } = shellNavigation({
    staff: Boolean(isStaff), admin: Boolean(isFullAdmin),
    cohort: selectedCohort, cohorts, schoolFeatures, loading: isLoading,
    alumniOnly: isAlumniOnlyEnrollment(enrollments),
  })
  const navItems = [...primary, ...more, ...admin]
  const showNotificationsBell = Boolean(isStaff) || navItems.some((item) => item.to.startsWith('/announcements'))
  const homePath = isStaff ? '/admin' : '/dashboard'

  useEffect(() => {
    if (navItems.length === 0 || typeof window === 'undefined') return

    const paths = Array.from(new Set(navItems.map((item) => item.to)))
    const preload = () => preloadPrimaryRoutes(paths)
    const win = window as Window & typeof globalThis & {
      requestIdleCallback?: (callback: IdleRequestCallback, options?: IdleRequestOptions) => number
      cancelIdleCallback?: (handle: number) => void
    }

    if (typeof win.requestIdleCallback === 'function' && typeof win.cancelIdleCallback === 'function') {
      const handle = win.requestIdleCallback(preload, { timeout: 1200 })
      return () => win.cancelIdleCallback?.(handle)
    }

    const timeoutId = globalThis.setTimeout(preload, 200)
    return () => globalThis.clearTimeout(timeoutId)
  }, [navItems])

  const [collapsedTooltip, setCollapsedTooltip] = useState<{ target: { kind: 'nav'; to: string } | { kind: 'static'; label: string }; top: number; left: number } | null>(null)
  const tooltipTriggerRef = useRef<HTMLElement | null>(null)
  const tooltipHideTimerRef = useRef<number | null>(null)
  const cancelCollapsedTooltipHide = useCallback(() => {
    if (tooltipHideTimerRef.current !== null) {
      window.clearTimeout(tooltipHideTimerRef.current)
      tooltipHideTimerRef.current = null
    }
  }, [])
  const showCollapsedTooltip = useCallback((target: { kind: 'nav'; to: string } | { kind: 'static'; label: string }, element: HTMLElement) => {
    if (!collapsed) return
    cancelCollapsedTooltipHide()
    tooltipTriggerRef.current = element
    const rect = element.getBoundingClientRect()
    setCollapsedTooltip({ target, top: rect.top + rect.height / 2, left: rect.right + 10 })
  }, [collapsed, cancelCollapsedTooltipHide])
  const hideCollapsedTooltip = useCallback(() => {
    cancelCollapsedTooltipHide()
    tooltipTriggerRef.current = null
    setCollapsedTooltip(null)
  }, [cancelCollapsedTooltipHide])
  const scheduleCollapsedTooltipHide = useCallback(() => {
    if (tooltipTriggerRef.current && document.activeElement === tooltipTriggerRef.current) return
    cancelCollapsedTooltipHide()
    tooltipHideTimerRef.current = window.setTimeout(() => {
      tooltipHideTimerRef.current = null
      if (tooltipTriggerRef.current && document.activeElement === tooltipTriggerRef.current) return
      tooltipTriggerRef.current = null
      setCollapsedTooltip(null)
    }, 100)
  }, [cancelCollapsedTooltipHide])
  useEffect(() => {
    hideCollapsedTooltip()
  }, [collapsed, location.pathname, location.search, hideCollapsedTooltip])
  useEffect(() => {
    if (!collapsedTooltip) return
    const onResize = () => hideCollapsedTooltip()
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') hideCollapsedTooltip()
    }
    window.addEventListener('resize', onResize)
    window.addEventListener('keydown', onKeyDown)
    return () => {
      window.removeEventListener('resize', onResize)
      window.removeEventListener('keydown', onKeyDown)
    }
  }, [collapsedTooltip, hideCollapsedTooltip])
  useEffect(() => () => cancelCollapsedTooltipHide(), [cancelCollapsedTooltipHide])

  const activePathname = location.state?.fromToday === true &&
    matchPath('/admin/cohorts/:cohortId/attendance/:officeHourId', location.pathname)
    ? '/admin'
    : location.pathname

  const isActive = (path: string, exact?: boolean) => {
    const pathname = path.split('?')[0]
    if (pathname === '/dashboard' || exact) return activePathname === pathname
    if (pathname === '/materials') {
      return (
        activePathname.startsWith('/materials') ||
        activePathname.startsWith('/lessons/') ||
        activePathname.startsWith('/modules/')
      )
    }
    return activePathname.startsWith(pathname)
  }

  const getNavUnreadCount = (path: string) => {
    if (path.startsWith('/announcements')) return unreadCount
    if (path.startsWith('/messages')) return messageUnreadCount
    return 0
  }

  // Updates opens the Notifications tab when everything unread lives there, so the badge leads to what set it.
  const navTarget = (item: (typeof navItems)[number]) => {
    if (!item.to.startsWith('/announcements') || unreadCount === 0 || announcementUnreadCount > 0) return item.to
    const [path, query = ''] = item.to.split('?')
    const params = new URLSearchParams(query)
    params.set('tab', 'inbox')
    return `${path}?${params}`
  }

  const getNavLabel = (item: (typeof navItems)[number]) => {
    const count = getNavUnreadCount(item.to)
    return count > 0 ? `${item.label}, ${count} unread` : item.label
  }

  const sidebarWidth = collapsed ? 'w-[68px]' : 'w-64'
  const mainMargin = collapsed ? 'lg:ml-[68px]' : 'lg:ml-64'
  const getLinkHandlers = (path: string) => ({
    onMouseEnter: () => preloadRoute(path),
    onFocus: () => preloadRoute(path),
    onTouchStart: () => preloadRoute(path),
  })
  const bottomNav = navItems.filter((item) => (isStaff ? ['/admin', '/admin/grading', '/admin/support', '/messages'] : ['/dashboard', '/materials', '/my-work', '/messages']).includes(item.to.split('?')[0]))
  const showsMobileCohortSwitcher = !isStaff && !isMessagesListRoute && (cohorts?.length ?? 0) > 1
  const routeTitle = mobileHeaderTitle(location.pathname, location.search)
  const mobileRouteTitle = routeTitle ?? brand.productName
  const pageContentClassName = isMessagesRoute
    ? 'h-full p-0 lg:p-4'
    : 'py-4 pb-[calc(5.25rem+env(safe-area-inset-bottom,0px))] pl-[max(1rem,env(safe-area-inset-left))] pr-[max(1rem,env(safe-area-inset-right))] sm:py-6 sm:pb-[calc(5.25rem+env(safe-area-inset-bottom,0px))] sm:pl-[max(1.5rem,env(safe-area-inset-left))] sm:pr-[max(1.5rem,env(safe-area-inset-right))] lg:p-8'

  const renderMobileLinks = (items: typeof navItems) => items.map((item) => (
              <Link
                key={item.to}
                to={navTarget(item)}
                onClick={() => closeMobileSidebar(false)}
                aria-current={isActive(item.to, item.exact) ? 'page' : undefined}
                {...getLinkHandlers(item.to)}
                className={`pressable flex min-h-11 items-center gap-3 rounded-lg px-3 py-2.5 text-sm font-medium ${
                  isActive(item.to, item.exact)
                    ? 'nav-selected font-semibold'
                    : 'text-ink-secondary hover:bg-surface-sunken hover:text-ink'
                }`}
              >
                <span className="relative">
                  <item.icon className="h-5 w-5" />
                </span>
                {item.label}
                {getNavUnreadCount(item.to) > 0 && <span className="ml-auto min-w-6 rounded-full bg-action-primary px-2 py-0.5 text-center text-xs font-semibold tabular-nums text-on-action">{getNavUnreadCount(item.to)}</span>}
              </Link>
            ))

  // Open, labeled groups (as on the desktop sidebar): nothing in the drawer hides behind a second "More".
  const renderMobileSection = (label: string, items: typeof navItems) => items.length > 0 && (
    <section className="border-t border-line pt-3" aria-label={label}>
      <h2 className="px-3 pb-2 text-xs font-semibold uppercase tracking-wide text-ink-muted">{label}</h2>
      <div className="space-y-1">{renderMobileLinks(items)}</div>
    </section>
  )

  const renderDesktopLinks = (items: typeof navItems) => items.map((item) => {
            const label = getNavLabel(item)
            const linkHandlers = getLinkHandlers(item.to)
            return (
            <Link
              key={item.to}
              to={navTarget(item)}
              aria-label={collapsed ? label : undefined}
              aria-current={isActive(item.to, item.exact) ? 'page' : undefined}
              onTouchStart={linkHandlers.onTouchStart}
              onClick={hideCollapsedTooltip}
              onMouseEnter={(event) => {
                linkHandlers.onMouseEnter()
                showCollapsedTooltip({ kind: 'nav', to: item.to }, event.currentTarget)
              }}
              onMouseLeave={scheduleCollapsedTooltipHide}
              onFocus={(event) => {
                linkHandlers.onFocus()
                showCollapsedTooltip({ kind: 'nav', to: item.to }, event.currentTarget)
              }}
              onBlur={hideCollapsedTooltip}
              className={`pressable group relative flex min-h-11 items-center ${collapsed ? 'justify-center' : 'gap-3'} rounded-lg ${collapsed ? 'px-2' : 'px-3'} py-2.5 text-sm font-medium ${
                isActive(item.to, item.exact)
                  ? 'nav-selected font-semibold'
                  : 'text-ink-secondary hover:bg-surface-sunken hover:text-ink'
              }`}
            >
              <span className="relative shrink-0">
                <item.icon className="h-5 w-5" />
                {collapsed && item.to.startsWith('/announcements') && unreadCount > 0 && (
                  <span data-unread-dot aria-hidden="true" className="absolute -right-1.5 -top-1.5 h-2.5 w-2.5 rounded-full bg-action-primary ring-2 ring-surface-raised" />
                )}
                {collapsed && item.to.startsWith('/messages') && messageUnreadCount > 0 && (
                  <span data-unread-dot aria-hidden="true" className="absolute -right-1.5 -top-1.5 h-2.5 w-2.5 rounded-full bg-action-primary ring-2 ring-surface-raised" />
                )}
              </span>
              {!collapsed && item.label}
              {!collapsed && item.to.startsWith('/announcements') && unreadCount > 0 && (
                <span className="ml-auto min-w-6 rounded-full bg-action-primary px-2 py-0.5 text-center text-xs font-semibold tabular-nums text-on-action">
                  {unreadCount}
                </span>
              )}
              {!collapsed && item.to.startsWith('/messages') && messageUnreadCount > 0 && (
                <span className="ml-auto min-w-6 rounded-full bg-action-primary px-2 py-0.5 text-center text-xs font-semibold tabular-nums text-on-action">
                  {messageUnreadCount}
                </span>
              )}
            </Link>
            )
            })

  return (
    <div className={isMessagesRoute ? 'keyboard-shell h-dvh overflow-hidden bg-surface-page' : 'min-h-dvh bg-surface-page'}>
      <a href="#main-content" aria-hidden={sidebarOpen || undefined} inert={sidebarOpen} className="sr-only z-[100] rounded-xl bg-surface-raised px-4 py-3 font-semibold text-ink shadow-overlay focus:not-sr-only focus:fixed focus:left-4 focus:top-4">
        Skip to main content
      </a>
      {/* Mobile header */}
      <header aria-hidden={sidebarOpen || undefined} inert={sidebarOpen} className="hide-with-keyboard sticky top-0 z-40 flex h-14 items-center gap-2 overflow-x-clip border-b border-line bg-surface-raised pl-[max(0.5rem,env(safe-area-inset-left))] pr-[max(0.5rem,env(safe-area-inset-right))] lg:hidden">
        {/* The bottom bar's More is the one way into the drawer on phones and tablets. */}
        <Link to={homePath} className={`pressable flex min-h-11 min-w-11 ${(showMobileSchoolName || activeSchoolName) ? 'max-w-[55%] sm:max-w-none' : 'shrink-0'} items-center justify-center gap-2 rounded-xl px-1 sm:justify-start`} aria-label={activeSchoolName || showMobileSchoolName ? `${activeSchoolName || brand.schoolName}, go to Today` : 'Go to Today'}>
          <SchoolMark size={32} />
          {activeSchoolName ? activeSchoolPill() : (showMobileSchoolName
            ? <span className="min-w-0 truncate text-sm font-bold tracking-tight text-ink sm:text-base">{brand.schoolName}</span>
            : <span className="hidden truncate font-bold tracking-tight text-ink sm:inline">{brand.productName}</span>)}
        </Link>
        {/* The Messages list has its own workspace switcher in its header: one switcher per screen (U-4.11).
            A phone conversation view hides that list, so the top bar keeps its switcher there. */}
        {!isStaff && !isMessagesListRoute && <CohortSwitcher compact />}
        {/* A fallback route titles itself with the product name, which is the school name on a branded school:
            the logo link already shows it, so the title would repeat it. */}
        {!showsMobileCohortSwitcher && !((showMobileSchoolName || activeSchoolName) && routeTitle === null) && (
          <span data-mobile-route-title className="min-w-0 truncate text-sm font-bold tracking-tight text-ink sm:hidden">
            {mobileRouteTitle}
          </span>
        )}
        <div className="ml-auto flex shrink-0 items-center gap-1">
          {showNotificationsBell && <Link to="/announcements?tab=inbox" aria-label={`Notifications${unreadCount ? `, ${unreadCount} unread` : ''}`} className="pressable relative inline-flex min-h-11 min-w-11 items-center justify-center rounded-xl text-ink-secondary hover:bg-surface-sunken"><Bell className="h-5 w-5" aria-hidden="true" />{unreadCount > 0 && <span aria-hidden="true" className="absolute right-0.5 top-0.5 rounded-full bg-action-primary px-1.5 text-xs font-bold tabular-nums text-on-action">{unreadCount > 99 ? '99+' : unreadCount}</span>}</Link>}
          <IconButton label="Search and go" onClick={() => setCommandPaletteOpen(true)}><Search className="h-5 w-5" aria-hidden="true" /></IconButton>
        </div>
      </header>

      {/* Mobile sidebar overlay */}
      <div aria-hidden={!sidebarOpen} className={`fixed inset-0 z-50 lg:hidden transition-opacity duration-[240ms] ease-out ${sidebarOpen ? 'pointer-events-auto opacity-100' : 'pointer-events-none opacity-0'}`}>
        <div className="fixed inset-0 bg-scrim" onClick={() => closeMobileSidebar()} />
        <div
          role="dialog"
          aria-modal="true"
          aria-label="Site navigation"
          onKeyDown={(event) => {
            if (event.key !== 'Tab') return
            const items = Array.from(event.currentTarget.querySelectorAll<HTMLElement>('a, button, select')).filter((item) => item.getClientRects().length > 0)
            const first = items[0], last = items.at(-1)
            if (event.shiftKey && document.activeElement === first) { event.preventDefault(); last?.focus() }
            else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first?.focus() }
          }}
          aria-hidden={!sidebarOpen}
          inert={!sidebarOpen}
          className={`fixed inset-y-0 left-0 flex w-[min(88vw,320px)] flex-col overflow-y-auto overscroll-contain bg-surface-raised pb-[env(safe-area-inset-bottom,0px)] pl-[env(safe-area-inset-left,0px)] shadow-overlay transition-transform duration-[240ms] ease-drawer ${sidebarOpen ? 'translate-x-0' : '-translate-x-full'}`}
        >
          <div className="flex h-14 shrink-0 items-center justify-between border-b border-line pl-4 pr-2">
            <Link to={homePath} onClick={() => closeMobileSidebar(false)} className="flex min-h-11 min-w-0 items-center gap-2 rounded-lg" aria-label="Go to Today">
              <SchoolMark size={28} />
              <span className="truncate font-semibold text-ink">{brand.productName}</span>
            </Link>
            <IconButton ref={closeButtonRef} label="Close navigation" onClick={() => closeMobileSidebar()}>
              <X className="h-5 w-5" aria-hidden="true" />
            </IconButton>
          </div>
          {activeSchoolName && <div className="px-4 pt-2">{activeSchoolPill(true)}</div>}
          <nav className="flex-1 space-y-1 p-3">
            <button type="button" onClick={() => { closeMobileSidebar(false); setCommandPaletteOpen(true) }} className="pressable mb-2 flex min-h-11 w-full items-center gap-3 rounded-xl border border-line-strong px-3 text-sm font-medium text-ink-muted hover:bg-surface-sunken"><Search className="h-5 w-5" aria-hidden="true" />Search and go</button>
            <div className="space-y-1 pb-2">{renderMobileLinks(primary)}</div>
            {renderMobileSection('More', more)}
            {renderMobileSection('Admin', admin)}
          </nav>
          <div className="border-t border-line p-3">
            <AccountMenu name={user?.full_name || user?.email || 'Your account'} role={user?.role} avatarUrl={user?.avatar_url} onNavigate={() => closeMobileSidebar()} />
            {brand.source === 'school' && brand.platformByline && <p className="pt-1 text-center"><PlatformByline byline={brand.platformByline} url={brand.operatorUrl} touch /></p>}
          </div>
        </div>
      </div>

    <div aria-hidden={sidebarOpen || undefined} inert={sidebarOpen} className="flex">
      {/* Desktop sidebar */}
      <aside className={`hidden lg:flex lg:flex-col ${sidebarWidth} lg:fixed lg:inset-y-0 border-r border-line bg-surface-raised`}>
        <div className={`flex h-14 items-center ${collapsed ? 'justify-center px-2' : 'px-6'} border-b border-line`}>
          <Link
            to={homePath}
            title="Go to Today"
            className={`flex min-h-11 items-center rounded-lg text-ink ${collapsed ? 'min-w-11 justify-center' : 'min-w-0 gap-2'}`}
            aria-label={activeSchoolName ? `${activeSchoolName}, go to Today` : 'Go to Today'}
          >
            <SchoolMark size={32} />
            {!collapsed && (activeSchoolPill() || <span className="truncate font-bold tracking-tight text-ink">{brand.productName}</span>)}
          </Link>
        </div>
        {collapsed && activeSchoolName && <div className="px-1 pt-2">{activeSchoolPill(true)}</div>}
        {!isStaff && (cohorts?.length ?? 0) > 1 && (
          <div className={`border-b border-line ${collapsed ? 'p-2' : 'px-4 py-3'}`}>
            <CohortSwitcher iconOnly={collapsed} />
          </div>
        )}
        <nav onScroll={hideCollapsedTooltip} className={`flex-1 overflow-y-auto ${collapsed ? 'p-2' : 'p-4'} space-y-1`}>
          <button
            type="button"
            onClick={() => {
              hideCollapsedTooltip()
              setCommandPaletteOpen(true)
            }}
            onMouseEnter={(event) => showCollapsedTooltip({ kind: 'static', label: 'Search (⌘K)' }, event.currentTarget)}
            onMouseLeave={scheduleCollapsedTooltipHide}
            onFocus={(event) => showCollapsedTooltip({ kind: 'static', label: 'Search (⌘K)' }, event.currentTarget)}
            onBlur={hideCollapsedTooltip}
            aria-label="Search and go"
            className={`pressable group relative mb-2 flex min-h-11 w-full items-center rounded-xl border border-line-strong text-sm font-medium text-ink-muted hover:bg-surface-sunken hover:text-ink ${collapsed ? 'justify-center px-2' : 'gap-3 px-3'}`}
          >
            <Search className="h-5 w-5" aria-hidden="true" />
            {!collapsed && <><span>Search</span><kbd className="ml-auto rounded-md bg-surface-sunken px-1.5 py-0.5 font-sans text-xs text-ink-muted">⌘K</kbd></>}
          </button>
          {renderDesktopLinks(primary)}
          {(more.length > 0 || admin.length > 0) && <section className="border-t border-line pt-3" aria-label="More">
            {!collapsed && <h2 className="px-3 pb-2 text-xs font-semibold uppercase tracking-wide text-ink-muted">More</h2>}
            {renderDesktopLinks([...more, ...admin])}
          </section>}
          </nav>

          {/* Collapse toggle */}
          <div className={`border-t border-line ${collapsed ? 'p-2' : 'p-3'}`}>
            <button
              type="button"
              onClick={() => {
                hideCollapsedTooltip()
                toggleCollapsed()
              }}
              onMouseEnter={(event) => showCollapsedTooltip({ kind: 'static', label: 'Expand sidebar' }, event.currentTarget)}
              onMouseLeave={scheduleCollapsedTooltipHide}
              onFocus={(event) => showCollapsedTooltip({ kind: 'static', label: 'Expand sidebar' }, event.currentTarget)}
              onBlur={hideCollapsedTooltip}
              aria-label={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
              className={`pressable group relative flex min-h-11 items-center ${collapsed ? 'justify-center w-full' : 'gap-3 w-full'} rounded-lg px-3 py-2 text-sm text-ink-muted hover:bg-surface-sunken hover:text-ink`}
            >
              {collapsed ? <PanelLeftOpen className="h-5 w-5" aria-hidden="true" /> : <PanelLeftClose className="h-5 w-5" aria-hidden="true" />}
              {!collapsed && <span>Collapse</span>}
            </button>
          </div>
          {collapsed && collapsedTooltip && (() => {
            const { target } = collapsedTooltip
            const tooltipText = target.kind === 'static'
              ? target.label
              : (() => {
                  const navItem = navItems.find((item) => item.to === target.to)
                  return navItem ? getNavLabel(navItem) : null
                })()
            if (!tooltipText) return null
            return (
              <span
                aria-hidden="true"
                onMouseEnter={cancelCollapsedTooltipHide}
                onMouseLeave={scheduleCollapsedTooltipHide}
                style={{ top: collapsedTooltip.top, left: collapsedTooltip.left }}
                className="fixed z-50 hidden -translate-y-1/2 whitespace-nowrap rounded-lg bg-surface-inverse px-3 py-2 text-xs font-semibold text-ink-on-inverse shadow-overlay before:absolute before:inset-y-0 before:-left-3 before:w-3 lg:block"
              >
                {tooltipText}
                <span className="absolute left-0 top-1/2 h-2 w-2 -translate-x-1/2 -translate-y-1/2 rotate-45 bg-surface-inverse" />
              </span>
            )
          })()}

          <div className={`border-t border-line ${collapsed ? 'p-2' : 'p-3'}`}>
            <AccountMenu name={user?.full_name || user?.email || 'Your account'} role={user?.role} avatarUrl={user?.avatar_url} compact={collapsed} />
          </div>
          {!collapsed && (
            <div className="px-4 pb-3 text-center">
              {/* Other schools show the platform byline here; CSG keeps its operator credit, unchanged. */}
              {brand.source === 'school' && brand.platformByline ? (
                <PlatformByline byline={brand.platformByline} url={brand.operatorUrl} />
              ) : brand.operatorUrl ? (
                <a
                  href={brand.operatorUrl}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="inline-block py-2 text-xs text-ink-muted transition-colors hover:text-ink"
                >
                  Built by <span className="font-medium">{brand.operatorName}</span>
                </a>
              ) : (
                <span className="inline-block py-2 text-xs text-ink-muted">
                  Built by <span className="font-medium">{brand.operatorName}</span>
                </span>
              )}
            </div>
          )}
        </aside>

        {/* Main content */}
        <main ref={mainRef} id="main-content" tabIndex={-1} className={`flex-1 min-w-0 ${mainMargin} ${isMessagesRoute ? `flex flex-col overflow-x-hidden keyboard-shell-main h-[calc(100dvh-7.75rem-env(safe-area-inset-bottom,0px))] [--composer-safe-bottom:0px] lg:[--composer-safe-bottom:env(safe-area-inset-bottom,0px)] overflow-hidden lg:h-dvh` : 'overflow-x-clip'}`}>
          <MaintenanceBanner className="shrink-0" />
          <div className={isMessagesRoute ? 'min-h-0 flex-1 p-0 lg:p-4' : pageContentClassName}><ReturnOrigin label={originLabel(`${location.pathname}${location.search}`)}>{children ?? <Outlet />}</ReturnOrigin></div>
        </main>
      </div>

      {(
        <nav style={{ gridTemplateColumns: `repeat(${bottomNav.length + 1}, minmax(0, 1fr))` }} aria-label="Primary navigation" aria-hidden={sidebarOpen || undefined} inert={sidebarOpen} className={`hide-with-keyboard fixed inset-x-0 bottom-0 z-40 grid border-t border-line bg-surface-raised pb-[env(safe-area-inset-bottom,0px)] pl-[max(0.25rem,env(safe-area-inset-left))] pr-[max(0.25rem,env(safe-area-inset-right))] lg:hidden`}>
          {bottomNav.map((item) => {
            const active = isActive(item.to, item.exact)
            const count = getNavUnreadCount(item.to)
            return (
              <Link
                key={item.to}
                to={item.to}
                aria-current={active ? 'page' : undefined}
                aria-label={getNavLabel(item)}
                {...getLinkHandlers(item.to)}
                className={`pressable relative flex h-[4.25rem] min-w-0 flex-col items-center justify-center gap-1 rounded-xl text-xs ${active ? 'font-semibold text-ink' : 'font-medium text-ink-muted hover:text-ink'}`}
              >
                {active && <span aria-hidden="true" className="absolute inset-x-0 top-0 mx-auto h-[3px] w-8 rounded-b-full bg-action-primary" />}
                <span className={`relative flex h-7 w-12 items-center justify-center rounded-full transition-colors duration-[180ms] ${active ? 'bg-surface-sunken' : ''}`}>
                  <item.icon className="h-5 w-5" aria-hidden="true" />
                  {count > 0 && <span className="absolute -right-0.5 -top-1 flex min-h-5 min-w-5 items-center justify-center rounded-full bg-action-primary px-1 text-xs font-semibold tabular-nums leading-none text-on-action ring-2 ring-surface-raised">{count > 9 ? '9+' : count}</span>}
                </span>
                <span className="max-w-full truncate px-0.5">{item.label}</span>
              </Link>
            )
          })}
          <button
            ref={menuButtonRef}
            type="button"
            aria-label="More navigation"
            aria-haspopup="dialog"
            aria-expanded={sidebarOpen}
            onClick={() => { restoreMenuButtonFocusRef.current = false; setSidebarOpen(true) }}
            className={`pressable relative flex h-[4.25rem] min-w-0 flex-col items-center justify-center gap-1 rounded-xl text-xs ${sidebarOpen ? 'font-semibold text-ink' : 'font-medium text-ink-muted hover:text-ink'}`}
          >
            <span className={`relative flex h-7 w-12 items-center justify-center rounded-full transition-colors duration-[180ms] ${sidebarOpen ? 'bg-surface-sunken' : ''}`}>
              <Ellipsis className="h-5 w-5" aria-hidden="true" />
            </span>
            <span className="max-w-full truncate px-0.5">More</span>
          </button>
        </nav>
      )}
      <CommandPalette key={user?.id} open={commandPaletteOpen} isStaff={Boolean(isStaff)} onClose={closeCommandPalette} />
    </div>
  )
}
