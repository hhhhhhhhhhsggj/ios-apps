// 夹具：factory 里抛错（宿主必须拿到同形状的失败 JSON，而不是空字符串）
window.__ModuleLoader__.load({
  id: 'lumo-fixture-web-throw-async',
  factory: function () { throw new Error('fixture factory 故意抛错'); }
});
