export const name = 'lumo-fixture-nested'
export function apply(ctx) {
  ctx.tools.register({
    name: 'ping',
    description: '返回 pong',
    execute: async (args) => 'pong:' + JSON.stringify(args || {}),
  })
}
