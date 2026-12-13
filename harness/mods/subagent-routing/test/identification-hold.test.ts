// The identification hold: with DSMR_RECALL=1, the first bus-publish of a
// dispatch (a message to one recipient carrying a `Locus:` line) whose locus
// has records on file is held, with the records named; publishing it again
// within 15 minutes to the same recipient on the same bus with the same
// Locus line, revised or not, sends it and clears the hold. Every other
// publish goes out on the first call.
//
// Sources of the fixtures: the messages are planted, neutral text naming a
// file in the planted alpha repository. The memory-search reply is the
// `ledger` reply recorded through Claude Code in
// test/fixtures/recall/engine-replies.ts (see that folder's SOURCE), served
// verbatim for every term so a dispatch has hits.
// No recorded bus-publish call is used: the recorded ones hold real messages.

import { expect, mock, test, type Engine, type MockClock } from 'claude-code/testing'
import type { McpToolResult, On } from 'claude-code'
import { statusText } from '../hooks/register'
import recorded from './fixtures/recall/engine-replies'

const SID = '22222222-3333-4444-5555-666666666666'
const CONFIG = '/home/op/.claude'
const ALPHA = '/home/op/ws/alpha'
const LOG = `${CONFIG}/logs/subagent-routing/${SID}.jsonl`
const PAGES = `${CONFIG}/projects/-home-op-ws-alpha/memory`
const TOOL = 'mcp__dsmr-mcp__bus-publish'

const DISPATCH = `Locus: scripts/launch.sh
Take the stagger out of the launch loop and report the dry-run lines before and after.`
const ACK = 'ack, on it after the current build'
const STATUS = 'Status: scripts/launch.sh builds clean on the branch; tests next.'

/** How the stand-in dsmr-mcp answers memory-search. */
type Mcp = 'recorded' | 'empty' | 'reject' | 'never'

type Eng = {
  published: Record<string, unknown>[]
  mcpCalls: Record<string, unknown>[]
  lines: () => Record<string, unknown>[]
  log: () => string
  setRecall: (on: boolean) => void
}

/** Stand-in engine rooted at the alpha repository, with the bus-publish tool beneath the hooks. */
function engine(on: On, opts: { recall?: boolean; mcp?: Mcp; selector?: string; clock?: MockClock } = {}): Eng {
  // A wait on a clock nobody advances is held, as a timer that has not fired yet.
  if (opts.clock === undefined) mock.clock(on)
  const mcp = opts.mcp ?? 'recorded'
  let recallOn = opts.recall === true
  let log = ''
  const eng: Eng = {
    published: [],
    mcpCalls: [],
    lines: () =>
      log
        .split('\n')
        .filter(l => l.trim() !== '')
        .map(l => JSON.parse(l) as Record<string, unknown>),
    log: () => log,
    setRecall: v => {
      recallOn = v
    },
  }
  on('env.get', (_$, e) => ({
    value:
      e.name === 'CLAUDE_CONFIG_DIR'
        ? CONFIG
        : e.name === 'HOME'
          ? '/home/op'
          : e.name === 'DSMR_RECALL' && recallOn
            ? '1'
            : e.name === 'DSMR_BUS_SELECTOR'
              ? opts.selector
              : undefined,
  }))
  on('session.cwd', () => ({ value: ALPHA }))
  on('session.root', () => ({ value: ALPHA }))
  on('session.id', () => ({ value: SID }))
  on('fs.exists', (_$, e) => ({ value: e.path === LOG ? log !== '' : e.path === `${ALPHA}/.git` }))
  on('fs.read', (_$, e) => {
    if (e.path === LOG && log !== '') return { value: log }
    throw new Error(`ENOENT: ${e.path}`)
  })
  on('fs.list', (_$, e) => {
    throw new Error(`ENOENT: ${e.path ?? ''}`)
  })
  on('fs.write', (_$, e) => {
    if (e.path === LOG) log = e.text
    return { value: undefined }
  })
  on('mcp.call', (_$, e) => {
    eng.mcpCalls.push(e.args)
    // A { deny } answer is how a call on $ rejects; a hook that throws is skipped instead.
    if (mcp === 'reject') return { deny: 'dsmr-mcp is not connected' }
    if (mcp === 'never') return new Promise(() => undefined)
    // `empty` answers the recorded reply of a search that matched no page.
    const entry = mcp === 'empty' ? recorded.replies['no-match'] : recorded.replies.ledger
    return { value: entry.reply as McpToolResult }
  })
  on('ui.toast', () => ({ value: undefined }))
  on('tool.call', { tool: TOOL }, (_$, e) => {
    eng.published.push({ ...(e as unknown as Record<string, unknown>) })
    return { result: { content: [{ type: 'text', text: 'published' }] } }
  })
  return eng
}

type Publish = { message: string; to?: string; bus?: string; agentId?: string }

async function publish($: Engine, args: Publish): Promise<{ deny?: string }> {
  const r = await $.tool.call({ tool: TOOL, ...args } as Parameters<Engine['tool']['call']>[0])
  return { deny: r.deny }
}

const holdLines = (eng: Eng): Record<string, unknown>[] => eng.lines().filter(l => l.event === 'hold')
const outcomes = (eng: Eng): unknown[] => holdLines(eng).map(l => l.outcome)

test('hold-then-release: a dispatch with records is held once, then goes out, then a new copy is held again', async ($, on) => {
  const eng = engine(on, { recall: true })
  const first = await publish($, { message: DISPATCH, to: 'beta' })
  expect(first.deny?.startsWith('Held once for an identification check.')).toBe(true)
  expect(first.deny).toContain(`<recall repository="${ALPHA}">`)
  expect(first.deny).toContain(`(${PAGES}/ledger-rounding.md)`)
  expect(first.deny).toContain(`(${PAGES}/posting-order.md)`)
  expect(first.deny).toContain('publish it again unchanged')
  expect(eng.published.length).toBe(0)
  const second = await publish($, { message: DISPATCH, to: 'beta' })
  expect(second.deny).toBe(undefined)
  expect(eng.published.length).toBe(1)
  expect(eng.published[0]?.message).toBe(DISPATCH)
  // The released key was removed, so the same text again is a new dispatch.
  const third = await publish($, { message: DISPATCH, to: 'beta' })
  expect(third.deny?.startsWith('Held once for an identification check.')).toBe(true)
  expect(eng.published.length).toBe(1)
  expect(outcomes(eng)).toEqual(['held', 'released', 'held'])
  const held = holdLines(eng)[0] ?? {}
  expect(held.repository).toBe(ALPHA)
  expect(held.to).toBe('beta')
  expect(held.pages).toEqual([`${PAGES}/ledger-rounding.md`, `${PAGES}/posting-order.md`])
  // Only a failed recall records a reason.
  expect('reason' in held).toBe(false)
})

test('different-recipient-is-new: the same dispatch to another sister is held on its own', async ($, on) => {
  const eng = engine(on, { recall: true })
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBeDefined()
  expect((await publish($, { message: DISPATCH, to: 'gamma' })).deny).toBeDefined()
  expect((await publish($, { message: DISPATCH, to: 'gamma' })).deny).toBe(undefined)
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBe(undefined)
  expect(eng.published.map(p => p.to)).toEqual(['gamma', 'beta'])
  expect(outcomes(eng)).toEqual(['held', 'held', 'released', 'released'])
})

test('broadcast-passes: a Locus line with no recipient goes out at once and searches nothing', async ($, on) => {
  const eng = engine(on, { recall: true })
  const r = await publish($, { message: DISPATCH })
  expect(r.deny).toBe(undefined)
  expect(eng.published.length).toBe(1)
  expect(eng.mcpCalls).toEqual([])
  const line = holdLines(eng)[0] ?? {}
  expect(line.outcome).toBe('not-dispatch')
  expect(line.to).toBe('')
})

test('routine-reply-passes: a directed ack and a directed status line go out at once', async ($, on) => {
  const eng = engine(on, { recall: true })
  for (const message of [ACK, STATUS]) {
    expect((await publish($, { message, to: 'beta' })).deny).toBe(undefined)
  }
  expect(eng.published.map(p => p.message)).toEqual([ACK, STATUS])
  expect(eng.mcpCalls).toEqual([])
  expect(holdLines(eng).map(l => [l.outcome, l.to])).toEqual([
    ['not-dispatch', 'beta'],
    ['not-dispatch', 'beta'],
  ])
})

test('no-hits-passes: a dispatch whose locus finds nothing goes out on the first publish', async ($, on) => {
  const eng = engine(on, { recall: true, mcp: 'empty' })
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBe(undefined)
  expect(eng.published.length).toBe(1)
  expect(eng.mcpCalls.length).toBeGreaterThan(0)
  expect(outcomes(eng)).toEqual(['passed'])
})

test('gate-off-never-holds: without DSMR_RECALL a dispatch goes out and nothing is searched', async ($, on) => {
  const eng = engine(on)
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBe(undefined)
  expect(eng.published.length).toBe(1)
  expect(eng.mcpCalls).toEqual([])
  expect(holdLines(eng)).toEqual([])
  // Control: the same dispatch with the gate on is held.
  eng.setRecall(true)
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBeDefined()
})

test('recall-failure-passes: a search that fails lets the dispatch out and logs error', async ($, on) => {
  const eng = engine(on, { recall: true, mcp: 'reject' })
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBe(undefined)
  expect(eng.published.length).toBe(1)
  expect(outcomes(eng)).toEqual(['error'])
})

test("a failed search's reason reaches the hold line", async ($, on) => {
  const eng = engine(on, { recall: true, mcp: 'reject' })
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBe(undefined)
  const line = holdLines(eng)[0] ?? {}
  expect(line.outcome).toBe('error')
  expect(String(line.reason ?? '')).toContain('dsmr-mcp is not connected')
})

test('recall-timeout-passes: a search that never answers lets the dispatch out at the budget, and no other search follows', async ($, on) => {
  const clock = mock.clock(on)
  const eng = engine(on, { recall: true, mcp: 'never', clock })
  const published = publish($, { message: DISPATCH, to: 'beta' })
  await clock.advance(4000)
  expect((await published).deny).toBe(undefined)
  expect(eng.published.length).toBe(1)
  expect(outcomes(eng)).toEqual(['timeout'])
  // The dispatch has two terms; the search for the second is never sent.
  await clock.advance(30_000)
  expect(eng.mcpCalls.map(c => c.query)).toEqual(['scripts/launch.sh'])
})

test('subagent-call-passes: a publish from a subagent loop goes out untouched', async ($, on) => {
  const eng = engine(on, { recall: true })
  expect((await publish($, { message: DISPATCH, to: 'beta', agentId: 'agent-1' })).deny).toBe(undefined)
  expect(eng.published.length).toBe(1)
  expect(eng.published[0]?.message).toBe(DISPATCH)
  expect(eng.mcpCalls).toEqual([])
  expect(holdLines(eng)).toEqual([])
  // Control: the same publish from the main loop is held.
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBeDefined()
})

test('log-lines: each gated publish writes one hold line, none carries the message, none counts as a spawn', async ($, on) => {
  const eng = engine(on, { recall: true })
  await publish($, { message: DISPATCH, to: 'beta' })
  await publish($, { message: DISPATCH, to: 'beta' })
  await publish($, { message: ACK, to: 'beta' })
  await publish($, { message: DISPATCH })
  const lines = holdLines(eng)
  expect(lines.map(l => l.outcome)).toEqual(['held', 'released', 'not-dispatch', 'not-dispatch'])
  for (const l of lines) {
    expect(l.session).toBe(SID)
    expect(typeof l.toolUseId).toBe('string')
    expect(typeof l.ts).toBe('string')
    expect(typeof l.ms).toBe('number')
    expect(typeof l.version).toBe('string')
    expect('message' in l).toBe(false)
  }
  expect(eng.log()).not.toContain('stagger')
  expect(eng.log()).not.toContain('current build')
  expect(statusText(LOG, eng.log())).toContain('this session: 0 spawns')
})

test('revised-republish-released: a dispatch revised after its hold, with the same Locus, goes out', async ($, on) => {
  const eng = engine(on, { recall: true })
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBeDefined()
  // The body is revised and the Locus line respaced and quoted; the locus is the same.
  const revised = `Locus:  \`scripts/launch.sh\`
Take the stagger out of the launch loop, keep the dry-run flag, and report the lines before and after.`
  expect((await publish($, { message: revised, to: 'beta' })).deny).toBe(undefined)
  expect(eng.published.map(p => p.message)).toEqual([revised])
  expect(outcomes(eng)).toEqual(['held', 'released'])
  // Control: a dispatch on another locus to the same recipient is held on its own.
  const other = 'Locus: scripts/build.sh\nDrop the cache step.'
  expect((await publish($, { message: other, to: 'beta' })).deny).toBeDefined()
})

test('recipient-spellings-match: a bare name, NAME@NAMESPACE and NAMESPACE/NAME are one recipient', async ($, on) => {
  const eng = engine(on, { recall: true })
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBeDefined()
  expect((await publish($, { message: DISPATCH, to: 'beta@/home/op/ws/beta' })).deny).toBe(undefined)
  expect((await publish($, { message: DISPATCH, to: '/home/op/ws/beta/beta' })).deny).toBeDefined()
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBe(undefined)
  expect(outcomes(eng)).toEqual(['held', 'released', 'held', 'released'])
})

test('bus-normalized-and-separate: the own bus named or left out is one bus; another bus is held on its own', async ($, on) => {
  const eng = engine(on, { recall: true, selector: 'fleet-a' })
  expect((await publish($, { message: DISPATCH, to: 'beta' })).deny).toBeDefined()
  // Held while the hold on the own bus is still open: another bus is another dispatch.
  expect((await publish($, { message: DISPATCH, to: 'beta', bus: 'fleet-b' })).deny).toBeDefined()
  expect((await publish($, { message: DISPATCH, to: 'beta', bus: 'fleet-a' })).deny).toBe(undefined)
  expect((await publish($, { message: DISPATCH, to: 'beta', bus: 'fleet-b' })).deny).toBe(undefined)
  expect(eng.published.map(p => p.bus)).toEqual(['fleet-a', 'fleet-b'])
  expect(outcomes(eng)).toEqual(['held', 'held', 'released', 'released'])
})
