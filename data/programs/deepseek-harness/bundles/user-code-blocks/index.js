/**
 * 宿主半区：界面能力全在浏览器半区，这里只做空壳元数据。
 */

/** 插件名（诊断日志里显示）。 */
export const name = 'dsh-user-code-blocks'

/** 与 package.json 对齐。 */
export const VERSION = '1.0.0'

/**
 * 插件入口。宿主侧没有要做的事。
 * @param ctx - Cordis 上下文。
 */
export function apply(ctx) {
  ctx.logger?.('dsh-user-code-blocks')?.info?.('[dsh-user-code-blocks] 宿主半为空壳，界面在浏览器半区')
}
