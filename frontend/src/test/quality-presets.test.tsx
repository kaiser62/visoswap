/** Quality card + tidy panel: the four one-tap setups and the panel order.
 *
 * These tests never assert a *default* moved. They assert what a tap writes,
 * what a tap leaves alone, and that the settings panel still mounts every
 * schema control while sections are collapsed and locked rows are hidden.
 */

import { cleanup, render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import App from '../App'
import { QUALITY_PRESETS, QUALITY_CARD_KEYS, describeValues } from '../lib/quality'
import {
  DEFAULT_OPEN_SECTIONS,
  OTHER_GROUP,
  PROJECT_GROUP_ORDER,
  orderGroups,
  restorerParts,
  sectionTitle,
} from '../lib/layout'
import schemaJson from '../../../visoswap/schema/schema.json'

const widgets = schemaJson.widgets as Record<
  string,
  {
    type: string
    tier: string
    group: string
    label: string
    default?: unknown
    options?: string[] | null
    gate?: unknown
  }
>
const keys = Object.keys(widgets)

/** A project-tier toggle with no gate: always visible and always writable. */
const SPARE_TOGGLE = 'FinalBlendAdjEnableToggle'

function schemaDoc() {
  const resolved: Record<string, unknown> = {}
  for (const [k, e] of Object.entries(widgets)) resolved[k] = { ...e, options: e.options ?? [] }
  return { schema: schemaJson.schema, widgets: resolved }
}

function defaultValues() {
  const values: Record<string, unknown> = {}
  for (const [k, e] of Object.entries(widgets)) values[k] = e.default ?? ''
  return values
}

function jsonResponse(body: unknown, status = 200) {
  return {
    ok: status >= 200 && status < 300,
    status,
    statusText: 'ok',
    json: async () => body,
  }
}

function stubFetch(putBodies: unknown[]) {
  const fetchMock = vi.fn(async (url: string, init?: RequestInit) => {
    if (init && init.method === 'PUT') {
      putBodies.push(JSON.parse(String(init.body)))
      return jsonResponse({ values: defaultValues() })
    }
    if (url === '/api/schema') return jsonResponse(schemaDoc())
    if (url === '/api/projects/t/settings') return jsonResponse({ values: defaultValues() })
    if (url === '/api/presets') return jsonResponse({ presets: [] })
    if (url === '/api/projects') return jsonResponse([{ id: 't', name: 'test' }])
    return jsonResponse({ detail: 'not found' }, 404)
  })
  vi.stubGlobal('fetch', fetchMock)
  return fetchMock
}

function field(key: string): Element {
  const el = document.querySelector(`[data-key="${key}"]`)
  if (!el) throw new Error(`no control for ${key}`)
  return el
}

/** Set a toggle to `want`, leaving it alone when it is already there. */
async function setToggle(user: ReturnType<typeof userEvent.setup>, key: string, want: boolean) {
  const el = field(key) as HTMLInputElement
  if (el.checked !== want) await user.click(el)
}

async function setSelect(user: ReturnType<typeof userEvent.setup>, key: string, value: string) {
  await user.selectOptions(field(key) as HTMLSelectElement, value)
}

beforeEach(() => {
  Object.defineProperty(window, 'location', { value: { search: '?project=t' }, writable: true })
})

async function ready() {
  await waitFor(() => {
    expect(document.querySelectorAll('[data-key]').length).toBe(keys.length)
  })
}

function overridesOf(body: unknown): Record<string, unknown> {
  return (body as { overrides: Record<string, unknown> }).overrides
}

describe('quality card', () => {
  it('each button writes exactly its own keys and none others', async () => {
    for (const preset of QUALITY_PRESETS) {
      const user = userEvent.setup()
      const putBodies: unknown[] = []
      stubFetch(putBodies)
      render(<App />)
      await ready()

      // Put every key this button writes on some other value first, so the tap
      // has something to change in every one of them.
      await setToggle(user, 'FaceRestorerEnableToggle', true)
      if ('FaceRestorerTypeSelection' in preset.values) {
        await setSelect(user, 'FaceRestorerTypeSelection', 'CodeFormer')
        await setSelect(user, 'FaceRestorerDetTypeSelection', 'Blend')
      }
      await setToggle(user, 'FaceRestorerEnableToggle', preset.values.FaceRestorerEnableToggle as boolean)
      await setToggle(user, 'FaceRestorerEnable2Toggle', !preset.values.FaceRestorerEnable2Toggle)
      await setSelect(user, 'SwapperResSelection', '384')

      await user.click(screen.getByRole('button', { name: preset.label }))
      await user.click(screen.getByRole('button', { name: 'Save to apply' }))

      await waitFor(() => expect(putBodies.length).toBe(1))
      const overrides = overridesOf(putBodies[0])
      expect(Object.keys(overrides).sort()).toEqual(Object.keys(preset.values).sort())
      for (const [key, value] of Object.entries(preset.values)) {
        expect(overrides[key]).toBe(value)
      }
      cleanup()
    }
  }, 30000)

  it('a tap keeps other unsaved edits and leaves the chosen blend alone', async () => {
    const user = userEvent.setup()
    const putBodies: unknown[] = []
    stubFetch(putBodies)
    render(<App />)
    await ready()

    // An unrelated edit, then a blend the user chose by hand.
    await user.click(field(SPARE_TOGGLE))
    await setToggle(user, 'FaceRestorerEnableToggle', true)
    const card = screen.getByTestId('quality-card')
    await user.click(within(card).getByRole('button', { name: '75' }))

    await user.click(screen.getByRole('button', { name: '256 + Restore' }))

    // The tap changed none of them: the blend still reads 75 and the unrelated
    // edit is still unsaved.
    expect((field('FaceRestorerBlendSlider') as HTMLInputElement).value).toBe('75')

    await user.click(screen.getByRole('button', { name: 'Save to apply' }))
    await waitFor(() => expect(putBodies.length).toBe(1), { timeout: 5000 })
    const overrides = overridesOf(putBodies[0])
    expect(overrides[SPARE_TOGGLE]).toBe(true)
    expect(overrides.SwapperResSelection).toBe('256')
    expect(overrides.FaceRestorerBlendSlider).toBe(75)
  })

  it('highlights the matching button and says Custom when nothing matches', async () => {
    const user = userEvent.setup()
    stubFetch([])
    render(<App />)
    await ready()

    // Defaults are resolution 128 with the restorer off.
    expect(screen.getByRole('button', { name: '128' })).toHaveAttribute('aria-pressed', 'true')
    expect(screen.queryByTestId('quality-custom')).toBeNull()

    // Turning the restorer on with its default alignment (Reference) matches no
    // row: the two restore rows ask for Original.
    await setToggle(user, 'FaceRestorerEnableToggle', true)
    expect(screen.getByTestId('quality-custom')).toBeTruthy()
    expect(screen.getByTestId('quality-current').textContent).toContain('128 · GFPGAN-v1.4')

    await user.click(screen.getByRole('button', { name: '256 + Restore' }))
    expect(screen.getByRole('button', { name: '256 + Restore' })).toHaveAttribute(
      'aria-pressed',
      'true',
    )
    expect(screen.queryByTestId('quality-custom')).toBeNull()
    expect(screen.getByTestId('quality-current').textContent).toContain('blend')
  })

  it('disables all four buttons for a swapper other than Inswapper128, with a reason', async () => {
    const user = userEvent.setup()
    stubFetch([])
    render(<App />)
    await ready()

    for (const preset of QUALITY_PRESETS) {
      expect(screen.getByRole('button', { name: preset.label })).toBeEnabled()
    }

    await setSelect(user, 'SwapModelSelection', 'GhostFace-v1')

    for (const preset of QUALITY_PRESETS) {
      expect(screen.getByRole('button', { name: preset.label })).toBeDisabled()
    }
    expect(screen.getByText(/these buttons apply to Inswapper128 only/i)).toBeTruthy()
  })

  it('offers no Save to apply until an edit exists, then saves the changed keys', async () => {
    const user = userEvent.setup()
    const putBodies: unknown[] = []
    stubFetch(putBodies)
    render(<App />)
    await ready()

    expect(screen.queryByRole('button', { name: 'Save to apply' })).toBeNull()

    await user.click(screen.getByRole('button', { name: '256' }))
    expect(screen.getByText(/Not saved: Preview and Start still use the saved settings/)).toBeTruthy()
    await user.click(screen.getByRole('button', { name: 'Save to apply' }))

    await waitFor(() => expect(putBodies.length).toBe(1), { timeout: 5000 })
    expect(overridesOf(putBodies[0]).SwapperResSelection).toBe('256')
  })
})

describe('tidy settings panel', () => {
  it('keeps every schema control mounted while sections start collapsed', async () => {
    stubFetch([])
    render(<App />)
    await ready()

    // One control per key, even though the Controls card itself starts closed
    // and only two sections are open.
    expect(document.querySelectorAll('[data-key]').length).toBe(keys.length)

    const closed = document.getElementById(`group-Face Mask`)
    expect(closed).toBeTruthy()
    const body = closed?.lastElementChild as HTMLElement
    expect(body.className).toContain('hidden')
    expect(closed?.querySelectorAll('[data-key]').length).toBeGreaterThan(0)
  })

  it('hides locked rows by default and shows them when asked', async () => {
    const user = userEvent.setup()
    stubFetch([])
    render(<App />)
    await ready()

    // A gated-off control inside Face Restorer, which is one of the two open
    // sections, so the only hidden ancestor it can have is its own row wrapper.
    // Open the Controls card first: while it is collapsed, its own body is the
    // nearest hidden ancestor of every control and the check proves nothing.
    await user.click(screen.getByRole('heading', { name: 'Controls' }))

    const locked = '[data-key="FaceRestorerTypeSelection"]'
    const control = document.querySelector(locked)
    expect(control).toBeTruthy()
    expect(control?.closest('div.hidden')).toBeTruthy()

    await user.click(screen.getByLabelText('Show locked settings'))
    expect(document.querySelector(locked)?.closest('div.hidden')).toBeNull()
  })

  it('shows project sections in the decided order, then Global', async () => {
    stubFetch([])
    render(<App />)
    await ready()

    const headings = Array.from(document.querySelectorAll('section h2')).map(
      (h) => h.textContent ?? '',
    )
    const positions = PROJECT_GROUP_ORDER.map((name) =>
      headings.findIndex((text) => text.startsWith(sectionTitle(name))),
    )
    expect(positions.every((p) => p >= 0)).toBe(true)
    expect([...positions].sort((a, b) => a - b)).toEqual(positions)

    const globalAt = headings.findIndex((text) => text.startsWith('Detectors'))
    expect(globalAt).toBeGreaterThan(Math.max(...positions))
    expect(headings.some((text) => text.startsWith('Face Editor & Makeup'))).toBe(true)
  })

  it('splits Face Restorer into the three parts, in order', async () => {
    stubFetch([])
    render(<App />)
    await ready()

    const section = document.getElementById('group-Face Restorer')
    const text = section?.textContent ?? ''
    expect(text).toContain('Restorer 1')
    expect(text).toContain('Restorer 2')
    expect(text).toContain('Expression restorer')
    expect(text.indexOf('Restorer 1')).toBeLessThan(text.indexOf('Restorer 2'))
    expect(text.indexOf('Restorer 2')).toBeLessThan(text.indexOf('Expression restorer'))
  })

  it('opens a section from the sidebar and finds it by search', async () => {
    const user = userEvent.setup()
    stubFetch([])
    render(<App />)
    await ready()

    // jsdom has no layout engine; the sidebar's scroll call must not throw.
    Element.prototype.scrollIntoView = vi.fn()
    const nav = screen.getByRole('navigation', { name: 'Settings sections' })
    await user.click(within(nav).getByRole('button', { name: /^Face Mask/ }))
    const section = document.getElementById('group-Face Mask')
    expect((section?.lastElementChild as HTMLElement).className).not.toContain('hidden')

    // A search opens matching sections and reveals matching locked rows.
    await user.type(screen.getByLabelText('Search settings'), 'SimilarityThreshold')
    const swapper = document.getElementById('group-Face Similarity')
    await waitFor(() => {
      expect((swapper?.lastElementChild as HTMLElement).className).not.toContain('hidden')
    })
  })
})

/** Keys of a section whose row is not hidden by anything inside the section. */
function shownKeys(group: string): string[] {
  const section = document.getElementById(`group-${group}`) as HTMLElement
  return Array.from(section.querySelectorAll<HTMLElement>('[data-key]'))
    .filter((el) => {
      for (let node = el.parentElement; node && node !== section; node = node.parentElement) {
        if (node.classList.contains('hidden')) return false
      }
      return true
    })
    .map((el) => el.dataset.key as string)
}

const sectionEl = (group: string) => document.getElementById(`group-${group}`) as HTMLElement

describe('desktop search', () => {
  it('shows only matching rows and sections, and everything again when cleared', async () => {
    const user = userEvent.setup()
    stubFetch([])
    render(<App />)
    await ready()
    const before = shownKeys('Face Restorer')
    const box = screen.getByLabelText('Search settings')

    await user.type(box, 'blend')
    const found = shownKeys('Face Restorer')
    expect(found).toContain('FaceRestorerBlendSlider')
    for (const key of found) {
      expect(`${key} ${widgets[key].label}`.toLowerCase()).toContain('blend')
    }

    await user.clear(box)
    expect(shownKeys('Face Restorer')).toEqual(before)
    expect(sectionEl('Face Mask').classList.contains('hidden')).toBe(false)
  }, 30000)

  it('a group name shows its unlocked rows', async () => {
    const user = userEvent.setup()
    stubFetch([])
    render(<App />)
    await ready()
    await user.type(screen.getByLabelText('Search settings'), 'Swapper')
    expect(shownKeys('Swapper')).toContain('SwapModelSelection')
    expect(shownKeys('Swapper')).toContain('SwapperResSelection')
  }, 30000)

  it('says when nothing matches, and a sidebar click leaves the search', async () => {
    const user = userEvent.setup()
    stubFetch([])
    render(<App />)
    await ready()
    Element.prototype.scrollIntoView = vi.fn()
    const box = screen.getByLabelText('Search settings') as HTMLInputElement

    await user.type(box, 'zzzz')
    expect(screen.getByText('No settings match this search.')).toBeTruthy()
    expect(sectionEl('Face Mask').classList.contains('hidden')).toBe(true)
    expect(document.querySelectorAll('[data-key]').length).toBe(keys.length)

    const nav = screen.getByRole('navigation', { name: 'Settings sections' })
    await user.click(within(nav).getByRole('button', { name: /^Face Mask/ }))
    expect(box.value).toBe('')
    expect(sectionEl('Face Mask').classList.contains('hidden')).toBe(false)
    expect((sectionEl('Face Mask').lastElementChild as HTMLElement).className).not.toContain('hidden')
    expect(screen.queryByText('No settings match this search.')).toBeNull()
  }, 30000)
})

describe('quality card while saving', () => {
  it('takes no tap until the save returns', async () => {
    const user = userEvent.setup()
    const base = stubFetch([])
    let release: () => void = () => {}
    vi.stubGlobal(
      'fetch',
      vi.fn(async (url: string, init?: RequestInit) => {
        if (init?.method === 'PUT') {
          await new Promise<void>((resolve) => {
            release = resolve
          })
          return jsonResponse({
            values: { ...defaultValues(), FaceRestorerEnableToggle: true },
          })
        }
        return base(url, init)
      }),
    )
    render(<App />)
    await ready()
    const card = within(screen.getByTestId('quality-card'))
    await user.click(card.getByRole('button', { name: '128 + Restore' }))
    await user.click(card.getByRole('button', { name: 'Save to apply' }))

    expect(card.getByRole('button', { name: '256' })).toBeDisabled()
    expect(card.getByRole('button', { name: '75' })).toBeDisabled()
    expect(card.getByRole('slider', { name: 'Restorer blend' })).toBeDisabled()

    release()
    await waitFor(() => expect(card.getByRole('button', { name: '256' })).toBeEnabled())
    expect(card.getByRole('button', { name: '75' })).toBeEnabled()
  }, 30000)
})

describe('current settings text', () => {
  it('names restorer 2 even when restorer 1 is off', () => {
    const values = {
      SwapperResSelection: '128',
      FaceRestorerEnableToggle: false,
      FaceRestorerEnable2Toggle: true,
    }
    expect(describeValues(values)).toBe('128 · restorer off · restorer 2 on')
  })
})

describe('layout constants', () => {
  it('orders known project groups first and keeps unknown ones at the end', () => {
    const names = ['Detectors', 'Face Mask', 'Zzz Unknown', 'Swapper']
    const ordered = orderGroups('Project', names)
    expect(ordered.slice(0, 2)).toEqual(['Swapper', 'Face Mask'])
    expect(ordered[ordered.length - 1]).toBe('Zzz Unknown')
    expect(orderGroups('Global', ['B', 'A'])).toEqual(['B', 'A'])
  })

  it('maps the unnamed group to its displayed name without changing the id', () => {
    expect(sectionTitle(OTHER_GROUP)).toBe('Face Editor & Makeup')
    expect(sectionTitle('Swapper')).toBe('Swapper')
    expect(DEFAULT_OPEN_SECTIONS).toEqual(['Swapper', 'Face Restorer'])
  })

  it('restorer parts cover every key once, in the decided order', () => {
    const restorerKeys = Object.keys(widgets).filter((k) => widgets[k].group === 'Face Restorer')
    const parts = restorerParts(restorerKeys)
    expect(parts.map((p) => p.title)).toEqual([
      'Restorer 1',
      'Restorer 2',
      'Expression restorer',
    ])
    const flat = parts.flatMap((p) => p.keys)
    expect(flat.sort()).toEqual([...restorerKeys].sort())
    expect(new Set(flat).size).toBe(flat.length)
    expect(parts[2].keys[0]).toBe('FaceExpressionEnableToggle')
    expect(parts[0].keys[0]).toBe('FaceRestorerEnableToggle')
  })

  it('never lists blend among the keys a button writes', () => {
    for (const preset of QUALITY_PRESETS) {
      expect(Object.keys(preset.values)).not.toContain('FaceRestorerBlendSlider')
    }
    expect(QUALITY_CARD_KEYS).toContain('FaceRestorerBlendSlider')
  })
})
