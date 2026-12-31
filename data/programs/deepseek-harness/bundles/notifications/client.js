window.__ModuleLoader__.load({
  id: 'dsh-notifications',
  factory(require) {
    const React = require('react')
    const h = React.createElement
    const dismissed = new Set()
    const button = { cursor: 'pointer', color: 'inherit', font: 'inherit', padding: '3px 7px', borderRadius: 6 }
    const colors = { success: '#269563', error: '#da514d', info: '#5088de' }

    function Notice({ item, dismiss }) {
      const [query, filter] = React.useState('')
      const [copied, setCopied] = React.useState(false)
      const lines = item.text.split('\n')
      const visible = lines.filter(line => line.toLowerCase().includes(query.toLowerCase()))
      return h('article', {
        role: item.level === 'error' ? 'alert' : 'status',
        style: { borderInlineStart: '4px solid ' + (colors[item.level] ?? colors.info), padding: '10px 12px' },
      },
      h('div', { style: { display: 'flex', alignItems: 'center', gap: 6 } },
        h('strong', { style: { flex: 1 } }, item.title),
        h('button', { style: button, onClick: async () => {
          try { await navigator.clipboard.writeText(item.copy?.text ?? item.text); setCopied(true) }
          catch { setCopied(false) }
        } }, copied ? 'Copied' : item.copy?.label ?? 'Copy'),
        h('button', { style: button, onClick: dismiss, 'aria-label': 'Dismiss notification' }, '×')),
      lines.length > 5 && h('input', {
        type: 'search', placeholder: 'Filter lines', value: query, onChange: e => filter(e.target.value),
        style: { width: '100%', marginTop: 6, color: 'inherit', background: 'transparent' },
      }),
      h('pre', { style: { whiteSpace: 'pre-wrap', overflowWrap: 'anywhere', userSelect: 'text',
        font: '12px/1.5 monospace', margin: '6px 0 0', maxHeight: '34vh', overflow: 'auto' } },
      visible.join('\n') || 'No matches'))
    }

    function Inbox({ sessionId }) {
      const [items, update] = React.useState([])
      const panel = React.useRef(null)
      const dismiss = id => {
        dismissed.add(id)
        if (dismissed.size > 256) dismissed.delete(dismissed.values().next().value)
        update(old => old.filter(item => item.id !== id))
      }
      React.useEffect(() => {
        const seen = new Set()
        const timers = new Set()
        const stream = new EventSource('/dsh-notifications?sessionId=' + encodeURIComponent(sessionId))
        stream.onmessage = event => {
          const item = JSON.parse(event.data)
          if (seen.has(item.id) || dismissed.has(item.id)) return
          seen.add(item.id)
          if (seen.size > 256) seen.delete(seen.values().next().value)
          update(old => [item, ...old].slice(0, 20))
          if (item.transient) {
            const timer = setTimeout(() => { timers.delete(timer); dismiss(item.id) }, 6000)
            timers.add(timer)
          }
        }
        return () => { stream.close(); timers.forEach(clearTimeout) }
      }, [sessionId])
      React.useEffect(() => {
        if (items.length) panel.current.showPopover()
      }, [items[0]?.id])
      if (!items.length) return null
      return h(React.Fragment, null,
        h('button', { style: button, onClick: () => panel.current.togglePopover() }, 'Notices · ' + items.length),
        h('section', { popover: 'manual', ref: panel, 'aria-label': 'Session notifications',
          style: { position: 'fixed', inset: '12px 12px auto auto', margin: 0, padding: 0,
            width: 'min(420px, 94vw)', maxHeight: '60vh', overflow: 'auto', border: '1px solid #8885',
            borderRadius: 10, boxShadow: '0 6px 28px #0002', font: '13px/1.45 system-ui',
            background: 'var(--dsw-alias-bg-layer-1, Canvas)', color: 'var(--dsw-alias-label-primary, CanvasText)' } },
        h('button', { style: button, onClick: () => panel.current.hidePopover() }, 'Minimize'),
        items.map(item => h(Notice, { key: item.id, item, dismiss: () => dismiss(item.id) }))))
    }

    return {
      inject: ['slots'],
      apply(ctx) {
        ctx.slots.inject('conversation.composer.dock', () => ctx.slots.register({
          name: 'conversation.composer.dock', id: 'session-notifications', order: 50,
          inject: sessionId => ({ sessionId }),
        }, ({ sessionId }) => h(Inbox, { key: sessionId, sessionId })))
      },
    }
  },
})
