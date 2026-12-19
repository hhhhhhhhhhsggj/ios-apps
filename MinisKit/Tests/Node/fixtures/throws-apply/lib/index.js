export const name = 'dsh-model'
export const inject = []
export function apply(ctx) {
  ctx.webServer.register({ path: '/api' })
}
