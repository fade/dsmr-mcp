// Whether a subagent's queued Bash call has waited too long to run, decided
// from the message that made it. Pure: register.ts supplies the message and
// the time.
//
// Calls of one message that cannot run in parallel run one after another
// (read-only Bash calls do run in parallel), and the subagent's next request
// waits for the last. Its prompt cache lives 5 minutes from the end of the
// message, so two long calls in one message can outlive it, and the next
// request then writes the whole context again.

/** How long the prompt cache lives, counted from the end of the message. */
export const CACHE_LIFE_MS = 300_000

/**
 * Age, counted from the end of its message, at which a queued call is refused.
 * CACHE_LIFE_MS, less the 180 s a subagent's foreground command can hold its
 * turn, less 10 s for the permission check and the next request.
 */
export const QUEUED_WAIT_LIMIT_MS = 110_000

/** One finished message of an agent: the ids of its tool calls in order, and when its stream ended. */
export type Message = { ids: readonly string[]; endedAt: number }

/** A queued call that is to be refused: its age, and its place among the calls of its message, from 1. */
export type QueuedWait = { waitedMs: number; position: number; calls: number }

/**
 * The wait of call `id` when it is to be refused, or null when it runs.
 * `message` is the agent's last finished message, undefined when none was
 * seen; `now` is undefined when the time could not be read. A call the message
 * does not hold belongs to a message still streaming, and runs.
 */
export function queuedWait(message: Message | undefined, id: string, now: number | undefined): QueuedWait | null {
  if (message === undefined) return null
  if (now === undefined) return null
  const index = message.ids.indexOf(id)
  if (index < 0) return null
  // The first call has waited for no other, so a message sent again always gets one call further.
  if (index === 0) return null
  const waitedMs = now - message.endedAt
  if (waitedMs < QUEUED_WAIT_LIMIT_MS) return null
  // The cache is already gone, so a refusal would save nothing.
  if (waitedMs >= CACHE_LIFE_MS) return null
  return { waitedMs, position: index + 1, calls: message.ids.length }
}

/** What the agent reads in place of the command's output. */
export function queuedWaitRefusal(wait: QueuedWait): string {
  return (
    `subagent-routing did not run this command: it waited ${Math.round(wait.waitedMs / 1000)} seconds behind the ` +
    'earlier calls of its message, and your prompt cache lasts 5 minutes. Send the command again in your next message, ' +
    'with one long wait per message. Later calls of the same message may already have run, or may still run: check ' +
    'before you rely on their order. This is not a permission refusal.'
  )
}
