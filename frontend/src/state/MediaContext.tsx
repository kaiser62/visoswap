/** React Context + useReducer media state container (plan 05.1-05 Task 2).
 *
 * Modeled structurally on SettingsContext.tsx: a state interface, a
 * discriminated action union, a pure exported reducer, a provider holding
 * `useReducer` with `useCallback` thunks, a memoized context value, and a hook
 * that throws when used outside the provider. The reducer stays pure — the
 * socket subscription and every network call live in the provider's effects
 * and callbacks.
 *
 * One container owns the run (scheduler state), the frame index, and the
 * socket. The socket is informational only: its refetch callback dispatches an
 * INDEX_LOADED, which REPLACES the index wholesale — on reconnect the refetched
 * index is authoritative over any replayed events (backend/api/ws.py contract;
 * the hub drops the oldest event for a saturated subscriber).
 */

import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useReducer,
  useRef,
  useState,
  type ReactNode,
} from 'react'
import {
  activateFace,
  getGenerationStatus,
  getProject,
  listFrames,
  startScheduler as postSchedulerStart,
  stopScheduler as postSchedulerStop,
  updateProject,
} from '../lib/api'
import { buildIndex, type FrameIndexEntry } from '../lib/frameindex'
import { openProjectSocket } from '../lib/ws'
import type {
  GapFillInfo,
  GenerationCounts,
  GenerationStatusResponse,
  LoadStatus,
  Project,
  RecordingInfo,
  SchedulerStartRequest,
  SocketEvent,
} from '../types'

/** How long Stop stays disabled after a gap fill begins, so the second half of
 *  a double press does not end the fill the first half started. */
export const FILL_ARM_DELAY_MS = 1000

/** User-facing generation mode (D-07). `export` uses the range marks when an
 * end mark exists, otherwise the full video. */
export type MediaMode = 'live' | 'interval' | 'export'

export interface RangeMarks {
  start: number | null
  end: number | null
}

export interface MediaState {
  status: LoadStatus
  projectId: string | null
  project: Project | null
  sourceFaceId: string | null
  index: FrameIndexEntry[]
  running: boolean
  /** The gap fill after Stop, or its final counts; null when none has run. */
  fill: GapFillInfo | null
  fullVideoMode: boolean
  counts: GenerationCounts
  averageDuration: number | null
  recording: RecordingInfo | null
  socketState: 'closed' | 'open'
  failedCount: number
  range: RangeMarks
  mode: MediaMode
  error: string | null
  /** The last rendered preview frame's url (D-09); null when none is shown. */
  previewUrl: string | null
  /** Automatic preview toggle — off by default (D-09). */
  automaticPreview: boolean
  /** The video element's paused state, reported by the player card. Auto-
   *  preview gates on this at fire time, not only at subscribe time. */
  videoPaused: boolean
  /** Overlay coverage as the player actually measured it (D-15d): how many
   *  playhead lookups found a generated frame at or before the playhead, out
   *  of how many were taken. Two integers only — the ratio is a render-time
   *  concern, and `lookups === 0` is the honest "not yet measured" state. */
  coverage: { hits: number; lookups: number }
  /** Timestamps of the frames the backend says it is generating right now,
   *  oldest first. Purely informational; playback never waits on it. */
  inFlight: number[]
}

export type MediaAction =
  | { type: 'PROJECT_SET'; projectId: string }
  | { type: 'PROJECT_LOADED'; project: Project }
  | { type: 'INDEX_LOADED'; entries: FrameIndexEntry[] }
  | { type: 'INDEX_UPSERTED'; entry: FrameIndexEntry }
  | {
      type: 'STATUS_LOADED'
      status: GenerationStatusResponse
    }
  | { type: 'RUNNING_SET'; running: boolean }
  | { type: 'FILL_SET'; fill: GapFillInfo | null }
  | { type: 'COUNTS_UPDATED'; counts: GenerationCounts }
  | { type: 'GENERATION_FAILED' }
  | { type: 'SOCKET_STATE'; open: boolean }
  | { type: 'RANGE_MARK'; which: 'start' | 'end'; t: number }
  | { type: 'RANGE_CLEARED' }
  | { type: 'MODE_SELECTED'; mode: MediaMode }
  | { type: 'MEDIA_ERROR'; message: string }
  | { type: 'SOURCE_FACE_SET'; sourceFaceId: string }
  | { type: 'PREVIEW_SET'; url: string }
  | { type: 'PREVIEW_CLEAR' }
  | { type: 'AUTO_PREVIEW_TOGGLE' }
  | { type: 'VIDEO_PAUSED'; paused: boolean }
  | { type: 'COVERAGE_SAMPLE'; hit: boolean }
  | { type: 'INFLIGHT_STARTED'; timestamp: number }
  | { type: 'INFLIGHT_SETTLED'; timestamp: number }

export const initialMediaState: MediaState = {
  status: 'loading',
  projectId: null,
  project: null,
  sourceFaceId: null,
  index: [],
  running: false,
  fill: null,
  fullVideoMode: false,
  counts: { pending: 0, processing: 0, completed: 0, failed: 0, cancelled: 0 },
  averageDuration: null,
  recording: null,
  socketState: 'closed',
  failedCount: 0,
  range: { start: null, end: null },
  mode: 'live',
  error: null,
  previewUrl: null,
  automaticPreview: false,
  videoPaused: true,
  coverage: { hits: 0, lookups: 0 },
  inFlight: [],
}

const NO_COVERAGE: MediaState['coverage'] = { hits: 0, lookups: 0 }

function normalizeCounts(counts: Partial<GenerationCounts> | undefined): GenerationCounts {
  return {
    pending: counts?.pending ?? 0,
    processing: counts?.processing ?? 0,
    completed: counts?.completed ?? 0,
    failed: counts?.failed ?? 0,
    cancelled: counts?.cancelled ?? 0,
  }
}

/** Pure reducer — exported for direct-call purity tests; contains no I/O. */
export function mediaReducer(state: MediaState, action: MediaAction): MediaState {
  switch (action.type) {
    case 'PROJECT_SET':
      // A new project starts from a clean slate except user preferences that
      // are project-independent (mode choice survives; marks do not).
      return {
        ...initialMediaState,
        mode: state.mode,
        status: 'loading',
        projectId: action.projectId,
      }
    case 'PROJECT_LOADED': {
      const mode: MediaMode =
        state.mode === 'export'
          ? 'export'
          : action.project.generation_mode === 'interval'
          ? 'interval'
          : 'live'
      return {
        ...state,
        project: action.project,
        sourceFaceId: action.project.source_face_id ?? null,
        mode,
      }
    }
    case 'INDEX_LOADED':
      return { ...state, index: action.entries, status: 'ready' }
    case 'INDEX_UPSERTED': {
      const next = [...state.index]
      const at = next.findIndex((e) => e.timestamp === action.entry.timestamp)
      if (at >= 0) next[at] = action.entry
      else {
        next.push(action.entry)
        next.sort((a, b) => a.timestamp - b.timestamp)
      }
      return { ...state, index: next }
    }
    case 'STATUS_LOADED':
      return {
        ...state,
        // A ratio only means something about one run, so a run starting wipes
        // whatever the previous one measured.
        coverage: action.status.running && !state.running ? NO_COVERAGE : state.coverage,
        running: action.status.running,
        fill: action.status.fill ?? null,
        fullVideoMode: action.status.full_video_mode,
        counts: normalizeCounts(action.status.counts),
        averageDuration: action.status.average_duration,
        recording: action.status.recording,
      }
    case 'RUNNING_SET':
      return {
        ...state,
        coverage: action.running && !state.running ? NO_COVERAGE : state.coverage,
        running: action.running,
        // The counts stay as the record of how the fill ended.
        fill:
          !action.running && state.fill?.active
            ? { ...state.fill, active: false }
            : state.fill,
      }
    case 'FILL_SET':
      return { ...state, fill: action.fill }
    case 'COUNTS_UPDATED':
      return { ...state, counts: normalizeCounts(action.counts) }
    case 'GENERATION_FAILED':
      return { ...state, failedCount: state.failedCount + 1 }
    case 'SOCKET_STATE':
      return { ...state, socketState: action.open ? 'open' : 'closed' }
    case 'RANGE_MARK':
      return action.which === 'start'
        ? { ...state, range: { ...state.range, start: action.t } }
        : { ...state, range: { ...state.range, end: action.t } }
    case 'RANGE_CLEARED':
      return { ...state, range: { start: null, end: null } }
    case 'MODE_SELECTED':
      return { ...state, mode: action.mode }
    case 'MEDIA_ERROR':
      return { ...state, status: 'error', error: action.message }
    case 'SOURCE_FACE_SET':
      return { ...state, sourceFaceId: action.sourceFaceId }
    case 'PREVIEW_SET':
      return { ...state, previewUrl: action.url }
    case 'PREVIEW_CLEAR':
      return { ...state, previewUrl: null }
    case 'AUTO_PREVIEW_TOGGLE':
      return { ...state, automaticPreview: !state.automaticPreview }
    case 'VIDEO_PAUSED':
      return { ...state, videoPaused: action.paused }
    case 'COVERAGE_SAMPLE':
      return {
        ...state,
        coverage: {
          hits: state.coverage.hits + (action.hit ? 1 : 0),
          lookups: state.coverage.lookups + 1,
        },
      }
    case 'INFLIGHT_STARTED':
      return state.inFlight.includes(action.timestamp)
        ? state
        : { ...state, inFlight: [...state.inFlight, action.timestamp] }
    case 'INFLIGHT_SETTLED':
      return { ...state, inFlight: state.inFlight.filter((t) => t !== action.timestamp) }
  }
}

interface MediaContextValue extends MediaState {
  /** The run is only rendering the gaps left behind and will stop by itself. */
  filling: boolean
  /** Whether the ordinary Stop (or Stop gap fill) button is usable. */
  canStop: boolean
  /** Estimated seconds until the gap fill ends; null until it can be measured. */
  fillSecondsLeft: number | null
  startRun: () => Promise<void>
  /** Stop the run. The first ordinary stop fills the gaps before stopping;
   *  a second one, during the fill, ends it. `force` gives up the recorder drain for a stop that
   *  always returns, for when a worker is wedged and the ordinary stop hangs. */
  stopRun: (options?: { force?: boolean }) => Promise<void>
  refreshStatus: () => Promise<void>
  setStartMark: (t: number) => void
  setEndMark: (t: number) => void
  clearRange: () => void
  selectMode: (mode: MediaMode) => void
  selectFace: (faceId: string) => Promise<void>
  updateInterval: (seconds: number) => Promise<void>
  /** Persist the fraction of native width the engine processes (D-15b). */
  updateScale: (scale: number) => Promise<void>
  /** Refetch the project payload and adopt it — the one refresh path every
   *  media mutation shares, so player, card and library read one truth. */
  refreshProject: () => Promise<void>
  /** Record the playhead so start/preview bodies carry the real position
   *  without re-rendering on every timeupdate. */
  reportPlayhead: (t: number) => void
  /** Read the last reported playhead (0 before the first report). */
  getPlayhead: () => number
  setPreviewUrl: (url: string) => void
  clearPreview: () => void
  toggleAutoPreview: () => void
  setVideoPaused: (paused: boolean) => void
  /** Record one overlay lookup outcome, hit or miss (D-15d). */
  recordCoverage: (hit: boolean) => void
}

const MediaContext = createContext<MediaContextValue | null>(null)

function describeError(err: unknown): string {
  if (err instanceof Error && err.message) return err.message
  return String(err)
}

export function MediaProvider({
  projectId,
  children,
}: {
  projectId: string | null
  children: ReactNode
}) {
  const [state, dispatch] = useReducer(mediaReducer, initialMediaState)

  // The playhead lives in a ref: it changes sixty times a second while
  // playing, and no render should depend on it — only the start/preview body
  // assembly reads it, at click time.
  const playheadRef = useRef(0)

  // Bootstrap: one pass per project — frame index, generation status, and the
  // project payload (video_src/fps feed the player card).
  useEffect(() => {
    if (!projectId) return
    let cancelled = false
    dispatch({ type: 'PROJECT_SET', projectId })
    void (async () => {
      try {
        const [framesResp, status, project] = await Promise.all([
          listFrames(projectId),
          getGenerationStatus(projectId),
          getProject(projectId),
        ])
        if (cancelled) return
        dispatch({ type: 'PROJECT_LOADED', project })
        dispatch({ type: 'STATUS_LOADED', status })
        dispatch({ type: 'INDEX_LOADED', entries: buildIndex(framesResp) })
      } catch (err) {
        if (!cancelled) {
          dispatch({
            type: 'MEDIA_ERROR',
            message: `Media bootstrap failed: ${describeError(err)}`,
          })
        }
      }
    })()
    return () => {
      cancelled = true
    }
  }, [projectId])

  // The socket: opened once per project, closed by the effect cleanup. Its
  // refetch callback replaces the index wholesale — reconnect heals by
  // refetching, never by trusting replayed events.
  useEffect(() => {
    if (!projectId) return
    const reloadIndex = () => {
      void listFrames(projectId)
        .then((resp) => dispatch({ type: 'INDEX_LOADED', entries: buildIndex(resp) }))
        .catch(() => {
          /* keep the last known index; the next event or reconnect retries */
        })
    }
    const onEvent = (event: SocketEvent) => {
      switch (event.type) {
        case 'hello':
          dispatch({ type: 'SOCKET_STATE', open: true })
          dispatch({ type: 'RUNNING_SET', running: event.running })
          dispatch({ type: 'COUNTS_UPDATED', counts: event.counts })
          dispatch({ type: 'FILL_SET', fill: event.fill ?? null })
          break
        case 'ping':
          break
        case 'scheduler_started':
          dispatch({ type: 'RUNNING_SET', running: true })
          dispatch({ type: 'FILL_SET', fill: null })
          break
        case 'scheduler_stopped':
          dispatch({ type: 'RUNNING_SET', running: false })
          break
        case 'gap_fill':
          dispatch({
            type: 'FILL_SET',
            fill: { active: true, total: event.total, done: event.done, left: event.left },
          })
          break
        case 'seek_reprioritized':
          break
        case 'queue_updated':
          dispatch({
            type: 'COUNTS_UPDATED',
            counts: normalizeCounts(event as Partial<GenerationCounts>),
          })
          break
        case 'generation_started':
          dispatch({ type: 'INFLIGHT_STARTED', timestamp: event.timestamp })
          break
        case 'generation_completed':
          dispatch({
            type: 'INDEX_UPSERTED',
            entry: {
              timestamp: event.timestamp,
              url: event.path,
              passthrough: event.passthrough === true,
            },
          })
          dispatch({ type: 'INFLIGHT_SETTLED', timestamp: event.timestamp })
          break
        case 'generation_failed':
          dispatch({ type: 'GENERATION_FAILED' })
          dispatch({ type: 'INFLIGHT_SETTLED', timestamp: event.timestamp })
          break
      }
    }
    const handle = openProjectSocket(projectId, onEvent, reloadIndex)
    return () => handle.close()
  }, [projectId])

  const refreshStatus = useCallback(async () => {
    if (!projectId) return
    try {
      const status = await getGenerationStatus(projectId)
      dispatch({ type: 'STATUS_LOADED', status })
    } catch {
      /* advisory read; the next event or manual refresh corrects it */
    }
  }, [projectId])

  const refreshProject = useCallback(async () => {
    if (!projectId) return
    try {
      const project = await getProject(projectId)
      dispatch({ type: 'PROJECT_LOADED', project })
    } catch (err) {
      dispatch({
        type: 'MEDIA_ERROR',
        message: `Refreshing the project failed: ${describeError(err)}`,
      })
    }
  }, [projectId])

  const startRun = useCallback(async () => {
    if (!projectId) return
    // The mode→flags mapping lives here, in one place (D-07/D-08): streaming
    // and interval follow the playhead; export covers the marked span, or the
    // whole video when no marks exist. One mark alone is refused before any
    // request — a half-marked range is a user mistake, not a run shape.
    let body: SchedulerStartRequest
    if (state.mode === 'export') {
      const { start, end } = state.range
      if (start === null && end === null) {
        body = { full_video: true, current_time: playheadRef.current }
      } else if (start !== null && end !== null) {
        const duration = end - start
        if (duration <= 0) {
          dispatch({ type: 'MEDIA_ERROR', message: 'End mark must come after the start mark.' })
          return
        }
        // The marks are sent alongside the same explicit flags every start body
        // carries, so the shape plan 05 pinned holds for every mode.
        body = {
          full_video: false,
          current_time: playheadRef.current,
          range_start: start,
          range_duration: duration,
        }
      } else {
        dispatch({
          type: 'MEDIA_ERROR',
          message:
            start === null
              ? 'Export needs a start mark — set one from the transport.'
              : 'Export needs an end mark — set one from the transport.',
        })
        return
      }
    } else {
      const generation_mode = state.mode === 'live' ? 'stream' : 'interval'
      body = { current_time: playheadRef.current, generation_mode }
    }
    try {
      await postSchedulerStart(projectId, body)
    } catch (err) {
      dispatch({ type: 'MEDIA_ERROR', message: `Starting the run failed: ${describeError(err)}` })
      return
    }
    dispatch({ type: 'PREVIEW_CLEAR' })
    dispatch({ type: 'FILL_SET', fill: null })
    await refreshStatus()
  }, [projectId, state.mode, state.range, refreshStatus])

  const filling = state.running && state.fill?.active === true

  // Disabled for a moment when a fill begins; see FILL_ARM_DELAY_MS.
  const [fillStopArmed, setFillStopArmed] = useState(false)
  useEffect(() => {
    if (!filling) return
    const timer = setTimeout(() => setFillStopArmed(true), FILL_ARM_DELAY_MS)
    return () => {
      clearTimeout(timer)
      setFillStopArmed(false)
    }
  }, [filling])

  // The estimate is the rate since the first progress seen for this fill, and
  // waits for a few frames so one slow frame cannot set it.
  const fillSampleRef = useRef<{ done: number; at: number } | null>(null)
  const [fillSecondsLeft, setFillSecondsLeft] = useState<number | null>(null)
  useEffect(() => {
    const fill = state.fill
    if (!fill?.active) {
      fillSampleRef.current = null
      setFillSecondsLeft(null)
      return
    }
    const sample = fillSampleRef.current
    if (sample === null || fill.done < sample.done) {
      fillSampleRef.current = { done: fill.done, at: Date.now() }
      setFillSecondsLeft(null)
    } else if (fill.done >= sample.done + 3) {
      const elapsed = (Date.now() - sample.at) / 1000
      setFillSecondsLeft((fill.left * elapsed) / (fill.done - sample.done))
    }
  }, [state.fill])

  const [stopping, setStopping] = useState(false)
  const stoppingRef = useRef(false)
  const canStop = state.running && !stopping && (!filling || fillStopArmed)

  const stopRun = useCallback(
    async (options: { force?: boolean } = {}) => {
      if (!projectId) return
      const force = options.force === true
      // Force stop is the way out of a stop that never returns, so it never waits.
      if (!force && stoppingRef.current) return
      stoppingRef.current = true
      setStopping(true)
      try {
        await postSchedulerStop(projectId, { force, fill: !force && !filling })
        await refreshStatus()
      } catch (err) {
        const what = force ? 'Force stopping' : 'Stopping'
        dispatch({ type: 'MEDIA_ERROR', message: `${what} the run failed: ${describeError(err)}` })
      } finally {
        stoppingRef.current = false
        setStopping(false)
      }
    },
    [projectId, filling, refreshStatus],
  )

  /**
   * Selecting a mode is a UI choice that also persists the row's generation
   * grid: live maps to `stream`, interval to `interval`. Export changes no
   * row field — it is a span choice resolved at start time from the marks.
   */
  const selectMode = useCallback(
    (mode: MediaMode) => {
      dispatch({ type: 'MODE_SELECTED', mode })
      if (!projectId || mode === 'export') return
      const generation_mode = mode === 'live' ? 'stream' : 'interval'
      void updateProject(projectId, { generation_mode })
        .then((project) => dispatch({ type: 'PROJECT_LOADED', project }))
        .catch(() => {
          /* persistence is best-effort; the mode still governs this session */
        })
    },
    [projectId],
  )

  /** The interval N persists through the project update endpoint because the
   *  scheduler reads it from the row, never from the start body. */
  const updateInterval = useCallback(
    async (seconds: number) => {
      if (!projectId || !Number.isFinite(seconds) || seconds <= 0) return
      try {
        const project = await updateProject(projectId, { interval: seconds })
        dispatch({ type: 'PROJECT_LOADED', project })
      } catch (err) {
        dispatch({
          type: 'MEDIA_ERROR',
          message: `Saving the interval failed: ${describeError(err)}`,
        })
      }
    },
    [projectId],
  )

  /** The processing scale persists the same way the interval does: the row is
   *  what the generator reads, so a value that never reached the row would be
   *  a knob that changes nothing. Above 1.0 is refused — upscaling is not a
   *  quality setting, it is wasted work (see docs/benchmark-baseline.md). */
  const updateScale = useCallback(
    async (scale: number) => {
      if (!projectId || !Number.isFinite(scale) || scale <= 0 || scale > 1) return
      try {
        const project = await updateProject(projectId, { processing_scale: scale })
        dispatch({ type: 'PROJECT_LOADED', project })
      } catch (err) {
        dispatch({
          type: 'MEDIA_ERROR',
          message: `Saving the processing scale failed: ${describeError(err)}`,
        })
      }
    },
    [projectId],
  )

  /** Activate a library face for the open project, then adopt the refreshed
   *  payload so the strip's active mark follows the row's truth (D-03). */
  const selectFace = useCallback(
    async (faceId: string) => {
      if (!projectId) return
      try {
        await activateFace(projectId, faceId)
        dispatch({ type: 'SOURCE_FACE_SET', sourceFaceId: faceId })
        dispatch({ type: 'PREVIEW_CLEAR' })
        dispatch({ type: 'FILL_SET', fill: null })
        // The backend throws away every frame made with the previous face, so
        // the index the overlay is drawing from now points at pictures that no
        // longer exist. Refetch it rather than let the old face keep showing.
        const [project, framesResp] = await Promise.all([
          getProject(projectId),
          listFrames(projectId),
        ])
        dispatch({ type: 'PROJECT_LOADED', project })
        dispatch({ type: 'INDEX_LOADED', entries: buildIndex(framesResp) })
        // After the payload, not before: PROJECT_LOADED re-derives the active
        // face from the row, and the face just activated is the truth about
        // what was activated. Nothing here may take the mark back off.
        dispatch({ type: 'SOURCE_FACE_SET', sourceFaceId: faceId })
      } catch (err) {
        dispatch({
          type: 'MEDIA_ERROR',
          message: `Activating the face failed: ${describeError(err)}`,
        })
      }
    },
    [projectId],
  )

  const setStartMark = useCallback((t: number) => {
    dispatch({ type: 'RANGE_MARK', which: 'start', t })
  }, [])

  const setEndMark = useCallback((t: number) => {
    dispatch({ type: 'RANGE_MARK', which: 'end', t })
  }, [])

  const clearRange = useCallback(() => {
    dispatch({ type: 'RANGE_CLEARED' })
  }, [])

  const reportPlayhead = useCallback((t: number) => {
    playheadRef.current = t
  }, [])

  const getPlayhead = useCallback(() => playheadRef.current, [])

  const setPreviewUrl = useCallback((url: string) => {
    dispatch({ type: 'PREVIEW_SET', url })
  }, [])

  const clearPreview = useCallback(() => {
    dispatch({ type: 'PREVIEW_CLEAR' })
  }, [])

  const toggleAutoPreview = useCallback(() => {
    dispatch({ type: 'AUTO_PREVIEW_TOGGLE' })
  }, [])

  const setVideoPaused = useCallback((paused: boolean) => {
    dispatch({ type: 'VIDEO_PAUSED', paused })
  }, [])

  /** Called by the player with the result of the overlay lookup it already
   *  performed — never a second lookup, never anything the handler must await. */
  const recordCoverage = useCallback((hit: boolean) => {
    dispatch({ type: 'COVERAGE_SAMPLE', hit })
  }, [])

  const value = useMemo<MediaContextValue>(
    () => ({
      ...state,
      filling,
      canStop,
      fillSecondsLeft,
      startRun,
      stopRun,
      refreshStatus,
      setStartMark,
      setEndMark,
      clearRange,
      selectMode,
      selectFace,
      updateInterval,
      updateScale,
      refreshProject,
      reportPlayhead,
      getPlayhead,
      setPreviewUrl,
      clearPreview,
      toggleAutoPreview,
      setVideoPaused,
      recordCoverage,
    }),
    [
      state,
      filling,
      canStop,
      fillSecondsLeft,
      startRun,
      stopRun,
      refreshStatus,
      setStartMark,
      setEndMark,
      clearRange,
      selectMode,
      selectFace,
      updateInterval,
      updateScale,
      refreshProject,
      reportPlayhead,
      getPlayhead,
      setPreviewUrl,
      clearPreview,
      toggleAutoPreview,
      setVideoPaused,
      recordCoverage,
    ],
  )

  return <MediaContext.Provider value={value}>{children}</MediaContext.Provider>
}

export function useMedia(): MediaContextValue {
  const ctx = useContext(MediaContext)
  if (!ctx) throw new Error('useMedia must be used within MediaProvider')
  return ctx
}
