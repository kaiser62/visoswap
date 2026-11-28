/** Quality card: four one-tap setups, the current settings, and the save nudge.
 *
 * One component for both surfaces (desktop right column and the mobile Controls
 * tab). It writes through `setValue` only, so a tap is an unsaved edit; it never
 * calls `applyPresetValues`, which would replace every value and clear the
 * user's other edits.
 *
 * The blend control is hand-rolled and deliberately carries no `data-key`: the
 * schema control count gate requires exactly one `[data-key]` per schema key,
 * and blend already has its own row in the Restorer 1 section.
 */

import { useSettings } from '../state/SettingsContext'
import {
  QUALITY_CARD_KEYS,
  QUALITY_PRESETS,
  describeValues,
  matchingPreset,
  presetChanges,
} from '../lib/quality'

const BLEND_QUICK = [50, 75, 100]

export function QualityCard() {
  const { schema, values, dirty, setValue, save, saving } = useSettings()

  if (!schema || !values) return null

  const matched = matchingPreset(values)
  const inswapper = String(values.SwapModelSelection ?? '') === 'Inswapper128'
  const restorerOn = Boolean(values.FaceRestorerEnableToggle)
  const blend = Number(values.FaceRestorerBlendSlider ?? 0)

  const dirtyKeys = Object.keys(dirty)
  const dirtyCount = dirtyKeys.length
  const otherDirty = dirtyKeys.filter((key) => !QUALITY_CARD_KEYS.includes(key)).length

  const apply = (presetId: string) => {
    const preset = QUALITY_PRESETS.find((candidate) => candidate.id === presetId)
    if (!preset) return
    for (const [key, value] of presetChanges(preset, values)) {
      setValue(key, value)
    }
  }

  return (
    <section
      className="overflow-hidden rounded-xl border border-line bg-card"
      aria-label="Quality"
      data-testid="quality-card"
    >
      <h2 className="flex min-h-12 items-center border-b border-line bg-raised px-4 text-[15px] font-semibold text-text">
        Quality
      </h2>
      <div className="space-y-3 p-4">
        <div className="grid grid-cols-2 gap-2">
          {QUALITY_PRESETS.map((preset) => {
            const active = matched?.id === preset.id
            return (
              <button
                key={preset.id}
                type="button"
                onClick={() => apply(preset.id)}
                // A save replaces the editor values when it returns, so a tap made
                // meanwhile would be lost.
                disabled={!inswapper || saving}
                aria-pressed={active}
                className={`rounded-lg border px-3 py-2 text-sm font-semibold transition-colors ${
                  active
                    ? 'border-accent bg-accent/15 text-accent'
                    : 'border-line bg-raised text-text hover:bg-active'
                } disabled:pointer-events-none disabled:opacity-50`}
              >
                {preset.label}
              </button>
            )
          })}
        </div>

        {!inswapper && (
          <p className="text-xs text-muted">
            Fixed by the swapper model: these buttons apply to Inswapper128 only.
            Pick Inswapper128 in Swapper to use them.
          </p>
        )}

        <div className="rounded-lg border border-line bg-raised px-3 py-2">
          <div className="text-xs text-muted">Current settings</div>
          <div className="text-sm font-semibold text-text" data-testid="quality-current">
            {describeValues(values)}
          </div>
          {!matched && (
            <div className="mt-0.5 text-xs text-muted" data-testid="quality-custom">
              Custom (your current settings)
            </div>
          )}
        </div>

        {restorerOn && (
          <div className="space-y-2 rounded-lg border border-line px-3 py-2">
            <div className="flex items-center justify-between text-xs text-muted">
              <span>Restorer blend</span>
              <span className="font-semibold text-text">{blend}</span>
            </div>
            <input
              type="range"
              min={0}
              max={100}
              step={1}
              value={blend}
              disabled={saving}
              onChange={(e) => setValue('FaceRestorerBlendSlider', Number(e.target.value))}
              aria-label="Restorer blend"
              className="w-full accent-accent"
            />
            <div className="flex gap-2">
              {BLEND_QUICK.map((value) => (
                <button
                  key={value}
                  type="button"
                  onClick={() => setValue('FaceRestorerBlendSlider', value)}
                  disabled={saving}
                  aria-pressed={blend === value}
                  className={`flex-1 rounded border px-2 py-1 text-xs font-semibold ${
                    blend === value
                      ? 'border-accent bg-accent/15 text-accent'
                      : 'border-line bg-raised text-text'
                  } disabled:opacity-50`}
                >
                  {value}
                </button>
              ))}
            </div>
          </div>
        )}

        {dirtyCount > 0 && (
          <div className="space-y-2 rounded-lg border border-accent/40 bg-accent/5 px-3 py-2">
            <p className="text-xs text-text">
              Not saved: Preview and Start still use the saved settings.
            </p>
            {otherDirty > 0 && (
              <p className="text-xs text-muted">
                Save to apply saves all {dirtyCount} unsaved changes, not just
                this card&apos;s.
              </p>
            )}
            <button
              type="button"
              onClick={() => void save()}
              disabled={saving}
              className="rounded bg-accent px-3 py-1.5 text-xs font-bold text-bg disabled:opacity-50"
            >
              Save to apply
            </button>
          </div>
        )}

        <p className="text-xs text-muted">Changes apply to the next Preview or Start.</p>
      </div>
    </section>
  )
}
