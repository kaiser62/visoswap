/** Gap fill after Stop: what each stop sends, and what the user sees. */

import { act, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { GapFillProgress } from '../components/GapFillProgress'
import { FILL_ARM_DELAY_MS, MediaProvider, useMedia } from '../state/MediaContext'

class FakeSocket {
  static last: FakeSocket
  onopen: (() => void) | null = null
  onmessage: ((ev: { data: unknown }) => void) | null = null
  onerror: (() => void) | null = null
  onclose: (() => void) | null = null
  constructor() {
    FakeSocket.last = this
  }
  close() {}
  send() {}
  emit(event: unknown) {
    this.onmessage?.({ data: JSON.stringify(event) })
  }
}

const server = {
  running: true,
  fill: null as null | { active: boolean; total: number; done: number; left: number },
  stopUrls: [] as string[],
  holdStop: null as null | Promise<void>,
}

const status = () => ({
  project_id: 't',
  running: server.running,
  full_video_mode: false,
  current_time: 0,
  counts: { pending: 0, processing: 0, completed: 0, failed: 0, cancelled: 0 },
  average_duration: null,
  recording: { available: false, complete: false, bytes: 0 },
  fill: server.fill,
})

const reply = (body: unknown) => ({
  ok: true,
  status: 200,
  statusText: 'ok',
  json: async () => body,
})

function Probe() {
  const media = useMedia()
  return (
    <>
      <button data-testid="stop" disabled={!media.canStop} onClick={() => void media.stopRun()}>
        {media.filling ? 'Stop gap fill' : 'Stop'}
      </button>
      <button data-testid="stop-anyway" onClick={() => void media.stopRun()} />
      <button data-testid="force" onClick={() => void media.stopRun({ force: true })} />
      <GapFillProgress />
    </>
  )
}

const flush = () => act(async () => { await vi.advanceTimersByTimeAsync(0) })
const wait = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
const emit = (event: unknown) => act(() => FakeSocket.last.emit(event))
const button = () => screen.getByTestId('stop') as HTMLButtonElement

async function mount() {
  render(
    <MediaProvider projectId="t">
      <Probe />
    </MediaProvider>,
  )
  await flush()
  await flush()
}

beforeEach(() => {
  vi.useFakeTimers()
  server.running = true
  server.fill = null
  server.stopUrls = []
  server.holdStop = null
  vi.stubGlobal('WebSocket', FakeSocket as unknown as typeof WebSocket)
  vi.stubGlobal(
    'fetch',
    vi.fn(async (url: string) => {
      if (url.includes('/scheduler/stop')) {
        server.stopUrls.push(url.replace('/api/projects/t/scheduler/stop', ''))
        await server.holdStop
        return reply(status())
      }
      if (url.endsWith('/frames')) return reply({ project_id: 't', interval: 1, duration: 60, frames: [] })
      if (url.endsWith('/generation/status')) return reply(status())
      return reply({ id: 't', name: 'T' })
    }),
  )
})

afterEach(() => {
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

describe('gap fill', () => {
  it('Stop asks for a fill, then becomes Stop gap fill, armed after a moment, and sends a plain stop', async () => {
    await mount()
    server.fill = { active: true, total: 720, done: 0, left: 720 }
    fireEvent.click(button())
    await flush()
    expect(server.stopUrls).toEqual(['?fill=true'])
    expect(button().textContent).toBe('Stop gap fill')
    expect(button().disabled).toBe(true)
    await wait(FILL_ARM_DELAY_MS)
    expect(button().disabled).toBe(false)

    server.running = false
    server.fill = { active: false, total: 720, done: 231, left: 489 }
    fireEvent.click(button())
    await flush()
    expect(server.stopUrls).toEqual(['?fill=true', ''])
    expect(screen.getByTestId('gap-fill-result').textContent).toBe('Gaps left: 489')
    expect(button().textContent).toBe('Stop')
  })

  it('a second press while the first stop is unanswered sends nothing, but force stop still goes', async () => {
    await mount()
    let release = () => {}
    server.holdStop = new Promise<void>((resolve) => { release = resolve })
    fireEvent.click(screen.getByTestId('stop-anyway'))
    await flush()
    expect(button().disabled).toBe(true)
    fireEvent.click(screen.getByTestId('stop-anyway'))
    fireEvent.click(screen.getByTestId('force'))
    await flush()
    expect(server.stopUrls).toEqual(['?fill=true', '?force=true'])
    await act(async () => release())
  })

  it('shows progress and an estimate from socket events, and the result when the run ends', async () => {
    await mount()
    await emit({ type: 'gap_fill', total: 720, done: 10, left: 710 })
    expect(screen.getByTestId('gap-fill').textContent).toContain('Filling gaps 10 / 720')
    expect(screen.getByTestId('gap-fill').textContent).not.toContain('s left')
    await wait(2000)
    await emit({ type: 'gap_fill', total: 720, done: 30, left: 690 })
    expect(screen.getByTestId('gap-fill').textContent).toContain('About 69 s left')
    await emit({ type: 'gap_fill', total: 720, done: 720, left: 0 })
    await emit({ type: 'scheduler_stopped' })
    expect(screen.getByTestId('gap-fill-result').textContent).toBe('Gaps filled: complete')
  })

  it('a reconnect hello and a new run replace what was shown', async () => {
    await mount()
    await emit({
      type: 'hello',
      project_id: 't',
      running: true,
      counts: {},
      fill: { active: true, total: 5, done: 2, left: 3 },
    })
    expect(screen.getByTestId('gap-fill').textContent).toContain('Filling gaps 2 / 5')
    await emit({ type: 'scheduler_started' })
    expect(screen.queryByTestId('gap-fill')).toBeNull()
    expect(button().textContent).toBe('Stop')
  })
})
