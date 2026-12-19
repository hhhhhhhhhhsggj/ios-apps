// inject 声明了 Lumo 没有的客户端服务：宿主必须在调用 apply 之前就拒绝，并如实说出缺什么。
window.__ModuleLoader__.load({
  id: 'lumo-fixture-web-needs-service',
  factory: (require) => {
    require('react');
    var module = { exports: {} };
    function apply(ctx) {
      window.__lumoNeedsServiceApplied = true;
      ctx.effect(() => ctx.webServer.register({ path: '/x' }));
    }
    module.exports = { apply: apply, inject: ['slots', 'webServer'] };
    return module.exports;
  }
});
