// #2051 The service catalog upstream (svc.upstream): what Caddy's internal mesh vhost (<service>.mesh.diegonmarcos.com,
// internal_routes) and the probes dial. Pure, so service-upstream.test.ts runs it without the fleet.
//   host: the container's cloud_run_bridge.host (#1686) > its bind_host > the VM's wg0 IP
//   port: the container's mesh_port > the service port.
// mesh_port is for a container whose service port is TLS with its own certificate (Stalwart's 2443 serves the public JMAP
// name): the hub's mesh vhost terminates TLS with the *.mesh wildcard and proxies plain HTTP, so it must reach the
// container's plain-HTTP mesh listener (Stalwart's 2080), not the TLS port (plain HTTP to 2443 answered 502).
export interface UpstreamContainer {
  port?: number | null;
  mesh_port?: number | null;
  bind_host?: string;
  cloud_run_bridge?: { host: string };
}

export function serviceUpstream(port: number | undefined, primary: UpstreamContainer | undefined, vmWgIp: string | undefined): string | undefined {
  const ip = primary?.cloud_run_bridge?.host ?? primary?.bind_host ?? vmWgIp;
  const p = primary?.mesh_port ?? port;
  return ip && p ? `${ip}:${p}` : undefined;
}
