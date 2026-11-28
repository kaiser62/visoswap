/** One logical group as a collapsible card of schema controls.
 *
 * Restyled to the Studio tokens (plan 05.1-04 Task 2): the heading gets the
 * raised surface webui2 gives card headers, and the control rows read as rows
 * via hairline separators. The id prop stays the scroll-spy anchor.
 *
 * Two rules live here because they are about mounting, not looks:
 *  - a collapsed section hides its body with a class, it does not unmount it;
 *  - a gated-off or non-matching row is hidden with a class for the same reason
 *    the Controls card is: the `[data-key]` count gate counts the DOM.
 */

import type { SchemaEntry, SettingValue } from '../types'
import { sectionParts } from '../lib/layout'
import { SchemaControl } from './SchemaControl'

interface GroupSectionProps {
  name: string
  /** What the user reads; `name` stays the schema's id. */
  title?: string
  keys: string[]
  widgets: Record<string, SchemaEntry>
  values: Record<string, SettingValue> | null
  onChange?: (key: string, value: SettingValue) => void
  disabledKeys?: Set<string>
  /** Rows to hide (locked ones, or rows a search did not match). */
  hiddenKeys?: Set<string>
  /** When searching, only these keys are shown; `null` shows everything. */
  visibleKeys?: Set<string> | null
  open: boolean
  onToggle: () => void
  id?: string
  /** Hidden by a search that matches nothing here; still mounted. */
  hidden?: boolean
}

export function GroupSection({
  name,
  title,
  keys,
  widgets,
  values,
  onChange,
  disabledKeys,
  hiddenKeys,
  visibleKeys = null,
  open,
  onToggle,
  id,
  hidden = false,
}: GroupSectionProps) {
  const parts = sectionParts(name, keys)

  const isHidden = (key: string) =>
    hiddenKeys?.has(key) === true ||
    (visibleKeys !== null && !visibleKeys.has(key))

  return (
    <section
      id={id}
      className={`overflow-hidden rounded-lg border border-line bg-card${hidden ? ' hidden' : ''}`}
    >
      <h2>
        <button
          type="button"
          onClick={onToggle}
          aria-expanded={open}
          className="flex min-h-11 w-full items-center justify-between gap-2 border-b border-line bg-raised px-4 text-left text-[15px] font-semibold text-text"
        >
          <span>{title ?? name}</span>
          <span className="text-xs font-semibold text-accent">
            {open ? 'Collapse' : 'Expand'}
          </span>
        </button>
      </h2>
      {/* Always mounted; closed is display:none. */}
      <div className={open ? '' : 'hidden'}>
        {parts.map((part, index) => (
          <div
            key={part.title ?? index}
            // A part with no row left to show takes its sub-heading with it.
            className={part.keys.every(isHidden) ? 'hidden' : 'border-b border-line last:border-b-0'}
          >
            {part.title ? (
              <div className="bg-card px-4 pt-2 pb-1 text-xs font-semibold uppercase tracking-wide text-muted">
                {part.title}
              </div>
            ) : null}
            <div className="divide-y divide-line px-4 py-1">
              {part.keys.map((key) => {
                const entry = widgets[key]
                if (!entry) return null
                return (
                  <div key={key} className={isHidden(key) ? 'hidden' : ''}>
                    <SchemaControl
                      keyName={key}
                      entry={entry}
                      value={values?.[key]}
                      onChange={onChange ? (v) => onChange(key, v) : undefined}
                      disabled={disabledKeys?.has(key) === true}
                    />
                  </div>
                )
              })}
            </div>
          </div>
        ))}
      </div>
    </section>
  )
}
