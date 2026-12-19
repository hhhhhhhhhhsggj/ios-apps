// Lumo 的 @deepseek-ai/dsh-tools 适配层（ESM）。
//
// 为什么需要它：真实 DSH 插件在自己的包里 `import { defineTool } from '@deepseek-ai/dsh-tools'`，
// 这个包由 DSH 宿主提供（不是插件依赖）。Lumo 没有 DSH 本体，也没有安装 npm 依赖，
// 所以把这一份「只做定义与参数校验」的最小实现放进 dsh/node_modules/@deepseek-ai/dsh-tools，
// 让 Node 的正常模块解析找到它。
//
// 依据（已核对 ccch1mneyyy/dsh-Go 的 docs/plugins/*、examples/plugins/* 与
// @deepseek-ai/dsh-tools 0.3.0-rc.4 的 schema.ts / contracts.ts）：
//   - parameters 是「统一 schema DSL」：{ 字段名: { type, required?: true, description?, enum?, const?, items?, properties?, additionalProperties?, oneOf? } }
//     type 支持 string / number / integer / boolean / null / array / object / json / oneOf。
//     `json` 是只用于作者的节点，投影成不带约束的 JSON Schema（{}）。
//   - defineTool 把 DSL 编成标准 JSON Schema（root: {type:'object', properties, required}），
//     并在 execute 前校验参数，不合法抛 ToolArgsError（code INVALID_ARGS）。
//   - output.render(args, value) 返回 ContentBlock[]（如 {type:'text', text}）。
//
// 这里不实现 ctx.tools / 注册表 / 策略 / 执行管线 —— 那些属于宿主，由 Lumo 的
// dsh-host.mjs 严格按同一份 ToolDefinition 契约做（register / execute / render）。
// 本文件不发网络请求、不读写文件、不执行外部代码。

const ANNOTATIONS = ['description', 'title', 'default', 'examples']

function isRecord(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v)
}

function authorError(message) {
  const e = new Error(message)
  e.name = 'JsonSchemaError'
  return e
}

function copyAnnotations(input, out) {
  for (const key of ANNOTATIONS) {
    if (Object.prototype.hasOwnProperty.call(input, key)) out[key] = input[key]
  }
  return out
}

/** 把 DSH 的统一 schema DSL 编成标准 JSON Schema 节点。 */
export function compileValueSchemaSpec(spec, path = 'schema', allowRequired = false) {
  if (!isRecord(spec)) throw authorError(`${path} 必须是 schema 对象`)
  const out = {}
  copyAnnotations(spec, out)
  if (Object.prototype.hasOwnProperty.call(spec, 'oneOf')) {
    if (!Array.isArray(spec.oneOf) || spec.oneOf.length < 2) {
      throw authorError(`${path}.oneOf 必须是至少两个分支的数组`)
    }
    if (Object.prototype.hasOwnProperty.call(spec, 'type')) {
      throw authorError(`${path} 不能同时写 type 与 oneOf`)
    }
    out.oneOf = spec.oneOf.map((branch, i) => compileValueSchemaSpec(branch, `${path}.oneOf[${i}]`, false))
    return out
  }
  const type = spec.type
  switch (type) {
    case 'json':
      // 作者专用的无约束节点，投影成不带约束的 JSON Schema。
      return out
    case 'object': {
      out.type = 'object'
      out.additionalProperties = spec.additionalProperties === true
      if (Object.prototype.hasOwnProperty.call(spec, 'properties')) {
        const { properties, required } = compilePropertyMap(spec.properties, `${path}.properties`)
        out.properties = properties
        if (required.length > 0) out.required = required
      }
      return out
    }
    case 'array':
      out.type = 'array'
      if (Object.prototype.hasOwnProperty.call(spec, 'items')) {
        out.items = compileValueSchemaSpec(spec.items, `${path}.items`, false)
      }
      return out
    case 'string':
    case 'number':
    case 'integer':
    case 'boolean':
    case 'null':
      out.type = type
      if (Object.prototype.hasOwnProperty.call(spec, 'enum')) {
        if (!Array.isArray(spec.enum)) throw authorError(`${path}.enum 必须是数组`)
        out.enum = spec.enum.slice()
      }
      if (Object.prototype.hasOwnProperty.call(spec, 'const')) out.const = spec.const
      return out
    default:
      throw authorError(
        `${path}.type 不支持：${String(type)}（支持 string/number/integer/boolean/null/array/object/json，或用 oneOf）`
      )
  }
}

function compilePropertyMap(map, path) {
  if (!isRecord(map)) throw authorError(`${path} 必须是对象（字段名 → schema）`)
  const properties = {}
  const required = []
  for (const key of Object.keys(map)) {
    const spec = map[key]
    properties[key] = compileValueSchemaSpec(spec, `${path}.${key}`, true)
    if (isRecord(spec) && spec.required === true) required.push(key)
  }
  return { properties, required }
}

/** parameters DSL → 隐式开放对象根的 JSON Schema。 */
export function parameterSchemaSpecToJsonSchema(spec) {
  const { properties, required } = compilePropertyMap(spec || {}, 'parameters')
  const schema = { type: 'object', properties }
  if (required.length > 0) schema.required = required
  return schema
}

/** 输出/嵌套值 schema DSL → JSON Schema。 */
export function valueSchemaSpecToJsonSchema(spec) {
  return compileValueSchemaSpec(spec === undefined ? { type: 'json' } : spec, 'schema', false)
}

export class ToolArgsError extends Error {
  constructor(violations) {
    const list = Array.isArray(violations) ? violations : [String(violations)]
    super(`invalid arguments: ${list.join('; ')}`)
    this.name = 'ToolArgsError'
    this.code = 'INVALID_ARGS'
    this.violations = list
  }
}

function typeOf(value) {
  if (value === null) return 'null'
  if (Array.isArray(value)) return 'array'
  if (typeof value === 'number') return Number.isInteger(value) ? 'integer' : 'number'
  return typeof value
}

function matchesType(value, type) {
  const actual = typeOf(value)
  if (type === 'number') return actual === 'number' || actual === 'integer'
  return actual === type
}

function deepEqual(a, b) {
  if (a === b) return true
  if (typeof a !== typeof b) return false
  if (a === null || b === null) return false
  if (typeof a !== 'object') return false
  try {
    return JSON.stringify(a) === JSON.stringify(b)
  } catch {
    return false
  }
}

/**
 * 校验一个值是否符合 JSON Schema 子集。
 * @returns {string[]} 违规列表；空数组表示通过。
 */
export function validateJsonSchemaValue(schema, value, path = 'value') {
  if (!isRecord(schema)) return []
  const violations = []

  if (Array.isArray(schema.oneOf)) {
    const passing = schema.oneOf.filter((branch) => validateJsonSchemaValue(branch, value, path).length === 0)
    if (passing.length !== 1) violations.push(`${path}: 必须正好符合 oneOf 的一个分支（当前符合 ${passing.length} 个）`)
    return violations
  }

  if (typeof schema.type === 'string' && !matchesType(value, schema.type)) {
    violations.push(`${path}: 应该是 ${schema.type}，实际是 ${typeOf(value)}`)
    return violations
  }

  if (Array.isArray(schema.enum) && !schema.enum.some((item) => deepEqual(item, value))) {
    violations.push(`${path}: 不在允许的枚举里`)
  }
  if (Object.prototype.hasOwnProperty.call(schema, 'const') && !deepEqual(schema.const, value)) {
    violations.push(`${path}: 必须等于 ${JSON.stringify(schema.const)}`)
  }

  if (Array.isArray(value)) {
    if (typeof schema.minItems === 'number' && value.length < schema.minItems) {
      violations.push(`${path}: 至少 ${schema.minItems} 项`)
    }
    if (typeof schema.maxItems === 'number' && value.length > schema.maxItems) {
      violations.push(`${path}: 最多 ${schema.maxItems} 项`)
    }
    if (isRecord(schema.items)) {
      value.forEach((item, i) => {
        violations.push(...validateJsonSchemaValue(schema.items, item, `${path}[${i}]`))
      })
    }
  }

  if (isRecord(value)) {
    const props = isRecord(schema.properties) ? schema.properties : {}
    if (Array.isArray(schema.required)) {
      for (const key of schema.required) {
        if (!Object.prototype.hasOwnProperty.call(value, key)) violations.push(`${path}.${key}: 必填`)
      }
    }
    for (const key of Object.keys(value)) {
      if (Object.prototype.hasOwnProperty.call(props, key)) {
        violations.push(...validateJsonSchemaValue(props[key], value[key], `${path}.${key}`))
      } else if (schema.additionalProperties === false) {
        violations.push(`${path}.${key}: 未声明的字段`)
      }
    }
  }

  return violations
}

/** 校验参数（DSL 入口）。 */
export function validateArgs(spec, args) {
  return validateJsonSchemaValue(parameterSchemaSpecToJsonSchema(spec), args, '')
}

/**
 * 按 DSH 的契约构造一个 ToolDefinition（宿主 dsh-host.mjs 直接执行它）。
 * 与官方 defineTool 一致：execute 前用编译好的 JSON Schema 校验参数。
 */
export function defineTool(options) {
  if (!isRecord(options)) throw new TypeError('defineTool(options) 需要一个对象')
  if (typeof options.name !== 'string' || options.name.trim() === '') {
    throw new TypeError('defineTool: 缺少 name')
  }
  if (typeof options.execute !== 'function') {
    throw new TypeError(`defineTool(${options.name}): 缺少 execute 函数`)
  }
  if (options.timeoutMs !== undefined && (!Number.isFinite(options.timeoutMs) || options.timeoutMs <= 0)) {
    throw new Error(`defineTool(${options.name}): timeoutMs 必须是正有限数`)
  }

  const parameters = parameterSchemaSpecToJsonSchema(options.parameters || {})
  const outputSpec = isRecord(options.output) ? options.output : {}
  const tool = {
    name: options.name,
    description: typeof options.description === 'string' ? options.description : '',
    parameters,
    // 标记来源：Lumo 宿主会优先用 output.render 生成模型可读文本。
    __lumoDefineTool: true,
  }

  const validated = (args) => {
    const violations = validateJsonSchemaValue(parameters, args === undefined ? {} : args, '')
    if (violations.length > 0) throw new ToolArgsError(violations)
    return args === undefined ? {} : args
  }

  tool.output = {}
  if (Object.prototype.hasOwnProperty.call(outputSpec, 'schema')) {
    tool.output.schema = valueSchemaSpecToJsonSchema(outputSpec.schema)
  }
  tool.output.render = typeof outputSpec.render === 'function'
    ? (args, value) => outputSpec.render(args, value)
    : (_args, value) => [{
      type: 'text',
      text: typeof value === 'string' ? value : JSON.stringify(value === undefined ? null : value),
    }]
  if (typeof outputSpec.presentationMeta === 'function') {
    tool.output.presentationMeta = (args, value) => outputSpec.presentationMeta(args, value)
  }

  for (const key of ['host', 'guidance', 'deferLoading', 'timeoutMs', 'projectContent', 'finalizeContent', 'presentCall', 'presentResult']) {
    if (options[key] !== undefined) tool[key] = options[key]
  }
  if (typeof options.isConcurrencySafe === 'function') {
    const classify = options.isConcurrencySafe
    tool.isConcurrencySafe = (args) => {
      try {
        validated(args)
        return classify(args) === true
      } catch {
        return false
      }
    }
  }

  tool.execute = async (args, exec) => options.execute(validated(args), exec)
  return tool
}

export default {
  defineTool,
  validateArgs,
  validateJsonSchemaValue,
  parameterSchemaSpecToJsonSchema,
  valueSchemaSpecToJsonSchema,
  compileValueSchemaSpec,
  ToolArgsError,
}
