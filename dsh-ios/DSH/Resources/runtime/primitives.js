// DSH UI 原语的最小兼容实现。
// 真实包需要 Node/esbuild 打包，这里提供同名组件的宽容替身，
// 让插件能 require 到东西而不是 undefined。
(function () {
  const R = window.React;
  if (!R) { window.DSHPrimitives = {}; return; }
  const h = R.createElement;

  const keepChildren = (tag, cls) => (p) => {
    const props = p || {};
    return h(tag, { className: cls, onClick: props.onClick }, props.children);
  };

  const comps = {
    Button: (p) => {
      const props = p || {};
      const kids = props.children || props.label || props.title || '';
      return h('button', {
        className: 'dsh-btn',
        disabled: !!props.disabled,
        onClick: props.onClick || props.onPress
      }, kids);
    },
    MarkdownText: (p) => {
      const props = p || {};
      const body = props.text != null ? props.text : props.children;
      return h('div', { className: 'dsh-md' }, body == null ? '' : body);
    },
    CodeBlock: (p) => {
      const props = p || {};
      const body = props.code != null ? props.code : props.children;
      return h('pre', { className: 'dsh-code' }, body == null ? '' : body);
    },
    DiffBlock: keepChildren('pre', 'dsh-diff'),
    DisclosureRow: (p) => {
      const props = p || {};
      return h('details', { className: 'dsh-row' },
               h('summary', null, props.title || props.label || ''),
               props.children);
    },
    HoverCard: keepChildren('div', 'dsh-hover'),
    ConnectionBanner: keepChildren('div', 'dsh-banner'),
    BrandWordmark: () => h('span', { className: 'dsh-wordmark' }, 'DSH'),
    FishLogo: (p) => h('span', { className: 'dsh-logo' }, '🐟'),
    IconChevronDown: (p) => h('span', null, '▾'),
    IconChevronRight: (p) => h('span', null, '▸'),
    IconClose: (p) => h('span', null, '×'),
    IconCopy: (p) => h('span', null, '⧉'),
    IconRefresh: (p) => h('span', null, '↻'),
    IconTrash: (p) => h('span', null, '🗑'),
    IconPlus: (p) => h('span', null, '+'),
    IconSearch: (p) => h('span', null, '🔍'),
  };

  const api = new Proxy(comps, {
    get(t, k) {
      if (k in t) return t[k];
      if (typeof k !== 'string') return undefined;
      // 尺寸类常量给个合理数字，避免参与运算时变 NaN
      if (/^DEFAULT_/.test(k) || /_MAX_/.test(k)) return 200;
      // 其余未知组件：透传包装，保证不是 undefined
      const Fallback = (p) => h('div', { 'data-dsh': k }, (p || {}).children);
      Fallback.displayName = String(k);
      t[k] = Fallback;
      return Fallback;
    },
    has() { return true; }
  });

  window.DSHPrimitives = api;
})();
