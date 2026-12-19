// 夹具：apply(ctx) 是异步的，稍等一下才注册插槽（验证异步 apply 的结果能回传）
window.__ModuleLoader__.load({
  id: 'lumo-fixture-web-slow-apply',
  factory: function (require) {
    var react = require('react');
    function apply(ctx) {
      return new Promise(function (resolve) {
        setTimeout(function () {
          ctx.slots.register({ name: 'main', key: 'slow-page', id: 'slow-page', label: '慢面板' }, function Slow() {
            return react.createElement('div', null, 'slow');
          });
          resolve();
        }, 10);
      });
    }
    return { apply: apply, inject: ['slots'] };
  }
});
