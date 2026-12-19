// @deepseek-ai/dsh-tools 适配层（Resources/node/shims/dsh-tools）的 Node 测试。
// 运行：node --test Tests/Node/*.test.mjs

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const shimURL = pathToFileURL(join(here, '..', '..', 'MinisKit', 'Resources', 'node', 'shims', 'dsh-tools', 'index.js')).href
const shim = await import(shimURL)

test('parameters DSL → JSON Schema：required 提升到父级，type 投影正确', () => {
  const schema = shim.parameterSchemaSpecToJsonSchema({
    path: { type: 'string', required: true, description: '路径' },
    limit: { type: 'integer' },
    tags: { type: 'array', items: { type: 'string' } },
    options: { type: 'object', additionalProperties: false, properties: { deep: { type: 'boolean', required: true } } },
    anything: { type: 'json' },
    choice: { oneOf: [{ type: 'string' }, { type: 'number' }] },
  })
  assert.equal(schema.type, 'object')
  assert.deepEqual(schema.required, ['path'])
  assert.equal(schema.properties.path.type, 'string')
  assert.equal(schema.properties.limit.type, 'integer')
  assert.deepEqual(schema.properties.tags, { type: 'array', items: { type: 'string' } })
  assert.equal(schema.properties.options.additionalProperties, false)
  assert.deepEqual(schema.properties.options.required, ['deep'])
  assert.deepEqual(schema.properties.anything, {}, 'json 节点应投影成无约束 schema')
  assert.equal(schema.properties.choice.oneOf.length, 2)
})

test('不认识的 type 要报作者错误，不是悄悄放过', () => {
  assert.throws(() => shim.parameterSchemaSpecToJsonSchema({ x: { type: 'date' } }), /type 不支持/)
})

test('validateJsonSchemaValue：类型、必填、枚举、additionalProperties、oneOf', () => {
  const schema = shim.parameterSchemaSpecToJsonSchema({
    text: { type: 'string', required: true },
    mode: { type: 'string', enum: ['a', 'b'] },
    nested: { type: 'object', additionalProperties: false, properties: { n: { type: 'number', required: true } } },
  })
  assert.deepEqual(shim.validateJsonSchemaValue(schema, { text: 'ok', mode: 'a', nested: { n: 1 } }, ''), [])
  assert.match(shim.validateJsonSchemaValue(schema, {}, '')[0], /text/)
  assert.match(shim.validateJsonSchemaValue(schema, { text: 1 }, '')[0], /应该是 string/)
  assert.match(shim.validateJsonSchemaValue(schema, { text: 'a', mode: 'c' }, '')[0], /枚举/)
  assert.match(shim.validateJsonSchemaValue(schema, { text: 'a', nested: { n: 1, extra: true } }, '')[0], /未声明的字段/)

  const oneOf = { oneOf: [{ type: 'string' }, { type: 'integer' }] }
  assert.equal(shim.validateJsonSchemaValue(oneOf, 'x', '').length, 0)
  assert.equal(shim.validateJsonSchemaValue(oneOf, true, '').length, 1)
})

test('defineTool 产出的定义与 DSH 契约一致，execute 前校验参数', async () => {
  const tool = shim.defineTool({
    name: 'demo',
    description: '演示',
    parameters: { text: { type: 'string', required: true } },
    output: {
      schema: { type: 'string' },
      render: (args, value) => [{ type: 'text', text: value.toUpperCase() + ':' + args.text }],
    },
    async execute(args) { return args.text },
  })
  assert.equal(tool.name, 'demo')
  assert.equal(tool.description, '演示')
  assert.equal(tool.parameters.type, 'object')
  assert.deepEqual(tool.parameters.required, ['text'])

  const value = await tool.execute({ text: 'hi' }, {})
  assert.equal(value, 'hi')
  assert.deepEqual(tool.output.render({ text: 'hi' }, value), [{ type: 'text', text: 'HI:hi' }])

  await assert.rejects(() => tool.execute({}, {}), (e) => {
    assert.equal(e.name, 'ToolArgsError')
    assert.equal(e.code, 'INVALID_ARGS')
    assert.ok(Array.isArray(e.violations) && e.violations.length === 1)
    return true
  })

  // 没有 render 时给出文本回退
  const plain = shim.defineTool({
    name: 'plain',
    description: '',
    parameters: {},
    output: { schema: { type: 'json' } },
    async execute() { return { a: 1 } },
  })
  assert.deepEqual(plain.output.render({}, { a: 1 }), [{ type: 'text', text: '{"a":1}' }])

  assert.throws(() => shim.defineTool({ name: 'x', description: '', parameters: {} }), /execute/)
  assert.throws(() => shim.defineTool({ name: 'x', description: '', parameters: {}, execute() {}, timeoutMs: 0 }), /timeoutMs/)
})
