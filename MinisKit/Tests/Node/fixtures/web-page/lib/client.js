// 兼容形态：没有 apply(ctx)，直接导出 React 页面组件（6d 的预览就是这样）
window.__ModuleLoader__.load({
  id: 'lumo-fixture-web-page',
  factory: (require) => {
    var React = require('react');
    var jsx = require('react/jsx-runtime');
    function Page() { return jsx.jsx('div', { children: 'fixture page' }); }
    return { default: Page };
  }
});
