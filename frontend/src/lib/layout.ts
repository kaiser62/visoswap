/** Display layout of the settings panel: group order, names and section parts.
 *
 * This is presentation only. The schema is still the single source of which
 * controls exist and what they are called; nothing here adds or removes one, and
 * a group or key this file does not know about is appended rather than dropped.
 *
 * Group *names* stay the schema's own strings, because they are ids: the anchor
 * (`group-<name>`), the sidebar entry and the scroll-spy all key off them. Only
 * what the user reads changes.
 */

export interface SectionPart {
  /** Sub-heading shown above the part; absent for a group that is one block. */
  title?: string
  keys: string[]
}

/** The schema's group for keys with `group: ''`. */
export const OTHER_GROUP = 'Other'

const SECTION_TITLES: Record<string, string> = {
  [OTHER_GROUP]: 'Face Editor & Makeup',
}

/** Project groups in the order the panel shows them; anything else follows. */
export const PROJECT_GROUP_ORDER = [
  'Swapper',
  'Face Restorer',
  'Face Mask',
  'Face Color Correction',
  'Blend Adjustments',
  'Face Similarity',
  'Face Compare',
  'Face Landmarks Correction',
  OTHER_GROUP,
]

/** Sections left open on a fresh page. Everything else starts collapsed. */
export const DEFAULT_OPEN_SECTIONS = ['Swapper', 'Face Restorer']

export function sectionTitle(name: string): string {
  return SECTION_TITLES[name] ?? name
}

/** Known groups first in `PROJECT_GROUP_ORDER`, then unknown ones in schema order. */
export function orderGroups(tier: 'Global' | 'Project', names: string[]): string[] {
  if (tier === 'Global') return [...names]
  const known = PROJECT_GROUP_ORDER.filter((name) => names.includes(name))
  const unknown = names.filter((name) => !PROJECT_GROUP_ORDER.includes(name))
  return [...known, ...unknown]
}

// Keys of the restorer split, in the order the parts read. Written out rather
// than inferred: the schema lists a group alphabetically, and this is a reading
// order (the toggle, then what it gates).
const RESTORER_1 = [
  'FaceRestorerEnableToggle',
  'FaceRestorerTypeSelection',
  'FaceRestorerDetTypeSelection',
  'FaceRestorerBlendSlider',
  'FaceFidelityWeightDecimalSlider',
]

const RESTORER_2 = [
  'FaceRestorerEnable2Toggle',
  'FaceRestorerType2Selection',
  'FaceRestorerDetType2Selection',
  'FaceRestorerBlend2Slider',
  'FaceFidelityWeight2DecimalSlider',
]

const EXPRESSION_TOGGLE = 'FaceExpressionEnableToggle'
const EXPRESSION_PREFIX = 'FaceExpression'

/**
 * The three headed parts of `Face Restorer`.
 *
 * The expression block is derived from its key prefix, toggle first, so a key
 * added upstream lands in the block instead of vanishing. Any key the rules miss
 * is appended in an untitled part: the panel never silently drops a control.
 */
export function restorerParts(keys: string[]): SectionPart[] {
  const present = (list: string[]) => list.filter((key) => keys.includes(key))

  const expression = keys.filter(
    (key) => key.startsWith(EXPRESSION_PREFIX) && key !== EXPRESSION_TOGGLE,
  )
  const expressionKeys = [
    ...(keys.includes(EXPRESSION_TOGGLE) ? [EXPRESSION_TOGGLE] : []),
    ...expression,
  ]

  const used = new Set([...present(RESTORER_1), ...present(RESTORER_2), ...expressionKeys])
  const leftovers = keys.filter((key) => !used.has(key))

  const parts: SectionPart[] = [
    { title: 'Restorer 1', keys: present(RESTORER_1) },
    { title: 'Restorer 2', keys: present(RESTORER_2) },
    { title: 'Expression restorer', keys: expressionKeys },
  ]
  if (leftovers.length > 0) parts.push({ keys: leftovers })
  return parts.filter((part) => part.keys.length > 0)
}

/** Parts for a group: the restorer split, or one untitled block. */
export function sectionParts(groupName: string, keys: string[]): SectionPart[] {
  if (groupName === 'Face Restorer') return restorerParts(keys)
  return [{ keys }]
}
