// 我们自己的夹具：按真实 DSH 网页端插件的契约写（__ModuleLoader__ + apply(ctx) + inject），
// 不含任何第三方代码。用来验证运行时的服务判定、注册收集、页面调起与清理。
window.__ModuleLoader__.load({
  id: 'lumo-fixture-web-plan-note',
  factory: (require) => {
    var module = { exports: {} };
    var React = require('react');
    var primitives = require('@deepseek-ai/dsh-client-ui-primitives');
    var h = React.createElement;

    var state = { note: '' };
    var listeners = new Set();
    function subscribe(fn) { listeners.add(fn); return function () { listeners.delete(fn) }; }
    function useStore() { return React.useSyncExternalStore(subscribe, function () { return state }); }

    function Pane(props) {
      var snapshot = useStore();
      var info = props && typeof props.useTabInfo === 'function' ? props.useTabInfo() : null;
      return h('div', { className: 'pane' }, [
        h('span', null, '计划批注 ' + (snapshot.note || '')),
        h('span', null, info && info.tab ? info.tab.title : 'no-tab')
      ]);
    }

    function Composer(props) {
      var pending = props && props.matched;
      if (!pending) return null;
      return h('div', null, String(pending.id));
    }

    function apply(ctx) {
      ctx.effect(function () {
        var dispose = ctx.sidebarRightTabs.register({
          id: 'plan-note',
          kind: 'plan-note',
          title: function () { return '计划批注'; }
        });
        return function () {
          window.__lumoFixtureTabDisposed = (window.__lumoFixtureTabDisposed || 0) + 1;
          if (typeof dispose === 'function') dispose();
        };
      }, 'fixture: sidebar tab type');

      ctx.effect(function () {
        return ctx.slots.register({
          name: 'sidebar.right.pane.tab',
          key: 'plan-note',
          inject: function () { return {}; }
        }, Pane);
      }, 'fixture: sidebar pane body');

      ctx.slots.inject('conversation.composer', function () {
        return ctx.slots.register({
          name: 'conversation.composer',
          select: function (props) { return props.pendingInteraction || null; },
          inject: function () { return { ctx: ctx }; }
        }, Composer);
      });

      // sidebarRight.openTab 由 inject 作用域里拿到（和真实 timekeeper 一样的写法）
      ctx.inject(['sidebarRight'], function (scope) {
        scope.sidebarRight.openTab('plan-note');
        return function () {};
      });

      void primitives;
    }

    module.exports = { apply: apply, inject: ['slots', 'sidebarRight', 'sidebarRightTabs'], name: 'fixture' };
    return module.exports;
  }
});
