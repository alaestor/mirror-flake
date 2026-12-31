import { createUserMessage } from '@deepseek-ai/dsh-llm'
import { execFile } from 'node:child_process'
import { isAbsolute } from 'node:path'

export const name = 'dsh-agent-directives'
export const inject = ['workingDirectory', 'sessionNotifications']

function dispatch(prompt, cwd) {
  const bin = process.env.AGENT_DIRECTIVES_BIN
  if (!isAbsolute(bin ?? '') || !isAbsolute(cwd ?? '')) {
    throw new Error('Missing directive runner or session working directory.')
  }
  return new Promise((resolve, reject) => {
    const child = execFile(bin, ['hook', 'dsh'], { cwd, maxBuffer: 4 << 20 }, (error, stdout, stderr) => {
      if (error) return reject(new Error(stderr.trim() || 'Directive runner failed.'))
      try {
        const result = JSON.parse(stdout)
        resolve(result)
      } catch {
        reject(new Error('Invalid directive runner response.'))
      }
    })
    child.stdin.on('error', error => reject(new Error(error.message)))
    child.stdin.end(JSON.stringify({ hook_event_name: 'UserPromptSubmit', prompt, cwd }))
  })
}

export function apply(ctx) {
  ctx.on('session/before-submit', async ({ agent, prompts, signal }, next) => {
    const prompt = prompts.flatMap(message => message.content)
      .filter(part => part.type === 'text').map(part => part.text).join('\n')
    if (!prompt.includes('^^')) return next()
    const decision = await next()
    if (decision.kind !== 'enter' || signal.aborted) return decision
    try {
      if (ctx.workingDirectory.host(agent.session)) throw new Error('Directives require a local DSH execution host.')
      const cwd = await ctx.workingDirectory.ensure(agent, signal)
      signal.throwIfAborted()
      const result = await dispatch(prompt, cwd)
      const { receipt, context: text, ok, displayed } = result
      const path = ok && receipt.split('\n').find(line => line.startsWith('/'))
      if (receipt) ctx.sessionNotifications.publish(agent.session.id, {
        level: ok ? 'success' : displayed ? 'info' : 'error',
        title: ok ? 'Directives completed' : displayed ? 'Directives' : 'Directive failed',
        text: receipt,
        transient: ok && !path,
        copy: path ? { label: 'Copy path', text: path } : undefined,
      })
      if (!ok) return { kind: 'reject' }
      if (!text) return decision
      const context = createUserMessage({
        source: { kind: name, form: 'notice', summary: 'Directive context' },
        content: [{ type: 'text', text }],
      })
      return { ...decision, messages: [...decision.messages, context] }
    } catch (error) {
      ctx.sessionNotifications.publish(agent.session.id, { level: 'error', title: 'Directive failed', text: error.message })
      return { kind: 'reject' }
    }
  })
}
