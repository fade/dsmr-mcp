// Recall for one subagent spawn (not yet implemented).

export type SearchReply = { content?: unknown; isError?: boolean; structuredContent?: unknown }

export type RecallIo = {
  read: (path: string) => Promise<string | null>
  exists: (path: string) => Promise<boolean>
  list: (path: string) => Promise<string[] | null>
  mcpCall: (args: Record<string, unknown>) => Promise<SearchReply>
  now: () => Promise<number>
  configDir: string
  homeDir: string
}

export type Locus = { repository: string | null; store: string | null; terms: string[] }
export type MemoryHit = { file: string; name: string; description: string; status: string[] }
export type TermHits = { term: string; hits: MemoryHit[] }
export type RankedPage = MemoryHit & { score: number; terms: number }
export type RecordHeading = { path: string; line: number; text: string; score: number }
export type RecallEntry = { kind: 'page'; page: RankedPage } | { kind: 'record'; heading: RecordHeading }
export type RecallResult = {
  outcome: string
  repository: string | null
  store: string | null
  terms: string[]
  pages: string[]
  records: string[]
  block: string | null
}

const unimplemented = (): never => {
  throw new Error('not implemented')
}

export async function locusOf(_p: string, _c: string | undefined, _r: string, _io: RecallIo): Promise<Locus> {
  return unimplemented()
}
export function parseSearch(_r: SearchReply): MemoryHit[] {
  return unimplemented()
}
export function rankHits(_t: TermHits[]): RankedPage[] {
  return unimplemented()
}
export async function recordHeadings(_r: string, _t: string[], _io: RecallIo): Promise<RecordHeading[]> {
  return unimplemented()
}
export function selectEntries(_p: RankedPage[], _h: RecordHeading[]): RecallEntry[] {
  return unimplemented()
}
export function recallBlock(_r: string, _e: RecallEntry[]): string | null {
  return unimplemented()
}
export function standardsSection(_t: string): string | null {
  return unimplemented()
}
export async function recall(_p: string, _c: string | undefined, _r: string, _io: RecallIo): Promise<RecallResult> {
  return unimplemented()
}
