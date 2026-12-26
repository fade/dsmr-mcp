// The queued-wait guard: a subagent's foreground Bash call that reaches its
// turn QUEUED_WAIT_LIMIT_MS or more after its message ended is refused, so the
// agent's next request is sent while its prompt cache is alive. Once the cache
// has expired, and in every other case, the call runs.
//
// The events come from test/fixtures/queued-wait/recordings.ts, recorded in
// live sessions (see SOURCE there), and are replayed in recorded order at
// their recorded times.
//
// Planted timing: `delayed` replays a recording only to the end of one
// message, then makes one of its calls at an age no recording holds.
// `closedUp` takes the time one recorded call ran out of a recording. The
// boundary, clock, and log tests use a planted message of three calls.
//
// Planted chunks: the recordings hold only the tool chunks of a response, so
// step-unchanged streams a planted response with every kind of chunk.

import { expect, test, type Engine } from 'claude-code/testing'
import type { On, TurnStepChunk, TurnStepResult } from 'claude-code'
import { CACHE_LIFE_MS, QUEUED_WAIT_LIMIT_MS } from '../hooks/queued-wait'
import { statusText } from '../hooks/register'
import recordings from './fixtures/queued-wait/recordings'

const SID = '33333333-4444-5555-6666-777777777777'
const CONFIG = '/home/op/.claude'
const LOG = `${CONFIG}/logs/subagent-routing/${SID}.jsonl`
const SPAWN_LINE = `${JSON.stringify({ toolUseId: 'toolu_spawn', action: 'unchanged' })}\n`

type Event = {
  at: number
  event: string
  agentId?: string
  index?: number
  id?: string
  ids?: string[]
  command?: string
  timeout?: number
  run_in_background?: boolean
}
const order = recordings.order as Event[]
const full = recordings.full as Event[]

/**
 * One model response as the test streams it: `push` queues a chunk, `announce`
 * the chunk of a Bash call, and the stream ends when `next` finds the queue
 * empty after `end`. `result` replaces fields of the step's result.
 */
class Response {
  private readonly chunks: TurnStepChunk[] = []
  private ended = false
  private wake: () => void = () => undefined

  constructor(readonly result: Partial<TurnStepResult> = {}) {}

  push(chunk: TurnStepChunk): void {
    this.chunks.push(chunk)
    this.wake()
  }

  announce(id: string): void {
    this.push({ kind: 'tool', index: 0, id, name: 'Bash' })
  }

  end(): void {
    this.ended = true
    this.wake()
  }

  async next(): Promise<TurnStepChunk | undefined> {
    while (this.chunks.length === 0 && !this.ended) await new Promise<void>(resolve => (this.wake = resolve))
    return this.chunks.shift()
  }
}

type Eng = {
  /** Sets the time $.clock.now answers, in milliseconds. */
  setNow: (ms: number) => void
  /** Ids of the Bash calls that reached the tool. */
  ran: string[]
  /** Deny text by the id of each refused call. */
  denied: Map<string, string>
  /** What the stand-in model streams next, by loop: an agent id, or undefined for the main loop. */
  responses: Map<string | undefined, Response>
  toasts: string[]
  log: () => string
  waits: () => Record<string, unknown>[]
  /** Whether $.clock.now is denied. */
  setClockFails: (on: boolean) => void
}

/** Stand-in engine: a model that streams the queued responses, and a Bash tool that answers at once. */
function engine(on: On, opts: { log?: string; logFails?: boolean } = {}): Eng {
  let clockFails = false
  let now = 0
  on('clock.now', () => (clockFails ? { deny: 'no clock' } : { value: now }))
  let log = opts.log ?? ''
  const eng: Eng = {
    setNow: ms => {
      now = ms
    },
    ran: [],
    denied: new Map(),
    responses: new Map(),
    toasts: [],
    log: () => log,
    waits: () =>
      log
        .split('\n')
        .filter(l => l.trim() !== '')
        .map(l => JSON.parse(l) as Record<string, unknown>)
        .filter(l => l.event === 'queued-wait'),
    setClockFails: v => {
      clockFails = v
    },
  }
  on('env.get', (_$, e) => ({ value: e.name === 'CLAUDE_CONFIG_DIR' ? CONFIG : e.name === 'HOME' ? '/home/op' : undefined }))
  on('session.cwd', () => ({ value: '/home/op/ws/alpha' }))
  on('session.id', () => ({ value: SID }))
  on('fs.exists', (_$, e) => ({ value: e.path === LOG && log !== '' }))
  on('fs.read', () => ({ value: log }))
  on('fs.write', (_$, e) => {
    if (opts.logFails === true) return { deny: 'read-only file system' }
    if (e.path === LOG) log = String(e.text)
    return { value: undefined }
  })
  on('ui.toast', (_$, e) => {
    eng.toasts.push(e.text)
    return { value: undefined }
  })
  on('turn.step', async function* (_$, e) {
    const response = eng.responses.get(e.agentId)
    for (let chunk = await response?.next(); chunk !== undefined; chunk = await response?.next()) yield chunk
    return { turnId: e.turnId, index: e.index, answer: '', toolUses: [], stopReason: 'tool_use', usage: null, ...response?.result }
  })
  on('tool.call', { tool: 'Bash' }, (_$, e) => {
    eng.ran.push(e.tool_use_id)
    return { result: { stdout: '', stderr: '', interrupted: false } }
  })
  return eng
}

type Stream = AsyncIterator<unknown>

/** Dispatches one step answered by `response`. */
function openStep($: Engine, eng: Eng, agentId: string | undefined, response: Response): Stream {
  eng.responses.set(agentId, response)
  const input = { turnId: 'turn', index: 0, model: 'm', messageCount: 1, ...(agentId === undefined ? {} : { agentId }) }
  return $.turn.step(input)[Symbol.asyncIterator]()
}

/** Streams a planted message of three calls, t1 to t3, of `agentId` to its end. */
async function plantMessage($: Engine, eng: Eng, agentId: string): Promise<void> {
  const response = new Response()
  for (const id of ['t1', 't2', 't3']) response.announce(id)
  response.end()
  const stream = openStep($, eng, agentId, response)
  while ((await stream.next()).done !== true);
}

async function call($: Engine, eng: Eng, ev: Event): Promise<void> {
  const id = ev.id ?? ''
  const r = await $.tool.call({
    tool: 'Bash',
    tool_use_id: id,
    command: ev.command ?? 'true',
    ...(ev.agentId === undefined ? {} : { agentId: ev.agentId }),
    ...(ev.timeout === undefined ? {} : { timeout: ev.timeout }),
    ...(ev.run_in_background === undefined ? {} : { run_in_background: ev.run_in_background }),
  } as Parameters<Engine['tool']['call']>[0])
  if (r.deny !== undefined) eng.denied.set(id, r.deny)
}

/** Raises the recorded steps and Bash calls in recorded order, each at its recorded time. */
async function replay($: Engine, eng: Eng, events: Event[]): Promise<void> {
  // The response each loop is streaming.
  const streaming = new Map<string | undefined, { response: Response; stream: Stream }>()
  for (const ev of events) {
    eng.setNow(ev.at)
    const open = streaming.get(ev.agentId)
    if (ev.event === 'step-start') {
      const response = new Response()
      streaming.set(ev.agentId, { response, stream: openStep($, eng, ev.agentId, response) })
    } else if (ev.event === 'tool-chunk') {
      open?.response.announce(ev.id ?? '')
      expect((await open?.stream.next())?.value).toEqual({ kind: 'tool', index: 0, id: ev.id, name: 'Bash' })
    } else if (ev.event === 'step-end') {
      open?.response.end()
      expect((await open?.stream.next())?.done).toBe(true)
    } else if (ev.event === 'call-enter') {
      await call($, eng, ev)
    }
  }
}

/** The step-end of the message that made call `id`. */
function endOf(events: Event[], id: string): Event {
  const end = events.find(o => o.event === 'step-end' && o.ids?.includes(id))
  if (end === undefined) throw new Error(`no recorded message holds ${id}`)
  return end
}

/** `events` to the end of the message that made call `id`, then that call alone, `ms` after the message ended. */
function delayed(events: Event[], id: string, ms: number): Event[] {
  const end = endOf(events, id)
  const enter = events.find(o => o.event === 'call-enter' && o.id === id)
  if (enter === undefined) throw new Error(`no recorded call ${id}`)
  return [...events.slice(0, events.indexOf(end) + 1).filter(o => o !== enter), { ...enter, at: end.at + ms }]
}

/** `events` as they fall when call `id` takes no time: every event after its start comes earlier by the time it ran. */
function closedUp(events: Event[], id: string): Event[] {
  const enter = events.findIndex(o => o.event === 'call-enter' && o.id === id)
  const exit = events.findIndex(o => o.event === 'call-exit' && o.id === id)
  const ran = (events[exit]?.at ?? NaN) - (events[enter]?.at ?? NaN)
  if (!(ran > 0)) throw new Error(`no recorded start and end of ${id}`)
  return events.map((o, i) => (i < exit ? o : { ...o, at: o.at - ran }))
}

/** The ids of the calls in message `n`, from 0, of the subagent, or of the main loop. */
function message(events: Event[], loop: 'agent' | 'main', n: number): string[] {
  const ends = events.filter(o => o.event === 'step-end' && (o.agentId === undefined) === (loop === 'main'))
  return ends[n]?.ids ?? []
}

const bashCalls = (events: Event[]): string[] => events.filter(o => o.event === 'call-enter').map(o => o.id ?? '')

test('stacked-waits-refused: the call behind a 170 s wait is refused, told to go again, and logged; the one at 350 s runs', async ($, on) => {
  const eng = engine(on)
  await replay($, eng, full)
  const [first, second, third] = message(full, 'agent', 0)
  expect([...eng.denied.keys()]).toEqual([second])
  expect(eng.ran).toContain(first)
  expect(eng.ran).not.toContain(second)
  expect(eng.ran).toContain(third)
  const text = eng.denied.get(second ?? '') ?? ''
  expect(text.startsWith('subagent-routing did not run this command:')).toBe(true)
  expect(text).toContain('170 seconds')
  expect(text).toContain('5 minutes')
  expect(text).toContain('again in your next message')
  expect(text).toContain('one long wait per message')
  expect(text).toContain('Later calls of the same message may already have run, or may still run')
  expect(text).toContain('not a permission refusal')
  const agentId = full.find(o => o.event === 'spawn')?.agentId
  expect(eng.waits().map(l => [l.toolUseId, l.agentId, l.waitedMs, l.position, l.calls])).toEqual([
    [second, agentId, 170_129, 2, 3],
  ])
  for (const l of eng.waits()) {
    expect(Object.keys(l)).toEqual(['ts', 'session', 'toolUseId', 'agentId', 'event', 'waitedMs', 'position', 'calls', 'version'])
    expect(l.session).toBe(SID)
  }
  expect(eng.log()).not.toContain('sleep')
})

test('next-message-runs: a call made while its message still streams runs, though the last message ended long ago', async ($, on) => {
  const eng = engine(on)
  const [first, second] = message(full, 'agent', 0)
  // As recorded the call comes 353 s after the previous message, when it would
  // run on age alone. Without the 180 s of the second call, it comes at 173 s.
  const events = closedUp(full, second ?? '')
  await replay($, eng, events)
  const [poll] = message(events, 'agent', 1)
  const enter = events.find(o => o.event === 'call-enter' && o.id === poll)
  // What makes this the case: the call precedes its own message's end, and its
  // age from the previous one's is an age that is refused.
  expect((enter?.at ?? 0) < endOf(events, poll ?? '').at).toBe(true)
  const age = (enter?.at ?? 0) - endOf(events, first ?? '').at
  expect(age).toBeGreaterThan(QUEUED_WAIT_LIMIT_MS)
  expect(age).toBeLessThan(CACHE_LIFE_MS)
  expect(eng.ran).toContain(poll)
})

test('first-call-runs: the first call of a message runs whatever its age', async ($, on) => {
  const [first] = message(full, 'agent', 0)
  const eng = engine(on)
  await replay($, eng, delayed(full, first ?? '', 200_000))
  expect(eng.ran).toEqual([first])
  expect(eng.waits()).toEqual([])
})

test('quick-calls-run: every call of the short session runs', async ($, on) => {
  const eng = engine(on)
  await replay($, eng, order)
  expect(eng.ran).toEqual(bashCalls(order))
  expect(eng.ran).toEqual(expect.arrayContaining(message(order, 'agent', 1)))
  expect(eng.waits()).toEqual([])
})

test('main-loop-runs: a queued call of the main loop runs at any age and is not logged', async ($, on) => {
  const last = message(order, 'main', 0)[2] ?? ''
  const eng = engine(on)
  await replay($, eng, delayed(order, last, 200_000))
  expect(eng.ran).toContain(last)
  expect(eng.denied.size).toBe(0)
  expect(eng.waits()).toEqual([])
})

test('background-call-runs: a queued run_in_background call runs at any age', async ($, on) => {
  const background = message(order, 'agent', 0)[3] ?? ''
  const eng = engine(on)
  await replay($, eng, delayed(order, background, 200_000))
  expect(order.find(o => o.event === 'call-enter' && o.id === background)?.run_in_background).toBe(true)
  expect(eng.ran).toContain(background)
  expect(eng.denied.size).toBe(0)
})

test('foreground-call-refused: the foreground call before it is refused at the same age', async ($, on) => {
  const foreground = message(order, 'agent', 0)[2] ?? ''
  const eng = engine(on)
  await replay($, eng, delayed(order, foreground, 200_000))
  expect([...eng.denied.keys()]).toEqual([foreground])
})

test('unseen-message-runs: a call of an agent with no recorded message runs', async ($, on) => {
  const eng = engine(on)
  eng.setNow(200_000)
  await call($, eng, { at: 0, event: 'call-enter', id: 't2', agentId: 'agent-1' })
  expect(eng.ran).toEqual(['t2'])
})

test('no-clock-runs: a call runs when the time cannot be read, at the message end or at the call', async ($, on) => {
  const eng = engine(on)
  await plantMessage($, eng, 'agent-1')
  eng.setNow(200_000)
  eng.setClockFails(true)
  await call($, eng, { at: 0, event: 'call-enter', id: 't2', agentId: 'agent-1' })
  expect(eng.ran).toEqual(['t2'])
  // The clock is back for the call, but not for the end of another agent's message.
  await plantMessage($, eng, 'agent-2')
  eng.setClockFails(false)
  eng.setNow(250_000)
  await call($, eng, { at: 0, event: 'call-enter', id: 't3', agentId: 'agent-2' })
  expect(eng.ran).toEqual(['t2', 't3'])
  // Control: with a clock throughout, the first agent's third call is refused.
  await call($, eng, { at: 0, event: 'call-enter', id: 't3', agentId: 'agent-1' })
  expect([...eng.denied.keys()]).toEqual(['t3'])
})

test('boundary: a call 109,999 ms old runs and one 110,000 ms old is refused', async ($, on) => {
  const eng = engine(on)
  await plantMessage($, eng, 'agent-1')
  eng.setNow(109_999)
  await call($, eng, { at: 0, event: 'call-enter', id: 't2', agentId: 'agent-1' })
  expect(eng.ran).toEqual(['t2'])
  eng.setNow(110_000)
  await call($, eng, { at: 0, event: 'call-enter', id: 't3', agentId: 'agent-1' })
  expect(eng.ran).toEqual(['t2'])
  expect([...eng.denied.keys()]).toEqual(['t3'])
})

test('expired-cache-runs: a call 299,999 ms old is refused and one 300,000 ms old runs', async ($, on) => {
  const eng = engine(on)
  await plantMessage($, eng, 'agent-1')
  eng.setNow(299_999)
  await call($, eng, { at: 0, event: 'call-enter', id: 't2', agentId: 'agent-1' })
  expect([...eng.denied.keys()]).toEqual(['t2'])
  eng.setNow(300_000)
  await call($, eng, { at: 0, event: 'call-enter', id: 't3', agentId: 'agent-1' })
  expect(eng.ran).toEqual(['t3'])
  expect([...eng.denied.keys()]).toEqual(['t2'])
})

test("step-unchanged: every chunk of a subagent's step, in order, and its result pass through as they came", async ($, on) => {
  const eng = engine(on)
  const usage = { input_tokens: 3, output_tokens: 5, cache_read_input_tokens: 7, cache_creation_input_tokens: 11, model: 'm' }
  const chunks: TurnStepChunk[] = [
    { kind: 'thinking', index: 0, text: 'two commands' },
    { kind: 'text', index: 1, text: 'Running ' },
    { kind: 'text', index: 1, text: 'both.' },
    { kind: 'tool', index: 2, id: 't1', name: 'Bash' },
    { kind: 'input', index: 2, json: '{"command":' },
    { kind: 'input', index: 2, json: '"true"}' },
    { kind: 'tool', index: 3, id: 't2', name: 'Read' },
    { kind: 'input', index: 3, json: '{"file_path":"/a"}' },
    { kind: 'stop', stopReason: 'tool_use', usage },
  ]
  const result: TurnStepResult = {
    turnId: 'turn',
    index: 0,
    answer: 'Running both.',
    toolUses: [
      { name: 'Bash', input: { command: 'true' } },
      { name: 'Read', input: { file_path: '/a' } },
    ],
    stopReason: 'tool_use',
    usage,
  }
  const response = new Response(result)
  for (const chunk of chunks) response.push(chunk)
  response.end()
  const stream = openStep($, eng, 'agent-1', response)
  const seen: unknown[] = []
  let next = await stream.next()
  for (; next.done !== true; next = await stream.next()) seen.push(next.value)
  expect(seen).toEqual(chunks)
  expect(next.value).toEqual(result)
})

test('unwritable-log-keeps-refusal: a refusal stands, and a toast names it, when its log line cannot be written', async ($, on) => {
  const eng = engine(on, { logFails: true })
  await plantMessage($, eng, 'agent-1')
  eng.setNow(200_000)
  await call($, eng, { at: 0, event: 'call-enter', id: 't2', agentId: 'agent-1' })
  expect(eng.ran).toEqual([])
  expect([...eng.denied.keys()]).toEqual(['t2'])
  expect(eng.log()).toBe('')
  expect(eng.toasts.filter(t => t.includes('a refused queued wait goes unrecorded')).length).toBe(1)
  expect(eng.toasts.filter(t => t.includes('spawns')).length).toBe(0)
})

test('refusals-are-not-spawns: refusal lines leave the status counts as they were', async ($, on) => {
  const eng = engine(on, { log: SPAWN_LINE })
  await plantMessage($, eng, 'agent-1')
  eng.setNow(200_000)
  await call($, eng, { at: 0, event: 'call-enter', id: 't2', agentId: 'agent-1' })
  expect(eng.waits().length).toBe(1)
  expect(statusText(LOG, eng.log())).toBe(statusText(LOG, SPAWN_LINE))
  expect(statusText(LOG, eng.log())).toContain('this session: 1 spawns')
})
