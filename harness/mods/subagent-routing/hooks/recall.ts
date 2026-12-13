// Recall for one subagent spawn: the repository that owns the work a brief
// names, the terms of its locus, and the design decisions on record for those
// terms, from that repository's memory store and its architecture records,
// as a short block to append to the brief.
//
// Every function here reads its arguments and the injected io, nothing else,
// so a recorded brief and recorded search replies give the same block.

/**
 * A memory-search reply as the engine's MCP call answers it. The structured
 * result is in `structuredContent` or, as JSON, in the first text block:
 * see searchResults.
 */
export type SearchReply = { content?: unknown; isError?: boolean; structuredContent?: unknown }

/** File access, the memory search, the clock, and fixed directories recall runs against. */
export type RecallIo = {
  /** Text of the file, or null when it is absent, a directory, or unreadable. */
  read: (path: string) => Promise<string | null>
  exists: (path: string) => Promise<boolean>
  /** Names of a directory's entries, or null when it cannot be listed. */
  list: (path: string) => Promise<string[] | null>
  /** One memory-search call with these arguments, answered as $.mcp.call resolves; rejects when the call fails. */
  mcpCall: (args: Record<string, unknown>) => Promise<SearchReply>
  /** Milliseconds since the epoch. */
  now: () => Promise<number>
  /** Claude Code configuration directory, absolute. */
  configDir: string
  /** Home directory; empty when unknown. */
  homeDir: string
}

/** The repository a brief's work belongs to, its memory store, and the terms of its locus. */
export type Locus = { repository: string | null; store: string | null; terms: string[] }

/** One memory page a search returned. */
export type MemoryHit = { file: string; name: string; description: string; status: string[] }

/** The pages one term's search returned, in the order returned. */
export type TermHits = { term: string; hits: MemoryHit[] }

/** A memory page with its score over every term and the number of terms that found it. */
export type RankedPage = MemoryHit & { score: number; terms: number }

/** A heading of a record file that names at least one term. */
export type RecordHeading = { path: string; line: number; text: string; score: number }

export type RecallEntry = { kind: 'page'; page: RankedPage } | { kind: 'record'; heading: RecordHeading }

/**
 * - `injected`: a block was appended.
 * - `no-locus`: the brief names no term, so nothing was searched.
 * - `no-hits`: the search and the records found nothing to append.
 * - `error`: the search failed; nothing appended.
 * - `timeout`: recall ran past its budget; nothing appended.
 * - `off`: DSMR_RECALL is not 1 in this session.
 * - `skipped-type`: the agent type is not one recall serves.
 * - `not-a-subagent`: a fork, resume, workflow agent, or teammate.
 * - `not-run`: the mod refused the spawn, so no agent starts.
 */
export type RecallOutcome =
  | 'injected'
  | 'no-locus'
  | 'no-hits'
  | 'error'
  | 'timeout'
  | 'off'
  | 'skipped-type'
  | 'not-a-subagent'
  | 'not-run'

export type RecallResult = {
  outcome: RecallOutcome
  repository: string | null
  store: string | null
  terms: string[]
  /** Paths of the memory pages in the block. */
  pages: string[]
  /** `path:line` of each record heading in the block. */
  records: string[]
  /** Milliseconds the step took. */
  ms: number
  /** The block to append, or null when nothing is appended. */
  block: string | null
  /** Why the search failed, on an `error` outcome. */
  reason?: string
}

/** Agent types whose spawns recall serves, by the type the spawn runs as. */
export const RECALL_TYPES: ReadonlySet<string> = new Set([
  'lisp-developer',
  'shell-developer',
  'gsd-executor',
  'gsd-planner',
  'gsd-phase-researcher',
  'gsd-debugger',
  'gsd-code-fixer',
  'gsd-verifier',
  'gsd-plan-checker',
  'general-purpose',
])

/** Agent types given the standards section when their own definition lacks it. */
export const STANDARDS_TYPES: ReadonlySet<string> = new Set(['gsd-executor', 'gsd-planner'])

/** The heading that opens the standards section of an agent definition. */
export const STANDARDS_HEADING = '## Work-product standards'

/** The agent definition the standards section is read from. */
export const STANDARDS_SOURCE = 'lisp-developer'

/** Milliseconds the search and record reads may take before a spawn goes on without them. */
export const RECALL_BUDGET_MS = 4000

/** Most bytes the appended block may hold. */
export const BLOCK_LIMIT_BYTES = 2000

const MAX_TERMS = 4
/** Directories above a path searched for a repository marker. */
const MAX_LEVELS = 8
/** Absolute paths of a brief tried for a repository. */
const MAX_PATHS = 8
const MAX_ENTRIES = 3
const MAX_PAGES = 2
const MAX_RECORDS = 1
const SEARCH_LIMIT = 5
const NAME_LIMIT = 120
const HEADING_LIMIT = 200
const REASON_LIMIT = 200
const ELLIPSIS = '...'

// The planning directory gsd-core reads, named once.
const PLANNING_DIR = '.planning'
const RECORD_FILES = [
  'docs/ARCHITECTURE.org',
  'docs/architecture.org',
  'ARCHITECTURE.org',
  'ARCHITECTURE.md',
  'docs/CONSTELLATION.org',
  `${PLANNING_DIR}/ARCHITECTURE.md`,
  `${PLANNING_DIR}/DECISIONS.md`,
]
const DECISION_RECORD = 'decision-record'

const STOPWORDS: ReadonlySet<string> = new Set([
  'src',
  'tests',
  'test',
  'lib',
  'scripts',
  'docs',
  'index',
  'main',
  'readme',
  'summary',
  'plan',
  'skill',
])

// A Locus line: `Locus:` as the first text of a line, spaces or tabs before
// it allowed, with text after it. A dispatch and its terms read the same line.
const LOCUS_LINE = /^[ \t]*Locus:[ \t]*(\S.*)$/m
// An absolute path: a slash, not two, after the text's start, whitespace, a
// bracket, a quote, a backtick, or an equals sign.
const ABSOLUTE_PATH = /(?<=^|[\s(<[{`'"=])\/(?!\/)[^\s`'"()<>[\]{},;|]+/g
const TOKEN_BREAK = /[\s`'"()<>[\]{},;|]+/
const FILE_TOKEN = /^[A-Za-z0-9._~@+/-]*[A-Za-z0-9_-]\.(?:lisp|asd|ts|sh|py|md|org|el|c|h)$/
const DESIGNATOR = /^[a-z0-9.-]+(?:\/[a-z0-9.-]+)+\/?$/
// A path the router reads as a plan: one that ends in -PLAN.md, in that case
// (route.ts, PLAN_LINE and ABSOLUTE_PLAN). Its patterns hold the name inside
// their context, so this mirrors the rule rather than sharing a definition;
// a looser test would drop real pages such as reopens-the-plan.md.
const PLAN_FILE = /-PLAN\.md$/
// That name in free text, where whatever follows it may end a path.
const PLAN_NAME = /-PLAN\.md/g
const ENCODER = new TextEncoder()

const INTRO = [
  "Design decisions on record for the area this task touches, from that repository's memory",
  'and records. Open one only when it bears on your task; the code and git win over a page.',
]

/** The memory store name of `repository`: every character outside A-Z, a-z and 0-9 becomes a hyphen. */
export function storeName(repository: string): string {
  return repository.replace(/[^A-Za-z0-9]/g, '-')
}

/**
 * The text after `Locus:` on the first Locus line of `text`, trimmed: a line
 * whose first text is `Locus:`, indented or not, with text after it. Null
 * when `text` has no such line.
 */
export function locusLine(text: string): string | null {
  return LOCUS_LINE.exec(text)?.[1]?.trim() ?? null
}

/**
 * Whether a bus message is a dispatch: `to` names one recipient and
 * `message` has a Locus line (locusLine). A broadcast, and a message with no
 * such line, is not a dispatch.
 */
export function isDispatch(to: unknown, message: unknown): boolean {
  return typeof to === 'string' && to.trim() !== '' && typeof message === 'string' && locusLine(message) !== null
}

/**
 * The repository that holds `path`: the nearest of `path` and at most eight
 * directories above it with a `.git` entry. A `.git` file (a linked worktree)
 * leads through its `gitdir:` line and that directory's `commondir` to the
 * main repository. Null when none is found.
 */
export async function repositoryOf(path: string, io: Pick<RecallIo, 'read' | 'exists'>): Promise<string | null> {
  let dir: string | null = resolveAgainst('/', path)
  for (let level = 0; dir !== null && level <= MAX_LEVELS; level++) {
    const marker = dir === '/' ? '/.git' : `${dir}/.git`
    if (await io.exists(marker)) return mainRepository(dir, marker, io)
    dir = parentOf(dir)
  }
  return null
}

/**
 * The repository a `.git` entry at `marker` in `dir` belongs to: `dir` itself
 * for a `.git` directory, the main repository for a linked worktree.
 */
async function mainRepository(dir: string, marker: string, io: Pick<RecallIo, 'read'>): Promise<string> {
  const text = await io.read(marker)
  const gitdirLine = text === null ? null : /^gitdir:[ \t]*(.+?)[ \t]*$/m.exec(text)
  if (gitdirLine?.[1] === undefined) return dir
  const gitdir = resolveAgainst(dir, gitdirLine[1])
  const commondir = (await io.read(`${gitdir}/commondir`))?.trim()
  const common =
    commondir !== undefined && commondir !== ''
      ? resolveAgainst(gitdir, commondir)
      : (/^(.*\/\.git)\/worktrees\/[^/]+$/.exec(gitdir)?.[1] ?? null)
  if (common === null || !common.endsWith('/.git')) return dir
  return common.slice(0, -'/.git'.length) || '/'
}

/**
 * Where the brief `prompt` points: the repository of the first of its
 * absolute paths, outside the configuration directory and `~/.cache`, that
 * lies in one, giving up after MAX_PATHS paths that lie in none; else the
 * repository of `spawnCwd`, or `spawnCwd` itself; else the same for
 * `sessionRoot`. The configuration directory is skipped because
 * it is often a repository of its own. Terms come from termsOf.
 */
export function locusOf(
  prompt: string,
  spawnCwd: string | undefined,
  sessionRoot: string | undefined,
  io: Pick<RecallIo, 'read' | 'exists' | 'configDir' | 'homeDir'>,
): Promise<Locus> {
  return locate(prompt, spawnCwd, sessionRoot, io)
}

async function locate(
  prompt: string,
  spawnCwd: string | undefined,
  sessionRoot: string | undefined,
  io: Pick<RecallIo, 'read' | 'exists' | 'configDir' | 'homeDir'>,
): Promise<Locus> {
  let repository: string | null = null
  let tried = 0
  for (const path of absolutePaths(prompt)) {
    if (outsideWork(path, io)) continue
    repository = await repositoryOf(path, io)
    if (repository !== null || ++tried >= MAX_PATHS) break
  }
  for (const dir of [spawnCwd, sessionRoot]) {
    if (repository !== null || dir === undefined || dir === '') continue
    repository = (await repositoryOf(dir, io)) ?? resolveAgainst('/', dir)
  }
  if (repository === null) return { repository: null, store: null, terms: [] }
  return { repository, store: storeName(repository), terms: termsOf(prompt, baseName(repository), io) }
}

/**
 * The search terms of `prompt`, at most four, deduplicated ignoring case, in
 * this order: the comma-separated items of its Locus line (locusLine); then, by
 * first appearance, the name without extension of each path-like token
 * ending in .lisp .asd .ts .sh .py .md .org .el .c or .h, and the last part
 * of each Lisp system or package designator such as `alpha/src/ledger`.
 *
 * Dropped: stopwords (src, tests, test, lib, scripts, docs, index, main,
 * readme, summary, plan, skill), `repositoryName`, any term under three
 * characters, and tokens under the configuration directory, under
 * `~/.cache`, or in a planning directory, none of which names an area of
 * the code.
 */
export function termsOf(prompt: string, repositoryName: string, io: Pick<RecallIo, 'configDir' | 'homeDir'>): string[] {
  const terms: string[] = []
  const seen = new Set<string>()
  const own = repositoryName.toLowerCase()
  const add = (raw: string): void => {
    const term = raw.trim()
    const key = term.toLowerCase()
    if (terms.length >= MAX_TERMS || term.length < 3 || STOPWORDS.has(key) || key === own || seen.has(key)) return
    seen.add(key)
    terms.push(term)
  }
  const locus = locusLine(prompt)
  if (locus !== null) {
    for (const item of locus.split(',')) add(item.replace(/^[\s`'"*]+|[\s`'"*.]+$/g, ''))
  }
  for (const raw of prompt.split(TOKEN_BREAK)) {
    const token = cleanToken(raw)
    if (token === null) continue
    if (token.startsWith('/') && outsideWork(token, io)) continue
    if (token.split('/').includes(PLANNING_DIR)) continue
    if (FILE_TOKEN.test(token)) {
      const base = baseName(token)
      add(base.slice(0, base.lastIndexOf('.')))
    } else if (DESIGNATOR.test(token)) {
      add(token.split('/').filter(s => s !== '').at(-1) ?? '')
    }
  }
  return terms
}

/**
 * The pages of one memory-search reply, retired pages left out. With `store`
 * given, a page is kept only when its result names that store, so a page from
 * another store, or one whose store is unknown, never reaches the block.
 * Throws when the reply is an error or carries no results list.
 */
export function parseSearch(reply: SearchReply, store?: string): MemoryHit[] {
  if (reply.isError === true) throw new Error(`memory-search failed: ${clip(firstText(reply.content))}`)
  const hits: MemoryHit[] = []
  for (const r of searchResults(reply)) {
    const file = field(r, 'file')
    if (typeof file !== 'string' || field(r, 'retired') === true) continue
    const from = field(r, 'store')
    if (store !== undefined && from !== store) continue
    const name = field(r, 'name')
    const description = field(r, 'description')
    const status = field(r, 'status')
    hits.push({
      file,
      name: typeof name === 'string' && name !== '' ? name : baseName(file),
      description: typeof description === 'string' ? description : '',
      status: Array.isArray(status)
        ? status.filter((s): s is string => typeof s === 'string')
        : typeof status === 'string'
          ? [status]
          : [],
    })
  }
  return hits
}

/**
 * The results list of a memory-search reply that is not an error.
 *
 * Claude Code 2.1.341's typings declare the tool's structured result as
 * `structuredContent`, so a results array there is read first. The replies
 * that engine actually hands back carry no `structuredContent`: the
 * structured result arrives as JSON in the first text block, as the replies
 * recorded in test/fixtures/recall/engine-replies.ts show.
 *
 * Throws, naming the shape it got, when the reply has neither.
 */
function searchResults(reply: SearchReply): unknown[] {
  const structured = field(reply.structuredContent, 'results')
  if (Array.isArray(structured)) return structured
  const text = firstText(reply.content)
  if (text === '') throw new Error('memory-search reply had no structuredContent results and no text')
  let parsed: unknown
  try {
    parsed = JSON.parse(text)
  } catch {
    throw new Error(`memory-search reply had no structuredContent results and its text was not JSON: ${clip(text)}`)
  }
  const results = field(parsed, 'results')
  if (!Array.isArray(results)) throw new Error(`memory-search reply text was JSON with no results list: ${clip(text)}`)
  return results
}

/**
 * One memory-search per term, one after another: scope all, confined to
 * `store`, retired pages hidden, five pages each, no context lines. No search
 * is sent once `signal` has aborted, so recall abandoned at its budget leaves
 * at most the search already sent running on the server. Rejects when any
 * call fails or `signal` aborts before the last search is sent.
 */
export async function recallQueries(
  store: string,
  terms: readonly string[],
  io: Pick<RecallIo, 'mcpCall'>,
  signal?: AbortSignal,
): Promise<TermHits[]> {
  const out: TermHits[] = []
  for (const term of terms) {
    if (signal?.aborted === true) throw new Error('recall stopped before its searches finished')
    const reply = await io.mcpCall({ query: term, scope: 'all', store, hide_retired: true, limit: SEARCH_LIMIT, context: 0 })
    out.push({ term, hits: parseSearch(reply, store) })
  }
  return out
}

/**
 * Pages over every term's results, best first. A page scores the sum over
 * terms of 1 / its 1-based rank in that term's results; ties go to the page
 * more terms found, then to the earlier path. A page whose path ends in
 * -PLAN.md, in that case, is left out.
 */
export function rankHits(termHits: readonly TermHits[]): RankedPage[] {
  const byFile = new Map<string, RankedPage>()
  for (const { hits } of termHits) {
    const counted = new Set<string>()
    hits.forEach((hit, i) => {
      if (counted.has(hit.file)) return
      counted.add(hit.file)
      const page = byFile.get(hit.file) ?? { ...hit, score: 0, terms: 0 }
      page.score += 1 / (i + 1)
      page.terms += 1
      byFile.set(hit.file, page)
    })
  }
  return [...byFile.values()]
    .filter(p => !PLAN_FILE.test(p.file))
    .sort((a, b) => b.score - a.score || b.terms - a.terms || compare(a.file, b.file))
}

/**
 * Headings of `repository`'s records that contain a term as a whole word,
 * ignoring case, best first: more terms matched, then the earlier file, then
 * the earlier line. The records, in this order, are each of these that
 * exists: docs/ARCHITECTURE.org, docs/architecture.org, ARCHITECTURE.org,
 * ARCHITECTURE.md, docs/CONSTELLATION.org, the planning directory's
 * ARCHITECTURE.md and DECISIONS.md, then every file of the planning
 * directory whose name holds `decision-record` and ends in .md, by name. A
 * heading is an org `* ` or markdown `# ` line outside a source block.
 */
export async function recordHeadings(
  repository: string,
  terms: readonly string[],
  io: Pick<RecallIo, 'read' | 'list'>,
): Promise<RecordHeading[]> {
  if (terms.length === 0) return []
  const listed = (await io.list(`${repository}/${PLANNING_DIR}`)) ?? []
  const decisionRecords = listed
    .filter(n => n.includes(DECISION_RECORD) && n.endsWith('.md'))
    .sort(compare)
    .map(n => `${PLANNING_DIR}/${n}`)
  const files = [...RECORD_FILES, ...decisionRecords].map(f => `${repository}/${f}`)
  const texts = await Promise.all(files.map(f => io.read(f)))
  const matchers = terms.map(wholeWord)
  const found: (RecordHeading & { order: number })[] = []
  const readTexts = new Set<string>()
  texts.forEach((text, order) => {
    // A file read twice under two spellings (a case-insensitive volume) counts once.
    if (text === null || readTexts.has(text)) return
    readTexts.add(text)
    const path = files[order] ?? ''
    for (const h of headingsOf(text)) {
      const score = matchers.filter(m => m.test(h.text)).length
      if (score > 0) found.push({ path, line: h.line, text: h.text, score, order })
    }
  })
  return found
    .sort((a, b) => b.score - a.score || a.order - b.order || a.line - b.line)
    .map(({ order: _order, ...heading }) => heading)
}

/**
 * At most three entries, memory pages first: up to two pages and one record
 * heading, and when one kind has fewer, the other fills the empty places in
 * its own rank order.
 */
export function selectEntries(pages: readonly RankedPage[], headings: readonly RecordHeading[]): RecallEntry[] {
  let nPages = Math.min(MAX_PAGES, pages.length)
  let nRecords = Math.min(MAX_RECORDS, headings.length)
  while (nPages + nRecords < MAX_ENTRIES && (nPages < pages.length || nRecords < headings.length)) {
    if (nPages < pages.length) nPages++
    else nRecords++
  }
  return [
    ...pages.slice(0, nPages).map((page): RecallEntry => ({ kind: 'page', page })),
    ...headings.slice(0, nRecords).map((heading): RecallEntry => ({ kind: 'record', heading })),
  ]
}

/**
 * The block appended to a brief, or null when no entry fits. It holds at
 * most 2,000 bytes: descriptions are cut to fit, a path never is, and an
 * entry whose path cannot fit is left out from the last. An entry whose path
 * ends in -PLAN.md, in that case, is left out, and clean drops the .md from
 * that name, in that case, in any text, so the block can never change how the
 * mod routes the spawn.
 */
export function recallBlock(repository: string, entries: readonly RecallEntry[]): string | null {
  return fitBlock(repository, entries)?.text ?? null
}

type BlockItem = { entry: RecallEntry; head: string; description: string; tail: string }

function fitBlock(repository: string, entries: readonly RecallEntry[]): { text: string; kept: RecallEntry[] } | null {
  const items: BlockItem[] = []
  for (const entry of entries) {
    if (entry.kind === 'page') {
      const p = entry.page
      if (PLAN_FILE.test(p.file)) continue
      const status = clean(p.status.join(', '), NAME_LIMIT)
      items.push({
        entry,
        head: `- ${clean(p.name, NAME_LIMIT)}${status === '' ? '' : ` [${status}]`}`,
        description: clean(p.description, Number.MAX_SAFE_INTEGER),
        tail: ` (${p.file})`,
      })
    } else {
      const h = entry.heading
      if (PLAN_FILE.test(h.path)) continue
      items.push({ entry, head: `- ${clean(h.text, HEADING_LIMIT)}`, description: '', tail: ` (${h.path}:${h.line})` })
    }
  }
  const opening = `<recall repository="${repository.replace(/["\r\n]/g, '')}">`
  const closing = '</recall>'
  for (let n = items.length; n > 0; n--) {
    const kept = items.slice(0, n)
    const fixed = byteLength([opening, ...INTRO, ...kept.map(i => `${i.head}${i.tail}`), closing].join('\n'))
    if (fixed > BLOCK_LIMIT_BYTES) continue
    const descriptions = allot(
      kept.map(i => i.description),
      BLOCK_LIMIT_BYTES - fixed,
    )
    const lines = kept.map((i, k) => {
      const d = descriptions[k] ?? ''
      return d === '' ? `${i.head}${i.tail}` : `${i.head}: ${d}${i.tail}`
    })
    return { text: [opening, ...INTRO, ...lines, closing].join('\n'), kept: kept.map(i => i.entry) }
  }
  return null
}

/**
 * The descriptions cut to share `room` bytes, each taking 2 more for its
 * `: `. The shortest are placed whole first; a description too long for its
 * share is cut and ends in `...`, and one with no room for a word is dropped.
 */
function allot(descriptions: readonly string[], room: number): string[] {
  const out = descriptions.map(() => '')
  const order = descriptions
    .map((d, i) => ({ i, size: byteLength(d) }))
    .filter(d => d.size > 0)
    .sort((a, b) => a.size - b.size)
  let left = room
  order.forEach(({ i, size }, k) => {
    const share = Math.floor(left / (order.length - k))
    if (size + 2 <= share) {
      out[i] = descriptions[i] ?? ''
      left -= size + 2
      return
    }
    const cut = cutBytes(descriptions[i] ?? '', share - 2)
    if (cut !== '') {
      out[i] = cut
      left -= byteLength(cut) + 2
    }
  })
  return out
}

/**
 * The lines of an agent definition's standards section: from its
 * `## Work-product standards` heading to the line before the next `## `
 * heading or the end, trailing blank lines left out. Null when the
 * definition has no such section.
 */
export function standardsSection(definition: string): string | null {
  const lines = definition.split(/\r?\n/)
  const start = lines.findIndex(l => l.trimEnd() === STANDARDS_HEADING)
  if (start < 0) return null
  let end = lines.findIndex((l, i) => i > start && l.startsWith('## '))
  if (end < 0) end = lines.length
  const section = lines.slice(start, end)
  while (section.length > 1 && (section.at(-1) ?? '').trim() === '') section.pop()
  return section.join('\n')
}

/** Whether an agent definition carries the standards section. */
export function hasStandards(definition: string): boolean {
  return standardsSection(definition) !== null
}

/**
 * Recall for one brief: its locus, the searches of its repository's memory
 * store, and the headings of its records, as the block to append. A brief
 * with no term searches nothing (`no-locus`); a failed search appends
 * nothing (`error`). The searches and the record reads run together, and no
 * search is sent once `signal` has aborted (recallQueries).
 */
export async function recall(
  prompt: string,
  spawnCwd: string | undefined,
  sessionRoot: string | undefined,
  io: RecallIo,
  signal?: AbortSignal,
): Promise<RecallResult> {
  const started = await io.now()
  const locus = await locusOf(prompt, spawnCwd, sessionRoot, io)
  const result = async (outcome: RecallOutcome, rest: Partial<RecallResult> = {}): Promise<RecallResult> => ({
    outcome,
    repository: locus.repository,
    store: locus.store,
    terms: locus.terms,
    pages: [],
    records: [],
    block: null,
    ...rest,
    ms: Math.max(0, (await io.now()) - started),
  })
  if (locus.repository === null || locus.store === null || locus.terms.length === 0) return result('no-locus')
  let termHits: TermHits[]
  let headings: RecordHeading[]
  try {
    ;[termHits, headings] = await Promise.all([
      recallQueries(locus.store, locus.terms, io, signal),
      recordHeadings(locus.repository, locus.terms, io),
    ])
  } catch (err) {
    return result('error', { reason: clip(err instanceof Error ? err.message : String(err)) })
  }
  const fitted = fitBlock(locus.repository, selectEntries(rankHits(termHits), headings))
  if (fitted === null) return result('no-hits')
  return result('injected', {
    block: fitted.text,
    pages: fitted.kept.flatMap(e => (e.kind === 'page' ? [e.page.file] : [])),
    records: fitted.kept.flatMap(e => (e.kind === 'record' ? [`${e.heading.path}:${e.heading.line}`] : [])),
  })
}

/** Headings of an org or markdown text with their 1-based line, source blocks skipped. */
function headingsOf(text: string): { line: number; text: string }[] {
  const out: { line: number; text: string }[] = []
  let fenced = false
  let inBlock = false
  text.split(/\r?\n/).forEach((raw, i) => {
    if (/^\s*(?:```|~~~)/.test(raw)) {
      fenced = !fenced
      return
    }
    if (/^\s*#\+begin_/i.test(raw)) inBlock = true
    else if (/^\s*#\+end_/i.test(raw)) inBlock = false
    if (fenced || inBlock) return
    const m = /^(?:\*+|#+)[ \t]+(.+?)[ \t]*$/.exec(raw)
    const heading = m?.[1]?.replace(/[ \t]+:[\w@#%:]+:$/, '')
    if (heading !== undefined && heading !== '') out.push({ line: i + 1, text: heading })
  })
  return out
}

/** A pattern matching `term` as a whole word, ignoring case; spaces match any whitespace. */
function wholeWord(term: string): RegExp {
  const words = term
    .trim()
    .split(/\s+/)
    .map(w => w.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))
    .join('\\s+')
  return new RegExp(`(?<![A-Za-z0-9])${words}(?![A-Za-z0-9])`, 'i')
}

/** Distinct absolute paths of `prompt` in order of first appearance, punctuation and line numbers removed. */
function absolutePaths(prompt: string): string[] {
  const seen = new Set<string>()
  for (const m of prompt.matchAll(ABSOLUTE_PATH)) {
    const path = cleanToken(m[0])
    if (path !== null && path.startsWith('/')) seen.add(path)
  }
  return [...seen]
}

/** A token without surrounding emphasis, trailing punctuation or a `:line` suffix; null when empty or a glob. */
function cleanToken(raw: string): string | null {
  const token = raw
    .replace(/^[*_#>@]+/, '')
    .replace(/[*_.:!?]+$/, '')
    .replace(/:\d+(?::\d+)?$/, '')
    .replace(/[.:!?]+$/, '')
  return token === '' || /[*?$]/.test(token) ? null : token
}

/** Whether `path` lies under the configuration directory or `~/.cache`. */
function outsideWork(path: string, io: Pick<RecallIo, 'configDir' | 'homeDir'>): boolean {
  return under(path, io.configDir) || (io.homeDir !== '' && under(path, `${io.homeDir}/.cache`))
}

function under(path: string, dir: string): boolean {
  return dir !== '' && (path === dir || path.startsWith(`${dir.replace(/\/+$/, '')}/`))
}

/** `rel` resolved against the absolute directory `base`, with `.` and `..` worked out. */
function resolveAgainst(base: string, rel: string): string {
  const out: string[] = []
  for (const segment of (rel.startsWith('/') ? rel : `${base}/${rel}`).split('/')) {
    if (segment === '' || segment === '.') continue
    if (segment === '..') out.pop()
    else out.push(segment)
  }
  return `/${out.join('/')}`
}

function parentOf(path: string): string | null {
  if (path === '/') return null
  const i = path.lastIndexOf('/')
  return i <= 0 ? '/' : path.slice(0, i)
}

function baseName(path: string): string {
  return path.replace(/\/+$/, '').split('/').at(-1) ?? ''
}

/** Text for the block: one line, no recall tag, no -PLAN.md name, at most `limit` characters. */
function clean(text: string, limit: number): string {
  const one = text
    .replace(/\s+/g, ' ')
    .replace(/<\/?recall\b/gi, '')
    .replace(PLAN_NAME, '-PLAN')
    .trim()
  const chars = Array.from(one)
  return chars.length > limit ? `${chars.slice(0, limit).join('').trimEnd()}${ELLIPSIS}` : one
}

/** `text` cut to at most `max` bytes, ending in `...` when cut; empty when no word fits. */
function cutBytes(text: string, max: number): string {
  if (byteLength(text) <= max) return text
  let size = byteLength(ELLIPSIS)
  let out = ''
  for (const ch of text) {
    const n = byteLength(ch)
    if (size + n > max) break
    out += ch
    size += n
  }
  out = out.trimEnd()
  return out === '' ? '' : `${out}${ELLIPSIS}`
}

function byteLength(text: string): number {
  return ENCODER.encode(text).length
}

function compare(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0
}

/** A failure reason on one line: each run of whitespace as one space, at most REASON_LIMIT characters. */
function clip(text: string): string {
  const line = text.replace(/\s+/g, ' ').trim()
  return line.length > REASON_LIMIT ? line.slice(0, REASON_LIMIT) : line
}

/** The text of the first text block, or '' when there is none. */
function firstText(content: unknown): string {
  if (!Array.isArray(content)) return ''
  const text = field(
    content.find(block => field(block, 'type') === 'text'),
    'text',
  )
  return typeof text === 'string' ? text : ''
}

function field(value: unknown, key: string): unknown {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
    ? (value as Record<string, unknown>)[key]
    : undefined
}
