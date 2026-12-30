/**
 * apk-web-route.ts -- the vhost route of one APK host, from the APK's build.json `web` block (#876).
 *
 *   web.kind "container"  Authelia (bearer or session) gates a reverse proxy to that container. A container that
 *                         authenticates its own clients (its declared route is auth none: the vault) is never
 *                         edge-gated, its own bearer would be refused there: the public host is landing_only
 *                         and the private mesh name serves it.
 *   web.kind "wasm"       Authelia gates the app's Kotlin/Wasm bundle, served from the declared
 *                         `url_scheme.wasm_origin` ({ upstream, path_prefix }): the route proxies to
 *                         `upstream` and `web.serve_path` is the path the bundle lives at
 *                         (<path_prefix>/<web.portal_slug>/). Until wasm_origin is declared (the
 *                         owner's deploy decision) a wasm app renders exactly as before: landing_only.
 *   absent / webapp       landing_only (every request 302s to the landing page).
 *
 * A `web` block with no `kind` is a Kotlin/Wasm page: that is cloud-u-android's convention
 * (cloud-android-ship-repo-workflow-engine.sh reads web.get("kind", "wasm")), and every #876 wasm
 * app declares its block that way. The route always carries the resolved `web.kind`.
 *
 * No route built here ever carries `auth: "none"`: absent `auth` is the Authelia gate (an anonymous
 * request is redirected to the landing page / Authelia login by the renderer), and the tests pin that.
 */
export interface WasmOrigin { upstream: string; path_prefix: string }

export interface ApkWebCtx {
  host: string;
  landing: string;
  containerUpstream: (container: string) => string | undefined;
  /** true when the service behind this upstream carries its own Authorization scheme (no edge gate). */
  ownAuth?: (upstream: string) => boolean;
  wasmOrigin?: WasmOrigin | null;
}

export interface ApkWebRoute {
  route: Record<string, any>;
  /** Container upstream that also earns the APK a private cloud-<name>.app name; null otherwise. */
  privateUpstream: string | null;
}

export function apkWebRoute(app: { name: string; web?: any }, ctx: ApkWebCtx): ApkWebRoute {
  const name = String(app.name);
  let web: any = app.web ? { ...app.web, kind: app.web.kind ?? "wasm" } : null;
  let upstream: string | undefined;
  let privateUpstream: string | null = null;
  let comment = `APK ${name}: no web target, landing redirect`;

  if (web?.kind === "container") {
    upstream = ctx.containerUpstream(web.target);
    if (!upstream) throw new Error(`APK ${name} declares web container '${web.target}' but no HTTP container of that name exists`);
    privateUpstream = upstream;
    comment = `APK ${name}: web target container ${web.target}`;
    if (ctx.ownAuth?.(upstream)) {
      comment = `APK ${name}: web target container ${web.target} authenticates itself, served on the mesh name only`;
      upstream = undefined;
    }
  } else if (web?.kind === "wasm" && ctx.wasmOrigin) {
    const slug = String(web.portal_slug ?? "");
    if (!slug) throw new Error(`APK ${name} declares web wasm but no portal_slug`);
    const { upstream: up, path_prefix: prefix } = ctx.wasmOrigin;
    if (!up || !prefix?.startsWith("/")) throw new Error(`url_scheme.wasm_origin needs upstream and a path_prefix starting with /`);
    upstream = up;
    web = { ...web, serve_path: `${prefix.replace(/\/$/, "")}/${slug}/` };
    comment = `APK ${name}: web target wasm bundle ${slug} (Authelia-gated)`;
  }

  return {
    route: {
      domain: ctx.host,
      ...(upstream ? { upstream } : { landing_only: true }),
      landing: ctx.landing,
      apk: name,
      ...(web ? { web } : {}),
      comment,
    },
    privateUpstream,
  };
}
