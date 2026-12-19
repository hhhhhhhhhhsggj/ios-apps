window.__ModuleLoader__.load({
  id: 'host-routes-only',
  factory(require) {
    const React = require('react')
    const h = React.createElement
    const inject = ['slots', 'locale']
    function apply(ctx) {
      ctx.locale.register('ns', { zh: { tab: '页面' }, en: { tab: 'Page' } })
      const t = ctx.locale.bind('ns')
      ctx.slots.inject('main', () => ctx.slots.register({ name: 'main', key: 'host-routes-only' }, () => h('div', null, t('tab'))))
    }
    return { inject, apply }
  },
})
