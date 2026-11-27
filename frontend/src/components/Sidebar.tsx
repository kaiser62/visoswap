/** Category sidebar (D-01): tier sections -> logical groups with counts.
 *
 * Order and displayed names come from `lib/layout`; `name` stays the schema's
 * own group string because it is the anchor id every other surface scrolls to.
 */

import type { SchemaEntry } from '../types'
import { orderGroups, sectionTitle } from '../lib/layout'

export interface GroupDef {
  name: string
  /** Displayed name; equal to `name` except for the unnamed group. */
  title: string
  keys: string[]
}

export interface TierDef {
  name: 'Global' | 'Project'
  groups: GroupDef[]
}

const TIER_ORDER: Array<'Global' | 'Project'> = ['Project', 'Global']

export function buildHierarchy(
  widgets: Record<string, SchemaEntry>,
): TierDef[] {
  const groups: Record<'Global' | 'Project', Map<string, string[]>> = {
    Global: new Map(),
    Project: new Map(),
  }
  for (const [key, entry] of Object.entries(widgets)) {
    const tier = entry.tier === 'global' ? 'Global' : 'Project'
    const groupName = entry.group === '' ? 'Other' : entry.group
    const list = groups[tier].get(groupName)
    if (list) list.push(key)
    else groups[tier].set(groupName, [key])
  }
  return TIER_ORDER.map((tier) => {
    const names = orderGroups(tier, [...groups[tier].keys()])
    return {
      name: tier,
      groups: names.map((name) => ({
        name,
        title: sectionTitle(name),
        keys: groups[tier].get(name) ?? [],
      })),
    }
  }).filter((tier) => tier.groups.length > 0)
}

export function Sidebar({
  hierarchy,
  activeGroup,
  onSelect,
  loading,
}: {
  hierarchy: TierDef[]
  activeGroup: string | null
  onSelect: (group: string) => void
  loading: boolean
}) {
  return (
    <nav
      className="sticky top-0 h-full overflow-y-auto border-r border-line bg-raised p-4"
      aria-label="Settings sections"
    >
      {loading && hierarchy.length === 0 ? (
        <>
          <div className="mb-2 h-4 w-24 animate-pulse rounded bg-line" />
          <div className="mb-2 h-4 w-32 animate-pulse rounded bg-line" />
          <div className="mb-2 h-4 w-20 animate-pulse rounded bg-line" />
        </>
      ) : (
        hierarchy.map((tier) => (
          <div key={tier.name} className="mb-4">
            <div className="mb-1 text-xs font-semibold uppercase tracking-wide text-muted">
              {tier.name}
            </div>
            <ul className="space-y-0.5">
              {tier.groups.map((group) => {
                const active = activeGroup === group.name
                return (
                  <li key={group.name}>
                    <button
                      type="button"
                      onClick={() => onSelect(group.name)}
                      aria-current={active ? 'true' : undefined}
                      className={`flex w-full items-center justify-between rounded px-2 py-1 text-left text-sm ${
                        active
                          ? 'bg-active font-semibold text-text'
                          : 'text-muted hover:bg-card'
                      }`}
                    >
                      <span className="truncate">{group.title}</span>
                      <span
                        className={`ml-2 text-xs ${active ? 'text-text/80' : 'text-muted/70'}`}
                      >
                        {group.keys.length}
                      </span>
                    </button>
                  </li>
                )
              })}
            </ul>
          </div>
        ))
      )}
    </nav>
  )
}
