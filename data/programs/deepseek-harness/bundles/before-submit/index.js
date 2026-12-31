export const name = 'dsh-before-submit'
export const inject = ['agents']

export function apply(ctx) {
  ctx.on('agent/pre-step', async (step, next) => {
    // Only freshly claimed owner input, never history, subagent tasks or injected context.
    const prompts = step.messages.filter(({ source }) =>
      source.kind === 'user' && source.rpcId !== undefined && source.principal === undefined)
    if (!prompts.length || step.signal.aborted) return next()

    const decision = await next()
    if (decision.kind !== 'enter' || step.signal.aborted) return decision
    const admitted = prompts.filter(prompt => decision.messages.some(message => message.id === prompt.id))
    if (!admitted.length) return decision
    return ctx.waterfall('session/before-submit', { ...step, prompts: admitted }, () => decision)
  })
}
