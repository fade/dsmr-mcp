// Recall's pure logic: the locus a brief names, the terms it yields, the
// ranking of search results, the record headings, the block appended to a
// prompt, and the standards section of an agent definition.
//
// Sources of the fixtures (test/fixtures/recall/SOURCE says how each was made):
// - briefs.ts and records.ts were written for these tests;
// - engine-replies.ts holds memory-search replies recorded through Claude
//   Code's $.mcp.call over the planted store under planted-store/;
// - search-*.ts are the server's own replies to the same searches, captured
//   from the verb before the engine handled them.

import { expect, test } from 'claude-code/testing'
import { absolutePlanPaths, planPaths } from '../hooks/route'
import {
  isDispatch,
  locusOf,
  parseSearch,
  rankHits,
  recall,
  recallBlock,
  recallQueries,
  recordHeadings,
  selectEntries,
  standardsSection,
  termsOf,
  type MemoryHit,
  type RankedPage,
  type RecallEntry,
  type RecallIo,
  type RecordHeading,
  type SearchReply,
} from '../hooks/recall'
import * as briefs from './fixtures/recall/briefs'
import { ARCHITECTURE, DEFINITION, DEFINITION_WITHOUT, STANDARDS } from './fixtures/recall/records'
import recorded from './fixtures/recall/engine-replies'
import busBroker from './fixtures/recall/search-bus-broker'
import fleetConfig from './fixtures/recall/search-fleet-config'
import ledger from './fixtures/recall/search-ledger'
import settlement from './fixtures/recall/search-settlement'

const ALPHA = '/home/op/ws/alpha'
const CONFIG = '/home/op/.claude'

/** One recorded memory-search call: its arguments and what $.mcp.call resolved to or rejected with. */
type Recorded = { args: Record<string, unknown>; outcome: string; reply?: unknown; error?: string }
const REPLIES: Record<string, Recorded> = recorded.replies

/** A copy of the reply recorded under `name`, exactly as $.mcp.call resolved it. */
function replyOf(name: string): SearchReply {
  const entry = REPLIES[name]
  if (entry?.outcome !== 'resolved') throw new Error(`no resolved reply recorded as ${name}`)
  return structuredClone(entry.reply) as SearchReply
}

/**
 * A recorded entry as RecallIo.mcpCall answers it: a copy of the reply, or,
 * for a call that rejected, a rejection with the recorded message.
 */
async function answerOf(entry: Recorded): Promise<SearchReply> {
  if (entry.outcome === 'rejected') throw new Error(entry.error)
  return structuredClone(entry.reply) as SearchReply
}

/**
 * A copy of the reply recorded under `name` whose results list `edit`
 * rewrites, at the place the recorded reply carries it: the JSON in its first
 * text block. The rest of the reply stays as recorded.
 */
function withResults(name: string, edit: (results: Record<string, unknown>[]) => Record<string, unknown>[]): SearchReply {
  const copy = replyOf(name)
  const block = (copy.content as { type: string; text: string }[])[0] as { type: string; text: string }
  const parsed = JSON.parse(block.text) as { results: Record<string, unknown>[] }
  parsed.results = edit(parsed.results)
  block.text = JSON.stringify(parsed)
  return copy
}

/**
 * Recall io over a planted file tree. `dirs` are directories (a `.git` among
 * them is a repository); `files` maps a path to its text. memory-search
 * answers with the recorded reply for the query (the no-match reply for a
 * query nothing was recorded for), and every call is kept in `calls`.
 */
function plantedIo(files: Record<string, string> = {}, dirs: string[] = [`${ALPHA}/.git`]): RecallIo & {
  calls: Record<string, unknown>[]
} {
  const calls: Record<string, unknown>[] = []
  return {
    calls,
    configDir: CONFIG,
    homeDir: '/home/op',
    read: async p => files[p] ?? null,
    exists: async p => p in files || dirs.includes(p),
    list: async dir => {
      const names = Object.keys(files)
        .filter(p => p.startsWith(`${dir}/`) && !p.slice(dir.length + 1).includes('/'))
        .map(p => p.slice(dir.length + 1))
      return names.length === 0 && !dirs.includes(dir) ? null : names
    },
    mcpCall: async args => {
      calls.push(args)
      const entry = Object.values(REPLIES).find(r => r.args.query === args.query) ?? (REPLIES['no-match'] as Recorded)
      return answerOf(entry)
    },
    now: async () => 0,
  }
}

test('locus-from-absolute-path: an absolute path names its repository, store and term', async () => {
  const locus = await locusOf(briefs.ABSOLUTE, undefined, '/home/op/elsewhere', plantedIo())
  expect(locus.repository).toBe(ALPHA)
  expect(locus.store).toBe('-home-op-ws-alpha')
  expect(locus.terms[0]).toBe('ledger')
  expect(locus.terms).toContain('settlement')
})

test('worktree-maps-to-main-repository: a linked worktree resolves to the repository that owns it', async () => {
  const io = plantedIo(
    {
      '/home/op/scratch/alpha-wt/.git': `gitdir: ${ALPHA}/.git/worktrees/alpha-wt\n`,
      [`${ALPHA}/.git/worktrees/alpha-wt/commondir`]: '../..\n',
    },
    [`${ALPHA}/.git`, `${ALPHA}/.git/worktrees/alpha-wt`],
  )
  const locus = await locusOf(briefs.WORKTREE, undefined, '/home/op/elsewhere', io)
  expect(locus.repository).toBe(ALPHA)
  expect(locus.store).toBe('-home-op-ws-alpha')
})

test('config-dir-paths-skipped: a path under the configuration directory never names the repository', async () => {
  // The configuration directory is itself a repository.
  const io = plantedIo({}, [`${CONFIG}/.git`, `${ALPHA}/.git`])
  const locus = await locusOf(briefs.CONFIG_FIRST, undefined, '/home/op/elsewhere', io)
  expect(locus.repository).toBe(ALPHA)
  expect(locus.terms).not.toContain('lisp-developer')
})

test('locus-line-wins-order: the items of a Locus line come first, in their order', async () => {
  const locus = await locusOf(briefs.LOCUS, undefined, ALPHA, plantedIo())
  expect(locus.terms.slice(0, 2)).toEqual(['bus broker', 'fleet-config'])
  expect(locus.terms).toContain('broker')
})

test('no-locus-no-block: a brief that names no locus searches nothing and appends nothing', async () => {
  const io = plantedIo()
  const result = await recall(briefs.NO_LOCUS, undefined, ALPHA, io)
  expect(result.outcome).toBe('no-locus')
  expect(result.terms).toEqual([])
  expect(result.block).toBe(null)
  expect(io.calls).toEqual([])
  // Control: a brief with a locus, from the same io, does search.
  const control = await recall(briefs.ABSOLUTE, undefined, ALPHA, plantedIo())
  expect(control.outcome).toBe('injected')
})

test('stopwords-and-repo-name-dropped: stopwords and the repository name yield no term', async () => {
  const locus = await locusOf(briefs.STOPWORDS, `${ALPHA}`, '/home/op/elsewhere', plantedIo())
  expect(locus.repository).toBe(ALPHA)
  const lower = locus.terms.map(t => t.toLowerCase())
  for (const dropped of ['src', 'tests', 'main', 'alpha']) expect(lower).not.toContain(dropped)
  expect(locus.terms).toEqual([])
})

test('ranking-sums-reciprocal-ranks: a page ranked 2nd for both terms outranks one ranked 1st for one', () => {
  const ledgerHits = parseSearch(replyOf('ledger'))
  const settlementHits = parseSearch(replyOf('settlement'))
  // The recorded replies hold the shape the test depends on.
  expect(ledgerHits.map(h => h.name)).toEqual(['ledger-rounding', 'posting-order'])
  expect(settlementHits.map(h => h.name)).toEqual(['settlement-batches', 'posting-order'])
  const ranked = rankHits([
    { term: 'ledger', hits: ledgerHits },
    { term: 'settlement', hits: settlementHits },
  ])
  expect(ranked.map(p => p.name)).toEqual(['posting-order', 'ledger-rounding', 'settlement-batches'])
  expect(ranked[0]?.score).toBe(1)
  expect(ranked[0]?.terms).toBe(2)
  expect(ranked[1]?.score).toBe(1)
  expect(ranked[1]?.terms).toBe(1)
})

test('block-under-budget-and-plan-free: three entries at most, 2,000 bytes at most, whole paths, no plan', async () => {
  const pages = rankHits([
    { term: 'bus broker', hits: parseSearch(replyOf('bus-broker')) },
    { term: 'fleet-config', hits: parseSearch(replyOf('fleet-config')) },
  ])
  // The planted plan page is among the recorded hits and never ranked.
  expect(parseSearch(replyOf('bus-broker')).some(h => h.file.endsWith('-PLAN.md'))).toBe(true)
  expect(pages.some(p => p.file.endsWith('-PLAN.md'))).toBe(false)
  const io = plantedIo({ [`${ALPHA}/docs/ARCHITECTURE.org`]: ARCHITECTURE })
  const headings = await recordHeadings(ALPHA, ['bus broker', 'fleet-config'], io)
  const entries = selectEntries(pages, headings)
  expect(entries.length).toBe(3)
  const block = recallBlock(ALPHA, entries)
  if (block === null) throw new Error('no block')
  // The two pages alone, uncut, pass the budget, so the cut was exercised.
  const whole = pages.slice(0, 2).reduce((n, p) => n + p.description.length + p.file.length, 0)
  expect(whole).toBeGreaterThan(2000)
  expect(block).not.toContain(pages[0]?.description ?? '')
  expect(block).toContain('...')
  expect(new TextEncoder().encode(block).length).toBeLessThanOrEqual(2000)
  expect(block.split('\n').filter(l => l.startsWith('- ')).length).toBe(3)
  for (const p of pages.slice(0, 2)) expect(block).toContain(`(${p.file})`)
  expect(block).toContain(`(${ALPHA}/docs/ARCHITECTURE.org:`)
  expect(block).not.toContain('-PLAN.md')
  expect(planPaths(block)).toEqual([])
  expect(absolutePlanPaths(block)).toEqual([])
  expect(block.startsWith(`<recall repository="${ALPHA}">\n`)).toBe(true)
  expect(block.endsWith('\n</recall>')).toBe(true)
  expect(block).toContain('- bus-broker-restart [active]: ')
})

test('only-router-plan-paths-dropped: a page or heading named -plan.md in another case reaches the block', () => {
  const store = '/home/op/.claude/projects/-home-op-ws-alpha/memory'
  const hit = (name: string, description: string): MemoryHit => ({
    file: `${store}/${name}.md`,
    name,
    description,
    status: ['active'],
  })
  const lower = hit('reopens-the-plan', 'An architectural fault reopens the plan; see reopens-the-plan.md.')
  const mixed = hit('owner-control-Plan', 'Mixed case, as in owner-control-Plan.md, is not a plan path.')
  const plan = hit('broker-rollout-PLAN', 'Names broker-rollout-PLAN.md (Plan) in its text.')
  const pages = rankHits([{ term: 'plan', hits: [lower, mixed, plan] }])
  expect(pages.map(p => p.file)).toEqual([lower.file, mixed.file])
  const heading: RecordHeading = { path: `${ALPHA}/docs/control-plane-plan.md`, line: 4, text: 'Why control-plane-plan.md stays', score: 1 }
  const planHeading: RecordHeading = { path: `${ALPHA}/docs/rollout-PLAN.md`, line: 2, text: 'Rollout', score: 1 }
  const block = recallBlock(ALPHA, [
    ...pages.map((page): RecallEntry => ({ kind: 'page', page })),
    { kind: 'page', page: { ...plan, score: 1, terms: 1 } },
    { kind: 'record', heading: planHeading },
    { kind: 'record', heading },
  ])
  if (block === null) throw new Error('no block')
  // Both pages enter whole: path, name, and the description's lowercase and mixed-case file names.
  expect(block).toContain(`(${lower.file})`)
  expect(block).toContain('- reopens-the-plan [active]: ')
  expect(block).toContain('see reopens-the-plan.md.')
  expect(block).toContain(`(${mixed.file})`)
  expect(block).toContain('owner-control-Plan.md')
  expect(block).toContain(`(${heading.path}:4)`)
  expect(block).toContain('- Why control-plane-plan.md stays')
  // A path the router reads as a plan never enters, and none forms in the text.
  expect(block).not.toContain(plan.file)
  expect(block).not.toContain(planHeading.path)
  expect(block).not.toContain('-PLAN.md')
  expect(planPaths(block)).toEqual([])
  expect(absolutePlanPaths(block)).toEqual([])
})

test('plan-name-in-text-loses-md: clean rewrites -PLAN.md in a name or description, and only that spelling', () => {
  const file = '/home/op/.claude/projects/-home-op-ws-alpha/memory/rollout-notes.md'
  const page: RankedPage = {
    file,
    name: 'rollout-notes',
    description: 'Written beside 01-02-PLAN.md (Plan); unlike the-plan.md, which is kept.',
    status: [],
    score: 1,
    terms: 1,
  }
  const block = recallBlock(ALPHA, [{ kind: 'page', page }])
  if (block === null) throw new Error('no block')
  expect(block).toContain('01-02-PLAN (Plan)')
  expect(block).toContain('the-plan.md, which is kept')
  expect(planPaths(block)).toEqual([])
})

test('record-headings-match-whole-words: a term matches a heading word, never part of one', async () => {
  const io = plantedIo({ [`${ALPHA}/docs/ARCHITECTURE.org`]: ARCHITECTURE })
  const headings = await recordHeadings(ALPHA, ['bus'], io)
  const texts = headings.map(h => h.text)
  expect(texts).toContain('Coordination bus')
  expect(texts).not.toContain('Busy ports')
  expect(texts.some(t => t.includes('not a heading'))).toBe(false)
  expect(headings.find(h => h.text === 'Coordination bus')?.line).toBe(3)
  expect(headings.every(h => h.path === `${ALPHA}/docs/ARCHITECTURE.org`)).toBe(true)
})

test('standards-section-extraction: the section runs from its heading to before the next one', () => {
  expect(standardsSection(DEFINITION)).toBe(STANDARDS)
  expect(standardsSection(DEFINITION_WITHOUT)).toBe(null)
})

test('other-stores-dropped: a page from another repository\'s store never reaches the block', async () => {
  // The client checks each result's store itself rather than trusting the server to confine the search.
  const spliced = withResults('ledger', results => [
    { ...results[0], store: '-home-op-ws-beta', file: '/home/op/.claude/projects/-home-op-ws-beta/memory/ledger-close.md', name: 'ledger-close' },
    ...results,
  ])
  const io = { mcpCall: async () => spliced }
  const [hits] = await recallQueries('-home-op-ws-alpha', ['ledger'], io)
  expect(hits?.hits.map(h => h.name)).toEqual(['ledger-rounding', 'posting-order'])
})

test('storeless-results-dropped: a result that names no store never reaches the block when recall asked for one', async () => {
  const spliced = withResults('ledger', results => {
    const unnamed: Record<string, unknown> = { ...results[0], file: '/home/op/.claude/projects/-home-op-ws-beta/memory/ledger-close.md', name: 'ledger-close' }
    delete unnamed.store
    return [unnamed, ...results]
  })
  const io = { mcpCall: async () => spliced }
  const [hits] = await recallQueries('-home-op-ws-alpha', ['ledger'], io)
  expect(hits?.hits.map(h => h.name)).toEqual(['ledger-rounding', 'posting-order'])
})

test('indented-locus-agrees: a dispatch and its terms read the same Locus line, indented or not', () => {
  const io = { configDir: CONFIG, homeDir: '/home/op' }
  const cases: [string, string][] = [
    ['column 0', 'Locus: ledger\nFix the totals.'],
    ['indented by spaces', '  Locus: ledger\nFix the totals.'],
    ['indented by a tab', '\tLocus: ledger\nFix the totals.'],
    ['after an empty Locus line', 'Locus:   \nLocus: ledger\nFix the totals.'],
  ]
  for (const [label, message] of cases) {
    expect([label, isDispatch('beta', message)]).toEqual([label, true])
    expect([label, termsOf(message, 'alpha', io)]).toEqual([label, ['ledger']])
  }
  // Controls: no Locus line, and one with nothing after it, are neither a dispatch nor a term source.
  for (const message of ['Status: ledger builds clean.', 'Locus:\nFix the totals.', '  Locus:   \nFix the totals.']) {
    expect(isDispatch('beta', message)).toBe(false)
    expect(termsOf(message, 'alpha', io)).toEqual([])
  }
})

// Recall against the replies recorded through Claude Code. A reply a test
// changes is a copy of a recorded one. The one reply built here is in
// engine-reply-structured-content-path: the server's own captured result in
// the shape the engine's typings declare.

/** The server's own reply to one search, as captured from the verb. */
type ServerCapture = { query: string; response: { result: { content: unknown; structuredContent: { results: Record<string, unknown>[] } } } }
const SERVER_CAPTURES: Record<string, ServerCapture> = {
  ledger,
  settlement,
  'bus-broker': busBroker,
  'fleet-config': fleetConfig,
}

/** The results at structuredContent.results, which no recorded engine reply carries. */
const oldLocation = (reply: SearchReply): unknown =>
  typeof reply.structuredContent === 'object' && reply.structuredContent !== null
    ? (reply.structuredContent as Record<string, unknown>).results
    : undefined

test('engine-reply-old-reader-control: no recorded reply has results where the old reader looked, yet ledger has pages', () => {
  const resolved = Object.entries(REPLIES).filter(([, r]) => r.outcome === 'resolved' && (r.reply as SearchReply).isError !== true)
  expect(resolved.length).toBe(5)
  for (const [name] of resolved) expect([name, Array.isArray(oldLocation(replyOf(name)))]).toEqual([name, false])
  expect(parseSearch(replyOf('ledger')).map(h => h.name)).toEqual(['ledger-rounding', 'posting-order'])
})

test('engine-reply-text-path: a recorded reply is read from the JSON in its first text block', () => {
  const reply = replyOf('ledger')
  expect('structuredContent' in reply).toBe(false)
  const text = (reply.content as { type: string; text: string }[])[0]?.text ?? ''
  const files = (JSON.parse(text) as { results: { file: string }[] }).results.map(r => r.file)
  expect(parseSearch(reply).map(h => h.file)).toEqual(files)
  // The same reply with its text made unreadable fails, naming the shape it got.
  const broken = replyOf('ledger')
  const block = (broken.content as { type: string; text: string }[])[0] as { type: string; text: string }
  block.text = block.text.slice(1)
  expect(() => parseSearch(broken)).toThrow('memory-search reply had no structuredContent results and its text was not JSON')
})

test('engine-reply-structured-content-path: a reply that carries structuredContent results is read there', () => {
  // The server's own result for ledger: structuredContent as the engine's typings declare it, and a
  // prose text block, so reading the text instead would throw.
  const result = SERVER_CAPTURES.ledger?.response.result as ServerCapture['response']['result']
  const text = (result.content as { text: string }[])[0]?.text ?? ''
  expect(() => JSON.parse(text)).toThrow()
  const reply: SearchReply = structuredClone({ content: result.content, isError: false, structuredContent: result.structuredContent })
  expect(parseSearch(reply).map(h => h.name)).toEqual(['ledger-rounding', 'posting-order'])
})

test('engine-reply-no-match: a recorded reply with no pages leaves recall at no-hits and appends nothing', async () => {
  const io = { ...plantedIo(), mcpCall: async () => replyOf('no-match') }
  const r = await recall(briefs.ABSOLUTE, undefined, ALPHA, io)
  expect(r.outcome).toBe('no-hits')
  expect(r.reason).toBe(undefined)
  expect(r.block).toBe(null)
  expect(r.pages).toEqual([])
})

test('engine-reply-matches-server: the pages read from each recorded reply are the server\'s own results, in order', () => {
  for (const [name, capture] of Object.entries(SERVER_CAPTURES)) {
    const expected = capture.response.result.structuredContent.results.filter(r => r.retired !== true).map(r => r.file)
    expect([name, parseSearch(replyOf(name), '-home-op-ws-alpha').map(h => h.file)]).toEqual([name, expected])
    expect(expected.length).toBeGreaterThan(0)
  }
})

test('engine-reply-retired-dropped: a retired result spliced into a recorded reply yields no page', () => {
  const spliced = withResults('ledger', results => [
    { ...results[0], file: '/home/op/.claude/projects/-home-op-ws-alpha/memory/ledger-legacy.md', name: 'ledger-legacy', retired: true },
    ...results,
  ])
  expect(parseSearch(spliced, '-home-op-ws-alpha').map(h => h.name)).toEqual(['ledger-rounding', 'posting-order'])
})

test('engine-reply-error: the recorded error makes the searches reject and recall fail with its text', async () => {
  const entry = REPLIES.error as Recorded
  const text =
    entry.outcome === 'rejected'
      ? (entry.error ?? '')
      : ((entry.reply as { content: { text: string }[] }).content[0]?.text ?? '')
  expect(text).not.toBe('')
  // A rejected call's message is the reason unchanged; an error reply's text follows "memory-search failed: ".
  const message = entry.outcome === 'rejected' ? text : `memory-search failed: ${text}`
  const io = { ...plantedIo(), mcpCall: () => answerOf(entry) }
  let rejected = ''
  await recallQueries('-home-op-ws-alpha', ['ledger'], io).catch((err: Error) => {
    rejected = err.message
  })
  expect(rejected).toContain(message)
  const r = await recall(briefs.ABSOLUTE, undefined, ALPHA, io)
  expect(r.outcome).toBe('error')
  expect(r.reason ?? '').toContain(message)
})

test('engine-reply-error-guard: an error reply whose text reads as a results list still fails', () => {
  // A copy of the recorded ledger reply marked as an error: its text parses as a results list.
  const disguised = replyOf('ledger')
  disguised.isError = true
  expect(() => parseSearch(disguised)).toThrow('memory-search failed:')
})

// Each place recall builds a failure reason clips it to REASON_LIMIT characters.

const REASON_LIMIT = 200
const PADDING = 'x'.repeat(10_000)

/** The message parseSearch throws for `reply`, or '' when it returns. */
function thrownBy(reply: SearchReply): string {
  try {
    parseSearch(reply)
    return ''
  } catch (err) {
    return (err as Error).message
  }
}

/** The first text block of a reply, to edit in place. */
const textBlock = (reply: SearchReply): { type: string; text: string } =>
  (reply.content as { type: string; text: string }[])[0] as { type: string; text: string }

test('reason-clipped-error-text: the text of a long error reply is clipped', () => {
  const reply = replyOf('error')
  textBlock(reply).text += PADDING
  const prefix = 'memory-search failed: '
  const message = thrownBy(reply)
  expect(message.startsWith(`${prefix}memory-search: query must contain at least one term.`)).toBe(true)
  expect(message.length).toBeLessThanOrEqual(prefix.length + REASON_LIMIT)
})

test('reason-clipped-unparseable-text: long text that is not JSON is clipped', () => {
  const reply = replyOf('ledger')
  textBlock(reply).text = textBlock(reply).text.slice(1) + PADDING
  const prefix = 'memory-search reply had no structuredContent results and its text was not JSON: '
  const message = thrownBy(reply)
  expect(message.startsWith(prefix)).toBe(true)
  expect(message.length).toBeLessThanOrEqual(prefix.length + REASON_LIMIT)
})

test('reason-clipped-json-without-results: long JSON text with no results list is clipped', () => {
  const reply = replyOf('ledger')
  const parsed = JSON.parse(textBlock(reply).text) as Record<string, unknown>
  parsed.hits = parsed.results
  delete parsed.results
  parsed.padding = PADDING
  textBlock(reply).text = JSON.stringify(parsed)
  const prefix = 'memory-search reply text was JSON with no results list: '
  const message = thrownBy(reply)
  expect(message.startsWith(prefix)).toBe(true)
  expect(message.length).toBeLessThanOrEqual(prefix.length + REASON_LIMIT)
})

test('reason-clipped-in-recall: a long rejection becomes a reason of at most the limit', async () => {
  const io = {
    ...plantedIo(),
    mcpCall: async (): Promise<SearchReply> => {
      throw new Error(`dsmr-mcp is not connected: ${PADDING}`)
    },
  }
  const r = await recall(briefs.ABSOLUTE, undefined, ALPHA, io)
  expect(r.outcome).toBe('error')
  expect((r.reason ?? '').startsWith('dsmr-mcp is not connected: ')).toBe(true)
  expect((r.reason ?? '').length).toBeLessThanOrEqual(REASON_LIMIT)
})
