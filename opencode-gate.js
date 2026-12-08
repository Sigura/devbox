// devbox's OpenCode plugin (OPENCODE_GATE, docs/opencode.md): checks by the harness, not by asking the model.
// - After an edit or write: a syntax check of the file; a failure is appended to the tool's result.
// - When a turn ends with files edited: scripts/check.sh, if the project has one; a failure goes back to the model,
//   at most MAX_ROUNDS times per user message.
// - Then, with the devbox-review agent configured (LLM_REVIEWER): another model sees only the user's messages and
//   the diff, in a session of its own; findings go back to the model, at most MAX_ROUNDS times per user message.
// Why the harness: local models told to run checks or reviews stop doing it in long sessions.
import { existsSync, readFileSync } from "node:fs"
import { extname, isAbsolute, join, relative } from "node:path"

const MAX_ROUNDS = 2
const REVIEWER = "devbox-review"
const CHECK_TIMEOUT = "300"
// JSON files whose tools allow comments and trailing commas (JSONC).
const JSONC = /(^|\/)((ts|js)config[^/]*\.json|devcontainer\.json|\.vscode\/[^/]+\.json|\.eslintrc\.json|\.babelrc\.json)$/

// The files an edit names: apply_patch, which OpenCode gives gpt- models instead of edit and write,
// names them inside its patch.
function edits(tool, args) {
  if (tool === "edit" || tool === "write") return args?.filePath ? [args.filePath] : []
  if (tool !== "apply_patch" || typeof args?.patchText !== "string") return null
  // "*** Move to:" right after an update renames that file.
  const files = []
  for (const m of args.patchText.matchAll(/^\*\*\* (Add File|Update File|Move to): (.+)$/gm)) {
    if (m[1] === "Move to") files[files.length - 1] = m[2].trim()
    else files.push(m[2].trim())
  }
  return files
}

function tail(text, n) {
  return text.length > n ? "…" + text.slice(-n) : text
}

export const DevboxGate = async ({ client, $, directory }) => {
  const sessions = new Map()
  const ours = new Set()
  const pending = new Map()
  let reviewer = false

  const state = (id) => {
    if (!sessions.has(id)) sessions.set(id, { edited: false, busy: false, checks: 0, reviews: 0, asks: [] })
    return sessions.get(id)
  }

  async function syntax(file) {
    const ext = extname(file).toLowerCase()
    let first = ""
    try {
      first = readFileSync(file, "utf8").split("\n", 1)[0]
    } catch {
      return null
    }
    if (ext === ".sh" || ext === ".bash" || /^#!.*\b(ba)?sh\b/.test(first)) {
      const r = await $`bash -n ${file}`.nothrow().quiet()
      if (r.exitCode !== 0) return r.stderr.toString().trim()
      const sc = await $`command -v shellcheck`.nothrow().quiet()
      if (sc.exitCode !== 0) return null
      const s = await $`shellcheck -S error ${file}`.nothrow().quiet()
      return s.exitCode === 0 ? null : s.stdout.toString().trim()
    }
    if (ext === ".py") {
      const r = await $`python3 -c ${"import sys; compile(open(sys.argv[1]).read(), sys.argv[1], 'exec')"} ${file}`
        .nothrow()
        .quiet()
      return r.exitCode === 0 ? null : r.stderr.toString().trim().split("\n").slice(-4).join("\n")
    }
    if (ext === ".json" && !JSONC.test(file)) {
      try {
        JSON.parse(readFileSync(file, "utf8"))
      } catch (e) {
        return `${file}: ${e.message}`
      }
    }
    return null
  }

  // Synthetic: the harness's text in the user's place, which Telegram's bridge doesn't take for someone typing.
  async function say(id, text, noReply = false) {
    const r = await client.session.prompt({ path: { id }, body: { noReply, parts: [{ type: "text", text, synthetic: true }] } })
    if (r.error) throw new Error(`prompt failed: ${JSON.stringify(r.error)}`)
  }

  async function check() {
    if (!existsSync(join(directory, "scripts", "check.sh"))) return null
    const r = await $`timeout ${CHECK_TIMEOUT} bash scripts/check.sh`.cwd(directory).nothrow().quiet()
    if (r.exitCode === 0) return null
    const out = tail((r.stdout.toString() + r.stderr.toString()).trim(), 6000)
    const why = r.exitCode === 124 ? `timed out after ${CHECK_TIMEOUT} s` : `failed (exit ${r.exitCode})`
    return `scripts/check.sh ${why} after your edits. Fix the cause (not the check), then stop:\n\`\`\`\n${out}\n\`\`\``
  }

  async function diff() {
    const git = await $`git rev-parse --is-inside-work-tree`.cwd(directory).nothrow().quiet()
    if (git.exitCode !== 0) return ""
    let text = (await $`git diff HEAD`.cwd(directory).nothrow().quiet()).stdout.toString()
    const others = (await $`git ls-files --others --exclude-standard`.cwd(directory).nothrow().quiet()).stdout
      .toString()
      .split("\n")
      .filter(Boolean)
    for (const f of others) {
      try {
        text += `\n=== new file ${f}\n${readFileSync(join(directory, f), "utf8")}`
      } catch {
        text += `\n=== new file ${f} (unreadable)`
      }
    }
    return tail(text, 60000)
  }

  async function review(id, s) {
    const changes = await diff()
    if (!changes.trim()) return null
    const child = await client.session.create({ body: { parentID: id, title: "devbox review" } })
    if (child.error) throw new Error(`review session: ${JSON.stringify(child.error)}`)
    ours.add(child.data.id)
    const task = tail(s.asks.join("\n---\n"), 6000)
    const r = await client.session.prompt({
      path: { id: child.data.id },
      body: { agent: REVIEWER, parts: [{ type: "text", text: `Task:\n${task}\n\nChanges:\n${changes}` }] },
    })
    if (r.error) throw new Error(`review: ${JSON.stringify(r.error)}`)
    const verdict = (r.data?.parts ?? [])
      .filter((p) => p.type === "text")
      .map((p) => p.text)
      .join("\n")
      .trim()
    if (!verdict || /^ok\.?$/i.test(verdict)) return null
    return (
      "An independent reviewer (another model, given only the task and the diff) reports:\n" +
      verdict +
      "\nFix the findings you agree with and say in one line why you skip the others."
    )
  }

  async function gate(id) {
    const s = state(id)
    if (s.busy || !s.edited || ours.has(id)) return
    s.busy = true
    try {
      const info = await client.session.get({ path: { id } })
      if (info.data?.parentID) return
      while (s.edited) {
        s.edited = false
        const failed = await check()
        if (failed) {
          if (s.checks >= MAX_ROUNDS) {
            await say(id, `devbox gate: scripts/check.sh still fails after ${MAX_ROUNDS} fix rounds; left to you.`, true)
            return
          }
          s.checks++
          await say(id, failed)
          continue
        }
        if (!reviewer || s.reviews >= MAX_ROUNDS) return
        const findings = await review(id, s)
        if (!findings) return
        s.reviews++
        await say(id, findings)
      }
    } finally {
      s.busy = false
    }
  }

  return {
    config: async (cfg) => {
      reviewer = Boolean(cfg.agent?.[REVIEWER])
    },
    "chat.message": async (input, output) => {
      const s = state(input.sessionID)
      if (s.busy) return
      s.checks = 0
      s.reviews = 0
      const text = (output.parts ?? [])
        .filter((p) => p.type === "text" && !p.synthetic)
        .map((p) => p.text)
        .join("\n")
      if (text) s.asks.push(text)
    },
    "tool.execute.before": async (input, output) => {
      const files = edits(input.tool, output.args)
      if (files) pending.set(input.callID, files)
    },
    "tool.execute.after": async (input, output) => {
      if (!pending.has(input.callID)) return
      const files = pending.get(input.callID)
      pending.delete(input.callID)
      if (!files.length) return
      state(input.sessionID).edited = true
      for (const p of files) {
        const file = isAbsolute(p) ? p : join(directory, p)
        const err = await syntax(file)
        if (err) output.output = `${output.output ?? ""}\n\nSyntax check failed for ${relative(directory, file)}, fix it:\n${tail(err, 3000)}`
      }
    },
    event: async ({ event }) => {
      if (event.type !== "session.idle") return
      await gate(event.properties.sessionID).catch((e) => console.error(`devbox gate: ${e.stack ?? e}`))
    },
  }
}
