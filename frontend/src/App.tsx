/** Studio shell: one page at `/` (D-01). Header, then a two-column Studio
 * grid whose right column holds the Controls card containing exactly what the
 * settings body rendered before (D-02: mini-sidebar + scrolling schema groups,
 * all controls always mounted). The left column holds the player card (plan
 * 05); Media stays a placeholder until plans 06–07.
 */

import { useEffect, useMemo, useState } from 'react'
import { flushSync } from 'react-dom'
import { Header } from './components/Header'
import { GalleryView } from './components/GalleryView'
import { GroupSection } from './components/GroupSection'
import { JobsCard } from './components/JobsCard'
import { MediaCard } from './components/MediaCard'
import { PlayerCard } from './components/PlayerCard'
import { ProjectsView } from './components/ProjectsView'
import { ComposeCard } from './components/ComposeCard'
import { ResultsCard } from './components/ResultsCard'
import { QualityCard } from './components/QualityCard'
import { Sidebar, buildHierarchy } from './components/Sidebar'
import { StudioCard, StudioGrid } from './components/StudioLayout'
import { Button, Card, Skeleton } from './components/ui'
import { isControlEnabled } from './lib/gates'
import { DEFAULT_OPEN_SECTIONS, sectionTitle } from './lib/layout'
import { MediaProvider } from './state/MediaContext'
import { SettingsProvider, useSettings } from './state/SettingsContext'
import { MobileApp } from './mobile/MobileApp'

function StudioBody() {
  const { status, schema, values, setValue, load } = useSettings()
  const [activeGroup, setActiveGroup] = useState<string | null>(null)
  const [search, setSearch] = useState('')
  const [showLocked, setShowLocked] = useState(false)
  // Explicit per-section overrides; absent means "use the default for this
  // state" (open for the two starting sections, matching ones while searching).
  const [openOverrides, setOpenOverrides] = useState<Record<string, boolean>>({})

  // Which keys are gated-off, recomputed as values change (flipping a deciding
  // parent re-enables/disables its children immediately).
  const disabledKeys = useMemo(() => {
    if (!schema || !values) return new Set<string>()
    const disabled = new Set<string>()
    for (const key of Object.keys(schema.widgets)) {
      if (!isControlEnabled(key, schema.widgets[key], values, schema.widgets)) {
        disabled.add(key)
      }
    }
    return disabled
  }, [schema, values])

  const hierarchy = useMemo(
    () => (schema ? buildHierarchy(schema.widgets) : []),
    [schema],
  )

  // Flat list of every group in panel order, plus its keys and title, so the
  // sidebar can scroll to any section and all controls are always rendered.
  const sections = useMemo(() => {
    const seen: string[] = []
    const meta: Array<{ name: string; title: string; keys: string[] }> = []
    for (const tier of hierarchy) {
      for (const group of tier.groups) {
        if (seen.includes(group.name)) continue
        seen.push(group.name)
        meta.push({ name: group.name, title: group.title, keys: group.keys })
      }
    }
    return meta
  }, [hierarchy])

  const query = search.trim().toLowerCase()
  const searching = query.length > 0

  // A key matches on its own key name, its label, or its group's displayed name.
  const keyMatches = (groupName: string, key: string) => {
    if (sectionTitle(groupName).toLowerCase().includes(query)) return true
    if (groupName.toLowerCase().includes(query)) return true
    const entry = schema?.widgets[key]
    return (
      key.toLowerCase().includes(query) ||
      (entry?.label ?? '').toLowerCase().includes(query)
    )
  }

  const groupMatches = (groupName: string, keys: string[]) =>
    sectionTitle(groupName).toLowerCase().includes(query) ||
    groupName.toLowerCase().includes(query) ||
    keys.some((key) => keyMatches(groupName, key))

  // Locked rows are hidden unless asked for, or unless a search matched them.
  const hiddenKeys = useMemo(() => {
    const hidden = new Set<string>()
    for (const key of disabledKeys) {
      const group = schema?.widgets[key]?.group ?? ''
      const groupName = group === '' ? 'Other' : group
      const matched = searching && keyMatches(groupName, key)
      if (!showLocked && !matched) hidden.add(key)
    }
    return hidden
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [disabledKeys, showLocked, searching, query, schema])

  useEffect(() => {
    void load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  if (status === 'error') {
    return (
      <div className="flex min-h-0 flex-1 items-center justify-center p-8">
        <Card className="max-w-md text-center">
          <p className="mb-2 text-base font-semibold text-text">
            Couldn't load settings
          </p>
          <p className="mb-4 text-sm text-muted">
            The backend didn't respond. Check that the server is running, then
            retry.
          </p>
          <Button onClick={() => void load()}>Retry</Button>
        </Card>
      </div>
    )
  }

  if (status === 'loading' || !schema) {
    return (
      <div className="flex min-h-0 flex-1 gap-6 p-6">
        <div className="w-56 shrink-0 space-y-2">
          <Skeleton className="h-8" />
          <Skeleton className="h-8" />
          <Skeleton className="h-8" />
        </div>
        <div className="flex-1 space-y-4">
          <Skeleton className="h-20" />
          <Skeleton className="h-20" />
          <Skeleton className="h-20" />
        </div>
      </div>
    )
  }

  const widgetKeys = Object.keys(schema.widgets)
  if (widgetKeys.length === 0) {
    return (
      <div className="flex min-h-0 flex-1 items-center justify-center p-8">
        <Card className="max-w-md text-center">
          <p className="mb-2 text-base font-semibold text-text">
            No settings available
          </p>
          <p className="text-sm text-muted">
            The schema returned no controls. Check that the backend is running
            and serving `/api/schema`, then reload.
          </p>
        </Card>
      </div>
    )
  }

  // Clicking a sidebar group scrolls its section into view; the sidebar stays
  // in sync with whichever section is nearest the viewport top.
  const scrollToGroup = (group: string) => {
    // A section the search does not match is hidden: drop the search first, and
    // render at once so there is something to scroll to.
    const target = sections.find((section) => section.name === group)
    const hiddenBySearch =
      searching && target !== undefined && !groupMatches(group, target.keys)
    flushSync(() => {
      setActiveGroup(group)
      if (hiddenBySearch) setSearch('')
      setOpenOverrides((prev) => ({ ...(hiddenBySearch ? {} : prev), [group]: true }))
    })
    document
      .getElementById(`group-${group}`)
      ?.scrollIntoView({ behavior: 'smooth', block: 'start' })
  }

  return (
    <StudioGrid
      left={
        <>
          <PlayerCard />
          <MediaCard />
          <ResultsCard />
        </>
      }
      right={
        <>
        <QualityCard />
        {/* Starts collapsed: the card is a fallback for the rare setting, and
          its body holds every control whether or not it is open. */}
        <StudioCard title="Controls">
          <div className="flex gap-4 p-4">
            <div className="w-56 shrink-0">
              <Sidebar
                hierarchy={hierarchy}
                activeGroup={activeGroup}
                onSelect={scrollToGroup}
                loading={false}
              />
            </div>
            <div className="min-h-0 min-w-0 flex-1 space-y-3">
              <div className="flex flex-wrap items-center gap-3">
                <input
                  type="search"
                  value={search}
                  onChange={(e) => {
                    setSearch(e.target.value)
                    // A new query re-applies the search defaults to every
                    // section, so a section opened for an old query does not
                    // stay open for one that no longer matches it.
                    setOpenOverrides({})
                  }}
                  placeholder="Search settings…"
                  aria-label="Search settings"
                  className="h-8 w-64 rounded border border-line bg-raised px-2 text-sm text-text placeholder-muted"
                />
                <label className="flex items-center gap-2 text-xs text-muted">
                  <input
                    type="checkbox"
                    checked={showLocked}
                    onChange={(e) => setShowLocked(e.target.checked)}
                    className="h-4 w-4 accent-accent"
                  />
                  Show locked settings
                </label>
              </div>
              {/* Bounded lane with its own vertical scroll, the way webui2 bounds
                its tab bodies; the scroll-spy reads scrollTop off this element. */}
              <div
                className="min-h-0 min-w-0 max-h-[calc(100vh-260px)] space-y-4 overflow-y-auto max-[969px]:max-h-none"
                onScroll={(e) => {
                  const target = e.currentTarget
                  let current: string | null = null
                  for (const section of sections) {
                    const el = document.getElementById(`group-${section.name}`)
                    // A section a search hid has offsetTop 0 and must not take the highlight.
                    if (!el || el.classList.contains('hidden')) continue
                    if (el.offsetTop - target.scrollTop <= 80) current = section.name
                  }
                  if (current && current !== activeGroup) setActiveGroup(current)
                }}
              >
                {searching && !sections.some((s) => groupMatches(s.name, s.keys)) && (
                  <p className="text-sm text-muted">No settings match this search.</p>
                )}
                {sections.map((section) => {
                  const matched = groupMatches(section.name, section.keys)
                  const open =
                    openOverrides[section.name] ??
                    (searching ? matched : DEFAULT_OPEN_SECTIONS.includes(section.name))
                  // A match on the group's name counts for every key in it.
                  const visible = searching
                    ? new Set(section.keys.filter((key) => keyMatches(section.name, key)))
                    : null
                  return (
                    <GroupSection
                      key={section.name}
                      id={`group-${section.name}`}
                      hidden={searching && !matched}
                      name={section.name}
                      title={section.title}
                      keys={section.keys}
                      widgets={schema.widgets}
                      values={values}
                      onChange={setValue}
                      disabledKeys={disabledKeys}
                      hiddenKeys={hiddenKeys}
                      visibleKeys={visible}
                      open={open}
                      onToggle={() =>
                        setOpenOverrides((prev) => ({ ...prev, [section.name]: !open }))
                      }
                    />
                  )
                })}
              </div>
            </div>
          </div>
        </StudioCard>
        {/* Beneath the controls: what the backend is doing right now, and how
          well the overlay is actually keeping up. */}
        <JobsCard />
        {/* Under the Generation card because a compose is the tail of a run:
          the queue fills when a run stops, so it reads in run order. */}
        <ComposeCard />
        </>
      }
    />
  )
}

/** MediaProvider sits INSIDE SettingsProvider and takes the already-resolved
 * project id from it — there is exactly one place that decides which project
 * is open, never a second resolution path. */
function MediaBoundary() {
  const { projectId } = useSettings()
  const [view, setView] = useState<'studio' | 'gallery' | 'projects'>('studio')
  return (
    <MediaProvider projectId={projectId}>
      <div className="flex items-center gap-2 border-b border-line px-4 py-2">
        <Button
          variant={view === 'studio' ? 'primary' : 'ghost'}
          onClick={() => setView('studio')}
          data-testid="view-studio"
        >
          Studio
        </Button>
        <Button
          variant={view === 'gallery' ? 'primary' : 'ghost'}
          onClick={() => setView('gallery')}
          data-testid="view-gallery"
        >
          Takes
        </Button>
        <Button
          variant={view === 'projects' ? 'primary' : 'ghost'}
          onClick={() => setView('projects')}
          data-testid="view-projects"
        >
          Projects
        </Button>
      </div>
      {/* Both views stay mounted and the inactive one is hidden with CSS, the
        same rule StudioCard applies to a collapsed body — at page scale. The
        studio holds every gated control, and unmounting it to look at takes
        would empty the control set the moment the user switched. */}
      <div
        hidden={view !== 'studio'}
        className={view === 'studio' ? 'contents' : ''}
        data-testid="studio-view"
      >
        <StudioBody />
      </div>
      <div
        hidden={view !== 'gallery'}
        className={view === 'gallery' ? 'min-h-0 flex-1 overflow-y-auto' : ''}
      >
        <GalleryView active={view === 'gallery'} />
      </div>
      <div
        hidden={view !== 'projects'}
        className={view === 'projects' ? 'min-h-0 flex-1 overflow-y-auto' : ''}
      >
        <ProjectsView
          active={view === 'projects'}
          onOpenStudio={() => setView('studio')}
        />
      </div>
    </MediaProvider>
  )
}

function MobileMediaBoundary({ onSwitchToDesktop }: { onSwitchToDesktop: () => void }) {
  const { projectId, load } = useSettings()

  useEffect(() => {
    void load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  return (
    <MediaProvider projectId={projectId}>
      <MobileApp onSwitchToDesktop={onSwitchToDesktop} />
    </MediaProvider>
  )
}

function checkIsMobile(): boolean {
  if (typeof window === 'undefined') return false
  return Boolean(window.location?.pathname && window.location.pathname.startsWith('/mobile'))
}

export default function App() {
  const [isMobile, setIsMobile] = useState(checkIsMobile)

  useEffect(() => {
    const onPopState = () => {
      setIsMobile(checkIsMobile())
    }
    window.addEventListener('popstate', onPopState)
    return () => window.removeEventListener('popstate', onPopState)
  }, [])

  const switchToDesktop = () => {
    window.history.pushState({}, '', `/${window.location.search}`)
    setIsMobile(false)
  }

  const switchToMobile = () => {
    window.history.pushState({}, '', `/mobile${window.location.search}`)
    setIsMobile(true)
  }

  return (
    <SettingsProvider>
      {isMobile ? (
        <MobileMediaBoundary onSwitchToDesktop={switchToDesktop} />
      ) : (
        <div className="flex h-screen flex-col bg-bg text-text">
          <Header onSwitchToMobile={switchToMobile} />
          <MediaBoundary />
        </div>
      )}
    </SettingsProvider>
  )
}
