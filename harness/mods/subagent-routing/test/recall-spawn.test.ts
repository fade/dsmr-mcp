// Recall in the spawn hook: what reaches the subagent's prompt with
// DSMR_RECALL on and off, when the search hangs or fails, through a
// fallback, and from the recall subcommand; and that recall never changes
// how a spawn is routed.
//
// Sources of the fixtures: the brief is test/fixtures/recall/briefs.ts,
// written for the tests; the memory-search replies are the ones recorded
// through Claude Code in test/fixtures/recall/engine-replies.ts (see that
// folder's SOURCE), answered verbatim. The project
// config, plan and agent definitions are planted.

import { expect, mock, test, type Engine, type MockClock } from 'claude-code/testing'
import type { AgentSpawnInput, McpToolResult, On } from 'claude-code'
import { statusText } from '../hooks/register'
import { ABSOLUTE } from './fixtures/recall/briefs'
import { DEFINITION, DEFINITION_WITHOUT, STANDARDS } from './fixtures/recall/records'
import recorded from './fixtures/recall/engine-replies'
import ledgerCapture from './fixtures/recall/search-ledger'

const SID = '11111111-2222-3333-4444-555555555555'
const CONFIG = '/home/op/.claude'
const ALPHA = '/home/op/ws/alpha'
const LOG = `${CONFIG}/logs/subagent-routing/${SID}.jsonl`
// The planning directory gsd-core reads, named once.
const PLANNING_DIR = '.planning'
const PROJECT_CONFIG = `${ALPHA}/${PLANNING_DIR}/config.json`
const PLAN = `${ALPHA}/${PLANNING_DIR}/phases/01-x/01-01-PLAN.md`
const SPECIALIZED = JSON.stringify({ planning: { agents: { executor: 'lisp-developer', specialized: true } } })
const LISP_DEFINITION = `${CONFIG}/agents/lisp-developer.md`
const PAGES = `${CONFIG}/projects/-home-op-ws-alpha/memory`
const BUDGET_MS = 4000
/** The heading line of the standards section. */
const STANDARDS_LINE = '## Work-product standards'

/** One recorded memory-search call: its arguments and what $.mcp.call resolved to or rejected with. */
type Recorded = { args: Record<string, unknown>; outcome: string; reply?: unknown; error?: string }
const REPLIES: Record<string, Recorded> = recorded.replies

/** The recorded entry for a query; the no-match entry when none was recorded for it. */
function recordedFor(query: unknown): Recorded {
  return Object.values(REPLIES).find(r => r.args.query === query) ?? (REPLIES['no-match'] as Recorded)
}

/**
 * A recorded entry as an mcp.call hook answers it: the reply verbatim, or,
 * for a call that rejected, a { deny } carrying the recorded message, so the
 * caller's promise rejects with it. A hook that throws is skipped instead.
 */
function answerOf(r: Recorded): { value: McpToolResult } | { deny: string } {
  if (r.outcome === 'rejected') return { deny: r.error ?? 'rejected' }
  return { value: r.reply as McpToolResult }
}

/**
 * A copy of the recorded ledger reply whose text is the server's own prose
 * text block for that search (search-ledger.ts): text with line breaks that is
 * not JSON.
 */
function proseReply(): McpToolResult {
  const reply = structuredClone((REPLIES.ledger as Recorded).reply) as McpToolResult
  const prose = (ledgerCapture.response.result.content as { text: string }[])[0]?.text ?? ''
  ;(reply.content[0] as { text: string }).text = prose
  return reply
}

/**
 * No recorded call rejected, so this entry is the recorded error entry marked
 * as a rejected call whose message is that entry's text.
 */
const REJECTED: Recorded = {
  args: (REPLIES.error as Recorded).args,
  outcome: 'rejected',
  error: ((REPLIES.error as Recorded).reply as McpToolResult & { content: { text: string }[] }).content[0]?.text ?? '',
}

/** How the stand-in dsmr-mcp answers memory-search. */
type Mcp = 'recorded' | 'never' | 'reject' | 'isError' | 'prose' | 'rejected-entry'

type Eng = {
  beneath: AgentSpawnInput[]
  mcpCalls: { server: string; tool: string; args: Record<string, unknown> }[]
  writes: string[]
  lines: () => Record<string, unknown>[]
  log: () => string
  setRecall: (on: boolean) => void
  setMcp: (mode: Mcp) => void
}

/**
 * Stand-in engine rooted at the alpha repository. `recall` sets DSMR_RECALL
 * to 1; `files` are readable files and `dirs` existing directories;
 * `deny(e, n)` refuses the nth spawn passed beneath when it returns a reason.
 */
function engine(
  on: On,
  opts: {
    recall?: boolean
    mcp?: Mcp
    files?: Record<string, string>
    dirs?: string[]
    deny?: (e: AgentSpawnInput, n: number) => string | undefined
    /** Awaited before each recorded search answers. */
    answerAfter?: () => Promise<void>
    /** The clock that answers $.clock; a fresh mock clock, never advanced, when not given. */
    clock?: MockClock
    /** Refuse every clock.sleep, as another plugin's hook may; a string is the refusal's reason. */
    refuseSleep?: boolean | string
  } = {},
): Eng {
  // A wait on a clock nobody advances is held, as a timer that has not fired yet.
  if (opts.refuseSleep !== undefined && opts.refuseSleep !== false) {
    const deny = opts.refuseSleep === true ? 'no timers in this session' : opts.refuseSleep
    on('clock.sleep', () => ({ deny }) as never)
  }
  else if (opts.clock === undefined) mock.clock(on)
  let recallOn = opts.recall === true
  let mcpMode: Mcp = opts.mcp ?? 'recorded'
  const files: Record<string, string> = { [LISP_DEFINITION]: '---\nname: lisp-developer\n---\n# Lisp\n', ...opts.files }
  const dirs = [`${ALPHA}/.git`, ...(opts.dirs ?? [])]
  const eng: Eng = {
    beneath: [],
    mcpCalls: [],
    writes: [],
    lines: () =>
      log
        .split('\n')
        .filter(l => l.trim() !== '')
        .map(l => JSON.parse(l) as Record<string, unknown>),
    log: () => log,
    setRecall: v => {
      recallOn = v
    },
    setMcp: mode => {
      mcpMode = mode
    },
  }
  let log = ''
  on('env.get', (_$, e) => ({
    value:
      e.name === 'CLAUDE_CONFIG_DIR'
        ? CONFIG
        : e.name === 'HOME'
          ? '/home/op'
          : e.name === 'DSMR_RECALL' && recallOn
            ? '1'
            : undefined,
  }))
  on('session.cwd', () => ({ value: ALPHA }))
  on('session.root', () => ({ value: ALPHA }))
  on('session.id', () => ({ value: SID }))
  on('fs.exists', (_$, e) => ({ value: e.path === LOG ? log !== '' : e.path in files || dirs.includes(e.path) }))
  on('fs.read', (_$, e) => {
    if (e.path === LOG) {
      if (log === '') throw new Error(`ENOENT: ${e.path}`)
      return { value: log }
    }
    const text = files[e.path]
    if (text === undefined) throw new Error(`ENOENT: ${e.path}`)
    return { value: text }
  })
  on('fs.list', (_$, e) => {
    const dir = e.path ?? ''
    if (!dirs.includes(dir)) throw new Error(`ENOENT: ${dir}`)
    return { value: [] }
  })
  on('fs.write', (_$, e) => {
    eng.writes.push(e.path)
    if (e.path === LOG) log = e.text
    return { value: undefined }
  })
  on('mcp.call', (_$, e) => {
    eng.mcpCalls.push({ server: e.server, tool: e.tool, args: e.args })
    const mode = mcpMode
    if (mode === 'never') return new Promise(() => undefined)
    // A { deny } answer is how a call on $ rejects; a hook that throws is skipped instead.
    if (mode === 'reject') return { deny: 'dsmr-mcp is not connected' }
    if (mode === 'isError') return answerOf(REPLIES.error as Recorded)
    if (mode === 'prose') return { value: proseReply() }
    if (mode === 'rejected-entry') return answerOf(REJECTED)
    const answer = answerOf(recordedFor(e.args.query))
    return opts.answerAfter === undefined ? answer : opts.answerAfter().then(() => answer)
  })
  on('agent.offer', () => ({ isOffered: true }))
  on('settings.read', () => ({ value: {} }))
  on('ui.toast', () => ({ value: undefined }))
  on('agent.spawn', (_$, e) => {
    eng.beneath.push(e)
    const deny = opts.deny?.(e, eng.beneath.length)
    return deny === undefined ? { model: e.model ?? 'definition', agentId: 'a' } : { deny }
  })
  return eng
}

const spawn = (id: string, subagentType: string, prompt = ABSOLUTE, model?: string): AgentSpawnInput =>
  ({
    tool_use_id: id,
    prompt,
    description: 'd',
    subagentType,
    ...(model === undefined ? {} : { model }),
    provider: { plugin: 'user', tier: 'user' },
    parentModel: 'opus',
    background: false,
    fork: false,
  }) as AgentSpawnInput

async function offerAll($: { agent: { offer: (e: never) => Promise<unknown> } }): Promise<void> {
  for (const agent of ['lisp-developer', 'shell-developer', 'gsd-executor']) {
    await $.agent.offer({ agent, description: '', source: 'userSettings', provider: { plugin: 'user', tier: 'user' } } as never)
  }
}

const lineOf = (eng: Eng, id: string): Record<string, unknown> => eng.lines().find(l => l.toolUseId === id) ?? {}
const recallOf = (eng: Eng, id: string): Record<string, unknown> => (lineOf(eng, id).recall ?? {}) as Record<string, unknown>

/** The command input as the test kit takes it; the engine stamps the rest. */
type CommandArgs = Parameters<Engine['command']['run']>[0]

const OPENING = `\n\n<recall repository="${ALPHA}">\n`

test('gate-on-injects: with DSMR_RECALL=1 the prompt carries the block and the log says injected', async ($, on) => {
  const eng = engine(on, { recall: true })
  await $.agent.spawn(spawn('toolu_on', 'lisp-developer'))
  const prompt = eng.beneath[0]?.prompt ?? ''
  expect(prompt.startsWith(`${ABSOLUTE}${OPENING}`)).toBe(true)
  expect(prompt.endsWith('\n</recall>')).toBe(true)
  expect(prompt).toContain(`(${PAGES}/posting-order.md)`)
  expect(eng.mcpCalls.map(c => [c.server, c.tool, c.args])).toEqual([
    ['dsmr-mcp', 'memory-search', { query: 'ledger', scope: 'all', store: '-home-op-ws-alpha', hide_retired: true, limit: 5, context: 0 }],
    ['dsmr-mcp', 'memory-search', { query: 'settlement', scope: 'all', store: '-home-op-ws-alpha', hide_retired: true, limit: 5, context: 0 }],
  ])
  const r = recallOf(eng, 'toolu_on')
  expect(r.outcome).toBe('injected')
  expect(r.repository).toBe(ALPHA)
  expect(r.store).toBe('-home-op-ws-alpha')
  expect(r.terms).toEqual(['ledger', 'settlement'])
  // No record file exists, so the pages fill all three places.
  expect(r.pages).toEqual([`${PAGES}/posting-order.md`, `${PAGES}/ledger-rounding.md`, `${PAGES}/settlement-batches.md`])
  expect(r.records).toEqual([])
  expect(typeof r.ms).toBe('number')
})

test('a spawn gets the pages of a memory-search reply recorded through Claude Code', async ($, on) => {
  const brief = '/home/op/briefs/ledger.txt'
  const eng = engine(on, { recall: true, files: { [brief]: ABSOLUTE } })
  // The recall subcommand's first line names the outcome, and the reason when recall failed.
  const shown = await $.command.run({ command: 'subagent-routing', args: `recall ${brief}` } as CommandArgs)
  expect(String(shown.text ?? '').split('\n')[0]).toContain(': injected;')
  await $.agent.spawn(spawn('toolu_recorded', 'lisp-developer'))
  const r = recallOf(eng, 'toolu_recorded')
  expect(r.outcome).toBe('injected')
  // Only a failed recall records a reason.
  expect('reason' in r).toBe(false)
  expect(r.pages).toContain(`${PAGES}/ledger-rounding.md`)
  expect(eng.beneath[0]?.prompt ?? '').toContain(`(${PAGES}/ledger-rounding.md)`)
})

test('gate-off-unchanged: without DSMR_RECALL the prompt is byte-identical and nothing is searched', async ($, on) => {
  const eng = engine(on)
  await $.agent.spawn(spawn('toolu_off', 'lisp-developer'))
  expect(eng.beneath[0]?.prompt).toBe(ABSOLUTE)
  expect(eng.mcpCalls).toEqual([])
  expect(recallOf(eng, 'toolu_off').outcome).toBe('off')
})

test('timeout-passes-unchanged: a search that never answers costs the budget, not the spawn', async ($, on) => {
  const clock = mock.clock(on)
  const eng = engine(on, { recall: true, mcp: 'never', clock })
  const spawned = $.agent.spawn(spawn('toolu_slow', 'lisp-developer'))
  // Just short of the budget the spawn still waits on recall.
  await clock.advance(BUDGET_MS - 1)
  expect(eng.beneath.length).toBe(0)
  // At the budget it goes on, well inside the budget plus 500 ms.
  await clock.advance(1)
  await spawned
  expect(clock.now()).toBeLessThan(BUDGET_MS + 500)
  expect(eng.beneath.length).toBe(1)
  expect(eng.beneath[0]?.prompt).toBe(ABSOLUTE)
  expect(recallOf(eng, 'toolu_slow').outcome).toBe('timeout')
})

test('abandoned-recall-stops-searching: once the budget passes, recall sends no further search', async ($, on) => {
  const clock = mock.clock(on)
  // Each search answers after 5 s, past the budget; the brief's terms are ledger and settlement.
  const eng = engine(on, { recall: true, answerAfter: () => clock.sleep(5000), clock })
  const spawned = $.agent.spawn(spawn('toolu_abandoned', 'lisp-developer'))
  await clock.advance(BUDGET_MS)
  await spawned
  expect(recallOf(eng, 'toolu_abandoned').outcome).toBe('timeout')
  // The first search answers at 5 s; the second is never sent.
  await clock.advance(30_000)
  expect(eng.mcpCalls.map(c => c.args.query)).toEqual(['ledger'])
})

test('refused-timer-fails-open: when the budget timer cannot start, recall fails at once and the spawn goes on', async ($, on) => {
  // Another plugin refuses every clock.sleep, and the search never answers.
  const eng = engine(on, { recall: true, mcp: 'never', refuseSleep: true })
  const started = Date.now()
  await $.agent.spawn(spawn('toolu_no_timer', 'lisp-developer'))
  expect(Date.now() - started).toBeLessThan(BUDGET_MS)
  expect(eng.beneath.length).toBe(1)
  expect(eng.beneath[0]?.prompt).toBe(ABSOLUTE)
  expect(recallOf(eng, 'toolu_no_timer').outcome).toBe('error')
})

test('refused-timer-reason-clipped: a long refusal of the budget timer gives a reason of at most 200 characters', async ($, on) => {
  const eng = engine(on, { recall: true, mcp: 'never', refuseSleep: `no timers in this session: ${'x'.repeat(10_000)}` })
  await $.agent.spawn(spawn('toolu_long_timer', 'lisp-developer'))
  const r = recallOf(eng, 'toolu_long_timer')
  expect(r.outcome).toBe('error')
  expect(String(r.reason ?? '').startsWith('recall budget timer did not start: ')).toBe(true)
  expect(String(r.reason ?? '').length).toBeLessThanOrEqual(200)
})

test("reason-one-line: a failure reason with line breaks stays on the recall subcommand's first line", async ($, on) => {
  const brief = '/home/op/briefs/ledger.txt'
  const eng = engine(on, { recall: true, mcp: 'prose', files: { [brief]: ABSOLUTE } })
  const shown = await $.command.run({ command: 'subagent-routing', args: `recall ${brief}` } as CommandArgs)
  const lines = String(shown.text ?? '').split('\n')
  expect(lines.length).toBe(1)
  expect(lines[0]).toContain(': error;')
  expect(lines[0]).toContain('its text was not JSON: 2 of 2 matching pages for "ledger"')
  await $.agent.spawn(spawn('toolu_prose', 'lisp-developer'))
  expect(String(recallOf(eng, 'toolu_prose').reason ?? '')).not.toContain('\n')
})

test('rejected-entry-reason: a recorded call that rejected reaches the log with its recorded message', async ($, on) => {
  const eng = engine(on, { recall: true, mcp: 'rejected-entry' })
  await $.agent.spawn(spawn('toolu_rejected', 'lisp-developer'))
  const r = recallOf(eng, 'toolu_rejected')
  expect(r.outcome).toBe('error')
  expect(String(r.reason ?? '')).toContain(REJECTED.error ?? '')
})

test('failure-passes-unchanged: a rejected or failed search leaves the prompt and the routing as they were', async ($, on) => {
  const eng = engine(on, { recall: true })
  for (const mcp of ['reject', 'isError'] as const) {
    eng.setMcp(mcp)
    await $.agent.spawn(spawn(`toolu_${mcp}`, 'lisp-developer', ABSOLUTE, 'opus'))
    expect(eng.beneath.at(-1)?.prompt).toBe(ABSOLUTE)
    expect(eng.beneath.at(-1)?.subagentType).toBe('lisp-developer')
    expect(eng.beneath.at(-1)?.model).toBe(undefined)
    expect(lineOf(eng, `toolu_${mcp}`).action).toBe('cleared-model')
    expect(recallOf(eng, `toolu_${mcp}`).outcome).toBe('error')
  }
})

test("a failed search's reason reaches the spawn's log line", async ($, on) => {
  const eng = engine(on, { recall: true, mcp: 'reject' })
  await $.agent.spawn(spawn('toolu_reason', 'lisp-developer'))
  const r = recallOf(eng, 'toolu_reason')
  expect(r.outcome).toBe('error')
  expect(String(r.reason ?? '')).toContain('dsmr-mcp is not connected')
})

test('routing-unchanged-by-recall: type, model and action are the same with recall on and off', async ($, on) => {
  const planPrompt = `<files_to_read>\n- ${PLAN} (Plan)\n</files_to_read>\nFix the rounding in ${ALPHA}/src/ledger.lisp.`
  const eng = engine(on, { files: { [PROJECT_CONFIG]: SPECIALIZED, [PLAN]: '---\nwave: 1\n---\n' } })
  await offerAll($ as never)
  const inputs: [string, string, string | undefined][] = [
    ['gsd-executor', planPrompt, 'opus'],
    ['gsd-executor', ABSOLUTE, 'opus'],
    ['shell-developer', ABSOLUTE, 'sonnet'],
    ['lisp-developer', ABSOLUTE, undefined],
    ['Explore', ABSOLUTE, undefined],
    ['general-purpose', ABSOLUTE, 'haiku'],
  ]
  let n = 0
  for (const [type, prompt, model] of inputs) {
    const outcome: Record<string, unknown>[] = []
    for (const recallOn of [false, true]) {
      eng.setRecall(recallOn)
      const id = `toolu_route_${n++}`
      const before = eng.beneath.length
      const result = await $.agent.spawn(spawn(id, type, prompt, model))
      const down = eng.beneath.length > before ? eng.beneath.at(-1) : undefined
      outcome.push({
        deny: result.deny !== undefined,
        type: down?.subagentType ?? null,
        model: down?.model ?? null,
        action: lineOf(eng, id).action,
      })
    }
    expect(outcome[1]).toEqual(outcome[0])
  }
  expect(inputs.length).toBeGreaterThanOrEqual(5)
  // The plan-less gsd-executor spawn was refused, and the refusal did no recall work.
  expect(recallOf(eng, 'toolu_route_3').outcome).toBe('not-run')
  expect(eng.mcpCalls.length).toBeGreaterThan(0)
})

test('fallback-carries-prompt: a changed spawn refused beneath runs as requested with the same prompt', async ($, on) => {
  const eng = engine(on, {
    recall: true,
    files: { [PROJECT_CONFIG]: SPECIALIZED, [PLAN]: '---\nwave: 1\n---\n' },
    deny: (_e, n) => (n === 1 ? 'Agent type lisp-developer not found' : undefined),
  })
  await offerAll($ as never)
  const prompt = `<files_to_read>\n- ${PLAN} (Plan)\n</files_to_read>\nFix the rounding in ${ALPHA}/src/ledger.lisp.`
  await $.agent.spawn(spawn('toolu_fb', 'gsd-executor', prompt, 'opus'))
  expect(eng.beneath.map(e => e.subagentType)).toEqual(['lisp-developer', 'gsd-executor'])
  const [first, second] = eng.beneath.map(e => e.prompt)
  expect(first?.startsWith(`${prompt}${OPENING}`)).toBe(true)
  expect(second?.startsWith(`${prompt}${OPENING}`)).toBe(true)
  expect(lineOf(eng, 'toolu_fb').action).toBe('fallback')
  expect(recallOf(eng, 'toolu_fb').outcome).toBe('injected')
})

test('status-recall-command: /subagent-routing recall <file> prints the block; bare, the status line', async ($, on) => {
  const brief = '/home/op/briefs/ledger.txt'
  // DSMR_RECALL unset: the subcommand changes no spawn, so it runs regardless.
  const eng = engine(on, { files: { [brief]: ABSOLUTE } })
  const shown = await $.command.run({ command: 'subagent-routing', args: `recall ${brief}` } as CommandArgs)
  const text = String(shown.text ?? '')
  expect(text).toContain(`<recall repository="${ALPHA}">`)
  expect(text).toContain('ledger, settlement')
  expect(text).toContain(ALPHA)
  const lines = eng.lines()
  expect(lines.length).toBe(1)
  expect(lines[0]?.event).toBe('recall-command')
  expect(lines[0]?.file).toBe(brief)
  expect('recall' in (lines[0] ?? {})).toBe(false)
  const bare = await $.command.run({ command: 'subagent-routing', args: '' } as CommandArgs)
  // The test's copy of the module loaded at another time: compare all but that.
  const loadedAt = /loaded \S+;/
  expect(String(bare.text).replace(loadedAt, 'loaded T;')).toBe(statusText(LOG, eng.log()).replace(loadedAt, 'loaded T;'))
  expect(String(bare.text).startsWith('subagent-routing 0.7.1 loaded ')).toBe(true)
})

// The standards copy: a GSD executor or planner whose own definition lacks
// the work-product standards section gets it, read from the lisp-developer
// definition, after any recall block.

const PLANNER_DEFINITION = `${CONFIG}/agents/gsd-planner.md`
const EXECUTOR_DEFINITION = `${CONFIG}/agents/gsd-executor.md`
const withStandards = { [LISP_DEFINITION]: DEFINITION, [PLANNER_DEFINITION]: DEFINITION_WITHOUT, [EXECUTOR_DEFINITION]: DEFINITION_WITHOUT }
const standardsOf = (eng: Eng, id: string): unknown => recallOf(eng, id).standards

test('standards-for-gsd-planner: a planner whose definition lacks the section gets it after the recall block', async ($, on) => {
  const eng = engine(on, { recall: true, files: withStandards })
  await $.agent.spawn(spawn('toolu_planner', 'gsd-planner'))
  const prompt = eng.beneath[0]?.prompt ?? ''
  expect(prompt.startsWith(`${ABSOLUTE}${OPENING}`)).toBe(true)
  expect(prompt.endsWith(`\n</recall>\n\n${STANDARDS}`)).toBe(true)
  expect(standardsOf(eng, 'toolu_planner')).toBe('injected')
})

test('standards-for-gsd-executor: an executor that stays gsd-executor gets the section', async ($, on) => {
  // No project config: the spawn cannot be placed and runs as gsd-executor.
  const eng = engine(on, { recall: true, files: withStandards })
  await $.agent.spawn(spawn('toolu_executor', 'gsd-executor', ABSOLUTE, 'opus'))
  expect(eng.beneath[0]?.subagentType).toBe('gsd-executor')
  expect(eng.beneath[0]?.prompt.endsWith(`\n\n${STANDARDS}`)).toBe(true)
  expect(standardsOf(eng, 'toolu_executor')).toBe('injected')
})

test('standards-present-no-copy: a definition that carries the section gets no copy', async ($, on) => {
  const eng = engine(on, {
    recall: true,
    files: { ...withStandards, [PROJECT_CONFIG]: SPECIALIZED, [PLAN]: '---\nwave: 1\n---\n' },
  })
  await offerAll($ as never)
  await $.agent.spawn(spawn('toolu_lisp', 'lisp-developer'))
  expect(eng.beneath[0]?.prompt).not.toContain(STANDARDS_LINE)
  expect(standardsOf(eng, 'toolu_lisp')).toBe('present')
  const planPrompt = `<files_to_read>\n- ${PLAN} (Plan)\n</files_to_read>\nFix the rounding in ${ALPHA}/src/ledger.lisp.`
  await $.agent.spawn(spawn('toolu_retyped', 'gsd-executor', planPrompt, 'opus'))
  expect(eng.beneath[1]?.subagentType).toBe('lisp-developer')
  expect(eng.beneath[1]?.prompt).not.toContain(STANDARDS_LINE)
  expect(standardsOf(eng, 'toolu_retyped')).toBe('present')
})

test('standards-absent-source: with no section in lisp-developer nothing is copied and the spawn proceeds', async ($, on) => {
  const eng = engine(on, { recall: true, files: { [LISP_DEFINITION]: DEFINITION_WITHOUT, [PLANNER_DEFINITION]: DEFINITION_WITHOUT } })
  const result = await $.agent.spawn(spawn('toolu_absent', 'gsd-planner'))
  expect(result.deny).toBe(undefined)
  expect(eng.beneath[0]?.prompt.endsWith('\n</recall>')).toBe(true)
  expect(standardsOf(eng, 'toolu_absent')).toBe('absent')
})

test('standards-survive-recall-failure: a hung or failed search still carries the section', async ($, on) => {
  const clock = mock.clock(on)
  const eng = engine(on, { recall: true, mcp: 'never', files: withStandards, clock })
  const spawned = $.agent.spawn(spawn('toolu_hung', 'gsd-planner'))
  await clock.advance(BUDGET_MS)
  await spawned
  expect(eng.beneath[0]?.prompt).toBe(`${ABSOLUTE}\n\n${STANDARDS}`)
  expect(recallOf(eng, 'toolu_hung').outcome).toBe('timeout')
  expect(standardsOf(eng, 'toolu_hung')).toBe('injected')
  eng.setMcp('reject')
  await $.agent.spawn(spawn('toolu_rejected', 'gsd-planner'))
  expect(eng.beneath[1]?.prompt).toBe(`${ABSOLUTE}\n\n${STANDARDS}`)
  expect(recallOf(eng, 'toolu_rejected').outcome).toBe('error')
  expect(standardsOf(eng, 'toolu_rejected')).toBe('injected')
})

test('standards-gate-off: without DSMR_RECALL a planner prompt is byte-identical', async ($, on) => {
  const eng = engine(on, { files: withStandards })
  await $.agent.spawn(spawn('toolu_gated', 'gsd-planner'))
  expect(eng.beneath[0]?.prompt).toBe(ABSOLUTE)
  expect(standardsOf(eng, 'toolu_gated')).toBe('off')
  // Control: the same spawn with the gate on gets the section.
  eng.setRecall(true)
  await $.agent.spawn(spawn('toolu_ungated', 'gsd-planner'))
  expect(eng.beneath[1]?.prompt.endsWith(`\n\n${STANDARDS}`)).toBe(true)
})

test('definitions-untouched: the mod writes only its log, never an agent definition', async ($, on) => {
  const eng = engine(on, { recall: true, files: withStandards })
  for (const [id, type] of [
    ['toolu_w1', 'gsd-planner'],
    ['toolu_w2', 'gsd-executor'],
    ['toolu_w3', 'lisp-developer'],
  ] as const) {
    await $.agent.spawn(spawn(id, type))
  }
  // The copy happened in these spawns, so the writes cover the cases that read definitions.
  expect(standardsOf(eng, 'toolu_w1')).toBe('injected')
  expect(standardsOf(eng, 'toolu_w3')).toBe('present')
  expect(eng.writes.length).toBeGreaterThan(0)
  expect(eng.writes.filter(p => !p.startsWith(`${CONFIG}/logs/subagent-routing/`))).toEqual([])
  expect(eng.writes.some(p => p.includes('/agents/'))).toBe(false)
})
