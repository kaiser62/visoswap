/** Progress of the gap fill that follows Stop, and how it ended. */

import { useMedia } from '../state/MediaContext'

export function GapFillProgress({ className = '' }: { className?: string }) {
  const { fill, filling, running, fillSecondsLeft } = useMedia()
  if (fill === null || fill.total <= 0) return null
  if (filling) {
    return (
      <div className={`space-y-1.5 ${className}`} data-testid="gap-fill">
        <div className="flex items-center justify-between gap-3 text-xs">
          <span className="font-semibold text-text">
            Filling gaps {fill.done} / {fill.total}
          </span>
          {fillSecondsLeft !== null && (
            <span className="text-muted">
              About {Math.max(1, Math.round(fillSecondsLeft))} s left
            </span>
          )}
        </div>
        <progress
          aria-label="Gap fill progress"
          className="block h-1.5 w-full accent-accent"
          max={fill.total}
          value={fill.done}
        />
        <p className="text-[11px] text-muted">
          Rendering the frames the run skipped. It stops by itself; Stop gap fill keeps what is done.
        </p>
      </div>
    )
  }
  if (running) return null
  return (
    <p
      className={`text-xs ${fill.left > 0 ? 'text-bad' : 'text-good'} ${className}`}
      data-testid="gap-fill-result"
    >
      {fill.left > 0 ? `Gaps left: ${fill.left}` : 'Gaps filled: complete'}
    </p>
  )
}
