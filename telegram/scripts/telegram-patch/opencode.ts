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

// The server's event stream as Claude Code's hook events, which chat-core.ts makes the status
// message from: a tool part running or ended, a prompt, and the session idle again as Stop.
// Subagents work in child sessions: their tools count, their idle isn't the turn's end.
// PermissionAsked and PermissionReplied are OpenCode's own (permission "ask" in its config), as are
// QuestionAsked and QuestionReplied (its question tool).
export type HookEvent = Record<string, unknown>
const TOOLS: Record<string, string> = {
  bash: 'Bash', edit: 'Edit', write: 'Write', read: 'Read', grep: 'Grep', glob: 'Glob',
  todowrite: 'TodoWrite', webfetch: 'WebFetch', task: 'Task', question: 'AskUserQuestion',
}
const ENDED: Record<string, string> = { completed: 'PostToolUse', error: 'PostToolUseFailure' }
const children = new Set<string>()
const roles = new Map<string, string>()
const running = new Set<string>()
let lastText: string | undefined

// What the model wrote last in this turn.
export function said(): string | undefined {
  return lastText
}

function hookEvents(type: string, p: any): HookEvent[] {
  if (type === 'session.created' || type === 'session.updated') {
    if (p.info?.parentID) children.add(p.info.id)
  } else if (type === 'message.updated') {
    roles.set(p.info.id, p.info.role)
  } else if (type === 'message.part.updated' && p.part.type === 'tool') {
    const { callID, state } = p.part
    const hook = state.status === 'running' ? (running.has(callID) ? undefined : 'PreToolUse') : ENDED[state.status]
    if (!hook) return []
    if (hook === 'PreToolUse') running.add(callID)
    else running.delete(callID)
    const input = state.input ?? {}
    return [{
      hook_event_name: hook, tool_name: TOOLS[p.part.tool] ?? p.part.tool, tool_use_id: callID,
      tool_input: input.filePath ? { ...input, file_path: input.filePath } : input,
    }]
  } else if (type === 'message.part.updated' && p.part.type === 'text' && !children.has(p.sessionID)) {
    if (roles.get(p.part.messageID) === 'user') {
      lastText = undefined
      return [{ hook_event_name: 'UserPromptSubmit', prompt: p.part.text }]
    }
    if (p.part.text?.trim()) lastText = p.part.text
  } else if (type === 'permission.asked') {
    return [{ hook_event_name: 'PermissionAsked', id: p.id, permission: p.permission, patterns: p.patterns, always: p.always }]
  } else if (type === 'permission.replied') {
    return [{ hook_event_name: 'PermissionReplied', id: p.requestID, reply: p.reply }]
  } else if (type === 'question.asked') {
    return [{ hook_event_name: 'QuestionAsked', id: p.id, questions: p.questions }]
  } else if (type === 'question.replied' || type === 'question.rejected') {
    return [{ hook_event_name: 'QuestionReplied', id: p.requestID, answers: p.answers }]
  } else if (type === 'session.error' && !children.has(p.sessionID)) {
    return [{ hook_event_name: 'Notification', title: 'OpenCode', message: p.error?.data?.message ?? p.error?.name ?? 'error' }]
  } else if (type === 'session.idle' && !children.has(p.sessionID)) {
    roles.clear()
    running.clear()
    return [{ hook_event_name: 'Stop', last_assistant_message: lastText }]
  }
  return []
}

export async function permissionReply(id: string, reply: 'once' | 'always' | 'reject'): Promise<void> {
  await api('POST', `/permission/${id}/reply`, { reply })
}

// One list of picked labels (or typed text) per question, in the questions' order.
export async function questionReply(id: string, answers: string[][]): Promise<void> {
  await api('POST', `/question/${id}/reply`, { answers })
}

const RECONNECT_MS = 3000

// Never returns: the stream ends when OpenCode restarts its server, and is opened again.
export async function events(on: (e: HookEvent) => void, log: (msg: string) => void): Promise<void> {
  for (;;) {
    try {
      const res = await fetch(base + '/event')
      if (!res.ok || !res.body) throw new Error(`${res.status}`)
      const decoder = new TextDecoder()
      let buffered = ''
      for await (const chunk of res.body) {
        buffered += decoder.decode(chunk, { stream: true })
        const frames = buffered.split('\n\n')
        buffered = frames.pop()!
        for (const frame of frames) {
          const data = frame.split('\n').filter(l => l.startsWith('data:')).map(l => l.slice(5)).join('\n')
          if (!data) continue
          // An event of a shape we don't know is skipped: the stream and the events after it stay.
          try {
            const e = JSON.parse(data)
            for (const hook of hookEvents(e.type, e.properties ?? {})) on(hook)
          } catch (err) {
            log(`OpenCode event skipped: ${err}`)
          }
        }
      }
    } catch (err) {
      log(`OpenCode's event stream: ${err}`)
    }
    await new Promise(r => setTimeout(r, RECONNECT_MS))
  }
}
