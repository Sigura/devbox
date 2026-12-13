#!/usr/bin/env bun
// Single getUpdates poller for the Telegram channel (Telegram allows one per
// token). Each session's server.ts connects over a Unix socket and gets a
// topic per project dir in every allowlisted DM; the daemon routes each update
// by topic to that session, which handles it with its own bot logic. A bot with
// topics off still works: its plain chat goes to the session started last. Started
// on demand by server.ts and exits once no session has been connected for a while.
//
// Socket protocol, one JSON object per line:
//   session → daemon  {type: 'hello', pid, cwd, notice, silent, commands}
//   daemon → session  {type: 'topic', name, threads: {chat_id: thread_id}} (empty threads: topics off) | {type: 'update', update} | {type: 'error', message}
import { createServer, connect, type Socket } from 'net'
import { readFileSync, writeFileSync, rmSync, renameSync, linkSync } from 'fs'
import { homedir, hostname } from 'os'
import { join, basename } from 'path'

const STATE_DIR = process.env.TELEGRAM_STATE_DIR
  ?? join(process.env.CLAUDE_CONFIG_DIR ?? join(homedir(), '.claude'), 'channels', 'telegram')
const SOCKET = join(STATE_DIR, 'daemon.sock')
const PID_FILE = join(STATE_DIR, 'daemon.pid')
const TOPICS_FILE = join(STATE_DIR, 'topics.json')
const ACCESS_FILE = join(STATE_DIR, 'access.json')
// Long enough to bridge a /restart or a tg-claude.sh relaunch.
const IDLE_EXIT_MS = 10 * 60_000
const TOKEN = process.env.TELEGRAM_BOT_TOKEN
// Tests point this at a fake Bot API.
const API = process.env.TG_API_BASE ?? 'https://api.telegram.org'

function log(msg: string): void {
  process.stderr.write(`${new Date().toISOString()} tg-daemon[${process.pid}]: ${msg}\n`)
}

if (!TOKEN) {
  log('TELEGRAM_BOT_TOKEN not set')
  process.exit(1)
}

function isDaemon(pid: number): boolean {
  try {
    return readFileSync(`/proc/${pid}/cmdline`, 'utf8').includes('tg-daemon')
  } catch {
    return false
  }
}

// A daemon in another container (devbox) has a pid we can't see in /proc,
// so a live socket also counts as "another daemon is running".
function socketAlive(): Promise<boolean> {
  return new Promise(resolve => {
    const s = connect(SOCKET)
    const done = (alive: boolean) => { s.destroy(); resolve(alive) }
    s.on('connect', () => done(true))
    s.on('error', () => done(false))
    s.setTimeout(1000, () => done(false))
  })
}

// link() is atomic and fails if the target exists, so the pid file is never seen half-written.
async function claimPidFile(): Promise<boolean> {
  const tmp = `${PID_FILE}.${process.pid}`
  writeFileSync(tmp, String(process.pid), { mode: 0o600 })
  try {
    for (let i = 0; i < 2; i++) {
      try {
        linkSync(tmp, PID_FILE)
        return true
      } catch (err) {
        if ((err as NodeJS.ErrnoException).code !== 'EEXIST') throw err
      }
      const holder = parseInt(readFileSync(PID_FILE, 'utf8'), 10)
      // Our own pid in the file is a stale one: a killed daemon in a container whose
      // pids restart at 1, so the next one gets the same pid and would mistake itself
      // for it (and exit, again and again, under --restart).
      if ((holder !== process.pid && isDaemon(holder)) || await socketAlive()) return false
      rmSync(PID_FILE, { force: true })
    }
    return false
  } finally {
    rmSync(tmp, { force: true })
  }
}

if (!(await claimPidFile())) {
  log('another daemon is running')
  process.exit(0)
}

class ApiError extends Error {
  constructor(readonly method: string, readonly code: number, readonly description: string) {
    super(`${method}: ${code} ${description}`)
  }
}

async function api<T>(method: string, params: object = {}): Promise<T> {
  const res = await fetch(`${API}/bot${TOKEN}/${method}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(params),
  })
  const body = await res.json() as { ok: boolean; result: T; error_code: number; description: string }
  if (!body.ok) throw new ApiError(method, body.error_code, body.description)
  return body.result
}

type Msg = {
  message_id: number
  message_thread_id?: number
  chat: { id: number; type: string }
  [key: string]: unknown
}
type Update = {
  update_id: number; message?: Msg; edited_message?: Msg; callback_query?: { id: string; message?: Msg }
  // The ⏹ under a status draft: it names the chat and topic, not a message.
  stopped_message_generation?: { chat: Msg['chat']; message_thread_id?: number; draft_id: number }
}

type Session = {
  socket: Socket
  connected: number
  pid?: number
  cwd?: string
  key?: string
  name?: string
  threads?: Record<string, number>
  // Topics are off for the bot: the session talks in the plain chat.
  plain?: boolean
}
const sessions = new Set<Session>()

// chat_id → topic key (cwd, or cwd#n for the nth concurrent session there) → thread id
type Topics = Record<string, Record<string, number>>

function loadTopics(): Topics {
  try {
    return JSON.parse(readFileSync(TOPICS_FILE, 'utf8'))
  } catch (err) {
    if ((err as NodeJS.ErrnoException).code === 'ENOENT') return {}
    throw err
  }
}

function saveTopics(t: Topics): void {
  const tmp = TOPICS_FILE + '.tmp'
  writeFileSync(tmp, JSON.stringify(t, null, 2) + '\n', { mode: 0o600 })
  renameSync(tmp, TOPICS_FILE)
}

function allowedChats(): string[] {
  try {
    return (JSON.parse(readFileSync(ACCESS_FILE, 'utf8')).allowFrom ?? []) as string[]
  } catch (err) {
    if ((err as NodeJS.ErrnoException).code === 'ENOENT') return []
    throw err
  }
}

function write(s: Session, msg: object): void {
  if (!s.socket.destroyed) s.socket.write(JSON.stringify(msg) + '\n')
}

function ago(ms: number): string {
  const m = Math.round(ms / 60_000)
  return m < 60 ? `${m}m` : `${Math.floor(m / 60)}h${m % 60}m`
}

async function getMe(): Promise<{ username: string; has_topics_enabled?: boolean }> {
  for (let attempt = 1; ; attempt++) {
    try {
      const me = await api<{ username: string; has_topics_enabled?: boolean }>('getMe')
      log(`bot @${me.username}, topics ${me.has_topics_enabled ? 'on' : 'off: the plain chat goes to the session started last'}`)
      return me
    } catch (err) {
      log(`getMe failed: ${err}`)
      await new Promise(r => setTimeout(r, Math.min(1000 * attempt, 15_000)))
    }
  }
}
let me = getMe()

let topicsLock = Promise.resolve()

// The notice doubles as a check that a stored topic still exists; the user
// may have deleted it, and Telegram has no call to look a topic up.
async function ensureTopic(topics: Topics, chat: string, key: string, name: string, notice: string, silent: boolean): Promise<number> {
  const known = topics[chat]?.[key]
  if (known != null) {
    try {
      await api('sendMessage', { chat_id: chat, message_thread_id: known, text: notice, disable_notification: silent })
      return known
    } catch (err) {
      if (!(err instanceof ApiError && /thread|topic/i.test(err.description))) throw err
      log(`topic ${known} for ${key} in ${chat} is gone (${err.description}), creating a new one`)
    }
  }
  const topic = await api<{ message_thread_id: number }>('createForumTopic', { chat_id: chat, name: name.slice(0, 128) })
  ;(topics[chat] ??= {})[key] = topic.message_thread_id
  await api('sendMessage', { chat_id: chat, message_thread_id: topic.message_thread_id, text: notice, disable_notification: silent })
  return topic.message_thread_id
}

// Topics off: what the plain chat can do, on every session start.
function plainNotice(notice: string, name: string, bot: string): string {
  return `${notice}\n\n⚠️ Topics are off for @${bot}, so there is one conversation.\n` +
    `💬 This chat goes to the session started last: ${name}.\n` +
    `🧵 A topic per project: @BotFather → /mybots → @${bot} → Bot Settings → turn topics (Threaded Mode) on, then /restart here.`
}

function plainSessions(): Session[] {
  return ready().filter(s => s.plain)
}

type BotCommand = { command: string; description: string }
const ADMIN_COMMANDS: BotCommand[] = [
  { command: 'projects', description: 'Your devbox projects (admin, outside topics)' },
  { command: 'devbox', description: 'A project\'s session: /devbox NAME [start|restart|stop] (admin, outside topics)' },
]
let commandsSet = ''

// Sessions bring the command menu, so it follows the newest patch; it is set once per change, and
// the admin's chat also gets the admin's commands.
async function setCommands(commands: BotCommand[] | undefined): Promise<void> {
  const chat = admin()
  const key = JSON.stringify([commands, chat])
  if (!commands?.length || key === commandsSet) return
  commandsSet = key
  try {
    await api('setMyCommands', { commands, scope: { type: 'all_private_chats' } })
    if (chat) await api('setMyCommands', { commands: [...commands, ...ADMIN_COMMANDS], scope: { type: 'chat', chat_id: chat } })
  } catch (err) {
    commandsSet = ''
    log(`setMyCommands failed: ${err}`)
  }
}

// Opens the topic for whoever has it in their chat with the bot (Bot API 10.4).
async function topicLink(thread: number): Promise<string> {
  return `https://t.me/${(await me).username}/${thread}`
}

// The topics of a project in a chat, by the project's name (a topic key's last path part).
function projectTopics(chat: string, name: string): number[] {
  return Object.entries(loadTopics()[chat] ?? {})
    .filter(([key]) => basename(key.replace(/#\d+$/, '')) === name)
    .map(([, thread]) => thread)
}

async function onHello(s: Session, m: { pid: number; cwd: string; notice: string; silent: boolean; commands?: BotCommand[] }): Promise<void> {
  void setCommands(m.commands)
  // Topics may have been turned on in @BotFather since the daemon started.
  if (!(await me).has_topics_enabled) me = getMe()
  const { has_topics_enabled: topicsOn, username } = await me
  s.pid = m.pid
  s.cwd = m.cwd
  // Picked synchronously so concurrent hellos from the same dir get different keys.
  const used = new Set([...sessions].map(o => o.key))
  let n = 1
  while (used.has(n === 1 ? m.cwd : `${m.cwd}#${n}`)) n++
  s.key = n === 1 ? m.cwd : `${m.cwd}#${n}`
  s.name = `${basename(m.cwd) || m.cwd}${n === 1 ? '' : ` (${n})`}`

  if (!topicsOn) {
    for (const chat of allowedChats()) {
      await api('sendMessage', { chat_id: chat, text: plainNotice(m.notice, s.name, username), disable_notification: m.silent })
        .catch(err => log(`notice to ${chat} failed: ${err}`))
    }
    s.plain = true
    s.threads = {}
    write(s, { type: 'topic', name: s.name, threads: {} })
    log(`session pid ${m.pid} in ${m.cwd} → plain chat (topics off)`)
    return
  }

  const run = topicsLock.then(async () => {
    const topics = loadTopics()
    const threads: Record<string, number> = {}
    try {
      for (const chat of allowedChats()) {
        threads[chat] = await ensureTopic(topics, chat, s.key!, s.name!, m.notice, m.silent)
      }
    } finally {
      saveTopics(topics)
    }
    s.threads = threads
    write(s, { type: 'topic', name: s.name, threads })
    log(`session pid ${m.pid} in ${m.cwd} → ${JSON.stringify(threads)}`)
  })
  topicsLock = run.catch(() => {})
  try {
    await run
  } catch (err) {
    log(`hello from ${m.cwd} failed: ${err}`)
    write(s, { type: 'error', message: `topic setup failed: ${err}` })
  }
}

function ready(): Session[] {
  return [...sessions].filter(s => s.threads).sort((a, b) => b.connected - a.connected)
}

async function sessionList(chat: string): Promise<void> {
  const live = ready()
  const text = live.length
    ? `Running sessions — open a session's topic to talk to it:\n\n${(await Promise.all(live.map(async s =>
      `• ${s.name} — ${s.cwd}, up ${ago(Date.now() - s.connected)}${s.threads![chat] != null ? `\n  ${await topicLink(s.threads![chat]!)}` : ''}`))).join('\n')}`
    : !(await me).has_topics_enabled
      ? 'Topics are off for this bot, so sessions can\'t register. Turn on topics for the bot in @BotFather, then relaunch the session.'
      : 'No Claude Code sessions are running. Start one with ~/.claude/scripts/tg-claude.sh in the project directory.'
  await api('sendMessage', { chat_id: chat, text })
}

async function orphanTopic(u: Update, chat: string, thread: number): Promise<void> {
  if (u.callback_query) {
    await api('answerCallbackQuery', { callback_query_id: u.callback_query.id, text: 'That session has ended.' })
    return
  }
  const key = Object.entries(loadTopics()[chat] ?? {}).find(([, id]) => id === thread)?.[0]
  const cwd = key?.replace(/#\d+$/, '')
  await api('sendMessage', {
    chat_id: chat,
    message_thread_id: thread,
    text: cwd
      ? `No session is running for ${cwd}. Start one there with ~/.claude/scripts/tg-claude.sh.`
      : 'This topic has no session. Send a message outside topics to see the running ones.',
  })
}

// /projects and /devbox NAME in the bot's own chat, for the admin only: devbox-projects on the host
// (gh-mcp.py serve-projects) lists the projects and runs devbox up, restart or stop; this container has no docker.
const PROJECTS_SOCK = process.env.DEVBOX_PROJECTS_SOCK
const PROJECTS_CMD = /^\/(projects|devbox)(?:@\w+)?(?:\s+(\S+))?(?:\s+(\S+))?\s*$/

function admin(): string | undefined {
  return process.env.TG_ADMIN || allowedChats()[0]
}

function projectsCall(tool: string, args: object): Promise<string> {
  return new Promise((resolve, reject) => {
    if (!PROJECTS_SOCK) return reject(new Error('this daemon was started without devbox-projects: devbox tg restart'))
    const s = connect(PROJECTS_SOCK)
    let buf = ''
    s.setEncoding('utf8')
    s.on('connect', () => s.write(JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name: tool, arguments: args } }) + '\n'))
    s.on('data', chunk => {
      buf += chunk
      const i = buf.indexOf('\n')
      if (i < 0) return
      s.destroy()
      let r: { result?: { content: { text: string }[]; isError?: boolean }; error?: { message: string } }
      try {
        r = JSON.parse(buf.slice(0, i))
      } catch {
        return reject(new Error(`devbox-projects: bad reply ${buf.slice(0, 200)}`))
      }
      if (r.error || !r.result) return reject(new Error(r.error?.message ?? 'devbox-projects: no result'))
      const text = r.result.content.map(c => c.text).join('\n')
      if (r.result.isError) reject(new Error(text))
      else resolve(text)
    })
    s.on('error', err => reject(new Error(`devbox-projects isn't running on the host (${err.message}): devbox tg up starts it`)))
    s.on('close', () => reject(new Error('devbox-projects closed the connection without a reply: devbox tg up restarts it')))
  })
}

const escapeHtml = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')

// list_projects' lines ("▶ NAME (running)", "· NAME") → up to four commands for those projects.
function projectExamples(list: string): string[] {
  const on: string[] = [], off: string[] = []
  for (const line of list.split('\n')) {
    const m = /^([▶·]) (\S+)( \(running\))?$/.exec(line)
    if (m) (m[1] === '▶' ? on : off).push(m[2])
  }
  return [
    ...on.slice(0, 1).flatMap(n => [`/devbox ${n} restart`, `/devbox ${n} stop`]),
    ...off.map(n => `/devbox ${n}`),
    ...on.slice(1).map(n => `/devbox ${n} restart`),
  ].slice(0, 4)
}

async function projectsCommand(chat: string, from: string | undefined, cmd: string, name?: string, action?: string): Promise<void> {
  const say = (text: string, html = false) => api('sendMessage', { chat_id: chat, text, ...(html && { parse_mode: 'HTML' }) })
  if (!from || from !== admin()) return void await say(`/${cmd} is for the bot's admin only (TG_ADMIN).`)
  const tool = cmd === 'projects' ? 'list_projects'
    : ['start', 'restart', 'stop'].includes(action ?? 'start') ? `${action ?? 'start'}_project` : undefined
  if (cmd === 'devbox' && (!name || !tool)) {
    return void await say('/devbox NAME [start|restart|stop]: starts that project\'s session (the default), makes it again (Claude continues) or stops it. /projects lists them.')
  }
  if (tool !== 'list_projects' && tool !== 'stop_project') await say(`${tool === 'start_project' ? 'Starting' : 'Restarting'} ${name}…`)
  try {
    if (cmd !== 'projects') return void await say(await projectsCall(tool!, { name }))
    const list = await projectsCall(tool!, {})
    const examples = projectExamples(list)
    const topics = await Promise.all([...list.matchAll(/^[▶·] (\S+)/gm)].map(async ([, n]) => {
      const thread = projectTopics(chat, n!)[0]
      return thread == null ? '' : `<a href="${await topicLink(thread)}">${escapeHtml(n!)}</a>`
    }))
    await say(`Projects (▶ running) — /devbox NAME [start|restart|stop]:\n\n${escapeHtml(list)}` +
      (topics.some(Boolean) ? `\n\nTopics: ${topics.filter(Boolean).join(' · ')}` : '') +
      (examples.length ? `\n\nTap to copy:\n${examples.map(e => `<code>${escapeHtml(e)}</code>`).join('\n')}` : ''), true)
  } catch (err) {
    await say(`/${cmd}: ${(err as Error).message}`)
  }
}

// t.me/<bot>?start=NAME (a deep link) sends /start NAME: the link to that project's topic.
const START_CMD = /^\/start(?:@\w+)?\s+([\w-]{1,64})\s*$/

async function startLink(chat: string, name: string): Promise<void> {
  const threads = projectTopics(chat, name)
  const text = threads.length
    ? `${name}: ${(await Promise.all(threads.map(topicLink))).join('\n')}`
    : `${name} has no topic here yet: it gets one when its session starts${chat === admin() ? ` (/devbox ${name})` : ''}.`
  await api('sendMessage', { chat_id: chat, text })
}

async function route(u: Update): Promise<void> {
  const stop = u.stopped_message_generation
  const msg = u.message ?? u.edited_message ?? u.callback_query?.message
    ?? (stop && { message_id: 0, chat: stop.chat, message_thread_id: stop.message_thread_id })
  if (!msg) return
  if (Object.keys(msg).some(k => k.startsWith('forum_topic_'))) return
  const chat = String(msg.chat.id)
  const allowed = allowedChats().includes(chat)
  if (msg.chat.type === 'private' && allowed) {
    const thread = msg.message_thread_id
    const m = thread == null && typeof msg.text === 'string' ? PROJECTS_CMD.exec(msg.text) : null
    if (m && u.message) {
      // Not awaited: devbox up takes up to a minute and a half, and the poll loop waits for route().
      void projectsCommand(chat, (msg.from as { id?: number } | undefined)?.id?.toString(), m[1], m[2], m[3])
        .catch(err => log(`/${m[1]} failed: ${err}`))
      return
    }
    const plain = plainSessions()[0]
    if (thread == null && plain) {
      write(plain, { type: 'update', update: u })
      return
    }
    const start = thread == null && u.message && typeof msg.text === 'string' ? START_CMD.exec(msg.text) : null
    if (start) return void await startLink(chat, start[1]!)
    if (thread == null) {
      if (u.edited_message || stop) return
      if (u.callback_query) await api('answerCallbackQuery', { callback_query_id: u.callback_query.id, text: 'That session has ended.' })
      else await sessionList(chat)
      return
    }
    const s = ready().find(s => s.threads![chat] === thread)
    if (s) write(s, { type: 'update', update: u })
    else if (!u.edited_message && !stop) await orphanTopic(u, chat, thread)
    return
  }
  // Pairing requests and groups run through the access gate of the newest session.
  const newest = ready()[0]
  if (newest) write(newest, { type: 'update', update: u })
}

let idleTimer: ReturnType<typeof setTimeout> | undefined
// A daemon that stopped reading for another one stays until restarted: devbox would start it again
// after an idle exit, and it would meet the other one and say so again.
let stoppedReading = false
function armIdle(): void {
  clearTimeout(idleTimer)
  if (stoppedReading) return
  idleTimer = setTimeout(() => {
    log('no sessions, exiting')
    shutdown()
  }, IDLE_EXIT_MS)
}

const server = createServer(socket => {
  const s: Session = { socket, connected: Date.now() }
  sessions.add(s)
  clearTimeout(idleTimer)
  let buf = ''
  socket.setEncoding('utf8')
  socket.on('data', chunk => {
    buf += chunk
    for (let i; (i = buf.indexOf('\n')) >= 0;) {
      const line = buf.slice(0, i)
      buf = buf.slice(i + 1)
      let m: { type?: string }
      try {
        m = JSON.parse(line)
      } catch {
        log(`bad line from session: ${line.slice(0, 200)}`)
        continue
      }
      if (m.type === 'hello') void onHello(s, m as Parameters<typeof onHello>[1])
    }
  })
  socket.on('close', () => {
    const wasCurrent = s.plain && plainSessions()[0] === s
    sessions.delete(s)
    if (s.pid) log(`session pid ${s.pid} in ${s.cwd} disconnected`)
    const next = plainSessions()[0]
    if (wasCurrent && next) {
      for (const chat of allowedChats()) {
        void api('sendMessage', { chat_id: chat, text: `💬 ${s.name} ended; this chat now goes to ${next.name}.`, disable_notification: true })
          .catch(err => log(`handover notice to ${chat} failed: ${err}`))
      }
    }
    if (!sessions.size) armIdle()
  })
  socket.on('error', err => log(`socket error: ${err}`))
})

let shuttingDown = false
function shutdown(): void {
  if (shuttingDown) return
  shuttingDown = true
  server.close()
  try {
    if (parseInt(readFileSync(PID_FILE, 'utf8'), 10) === process.pid) {
      rmSync(PID_FILE)
      rmSync(SOCKET, { force: true })
    }
  } catch {}
  process.exit(0)
}
process.on('SIGTERM', shutdown)
process.on('SIGINT', shutdown)
process.on('SIGHUP', shutdown)

// Holding the pid file means any socket left behind belongs to a dead daemon.
rmSync(SOCKET, { force: true })
server.listen(SOCKET, () => log(`listening on ${SOCKET}`))
armIdle()

// Telegram allows one getUpdates poller per bot. A second one (usually devbox or a Claude with
// --channels on another machine with this bot) ends the other's open poll, so both see 409s now and
// then and each gets some of the messages. When 409s keep coming, the daemon that started recently
// stops polling for good, so the one that was there first keeps the bot; that one warns, and says
// when they stopped. A poll after stopping would take messages again, so it stays off until restarted.
class Conflicts {
  static WINDOW_MS = 5 * 60_000
  // A previous daemon's last poll, still open after a restart, makes one or two.
  static COUNT = 4
  static NEW_MS = 10 * 60_000
  private seen: number[] = []
  private warned = false
  constructor(private readonly started: number) {}

  conflict(now: number): 'stop' | 'warn' | undefined {
    this.seen = [...this.seen.filter(t => now - t < Conflicts.WINDOW_MS), now]
    if (this.seen.length < Conflicts.COUNT) return
    if (now - this.started < Conflicts.NEW_MS) return 'stop'
    if (this.warned) return
    this.warned = true
    return 'warn'
  }

  ok(now: number): 'clear' | undefined {
    if (!this.warned || now - this.seen.at(-1)! < Conflicts.WINDOW_MS) return
    this.warned = false
    this.seen = []
    return 'clear'
  }
}

const MACHINE = process.env.DEVBOX_HOST || hostname()
const CONFLICT_NOTES = {
  stop: `⚠️ Another program already reads this bot's messages (Telegram 409), so the daemon on ${MACHINE} stopped reading them: sessions there get no messages. Usually devbox or a Claude with --channels on another machine with this bot. Stop that one, then devbox tg restart on ${MACHINE}; or give one machine its own bot (TG_BOT).`,
  warn: `⚠️ Another program also reads this bot's messages (Telegram 409), so some of yours go to it: they get lost, or answered "This topic has no session". Usually devbox or a Claude with --channels on another machine with this bot. Stop it there (devbox tg down), or give one machine its own bot (TG_BOT).`,
  clear: `✅ No other program has read this bot's messages for 5 minutes: ${MACHINE} reads them alone again.`,
}

function notifyAll(text: string): void {
  log(text)
  for (const chat of allowedChats()) void api('sendMessage', { chat_id: chat, text }).catch(err => log(`notice to ${chat} failed: ${err}`))
}

await me
let offset = 0
const conflicts = new Conflicts(Date.now())
for (let attempt = 0; !shuttingDown;) {
  try {
    const updates = await api<Update[]>('getUpdates', { offset, timeout: 30, allowed_updates: ['message', 'edited_message', 'callback_query', 'stopped_message_generation'] })
    attempt = 0
    const note = conflicts.ok(Date.now())
    if (note) notifyAll(CONFLICT_NOTES[note])
    for (const u of updates) {
      offset = u.update_id + 1
      await route(u).catch(err => log(`update ${u.update_id} failed: ${err}`))
    }
  } catch (err) {
    attempt++
    const conflict = err instanceof ApiError && err.code === 409
    if (!conflict) {
      log(`getUpdates failed: ${err}`)
      await new Promise(r => setTimeout(r, Math.min(1000 * attempt, 15_000)))
      continue
    }
    log('getUpdates 409: another poller holds the token')
    const note = conflicts.conflict(Date.now())
    if (note) notifyAll(CONFLICT_NOTES[note])
    // The sockets stay up: sessions keep running, and a restart here picks the bot up again.
    if (note === 'stop') {
      stoppedReading = true
      clearTimeout(idleTimer)
      break
    }
    await new Promise(r => setTimeout(r, 15_000))
  }
}
