// 模仿真实 dsh-timekeeper 的宿主半侧：声明 inject 需要 webServer / commands。
import { join } from 'node:path'
const name = 'timekeeper'
const inject = ['webServer', 'commands']
function apply(ctx) {
  ctx.effect(() => ctx.webServer.register({ path: '/x' }))
  ctx.tools.register({ name: 'should_not_load', execute: async () => 'x' })
}
export { apply, inject, name }
export const used = join('a', 'b')
