import { randomUUID } from 'node:crypto'

export const name = 'dsh-notifications'
export const inject = ['webServer']

export function apply(ctx) {
  const clients = new Map()
  const recent = []
  const prune = () => {
    while (recent.length && recent[0].expires <= Date.now()) recent.shift()
  }

  function send(res, notice) {
    if (!res.write('data: ' + JSON.stringify(notice) + '\n\n')) res.end()
  }

  ctx.provide('sessionNotifications', {
    publish(sessionId, { title, text, level = 'info', copy, transient = false }) {
      if (!sessionId || !title || typeof text !== 'string') throw new TypeError('Missing notification fields')
      const notice = {
        id: randomUUID(), title: title.slice(0, 120), level,
        copy: copy && { label: copy.label.slice(0, 40), text: copy.text.slice(0, 16384) },
        transient,
        text: text.length > 16384 ? text.slice(0, 16384) + '\n… (truncated)' : text,
      }
      prune()
      if (!transient) recent.push({ sessionId, notice, expires: Date.now() + 300000 })
      if (recent.length > 64) recent.shift()
      for (const [res, id] of clients) if (id === sessionId) send(res, notice)
    },
  })

  const unregister = ctx.webServer.register({
    kind: 'exact', path: '/dsh-notifications', auth: 'required',
    handler(req, res, peer) {
      if (peer?.principal.kind !== 'owner') return res.writeHead(403).end()
      if (req.method !== 'GET') return res.writeHead(405).end()
      const sessionId = new URL(req.url, 'http://localhost').searchParams.get('sessionId')
      if (!sessionId) return res.writeHead(400).end()
      res.writeHead(200, {
        'Content-Type': 'text/event-stream',
        'Cache-Control': 'no-store',
        'X-Accel-Buffering': 'no',
      })
      res.write(': connected\n\n')
      clients.set(res, sessionId)
      const close = () => res.end()
      peer.signal.addEventListener('abort', close, { once: true })
      res.once('close', () => {
        clients.delete(res)
        peer.signal.removeEventListener('abort', close)
      })
      prune()
      for (const item of recent) {
        if (item.sessionId === sessionId && !res.writableEnded) send(res, item.notice)
      }
    },
  })
  const timer = setInterval(() => {
    prune()
    for (const res of clients.keys()) if (!res.write(': keepalive\n\n')) res.end()
  }, 20000)
  ctx.effect(() => () => {
    clearInterval(timer)
    unregister()
    for (const res of clients.keys()) res.end()
  }, "session notifications")
}
