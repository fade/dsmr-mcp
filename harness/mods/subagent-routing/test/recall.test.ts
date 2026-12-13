// Recall's pure logic: the locus a brief names, the terms it yields, the
// ranking of search results, the record headings, the block appended to a
// prompt, and the standards section of an agent definition.
//
// Sources of the fixtures (test/fixtures/recall/SOURCE says how each was made):
// - briefs.ts and records.ts were written for these tests;
// - engine-replies.ts holds memory-search replies recorded through Claude
//   Code's $.mcp.call over the planted store under planted-store/.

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

/** A recorded entry as the engine answers it: a copy of the reply, or a throw of the recorded message. */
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
