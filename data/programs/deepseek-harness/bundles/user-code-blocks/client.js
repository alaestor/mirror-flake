/**
 * 用户消息里的围栏代码块：默认折叠，点一下展开。
 *
 * 用户消息的正文是按规则逐段解析的（conversation.user.text），普通文本只是
 * 把换行压成一个 span，代码块没有任何样式。这个插件注册一条 user-text 规则：
 * 匹配 ```lang ... ``` 围栏，产出一个 kind='code' 的节点，再给它挂一个默认
 * 折叠的预览组件（摘要一行 + 行数 + 展开按钮），展开后显示完整代码。
 *
 * 纯 JavaScript，没有构建步骤；React 从浏览器模块表里 require。
 */

window.__ModuleLoader__.load({
  id: 'dsh-user-code-blocks',
  factory(require) {
    const React = require('react')
    const h = React.createElement

    const NS = 'dsh-user-code-blocks'
    const STYLE_ID = 'dsh-user-code-blocks-style'
    const PREVIEW_LINES = 1

    const DICT = {
      zh: {
        code: '代码',
        lines: '行',
        expand: '展开代码',
        collapse: '收起代码',
      },
      en: {
        code: 'Code',
        lines: 'lines',
        expand: 'Show code',
        collapse: 'Hide code',
      },
    }

    const CSS = `
.dcbRoot { display: block; margin: 6px 0; border: 1px solid var(--dsw-alias-border-l2, #d8d8d8); border-radius: var(--dsw-radius-sm, 6px); background: var(--dsw-alias-bg-layer-1, rgba(0,0,0,.03)); overflow: hidden; }
.dcbToggle { display: flex; width: 100%; align-items: center; gap: 6px; padding: 5px 8px; border: 0; background: transparent; color: var(--dsw-alias-label-secondary, #555); font: inherit; font-size: 12px; line-height: 1.5; text-align: left; cursor: pointer; }
.dcbToggle:hover { background: var(--dsw-alias-interactive-bg-hover, rgba(0,0,0,.05)); color: var(--dsw-alias-label-primary, #222); }
.dcbToggle:focus-visible { outline: none; box-shadow: inset 0 0 0 2px var(--dsw-focus-ring-color, var(--dsw-alias-brand-primary, #3b82f6)); }
.dcbLang { flex: none; padding: 1px 6px; border-radius: 4px; background: var(--dsw-alias-interactive-bg-hover, rgba(0,0,0,.07)); font-size: 11px; font-weight: 600; text-transform: lowercase; }
.dcbSummary { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; opacity: .75; font-family: var(--dsw-font-markdown-code, ui-monospace, monospace); font-size: 11px; }
.dcbCount { flex: none; opacity: .65; font-size: 11px; }
.dcbCaret { flex: none; opacity: .6; font-size: 11px; }
.dcbBody { border-top: 1px solid var(--dsw-alias-border-l2, #d8d8d8); }
.dcbPre { margin: 0; padding: 8px 10px; overflow: auto; max-height: 40vh; font-family: var(--dsw-font-markdown-code, ui-monospace, monospace); font-size: var(--dsw-font-code-block, 11px); line-height: 1.5; color: var(--dsw-alias-label-primary, #222); white-space: pre; }
`

    /** 复制桌面小部件的思路：样式挂进 head，重复挂载不重复插。 */
    function insertStyles() {
      const existing = document.getElementById(STYLE_ID)
      if (existing !== null) return () => {}
      const element = document.createElement('style')
      element.id = STYLE_ID
      element.textContent = CSS
      document.head.appendChild(element)
      return () => {
        element.remove()
      }
    }

    const FALLBACK = { code: 'Code', lines: 'lines', expand: 'Show code', collapse: 'Hide code' }

    /** 翻译函数：槽位给的 t 优先，缺了就用英文内置回退。 */
    function tString(props, key) {
      const raw = props !== null && typeof props === 'object' && typeof props.t === 'function' ? props.t : undefined
      if (raw !== undefined) {
        try {
          const value = raw(key)
          if (typeof value === 'string' && value !== '' && value !== key) return value
        } catch {
          /* 落到内置回退 */
        }
      }
      return FALLBACK[key] ?? key
    }

    /**
     * 围栏规则：匹配最靠近 `from` 的 ``` 围栏。
     * 返回 kind='code' 的节点；没匹配到返回 undefined。
     */
    const codeRule = {
      id: 'code',
      order: -100,
      match(text, from) {
        const re = /```([A-Za-z0-9_+-]*)[ \t]*\r?\n([\s\S]*?)```/g
        re.lastIndex = from
        const match = re.exec(text)
        if (match === null) return undefined
        if (match.index < from) return undefined
        const start = match.index
        const end = match.index + match[0].length
        if (end <= start) return undefined
        const lang = (match[1] ?? '').toLowerCase()
        let code = match[2] ?? ''
        if (code.endsWith('\n')) code = code.slice(0, -1)
        return { id: 'code', start, end, data: { lang, code } }
      },
    }

    /** 折叠预览本体。 */
    function CodeBlockInner(props) {
      const node = props !== null && typeof props === 'object' ? props.node : undefined
      const data = node !== null && typeof node === 'object' ? node.data : undefined
      const code = data !== null && typeof data === 'object' && typeof data.code === 'string' ? data.code : ''
      const lang = data !== null && typeof data === 'object' && typeof data.lang === 'string' ? data.lang : ''
      const width = code.split('\n').length
      const firstLine = code.split('\n').find((line) => line.trim() !== '') ?? ''
      const [expanded, setExpanded] = React.useState(false)

      const lineCount = `${width} ${tString(props, 'lines')}`
      const langLabel = lang !== '' ? lang : tString(props, 'code')
      const toggleLabel = expanded ? tString(props, 'collapse') : tString(props, 'expand')

      return h(
        'span',
        { className: 'dcbRoot' },
        h(
          'button',
          {
            type: 'button',
            className: 'dcbToggle',
            'aria-expanded': expanded ? 'true' : 'false',
            title: toggleLabel,
            onClick: () => setExpanded((prev) => !prev),
          },
          h('span', { className: 'dcbLang' }, langLabel),
          h('span', { className: 'dcbSummary' }, expanded ? '' : (firstLine || '…')),
          h('span', { className: 'dcbCount' }, lineCount),
          h('span', { className: 'dcbCaret' }, expanded ? '▾' : '▸'),
        ),
        expanded
          ? h('div', { className: 'dcbBody' },
              h('pre', { className: 'dcbPre' }, h('code', { className: 'dcbCode' }, code)))
          : null,
      )
    }

    class Boundary extends React.Component {
      constructor(props) {
        super(props)
        this.state = { failed: false }
      }
      static getDerivedStateFromError() {
        return { failed: true }
      }
      componentDidCatch(error) {
        console.error('[dsh-user-code-blocks] 渲染失败：', error)
      }
      render() {
        return this.state.failed ? null : this.props.children
      }
    }

    function CodeBlock(props) {
      if (props === null || typeof props !== 'object') return null
      const node = props.node
      if (node === null || typeof node !== 'object' || node.id !== 'code') return null
      return h(Boundary, null, h(CodeBlockInner, props))
    }

    return {
      inject: ['slots', 'locale', 'uiConversation'],

      /**
       * 注册字典、样式表、user-text 规则和节点条目。
       * @param {object} ctx - 浏览器侧 Cordis 上下文。
       */
      apply(ctx) {
        const locale = ctx.get('locale')
        const uiConversation = ctx.get('uiConversation')
        if (locale !== undefined && locale !== null && typeof locale.register === 'function') {
          ctx.effect(() => locale.register(NS, DICT), 'user-code-blocks: dictionaries')
        }
        ctx.effect(() => insertStyles(), 'user-code-blocks: styles')

        if (uiConversation !== undefined && uiConversation !== null
          && uiConversation.userText !== undefined && typeof uiConversation.userText.register === 'function') {
          ctx.effect(() => uiConversation.userText.register(codeRule), 'user-code-blocks: rule')
        } else {
          console.warn('[dsh-user-code-blocks] uiConversation.userText 不可用，代码块将不折叠')
        }

        ctx.slots.inject('conversation.user.text.node', () => ctx.slots.register(
          { name: 'conversation.user.text.node', key: 'code', priority: 100 },
          CodeBlock,
        ))
      },
    }
  },
})
