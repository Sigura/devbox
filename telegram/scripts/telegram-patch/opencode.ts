/**
 * Delivery to OpenCode through its server API, for a devbox channel server that OpenCode starts as
 * one of its MCP servers. devbox runs the TUI as `opencode --port` and names the address in
 * DEVBOX_OPENCODE_URL; without it chat-core.ts types into the pane as before. The API has no call
 * for "the session the TUI shows", so the module keeps its own and moves the TUI to it.
 * Paths and shapes are those of OpenCode 1.19.5.
 */

type Session = { id: string; title?: string; cost?: number; tokens?: Tokens; time: { created: number; updated: number } }
type ModelRef = { providerID: string; modelID: string }
type Tokens = { input: number; output: number; reasoning: number; cache: { read: number; write: number } }
type Message = { info: { role: string; providerID?: string; modelID?: string; cost?: number; tokens?: Tokens } }
type Providers = { providers: { id: string; models: Record<string, { limit?: { context?: number } }> }[]; default: Record<string, string> }

const base = process.env.DEVBOX_OPENCODE_URL?.replace(/\/+$/, '')
// devbox passes what the TUI was started with: `--continue` or `--resume ID` (session.sh).
const resume = process.env.DEVBOX_RESUME ?? ''

let current: string | undefined = /^--resume (\S+)$/.exec(resume)?.[1]
let touched = Date.now()
let model: ModelRef | undefined

export function available(): boolean {
  return base != null
}

async function api<T>(method: 'GET' | 'POST', path: string, body?: unknown, timeout = 15_000): Promise<T> {
  const res = await fetch(base + path, {
    method,
    headers: body === undefined ? {} : { 'content-type': 'application/json' },
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: AbortSignal.timeout(timeout),
  })
  if (!res.ok) throw new Error(`OpenCode ${method} ${path}: ${res.status} ${(await res.text()).slice(0, 200)}`)
  return (res.status === 204 ? undefined : await res.json()) as T
}

async function show(id: string): Promise<void> {
  current = id
  touched = Date.now()
  await api('POST', '/tui/select-session', { sessionID: id })
}

// A session someone worked in at the terminal since our last message is the one the TUI shows now.
async function session(): Promise<string | undefined> {
  const [latest] = await api<Session[]>('GET', '/session?roots=true&limit=1')
  if (latest && latest.id !== current && (latest.time.updated > touched || (!current && resume === '--continue'))) current = latest.id
  return current
}

export async function deliver(text: string): Promise<void> {
  const id = await session() ?? (await api<Session>('POST', '/session', {})).id
  await show(id)
  await api('POST', `/session/${id}/prompt_async`, { parts: [{ type: 'text', text }], ...(model ? { model } : {}) })
}

export async function newSession(): Promise<string> {
  const { id } = await api<Session>('POST', '/session', {})
  await show(id)
  return id
}

export async function sessions(limit: number): Promise<{ id: string; title: string; updated: number; current: boolean }[]> {
  const id = await session()
  const list = await api<Session[]>('GET', `/session?roots=true&limit=${limit}`)
  return list.map(s => ({ id: s.id, title: s.title ?? s.id, updated: s.time.updated, current: s.id === id }))
}

export async function resumeSession(id: string): Promise<string> {
  const s = await api<Session>('GET', `/session/${id}`)
  await show(s.id)
  return s.title ?? s.id
}

async function lastAssistant(id: string): Promise<Message['info'] | undefined> {
  const messages = await api<Message[]>('GET', `/session/${id}/message`)
  return messages.map(m => m.info).reverse().find(i => i.role === 'assistant' && i.tokens)
}

// False when the session has no answer yet: nothing to compact, and no model to do it with.
// The call returns when the summary is written.
export async function compact(): Promise<boolean> {
  const id = await session()
  const last = id && await lastAssistant(id)
  const by = model ?? (last && last.providerID && last.modelID ? { providerID: last.providerID, modelID: last.modelID } : undefined)
  if (!id || !last || !by) return false
  await api('POST', `/session/${id}/summarize`, by, 600_000)
  return true
}

// The model of the messages sent from the chat; the TUI keeps its own choice. Without a match, the names there are.
export async function setModel(name: string): Promise<{ set?: string; known: string[] }> {
  const { providers } = await api<Providers>('GET', '/config/providers')
  const refs = providers.flatMap(p => Object.keys(p.models).map(m => ({ providerID: p.id, modelID: m })))
  const known = refs.map(r => `${r.providerID}/${r.modelID}`)
  const hits = refs.filter(r => `${r.providerID}/${r.modelID}` === name || r.modelID === name)
  if (hits.length !== 1) return { known }
  model = hits[0]
  return { set: `${model.providerID}/${model.modelID}`, known }
}

export async function usage(): Promise<{ cost: number; tokens?: Tokens; model?: string; context?: number; limit?: number } | undefined> {
  const id = await session()
  if (!id) return undefined
  const s = await api<Session>('GET', `/session/${id}`)
  const last = await lastAssistant(id)
  if (!last?.tokens) return { cost: s.cost ?? 0, tokens: s.tokens }
  const { providers } = await api<Providers>('GET', '/config/providers')
  return {
    cost: s.cost ?? 0,
    tokens: s.tokens,
    model: `${last.providerID}/${last.modelID}`,
    context: last.tokens.input + last.tokens.cache.read + last.tokens.cache.write,
    limit: providers.find(p => p.id === last.providerID)?.models[last.modelID ?? '']?.limit?.context,
  }
}

// Each MCP server's state, after one try to connect those that failed.
export async function mcp(): Promise<Record<string, string>> {
  const status = () => api<Record<string, { status: string; error?: string }>>('GET', '/mcp')
  const refused: Record<string, string> = {}
  for (const [name, s] of Object.entries(await status())) {
    if (s.status === 'failed') await api('POST', `/mcp/${encodeURIComponent(name)}/connect`).catch(err => { refused[name] = String(err) })
  }
  return Object.fromEntries(Object.entries(await status()).map(([name, s]) => [name, refused[name] ?? (s.error ? `${s.status}: ${s.error}` : s.status)]))
}
