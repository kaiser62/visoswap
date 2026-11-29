/** The four quality buttons, as data.
 *
 * A button writes only the keys listed here and only where the current value
 * differs, through the normal `setValue` path. That makes a tap an ordinary
 * unsaved edit: other edits survive and Discard returns to the saved settings.
 * Nothing in this file runs on load, on project open or on project creation, so
 * no default moves.
 *
 * Blend is deliberately absent: it is a user preference, not part of a quality
 * tier, and a button must never overwrite it.
 */

import type { SettingValue, Values } from '../types'

export interface QualityPreset {
  id: string
  label: string
  /** Only the keys this button writes. A key absent here is left alone. */
  values: Record<string, SettingValue>
}

export const RESTORER_TYPE = 'GFPGAN-v1.4'
export const RESTORER_ALIGNMENT = 'Original'

export const QUALITY_PRESETS: QualityPreset[] = [
  {
    id: '128',
    label: '128',
    values: {
      SwapperResSelection: '128',
      FaceRestorerEnableToggle: false,
      FaceRestorerEnable2Toggle: false,
    },
  },
  {
    id: '128-restore',
    label: '128 + Restore',
    values: {
      SwapperResSelection: '128',
      FaceRestorerEnableToggle: true,
      FaceRestorerEnable2Toggle: false,
      FaceRestorerTypeSelection: RESTORER_TYPE,
      FaceRestorerDetTypeSelection: RESTORER_ALIGNMENT,
    },
  },
  {
    id: '256',
    label: '256',
    values: {
      SwapperResSelection: '256',
      FaceRestorerEnableToggle: false,
      FaceRestorerEnable2Toggle: false,
    },
  },
  {
    id: '256-restore',
    label: '256 + Restore',
    values: {
      SwapperResSelection: '256',
      FaceRestorerEnableToggle: true,
      FaceRestorerEnable2Toggle: false,
      FaceRestorerTypeSelection: RESTORER_TYPE,
      FaceRestorerDetTypeSelection: RESTORER_ALIGNMENT,
    },
  },
]

/** Every key the card itself may write, blend included. */
export const QUALITY_CARD_KEYS: string[] = Array.from(
  new Set([
    ...QUALITY_PRESETS.flatMap((preset) => Object.keys(preset.values)),
    'FaceRestorerBlendSlider',
  ]),
)

/** The button whose row matches the current values (blend ignored), if any. */
export function matchingPreset(values: Values | null): QualityPreset | null {
  if (!values) return null
  return (
    QUALITY_PRESETS.find((preset) =>
      Object.entries(preset.values).every(([key, value]) => values[key] === value),
    ) ?? null
  )
}

/** `256 · GFPGAN-v1.4 · Original · blend 75`, or `128 · restorer off`. */
export function describeValues(values: Values | null): string {
  if (!values) return ''
  const resolution = String(values.SwapperResSelection ?? '')
  // Restorer 2 does not depend on restorer 1, so it is named in both cases.
  const second = values.FaceRestorerEnable2Toggle ? ['restorer 2 on'] : []
  if (!values.FaceRestorerEnableToggle) {
    return [resolution, 'restorer off', ...second].join(' · ')
  }
  const parts = [
    resolution,
    String(values.FaceRestorerTypeSelection ?? ''),
    String(values.FaceRestorerDetTypeSelection ?? ''),
    `blend ${Number(values.FaceRestorerBlendSlider ?? 0)}`,
  ]
  return [...parts, ...second].join(' · ')
}

/** The `[key, value]` pairs a tap still has to write. Empty means already there. */
export function presetChanges(
  preset: QualityPreset,
  values: Values | null,
): Array<[string, SettingValue]> {
  if (!values) return []
  return Object.entries(preset.values).filter(
    ([key, value]) => values[key] !== value,
  ) as Array<[string, SettingValue]>
}
