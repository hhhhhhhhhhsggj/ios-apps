// DSH 插件宿主的测试夹具（我们自己写的合成插件，按 dsh-Go 真实协议的最小样例，不含任何第三方代码）。
// 真实插件就是这样写：import { defineTool } from '@deepseek-ai/dsh-tools'。

import { defineTool } from '@deepseek-ai/dsh-tools'

export const name = 'lumo-fixture-sample'
export const inject = ['tools']

export function apply(ctx) {
  // 1) defineTool 风格（真实 DSH 插件的标准写法）
  ctx.tools.register(defineTool({
    name: 'echo.upper case',
    description: '把 text 转成大写。',
    parameters: {
      text: { type: 'string', required: true, description: '要转换的文本' },
      times: { type: 'integer', description: '重复次数，默认 1' },
    },
    output: {
      schema: { type: 'string' },
      render: (_args, value) => [{ type: 'text', text: `结果：${value}` }],
    },
    async execute(args) {
      const times = Math.max(1, Math.min(5, Number(args.times) || 1))
      return Array(times).fill(String(args.text).toUpperCase()).join('|')
    },
  }))

  ctx.tools.register(defineTool({
    name: 'boom',
    description: '总是抛错，用来验证失败原因。',
    parameters: {},
    output: {
      schema: { type: 'string' },
      render: (_a, v) => [{ type: 'text', text: String(v) }],
    },
    async execute() {
      throw new Error('fixture 故意失败')
    },
  }))

  // 2) 手写 JSON Schema + handler 的另一种常见写法
  ctx.tools.register({
    name: 'sum_numbers',
    description: '把 numbers 数组求和。',
    parameters: {
      type: 'object',
      properties: { numbers: { type: 'array', items: { type: 'number' } } },
      required: ['numbers'],
    },
    handler: async (args) => {
      const list = Array.isArray(args.numbers) ? args.numbers : []
      return { total: list.reduce((a, b) => a + Number(b || 0), 0), count: list.length }
    },
  })

  // 3) 需要 Lumo 没有的服务的 inject：回调不该执行，工具不该出现
  ctx.inject(['dshGo'], () => {
    ctx.tools.register({
      name: 'never_registered',
      description: '不应该出现',
      schema: { type: 'object', properties: {}, required: [] },
      execute: async () => 'no',
    })
  })
}
