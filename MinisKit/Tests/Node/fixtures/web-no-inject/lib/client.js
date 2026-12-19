// 只声明了 slots，却直接取 ctx.sidebarRightTabs：按 Cordis 语义要抛 without inject
window.__ModuleLoader__.load({
  id: 'lumo-fixture-web-no-inject',
  factory: (require) => {
    require('react');
    var module = { exports: {} };
    function apply(ctx) {
      void ctx.slots;
      var tabs = ctx.sidebarRightTabs;
      return tabs;
    }
    module.exports = { apply: apply, inject: ['slots'] };
    return module.exports;
  }
});
