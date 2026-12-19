// factory 里抛错：必须把真实原因带回给宿主与模型
window.__ModuleLoader__.load({
  id: 'lumo-fixture-web-broken',
  factory: (require) => {
    require('react');
    throw new Error('fixture factory 故意失败');
  }
});
