// 夹具：模仿 dsh-emotion 0.4.1 浏览器半包的注册形状（只 inject slots，注册 conversation.input.left 一枚 chip）
window.__ModuleLoader__.load({
  id: 'lumo-fixture-web-emotion-like',
  factory: function (require) {
    var react = require('react');
    function Chip() { return react.createElement('button', null, '情绪 关'); }
    function apply(ctx) {
      ctx.effect(function () {
        return ctx.slots.inject('conversation.input.left', function () {
          return ctx.slots.register({ name: 'conversation.input.left', id: 'dsh-emotion:chip', order: 90, registrant: 'dsh-emotion' }, function () {
            return react.createElement(Chip);
          });
        });
      }, 'chip');
    }
    return { apply: apply, inject: ['slots'] };
  }
});
