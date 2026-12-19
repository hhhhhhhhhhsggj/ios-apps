/**
 * Lumo 测试夹具：模仿「侧栏入口 + main 面板」型网页插件（dsh-cyberegg 0.1.8 的注册形状，
 * 由我们按静态核对结果重写，不复制任何第三方代码，也不执行第三方包）。
 *
 * 注册方式（静态核对 dsh-cyberegg 后归纳）：
 *   - inject = ['slots', 'locale']
 *   - ctx.effect(() => ctx.locale.register(ns, { zh, en }), '…')
 *   - const t = ctx.locale.bind(ns)
 *   - ctx.slots.inject('sidebar.panellist', () => ctx.slots.register({ name, id, order, label: () => t('tabLabel') }, Icon))
 *   - ctx.slots.inject('main', () => ctx.slots.register({ name: 'main', key: PANEL_ID, inject: () => ({ t, backToConversation }) }, Page))
 *   - 点「返回对话」时 ctx.get('layout')?.selectPanel?.(null)
 *   - 面板一挂载就会用相对地址 fetch('/…') 读数据（Lumo 会回 404，插件自己显示「未安装」）
 */
window.__ModuleLoader__.load({
  id: 'web-panel-page',
  factory(require) {
    const React = require('react')
    const h = React.createElement
    const PANEL_ID = 'panel-fixture'
    const NS = 'fixture-panel'
    const ZH = { tabLabel: '面板', title: '测试面板', back: '返回对话', missing: '未安装依赖' }
    const EN = { tabLabel: 'Panel', title: 'Test panel', back: 'Back to chat', missing: 'Dependency not installed' }

    function PanelIcon(props) {
      return h('svg', { width: props && props.size ? props.size : 16, viewBox: '0 0 16 16' })
    }

    function PanelPage(props) {
      const t = props.t
      const [fetched, setFetched] = React.useState('')
      React.useEffect(() => {
        // 面板打开就发请求：用来验证宿主是否如实回 404，而不是假装成功
        window.__lumoFixtureFetches = window.__lumoFixtureFetches || []
        window.__lumoFixtureFetches.push({ url: '/plugins/fixture-dep/usage', t: t('title') })
        setFetched('done')
      }, [])
      return h('div', { className: 'panel-fixture' },
        h('h1', null, t('title')),
        h('span', null, fetched),
        h('button', { onClick: props.backToConversation }, t('back')))
    }

    const inject = ['slots', 'locale']

    function apply(ctx) {
      ctx.effect(() => ctx.locale.register(NS, { zh: ZH, en: EN }), 'fixture: copy')
      const t = ctx.locale.bind(NS)
      const backToConversation = () => {
        try { ctx.get('layout')?.selectPanel?.(null) } catch (e) { /* older shell */ }
      }
      ctx.slots.inject('sidebar.panellist', () =>
        ctx.slots.register({
          name: 'sidebar.panellist',
          id: PANEL_ID,
          order: 60,
          label: () => t('tabLabel'),
          locale: NS,
        }, PanelIcon))
      ctx.slots.inject('main', () =>
        ctx.slots.register({
          name: 'main',
          key: PANEL_ID,
          locale: NS,
          inject: () => ({ t, backToConversation }),
        }, PanelPage))
    }

    return { inject, apply }
  },
})
