// Hooks: route each subagent spawn through decide(), log the outcome, and
// answer /subagent-routing with what this session's spawns came to.
//
// Log: <config>/logs/subagent-routing/<session>.jsonl, one JSON line per spawn
// and one `loaded` line per session start; a log near its size limit is moved
// aside to <session>.jsonl.<n>, where .1 is the oldest. When SUBAGENT_ROUTING_CAPTURE names
// a directory, each spawn's input, io tape and decision are also written there
// as <tool_use_id>.json for replay.
//
// The spawn hook denies only a spawn decide() refuses: a gsd-executor spawn
// the rules cannot place, in a project whose config sets
// planning.agents.specialized true. A refused spawn stays refused when the
// hook fails afterwards. Any other spawn the rules cannot place, and one whose
// hook fails before a refusal, proceeds exactly as requested. A spawn is passed
// on as another agent type only when the engine last offered that type in
// this session and no Agent permission rule names it: the engine checks a
// retyped spawn after the agent.spawn chain has handed it over, and a refusal
// there cannot be recovered inside the chain. A changed spawn a hook beneath
// refuses runs once more as requested (action `fallback`); when that is
// refused too, no agent starts (action `refused`). The log line says why, and
// the first such spawn of each kind in a session raises a toast.
//
// The Agent tool hook raises one agent type's effort on its Agent call to a
// floor before the spawn (callEffort), and matches no other Agent call; the
// spawn's log line records the effort it set.
//
// With DSMR_RECALL=1 in the session's environment, a spawn the mod passes on
// as an agent type recall serves gets, appended to its prompt, the design
// decisions on record for the area its brief names (recall.ts). Recall runs
// after the routing decision, on the prompt as requested, so it cannot change
// the decision; it is given RECALL_BUDGET_MS, and a search that fails, hangs,
// or cannot reach dsmr-mcp appends no recall block, though a GSD executor or
// planner still gets the standards section. Every spawn line
// records what recall did. `/subagent-routing recall <file>` prints the block
// for the brief in a file.
//
// Behind the same gate, the main loop's first bus-publish of a dispatch (a
// message to one recipient with a `Locus:` line) whose locus has records is
// refused once with those records; a publish to the same recipient on the
// same bus with the same Locus line, revised or not, within HOLD_WINDOW_MS,
// goes out, and the release clears the hold. Every
// other publish, and any publish whose recall fails or runs out of time,
// goes out on the first call. Each gated publish writes one `hold` line.
//
// In every session, a subagent's queued foreground Bash call is refused when
// it reaches its turn QUEUED_WAIT_LIMIT_MS or more after its message ended
// (queued-wait.ts), so the agent's next request still finds its prompt cache.
// From CACHE_LIFE_MS on the cache is gone, and the call runs. The main loop,
// the first call of a message, a run_in_background call, and a call whose age
// cannot be told are never refused. Each refusal writes one `queued-wait` line.

import type { AgentSpawnInput, AgentSpawnResult, EngineInterface, HookFailure, Register } from 'claude-code'
import {
  RECALL_BUDGET_MS,
  RECALL_TYPES,
  STANDARDS_SOURCE,
  STANDARDS_TYPES,
  hasStandards,
  isDispatch,
  locusLine,
  recall,
  standardsSection,
  type RecallIo,
  type RecallOutcome,
  type RecallResult,
} from './recall'
import { queuedWait, queuedWaitRefusal, type Message, type QueuedWait } from './queued-wait'
import { callEffort, decide, definitionEffort, ioDirs, permissionRuleAgainst, type Action, type Decision, type Effort, type RouteIo } from './route'

const VERSION = '0.7.1'
/** The MCP server and verb recall searches memory with. */
const MEMORY_SERVER = 'dsmr-mcp'
const MEMORY_TOOL = 'memory-search'
const LOG_DIR = 'logs/subagent-routing'
const SAFE_NAME = /^[A-Za-z0-9_-]+$/
const ERROR_TEXT_LIMIT = 200
/**
 * A log this many characters long is moved aside before the next line. At
 * most 3 bytes a character, it stays under the 4 MiB limit of a read or write.
 */
const LOG_ROTATE_CHARS = 1024 * 1024
/** Highest numbered segment a log is moved aside to. */
const LOG_SEGMENTS = 99
/** Actions that raise a toast, once per session each. */
const LOUD: ReadonlySet<string> = new Set(['cannot-decide', 'fallback', 'refused', 'error'])
const COUNTED = ['rewrote', 'cleared-model', 'unchanged', 'cannot-decide', 'fallback', 'refused', 'error'] as const
/** When this module was registered; the status line falls back to it. */
const MODULE_LOADED_AT = new Date().toISOString()

/**
 * - `fallback`: the changed spawn was refused, and it ran as requested.
 * - `refused` (from Action): no agent started; decide() refused the spawn, or
 *   the changed spawn and the spawn as requested were both refused.
 */
type LogAction = Action | 'fallback' | 'error'
/** Opening of the Agent tool error for a spawn decide() refuses. */
const REFUSAL = 'subagent-routing refused this gsd-executor spawn: '
type Agent = { type: string; model: string | null }

/** One engine call the decision depended on, with what it answered. */
export type TapeEntry = {
  op:
    | 'env.get'
    | 'session.cwd'
    | 'session.root'
    | 'session.id'
    | 'fs.read'
    | 'fs.exists'
    | 'agent.offered'
    | 'settings.permissions'
  arg: string
  result: string | boolean | null
}

/** One line of the spawn log. */
export type SpawnLogLine = {
  ts: string
  session: string
  toolUseId: string
  parentAgentId: string | null
  shape: string
  plan: string | null
  requested: Agent
  set: Agent
  resolvedModel: string | null
  agentId: string | null
  action: LogAction
  reason: string
  /** Effort the mod set on the spawn's Agent call; null when it set none. */
  effort: Effort | null
  /** What recall did for the spawn. */
  recall: RecallLog
  version: string
  error?: { name: string; message: string }
}

/** What recall did for one spawn, as its log line records it. */
export type RecallLog = {
  outcome: RecallOutcome
  repository: string | null
  store: string | null
  terms: string[]
  /** Paths of the memory pages appended. */
  pages: string[]
  /** `path:line` of each record heading appended. */
  records: string[]
  ms: number
  /** Why recall failed, on an `error` outcome; absent otherwise. */
  reason?: string
  /** What the standards copy did. */
  standards: StandardsOutcome
}

/**
 * - `injected`: the standards section was appended.
 * - `present`: the definition the spawn runs as already carries it.
 * - `absent`: the lisp-developer definition has no section to copy.
 * - `not-applicable`: neither gsd-executor nor gsd-planner, or no agent starts.
 * - `off`: DSMR_RECALL is not 1 in this session.
 * - `error`: the definitions could not be read; nothing appended.
 */
export type StandardsOutcome = 'injected' | 'present' | 'absent' | 'not-applicable' | 'off' | 'error'

/** What the standards copy appends to one spawn: the section, or null. */
type Standards = { outcome: StandardsOutcome; text: string | null }

/** A recall result that appends nothing, for an outcome decided before any search. */
function noRecall(outcome: RecallOutcome, ms = 0): RecallResult {
  return { outcome, repository: null, store: null, terms: [], pages: [], records: [], ms, block: null }
}

function recallLogOf(r: RecallResult, standards: StandardsOutcome): RecallLog {
  return {
    outcome: r.outcome,
    repository: r.repository,
    store: r.store,
    terms: r.terms,
    pages: r.pages,
    records: r.records,
    ms: r.ms,
    ...(r.reason === undefined ? {} : { reason: r.reason }),
    standards,
  }
}

// What recall did for each in-flight spawn, for the failure handler.
const recalls = new Map<string, RecallLog>()

/** The log's recall entry for spawn `toolUseId`: what recall did, or `error` when the hook failed before recording it. */
function recallSoFar(toolUseId: string): RecallLog {
  return (
    recalls.get(toolUseId) ??
    recallLogOf({ ...noRecall('error'), reason: 'the routing hook failed before it recorded what recall did' }, 'error')
  )
}

/**
 * The standards copy for a spawn that runs as agent type `type`. A
 * definition that carries the section, the project's
 * `.claude/agents/<type>.md` when readable, else `<configDir>/agents/<type>.md`,
 * gets none; so does any type outside STANDARDS_TYPES. Otherwise the section
 * is read from `<configDir>/agents/lisp-developer.md`. Reads only, and never
 * rejects: a failed read appends nothing.
 */
async function standardsFor(
  type: string,
  io: Pick<RouteIo, 'read' | 'configDir' | 'projectDir'>,
): Promise<Standards> {
  try {
    let definition: string | null = null
    for (const path of [`${io.projectDir}/.claude/agents/${type}.md`, `${io.configDir}/agents/${type}.md`]) {
      definition = await io.read(path)
      if (definition !== null) break
    }
    if (definition !== null && hasStandards(definition)) return { outcome: 'present', text: null }
    if (!STANDARDS_TYPES.has(type)) return { outcome: 'not-applicable', text: null }
    const source = await io.read(`${io.configDir}/agents/${STANDARDS_SOURCE}.md`)
    const section = source === null ? null : standardsSection(source)
    return section === null ? { outcome: 'absent', text: null } : { outcome: 'injected', text: section }
  } catch {
    return { outcome: 'error', text: null }
  }
}

/** Recall's file access and search through the engine. */
function recallIo($: EngineInterface, configDir: string, homeDir: string): RecallIo {
  return {
    configDir,
    homeDir,
    read: path =>
      $.fs.read(path).then(
        t => (typeof t === 'string' ? t : null),
        () => null,
      ),
    exists: path => $.fs.exists(path).catch(() => false),
    list: path =>
      $.fs.list(path).then(
        entries => entries.map(entry => entry.name),
        () => null,
      ),
    mcpCall: args => $.mcp.call(MEMORY_SERVER, MEMORY_TOOL, args),
    now: async () => Date.now(),
  }
}

/**
 * Recall for `prompt`, or `timeout` once RECALL_BUDGET_MS pass first, or
 * `error` at once when the timer cannot start. The timer stops either way;
 * once the race is settled recall sends no further search, and one already
 * sent is left to settle unread. Never rejects.
 */
async function recallWithin(
  $: EngineInterface,
  prompt: string,
  spawnCwd: string | undefined,
  sessionRoot: string | undefined,
  io: RecallIo,
): Promise<RecallResult> {
  const started = Date.now()
  // Aborted when the race settles: it stops the timer, and stops recall
  // sending searches nobody will read.
  const stop = new AbortController()
  const work = recall(prompt, spawnCwd, sessionRoot, io, stop.signal).catch(
    (err): RecallResult => ({ ...noRecall('error', Date.now() - started), reason: reasonOf(messageOf(err)) }),
  )
  const timer = $.clock.sleep(RECALL_BUDGET_MS, { signal: stop.signal }).then(
    () => noRecall('timeout', Date.now() - started),
    (err): RecallResult | Promise<RecallResult> =>
      // Aborted because the work settled first: the work's result stands.
      // Otherwise the timer could not start, and nothing would bound recall,
      // so recall fails at once and the spawn or publish goes on without it.
      stop.signal.aborted
        ? new Promise<RecallResult>(() => undefined)
        : {
            ...noRecall('error', Date.now() - started),
            reason: reasonOf(`recall budget timer did not start: ${messageOf(err)}`),
          },
  )
  try {
    return await Promise.race([work, timer])
  } finally {
    stop.abort()
  }
}

// $.fs has no append: every log write is a read and a whole-file write,
// serialized through this chain so concurrent spawns do not drop lines.
let logChain: Promise<void> = Promise.resolve()

/**
 * Matcher of the Agent tool.call hook: Agent calls for the agent types
 * callEffortTypes() names, and no others. Claude Code cannot move a call to
 * the background while a hook that may match it is registered. A literal kept
 * inside the module: `claude plugin validate` reads neither a computed nor an
 * exported matcher. call-effort.test.ts pins it to CALL_EFFORT.
 */
const AGENT_CALL_MATCHER = { tool: 'Agent', subagent_type: ['gsd-plan-checker'] } as const

/**
 * The `effort` of the definition of agent type `type`, or null when it cannot
 * be read. Never rejects.
 */
async function definitionEffortOf($: EngineInterface, type: string): Promise<string | null> {
  try {
    const { config, home } = await configDirOf($, [])
    const dirs = ioDirs(config, home, await $.session.root())
    return await definitionEffort(type, tapedIo($, dirs, []))
  } catch {
    return null
  }
}

// Effort set on each in-flight Agent call, keyed by tool_use_id. The Agent
// tool raises agent.spawn on the same tool_use_id inside the call's next.
const callEfforts = new Map<string, Effort>()

/** Effort set on the Agent call `toolUseId`, or null. */
function effortOf(toolUseId: string): Effort | null {
  return callEfforts.get(toolUseId) ?? null
}

/** `reason` with the effort clause appended when `effort` is set. */
function withEffort(reason: string, effort: Effort | null): string {
  return effort === null ? reason : `${reason}; the Agent call was set to effort ${effort}`
}

// What each in-flight spawn was passed down as, for the failure handler.
const passedDown = new Map<string, Agent>()

// Each in-flight spawn decide() refused, for the failure handler: the deny,
// the decision, and whether its log line was written.
const refusals = new Map<string, { deny: string; decision: Decision; logged: boolean }>()

// Toasts already raised, keyed by session and kind, so a log that cannot be
// read or written does not repeat them.
const toasted = new Set<string>()

// What the agent.offer chain beneath answered for each agent type, keyed by
// session and type. The engine offers every type a call can dispatch just
// before that call's agent.spawn chain runs.
const offered = new Map<string, boolean>()

function offerKey(session: string, type: string): string {
  return `${session}\t${type}`
}

/**
 * Why a spawn requested as `e.subagentType` must not be passed on as
 * `target`, or undefined when it may: `target` was last offered in this
 * session and no Agent permission rule names it. A fact that cannot be read
 * refuses the rewrite. Never rejects.
 */
async function rewriteBlocker(
  $: EngineInterface,
  e: { subagentType: string; parentAgentId?: string },
  target: string,
  tape: TapeEntry[],
): Promise<string | undefined> {
  if (e.parentAgentId !== undefined) {
    return `the spawn comes from agent ${e.parentAgentId}, whose dispatchable agent types are not known`
  }
  try {
    const isOffered = offered.get(offerKey(await $.session.id(), target))
    tape.push({ op: 'agent.offered', arg: target, result: isOffered ?? null })
    if (isOffered === undefined) return `${target} has not been offered in this session`
    if (!isOffered) return `${target} is not offered in this session`
    const permissions = await $.settings.read({ key: 'permissions' })
    tape.push({ op: 'settings.permissions', arg: '', result: JSON.stringify(permissions ?? null) })
    return permissionRuleAgainst(permissions, target, e.subagentType) ?? undefined
  } catch (err) {
    return `the offered agent types or the permission rules could not be read (${messageOf(err)})`
  }
}

/**
 * The log's text before the append, null when it could not be read, and the
 * reason the line was not written, when it was not.
 */
type Appended = { before: string | null; failure?: string }

function messageOf(err: unknown): string {
  return clip(err instanceof Error ? err.message : String(err))
}

/** Why recall failed, for a log line or the recall subcommand: one line, each run of whitespace as one space, clipped. */
function reasonOf(text: string): string {
  return clip(text.replace(/\s+/g, ' ').trim())
}

/** The first numbered segment beside `path` that does not exist yet. */
async function freeSegment($: EngineInterface, path: string): Promise<string> {
  for (let n = 1; n <= LOG_SEGMENTS; n++) {
    if (!(await $.fs.exists(`${path}.${n}`))) return `${path}.${n}`
  }
  throw new Error(`${LOG_SEGMENTS} moved-aside segments already exist`)
}

/**
 * Appends `record` to `path`. A log that exists is never written unless it
 * was read whole first; one that would pass LOG_ROTATE_CHARS is moved aside
 * to a free numbered segment and the line starts a fresh log.
 */
function appendLine($: EngineInterface, path: string, record: unknown): Promise<Appended> {
  const step = logChain.then(async (): Promise<Appended> => {
    const line = `${JSON.stringify(record)}\n`
    let before: string
    try {
      const exists = await $.fs.exists(path)
      const text = exists ? await $.fs.read(path) : ''
      if (typeof text !== 'string') throw new Error('the log read as bytes')
      before = text
    } catch (err) {
      return { before: null, failure: `cannot read ${path}: ${messageOf(err)}` }
    }
    try {
      if (before.length + line.length > LOG_ROTATE_CHARS) {
        await $.fs.write(await freeSegment($, path), before)
        await $.fs.write(path, line)
      } else {
        await $.fs.write(path, `${before}${line}`)
      }
    } catch (err) {
      return { before, failure: `cannot write ${path}: ${messageOf(err)}` }
    }
    return { before }
  })
  logChain = step.then(
    () => undefined,
    () => undefined,
  )
  return step.catch(err => ({ before: null, failure: messageOf(err) }))
}

/** Raises `text` as a toast unless `key` already raised one. */
function toastOnce($: EngineInterface, key: string, text: string): void {
  if (toasted.has(key)) return
  toasted.add(key)
  try {
    $.ui.toast(text)
  } catch {
    // A surface with no toast still has the log line.
  }
}

function logLines(text: string): Record<string, unknown>[] {
  const lines: Record<string, unknown>[] = []
  for (const line of text.split('\n')) {
    if (line.trim() === '') continue
    try {
      const v: unknown = JSON.parse(line)
      if (typeof v === 'object' && v !== null) lines.push(v as Record<string, unknown>)
    } catch {
      // A torn or foreign line is not counted.
    }
  }
  return lines
}

function logPath(configDir: string, session: string): string {
  return `${configDir}/${LOG_DIR}/${session}.jsonl`
}

function clip(text: string): string {
  return text.length > ERROR_TEXT_LIMIT ? text.slice(0, ERROR_TEXT_LIMIT) : text
}

async function configDirOf($: EngineInterface, tape: TapeEntry[]): Promise<{ config?: string; home?: string }> {
  const config = await $.env.get('CLAUDE_CONFIG_DIR')
  tape.push({ op: 'env.get', arg: 'CLAUDE_CONFIG_DIR', result: config ?? null })
  const home = await $.env.get('HOME')
  tape.push({ op: 'env.get', arg: 'HOME', result: home ?? null })
  return { config, home }
}

function tapedIo($: EngineInterface, dirs: Pick<RouteIo, 'configDir' | 'projectDir' | 'homeDir'>, tape: TapeEntry[]): RouteIo {
  return {
    ...dirs,
    read: async path => {
      const text = await $.fs.read(path).then(
        t => (typeof t === 'string' ? t : null),
        () => null,
      )
      tape.push({ op: 'fs.read', arg: path, result: text })
      return text
    },
    exists: async path => {
      const found = await $.fs.exists(path).catch(() => false)
      tape.push({ op: 'fs.exists', arg: path, result: found })
      return found
    },
  }
}

/**
 * Writes `line` to the session's log. Raises a toast, once per session each,
 * when the line could not be written, and when its action is loud and no
 * earlier line or toast of the session had that action. `refusedHere` marks a
 * spawn decide() refused, which no hook beneath saw.
 */
async function record($: EngineInterface, configDir: string, line: SpawnLogLine, refusedHere = false): Promise<void> {
  if (!SAFE_NAME.test(line.session)) return
  const path = logPath(configDir, line.session)
  const appended = await appendLine($, path, line)
  if (appended.failure !== undefined) {
    toastOnce(
      $,
      `${line.session}\tlog`,
      `subagent-routing could not write its log, so spawns go unrecorded: ${appended.failure}`,
    )
  }
  if (!LOUD.has(line.action)) return
  const key = `${line.session}\t${line.action}`
  if (appended.before !== null && logLines(appended.before).some(l => l.action === line.action)) {
    toasted.add(key)
    return
  }
  const asRequested = line.set.type === line.requested.type && line.set.model === line.requested.model
  const what =
    line.action === 'fallback'
      ? 'ran a spawn as requested after its change was refused'
      : refusedHere
        ? 'refused a gsd-executor spawn it could not place'
        : line.action === 'refused'
        ? 'started no agent: a changed spawn and the spawn as requested were both refused'
        : asRequested
        ? 'left a spawn as requested'
        : `passed a spawn on as ${line.set.type}, then failed`
  toastOnce($, key, `subagent-routing ${what}: ${line.reason}. Log: ${path}`)
}

/** The status line for /subagent-routing, counted from the session's log text. */
export function statusText(path: string, text: string): string {
  const lines = logLines(text)
  const loaded = lines.filter(l => l.event === 'loaded').at(-1)?.ts
  // A hold line carries a toolUseId and an event; a spawn line has no event.
  const spawns = lines.filter(l => typeof l.toolUseId === 'string' && l.event === undefined)
  const count = (action: string): number => spawns.filter(l => l.action === action).length
  const [rewrote, cleared, unchanged, undecided, fellBack, refusedBoth, failed] = COUNTED.map(count)
  return (
    `subagent-routing ${VERSION} loaded ${typeof loaded === 'string' ? loaded : MODULE_LOADED_AT}; log ${path}; ` +
    `this session: ${spawns.length} spawns, ${rewrote} rewrote, ${cleared} cleared-model, ` +
    `${unchanged} unchanged, ${undecided} cannot-decide, ${fellBack} fallback, ${refusedBoth} refused, ${failed} error`
  )
}

/**
 * Writes the refused line for a spawn whose hook failed after decide() refused
 * it, with the failure attached. Never rejects.
 */
async function recordFailedRefusal(
  $: EngineInterface,
  e: AgentSpawnInput,
  decision: Decision,
  failure: HookFailure,
): Promise<void> {
  try {
    const { config, home } = await configDirOf($, [])
    const { configDir } = ioDirs(config, home, e.cwd ?? (await $.session.cwd()))
    const name = failure.kind
    const message = clip(failure.message ?? '')
    const requested = { type: e.subagentType, model: e.model ?? null }
    await record(
      $,
      configDir,
      {
        ts: new Date().toISOString(),
        session: await $.session.id(),
        toolUseId: e.tool_use_id,
        parentAgentId: e.parentAgentId ?? null,
        shape: decision.shape,
        plan: decision.planPath,
        requested,
        set: requested,
        resolvedModel: null,
        agentId: null,
        action: 'refused',
        reason: withEffort(
          `${decision.reason}; the routing hook then failed (${name}${message === '' ? '' : `: ${message}`})`,
          effortOf(e.tool_use_id),
        ),
        effort: effortOf(e.tool_use_id),
        recall: recallSoFar(e.tool_use_id),
        version: VERSION,
        error: { name, message },
      },
      true,
    )
  } catch {
    // The refusal stands whether or not the line was written.
  }
}

/**
 * What `/subagent-routing recall <file>` prints: recall run on the brief in
 * `file` against the session root, as a spawn of an agent type recall serves
 * would get it, whether or not DSMR_RECALL is set. It changes no spawn.
 */
async function recallCommand($: EngineInterface, file: string, io: RecallIo): Promise<string> {
  if (!file.startsWith('/')) return 'subagent-routing recall: name the absolute path of a text file that holds a brief'
  const brief = await $.fs.read(file).then(
    t => (typeof t === 'string' ? t : null),
    () => null,
  )
  if (brief === null) return `subagent-routing recall: cannot read ${file} as text`
  const sessionRoot = await $.session.root().catch(() => undefined)
  const r = await recallWithin($, brief, undefined, sessionRoot, io)
  const head =
    `subagent-routing recall ${file}: ${r.outcome}; repository ${r.repository ?? 'none'}; ` +
    `store ${r.store ?? 'none'}; terms ${r.terms.length === 0 ? 'none' : r.terms.join(', ')}; ${r.ms} ms` +
    (r.reason === undefined ? '' : `; ${r.reason}`)
  return r.block === null ? head : `${head}\n${r.block}`
}

/** How long a held dispatch waits for its re-publish; after that the same message is held anew. */
const HOLD_WINDOW_MS = 15 * 60 * 1000

/**
 * - `held`: the publish was refused once, with the records on its locus.
 * - `released`: the re-publish of a held dispatch; it went out.
 * - `passed`: a dispatch whose locus has no terms or no hits; it went out.
 * - `not-dispatch`: no recipient, or no `Locus:` line; it went out, unsearched.
 * - `error`: recall or the hook failed; it went out.
 * - `timeout`: recall ran past its budget; it went out.
 */
export type HoldOutcome = 'held' | 'released' | 'passed' | 'not-dispatch' | 'error' | 'timeout'

/** One line of the log for a gated bus-publish. It never carries the message. */
export type HoldLogLine = {
  ts: string
  session: string
  toolUseId: string
  event: 'hold'
  outcome: HoldOutcome
  /** The recipient; empty for a broadcast. */
  to: string
  repository: string | null
  terms: string[]
  /** Paths of the memory pages shown. */
  pages: string[]
  /** `path:line` of each record heading shown. */
  records: string[]
  ms: number
  /** Why recall failed, on an `error` outcome; absent otherwise. */
  reason?: string
  version: string
}

// Each dispatch held and not yet re-published, keyed by holdKey, with the
// time it was held.
const holds = new Map<string, number>()

/**
 * The key one hold covers: the bus, the recipient, and the Locus line, so a
 * dispatch revised after its hold, with the same Locus line, is released.
 *
 * - bus: `bus` when named, else `ownBus` (DSMR_BUS_SELECTOR), else empty for
 *   the host's unnamed bus; naming the session's own bus is leaving it out.
 * - recipient: the bare name of a bare name, `NAME@NAMESPACE`, or
 *   `NAMESPACE/NAME`, spaces trimmed.
 * - Locus line: its comma-separated items without surrounding quotes,
 *   backticks, asterisks or a trailing full stop, runs of whitespace as one
 *   space, in lower case.
 */
function holdKey(bus: unknown, ownBus: string | undefined, to: string, message: string): string {
  const named = typeof bus === 'string' && bus.trim() !== '' ? bus.trim() : (ownBus ?? '').trim()
  const address = to.trim()
  const recipient = address.includes('/')
    ? (address.split('/').at(-1) ?? '')
    : address.includes('@')
      ? address.slice(0, address.indexOf('@'))
      : address
  const locus = (locusLine(message) ?? '')
    .split(',')
    .map(item =>
      item
        .replace(/^[\s`'"*]+|[\s`'"*.]+$/g, '')
        .replace(/\s+/g, ' ')
        .toLowerCase(),
    )
    .filter(item => item !== '')
    .join(',')
  return `${named}\u0000${recipient.trim()}\u0000${locus}`
}

/** What the hold does with one gated publish, and the deny text when it holds it. */
type HoldVerdict = { outcome: HoldOutcome; recalled: RecallResult; deny?: string }

/**
 * The verdict on one main-loop bus-publish with the gate on. Holds only a
 * dispatch whose locus has hits and that was not held in the last
 * HOLD_WINDOW_MS; never rejects, and any failure lets the publish out.
 */
async function holdVerdict($: EngineInterface, bus: unknown, to: unknown, message: unknown): Promise<HoldVerdict> {
  if (!isDispatch(to, message) || typeof to !== 'string' || typeof message !== 'string') {
    return { outcome: 'not-dispatch', recalled: noRecall('off') }
  }
  try {
    const now = await $.clock.now().catch(() => Date.now())
    for (const [k, at] of holds) if (now - at > HOLD_WINDOW_MS) holds.delete(k)
    const ownBus = await $.env.get('DSMR_BUS_SELECTOR').catch(() => undefined)
    const key = holdKey(bus, ownBus, to, message)
    if (holds.has(key)) {
      holds.delete(key)
      return { outcome: 'released', recalled: noRecall('off') }
    }
    const { config, home } = await configDirOf($, [])
    const sessionRoot = await $.session.root().catch(() => undefined)
    const dirs = ioDirs(config, home, sessionRoot ?? (await $.session.cwd()))
    const r = await recallWithin($, message, undefined, sessionRoot, recallIo($, dirs.configDir, dirs.homeDir))
    if (r.outcome === 'error' || r.outcome === 'timeout') return { outcome: r.outcome, recalled: r }
    if (r.outcome !== 'injected' || r.block === null) return { outcome: 'passed', recalled: r }
    holds.set(key, now)
    return {
      outcome: 'held',
      recalled: r,
      deny:
        `Held once for an identification check. This dispatch names ${r.terms.join(', ')} in ` +
        `${r.repository ?? 'an unknown repository'}; these records bear on it:\n${r.block}\n` +
        'If the dispatch still stands, publish it again unchanged and it goes out.',
    }
  } catch (err) {
    return { outcome: 'error', recalled: { ...noRecall('error'), reason: reasonOf(messageOf(err)) } }
  }
}

/** Writes the hold line for one gated publish. Never rejects. */
async function recordHold($: EngineInterface, toolUseId: string, to: unknown, verdict: HoldVerdict): Promise<void> {
  try {
    const session = await $.session.id()
    if (!SAFE_NAME.test(session)) return
    const { config, home } = await configDirOf($, [])
    const { configDir } = ioDirs(config, home, await $.session.cwd())
    const r = verdict.recalled
    const line: HoldLogLine = {
      ts: new Date().toISOString(),
      session,
      toolUseId,
      event: 'hold',
      outcome: verdict.outcome,
      to: typeof to === 'string' ? to : '',
      repository: r.repository,
      terms: r.terms,
      pages: r.pages,
      records: r.records,
      ms: r.ms,
      ...(r.reason === undefined ? {} : { reason: r.reason }),
      version: VERSION,
    }
    const appended = await appendLine($, logPath(configDir, session), line)
    if (appended.failure !== undefined) {
      toastOnce($, `${session}\tlog`, `subagent-routing could not write its log, so spawns go unrecorded: ${appended.failure}`)
    }
  } catch {
    // The publish goes on whether or not the line was written.
  }
}

/** One line of the log for a refused queued Bash call. It never carries the command. */
export type QueuedWaitLogLine = {
  ts: string
  session: string
  toolUseId: string
  agentId: string
  event: 'queued-wait'
  /** Time from the end of the call's message to its turn. */
  waitedMs: number
  /** The call's place among the calls of its message, from 1. */
  position: number
  /** How many calls the message made. */
  calls: number
  version: string
}

// Each subagent's last finished message, by agent id.
const messages = new Map<string, Message>()

/** The engine's time in milliseconds, or undefined when it cannot be read. Never rejects. */
function clockNow($: EngineInterface): Promise<number | undefined> {
  return $.clock.now().catch(() => undefined)
}

/** Writes the queued-wait line for one refused call. Never rejects. */
async function recordQueuedWait($: EngineInterface, toolUseId: string, agentId: string, wait: QueuedWait): Promise<void> {
  try {
    const session = await $.session.id()
    if (!SAFE_NAME.test(session)) return
    const { config, home } = await configDirOf($, [])
    const { configDir } = ioDirs(config, home, await $.session.cwd())
    const line: QueuedWaitLogLine = {
      ts: new Date().toISOString(),
      session,
      toolUseId,
      agentId,
      event: 'queued-wait',
      waitedMs: wait.waitedMs,
      position: wait.position,
      calls: wait.calls,
      version: VERSION,
    }
    const appended = await appendLine($, logPath(configDir, session), line)
    if (appended.failure !== undefined) {
      toastOnce($, `${session}\tqueued-wait-log`, `subagent-routing could not write its log, so a refused queued wait goes unrecorded: ${appended.failure}`)
    }
  } catch {
    // The refusal stands whether or not the line was written.
  }
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    const result = await next(e)
    await $.command
      .register({ name: 'subagent-routing', description: 'Show what subagent-routing did in this session' })
      .catch(() => undefined)
    const { config, home } = await configDirOf($, [])
    const { configDir } = ioDirs(config, home, e.cwd)
    const session = await $.session.id()
    if (SAFE_NAME.test(session)) {
      const engine = await $.session.version().then(v => v.version, () => null)
      await appendLine($, logPath(configDir, session), {
        ts: new Date().toISOString(),
        session,
        event: 'loaded',
        version: VERSION,
        root: $.plugin.root,
        claudeCode: engine,
      })
    }
    return result
  })

  on('command.run', { command: 'subagent-routing' }, async ($, e) => {
    const { config, home } = await configDirOf($, [])
    const { configDir, homeDir } = ioDirs(config, home, await $.session.cwd())
    const session = await $.session.id()
    const path = logPath(configDir, session)
    const sub = /^\s*recall(?:\s+(.*?))?\s*$/.exec(e.args ?? '')
    if (sub !== null) {
      const file = sub[1] ?? ''
      if (SAFE_NAME.test(session)) {
        await appendLine($, path, { ts: new Date().toISOString(), session, event: 'recall-command', file, version: VERSION })
      }
      return { text: await recallCommand($, file, recallIo($, configDir, homeDir)) }
    }
    const text = SAFE_NAME.test(session)
      ? await $.fs.read(path).then(
          t => (typeof t === 'string' ? t : ''),
          () => '',
        )
      : ''
    return { text: statusText(path, text) }
  })

  // No .catch: a hook that fails before next is skipped and the call runs as
  // written; one that fails after next keeps what next settled to, and the
  // call does not run again.
  on('tool.call', AGENT_CALL_MATCHER, async ($, e, next) => {
    if (e.tool !== 'Agent' || e.effort !== undefined || e.subagent_type === undefined) return next(e)
    // Read for whatever type the matcher let through; callEffort then applies CALL_EFFORT.
    const effort = callEffort(e.subagent_type, e.effort, await definitionEffortOf($, e.subagent_type))
    if (effort === undefined) return next(e)
    callEfforts.set(e.tool_use_id, effort)
    try {
      return await next({ ...e, effort })
    } finally {
      callEfforts.delete(e.tool_use_id)
    }
  })

  // The identification hold. A subagent's publish and a session without the
  // gate pass untouched and write no line. The deny is returned without
  // next, so the held publish never reaches the bus.
  on('tool.call', { tool: 'mcp__dsmr-mcp__bus-publish' }, async ($, e, next) => {
    if (e.tool !== 'mcp__dsmr-mcp__bus-publish' || e.agentId !== undefined) return next(e)
    const recallOn = await $.env.get('DSMR_RECALL').then(
      v => v === '1',
      () => false,
    )
    if (!recallOn) return next(e)
    const verdict = await holdVerdict($, e.bus, e.to, e.message)
    await recordHold($, e.tool_use_id, e.to, verdict)
    return verdict.deny === undefined ? next(e) : { deny: verdict.deny }
  })

  // The queued-wait guard: the step hook keeps each subagent's last finished
  // message, and the Bash hook reads it. The step's result lists its tool calls
  // without ids, so the ids come from the chunks. A call can start while its
  // message is still streaming; it is then in no finished message, and runs.
  // No .catch on either: Claude Code skips a hook that fails, and the call runs.
  on('turn.step', { agentId: /./ }, async function* ($, e, next) {
    const ids: string[] = []
    const stream = next(e)
    for await (const chunk of stream) {
      if (chunk.kind === 'tool') ids.push(chunk.id)
      yield chunk
    }
    const result = await stream.result
    const endedAt = await clockNow($)
    if (e.agentId !== undefined && endedAt !== undefined) messages.set(e.agentId, { ids, endedAt })
    return result
  })

  on('tool.call', { tool: 'Bash', agentId: /./ }, async ($, e, next) => {
    if (e.tool !== 'Bash' || e.agentId === undefined) return next(e)
    if (e.run_in_background === true) return next(e)
    const wait = queuedWait(messages.get(e.agentId), e.tool_use_id, await clockNow($))
    if (wait === null) return next(e)
    await recordQueuedWait($, e.tool_use_id, e.agentId, wait)
    return { deny: queuedWaitRefusal(wait) }
  })

  on('agent.offer', async ($, e, next) => {
    const result = await next(e)
    try {
      offered.set(offerKey(await $.session.id(), e.agent), result.isOffered === true)
    } catch {
      // Not kept: the type keeps any earlier answer, and with none reads as never offered.
    }
    return result
  })

  on('agent.spawn', async ($, e, next) => {
    const capture = await $.env.get('SUBAGENT_ROUTING_CAPTURE')
    const tape: TapeEntry[] = []
    const { config, home } = await configDirOf($, tape)
    // A cwd the call sets is where the subagent runs; otherwise the project
    // root. A shell `cd` moves the session cwd, never the root.
    let projectDir = e.cwd
    if (projectDir === undefined) {
      projectDir = await $.session.root()
      tape.push({ op: 'session.root', arg: '', result: projectDir })
    }
    const dirs = ioDirs(config, home, projectDir)

    let decision: Decision
    let failure: { name: string; message: string } | undefined
    try {
      decision = await decide(e, tapedIo($, dirs, tape))
    } catch (err) {
      failure = {
        name: err instanceof Error ? err.name : typeof err,
        message: clip(err instanceof Error ? err.message : String(err)),
      }
      decision = {
        action: 'unchanged',
        subagentType: e.subagentType,
        model: e.model,
        reason: `the decision failed (${failure.name}: ${failure.message})`,
        kind: 'subagent',
        shape: 'other',
        planPath: null,
      }
    }

    if (
      (decision.action === 'rewrote' || decision.action === 'cleared-model') &&
      decision.subagentType !== e.subagentType
    ) {
      const blocker = await rewriteBlocker($, e, decision.subagentType, tape)
      if (blocker !== undefined) {
        decision = {
          ...decision,
          action: 'cannot-decide',
          subagentType: e.subagentType,
          model: e.model,
          reason: `${decision.reason}; not passed on as ${decision.subagentType}: ${blocker}`,
        }
      }
    }

    // The mod's own refusal is answered without next: a deny this hook
    // returns after next has answered fails the hook.
    const refusedHere = decision.action === 'refused'
    // The fleet's opt-in: recall is off unless DSMR_RECALL is 1. A refused
    // spawn starts no agent, so it gets no recall work.
    const recallOn = await $.env.get('DSMR_RECALL').then(
      v => v === '1',
      () => false,
    )
    let recalled: RecallResult
    if (!recallOn) recalled = noRecall('off')
    else if (refusedHere) recalled = noRecall('not-run')
    else if (decision.kind !== 'subagent') recalled = noRecall('not-a-subagent')
    else if (!RECALL_TYPES.has(decision.subagentType)) recalled = noRecall('skipped-type')
    else {
      const sessionRoot = await $.session.root().catch(() => undefined)
      recalled = await recallWithin($, e.prompt, e.cwd, sessionRoot, recallIo($, dirs.configDir, dirs.homeDir))
    }
    // The standards copy sits behind the same gate and outside the recall
    // budget: a local read, so a search that failed or ran out of time does
    // not cost it. It is worked out for the type each spawn goes down as.
    const standardsIo = { read: tapedIo($, dirs, []).read, configDir: dirs.configDir, projectDir: dirs.projectDir }
    const standardsAs = async (type: string): Promise<Standards> =>
      !recallOn
        ? { outcome: 'off', text: null }
        : refusedHere || decision.kind !== 'subagent'
          ? { outcome: 'not-applicable', text: null }
          : standardsFor(type, standardsIo)
    let standards = await standardsAs(decision.subagentType)
    recalls.set(e.tool_use_id, recallLogOf(recalled, standards.outcome))
    // The block, then the standards section, are appended to whichever spawn
    // goes down, the as-requested retry included.
    const withExtras = (s: AgentSpawnInput, extra: Standards): AgentSpawnInput => {
      const parts = [recalled.block, extra.text].filter((p): p is string => p !== null)
      return parts.length === 0 ? s : { ...s, prompt: [e.prompt, ...parts].join('\n\n') }
    }

    let result: AgentSpawnResult
    let refused: string | undefined
    if (refusedHere) {
      result = { deny: `${REFUSAL}${decision.reason}` }
      refusals.set(e.tool_use_id, { deny: result.deny, decision, logged: false })
    } else {
      const changes = decision.action === 'rewrote' || decision.action === 'cleared-model'
      const down = withExtras(changes ? { ...e, subagentType: decision.subagentType, model: decision.model } : e, standards)
      passedDown.set(e.tool_use_id, { type: down.subagentType, model: down.model ?? null })
      result = await next(down)
      if (changes && result.deny !== undefined) {
        refused = result.deny
        passedDown.set(e.tool_use_id, { type: e.subagentType, model: e.model ?? null })
        if (e.subagentType !== decision.subagentType) standards = await standardsAs(e.subagentType)
        recalls.set(e.tool_use_id, recallLogOf(recalled, standards.outcome))
        result = await next(withExtras(e, standards))
      }
    }
    const set: Agent =
      refused === undefined
        ? { type: decision.subagentType, model: decision.model ?? null }
        : { type: e.subagentType, model: e.model ?? null }

    const session = await $.session.id()
    tape.push({ op: 'session.id', arg: '', result: session })
    const effort = effortOf(e.tool_use_id)
    const line: SpawnLogLine = {
      ts: new Date().toISOString(),
      session,
      toolUseId: e.tool_use_id,
      parentAgentId: e.parentAgentId ?? null,
      shape: decision.shape,
      plan: decision.planPath,
      requested: { type: e.subagentType, model: e.model ?? null },
      set,
      resolvedModel: result.deny === undefined ? result.model : null,
      agentId: result.deny === undefined ? (result.agentId ?? null) : null,
      action:
        failure !== undefined
          ? 'error'
          : refused === undefined
            ? decision.action
            : result.deny === undefined
              ? 'fallback'
              : 'refused',
      reason: withEffort(
        refused === undefined
          ? decision.reason
          : result.deny === undefined
            ? `${decision.reason}; ${decision.subagentType} was refused (${clip(refused)}), so it ran as requested`
            : `${decision.reason}; ${decision.subagentType} was refused (${clip(refused)}) and running it as requested ` +
              `was refused too (${clip(result.deny)}), so no agent started`,
        effort,
      ),
      effort,
      recall: recallLogOf(recalled, standards.outcome),
      version: VERSION,
      ...(failure === undefined ? {} : { error: failure }),
    }
    await record($, dirs.configDir, line, refusedHere)
    const refusal = refusals.get(e.tool_use_id)
    if (refusal !== undefined) refusal.logged = true
    passedDown.delete(e.tool_use_id)
    recalls.delete(e.tool_use_id)

    if (capture !== undefined && capture !== '' && SAFE_NAME.test(e.tool_use_id)) {
      const engine = await $.session.version().then(v => v.version, () => null)
      await $.fs
        .write(
          `${capture.replace(/\/+$/, '')}/${e.tool_use_id}.json`,
          `${JSON.stringify(
            {
              input: { ...e },
              tape,
              decision: { ...decision, model: decision.model ?? null },
              source: { kind: 'hook', claudeCode: engine, capturedAt: line.ts },
            },
            null,
            2,
          )}\n`,
        )
        .catch(() => undefined)
    }

    refusals.delete(e.tool_use_id)
    return result
  }).catch(async ($, e, next) => {
    // A spawn decide() refused stays refused: next was never called for it.
    const refusal = refusals.get(e.tool_use_id)
    if (refusal !== undefined && !next.called) {
      refusals.delete(e.tool_use_id)
      if (!refusal.logged) await recordFailedRefusal($, e, refusal.decision, next.error)
      recalls.delete(e.tool_use_id)
      return { deny: refusal.deny }
    }
    // next(e) replays the spawn the hook already passed on, or runs it as
    // requested when the hook failed before passing it on.
    const result = await next(e)
    try {
      const { config, home } = await configDirOf($, [])
      const { configDir } = ioDirs(config, home, e.cwd ?? (await $.session.cwd()))
      const session = await $.session.id()
      const name = next.error.kind
      const message = clip(next.error.message ?? '')
      const set = passedDown.get(e.tool_use_id) ?? { type: e.subagentType, model: e.model ?? null }
      passedDown.delete(e.tool_use_id)
      await record($, configDir, {
        ts: new Date().toISOString(),
        session,
        toolUseId: e.tool_use_id,
        parentAgentId: e.parentAgentId ?? null,
        shape: 'other',
        plan: null,
        requested: { type: e.subagentType, model: e.model ?? null },
        set,
        resolvedModel: result.deny === undefined ? result.model : null,
        agentId: result.deny === undefined ? (result.agentId ?? null) : null,
        action: 'error',
        reason: withEffort(`the routing hook failed (${name}${message === '' ? '' : `: ${message}`})`, effortOf(e.tool_use_id)),
        effort: effortOf(e.tool_use_id),
        recall: recallSoFar(e.tool_use_id),
        version: VERSION,
        error: { name, message },
      })
    } catch {
      // The spawn's result stands whether or not the line was written.
    }
    recalls.delete(e.tool_use_id)
    return result
  })
}
