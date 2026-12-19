// Lumo 夹具：模仿「宿主半侧只注册 webServer 路由、不注册任何工具」的网页端插件
// （静态核对 dsh-cyberegg 0.1.8 index.js 后重写，不复制第三方代码）。
export const name = 'host-routes-only'

export function apply(ctx) {
  ctx.inject(['webServer'], (host) => {
    const server = host.webServer || (host.get && host.get('webServer'))
    if (!server) return
    host.effect(() => server.register({ kind: 'exact', path: '/plugins/host-routes-only/store', handler: () => {} }))
  })
}
