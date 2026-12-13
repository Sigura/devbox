/**
 * Telegram's rich messages (Bot API 10.1) and what a reply or a quote refers to: plain functions
 * ours.ts imports, apart from the bot so tests can run them. tg-patch.sh installs this file beside it.
 */

import { COPY_MAX } from './chat-core.ts'

// The docs cap a rich message at 32768 "UTF-8 characters" without saying whether markup counts;
// UTF-8 bytes with some room is safe either way.
export const RICH_MAX_BYTES = 32_000
export const EARLIER_MAX = 1500

type Obj = Record<string, any>

// RichText: a string, an array of RichText, or a typed object whose text is RichText again.
export function richText(t: unknown): string {
  if (typeof t === 'string') return t
  if (Array.isArray(t)) return t.map(richText).join('')
  if (!t || typeof t !== 'object') return ''
  const o = t as Obj
  switch (o.type) {
    case 'custom_emoji': return String(o.alternative_text ?? '')
    case 'mathematical_expression': return String(o.expression ?? '')
    case 'button': return richText(o.button?.text)
    case 'anchor': return ''
    default: return richText(o.text)
  }
}

function caption(c: Obj | undefined): string {
  return c ? richText(c.text) : ''
}

function blockText(b: Obj): string {
  switch (b.type) {
    case 'divider': return '---'
    case 'anchor': case 'buttons': return ''
    case 'mathematical_expression': return String(b.expression ?? '')
    case 'heading': case 'paragraph': case 'pre': case 'footer': case 'pullquote': return richText(b.text)
    case 'list':
      return (b.items as Obj[] ?? []).map(it => {
        const box = it.has_checkbox ? (it.is_checked ? '[x] ' : '[ ] ') : ''
        return `${it.label ?? '•'} ${box}${blocksText(it.blocks)}`
      }).join('\n')
    case 'blockquote': case 'expandable_blockquote':
      return blocksText(b.blocks).split('\n').map(l => `> ${l}`).join('\n')
    case 'table':
      return (b.cells as Obj[][] ?? []).map(row => row.map(c => richText(c.text)).join(' | ')).join('\n')
    case 'details': return [richText(b.summary), blocksText(b.blocks)].filter(Boolean).join('\n')
    case 'collage': case 'slideshow': return [blocksText(b.blocks), caption(b.caption)].filter(Boolean).join('\n')
    case 'map': return caption(b.caption) || '[map]'
    default: return caption(b.caption) || (b.text != null ? richText(b.text) : `[${b.type}]`)
  }
}

function blocksText(blocks: unknown): string {
  return (Array.isArray(blocks) ? blocks as Obj[] : []).map(blockText).filter(Boolean).join('\n\n')
}

// A rich message has no text: its blocks as plain text, for anything that reads a message back.
export function richToText(rich: { blocks?: unknown } | undefined): string {
  return rich ? blocksText(rich.blocks) : ''
}

export function messageText(m: Obj | undefined): string {
  if (!m) return ''
  return m.text ?? m.caption ?? richToText(m.rich_message)
}

// What a message replies to or quotes, for Claude to read before the message. A message in a topic
// replies to the topic's creation message, which says nothing.
export function earlier(m: Obj, botUsername: string): { id: number; author: string; text: string } | undefined {
  const r = m.reply_to_message as Obj | undefined
  if (!r || r.forum_topic_created) return undefined
  const text = (m.quote?.text || richText(m.quote?.rich_texts) || messageText(r)).trim()
  if (!text) return undefined
  const from = r.from as Obj | undefined
  const author = from?.username && from.username === botUsername ? 'you' : from?.username ?? from?.first_name ?? 'unknown'
  const clipped = text.length > EARLIER_MAX ? text.slice(0, EARLIER_MAX) + '…' : text
  return { id: r.message_id, author, text: clipped }
}

const FENCE = /^\s*(```|~~~)/

// Paragraphs separated by blank lines; a fenced code block or a <details> block stays in one.
function paragraphs(md: string): string[] {
  const out: string[] = []
  let cur: string[] = []
  let fence = false
  let details = 0
  for (const line of md.split('\n')) {
    if (FENCE.test(line)) fence = !fence
    else if (!fence) details = Math.max(0, details + (line.match(/<details[\s>]/g)?.length ?? 0) - (line.match(/<\/details>/g)?.length ?? 0))
    if (!fence && !details && !line.trim()) {
      if (cur.length) out.push(cur.join('\n'))
      cur = []
    } else cur.push(line)
  }
  if (cur.length) out.push(cur.join('\n'))
  return out
}

const bytes = (s: string) => Buffer.byteLength(s)

function splitLine(line: string, max: number): string[] {
  const out: string[] = []
  let cur = ''
  for (const ch of line) {
    if (bytes(cur + ch) > max) {
      out.push(cur)
      cur = ''
    }
    cur += ch
  }
  return [...out, cur]
}

// A paragraph over the cap goes by lines; a code block cut in pieces closes and reopens its fence.
function splitParagraph(p: string, max: number): string[] {
  const fence = FENCE.exec(p)?.[1]
  const open = fence ? p.split('\n')[0]! + '\n' : ''
  const room = max - bytes(open) - 4
  const out: string[] = []
  let cur = ''
  for (const line of p.split('\n').flatMap(l => splitLine(l, room))) {
    const next = cur ? `${cur}\n${line}` : line
    if (cur && bytes(next) > room) {
      out.push(cur)
      cur = line
    } else cur = next
  }
  if (cur) out.push(cur)
  if (!fence) return out
  return out.map((s, i) => `${i ? open : ''}${s}${i < out.length - 1 ? `\n${fence}` : ''}`)
}

// Rich messages over the cap: split on paragraphs, each piece a message of its own.
export function splitMarkdown(md: string, max = RICH_MAX_BYTES): string[] {
  if (bytes(md) <= max) return [md]
  const out: string[] = []
  let cur = ''
  for (const p of paragraphs(md).flatMap(p => bytes(p) > max ? splitParagraph(p, max) : [p])) {
    const next = cur ? `${cur}\n\n${p}` : p
    if (cur && bytes(next) > max) {
      out.push(cur)
      cur = p
    } else cur = next
  }
  if (cur) out.push(cur)
  return out
}

// The 📋 Copy button's text for a markdown reply: its only fenced code block, when that is short.
export function markdownCopy(md: string): string | undefined {
  const blocks = [...md.matchAll(/^\s*(```|~~~)[^\n]*\n([\s\S]*?)\n\s*\1\s*$/gm)]
  if (blocks.length !== 1) return undefined
  const text = blocks[0]![2]!.trim()
  return text && text.length <= COPY_MAX ? text : undefined
}
