import yaml from 'yaml'
export const name = 'lumo-fixture-missing-dep'
export function apply(ctx) { ctx.tools.register({ name: 'x', execute: async () => String(yaml) }) }
