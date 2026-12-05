// #2051 The service catalog upstream (svc.upstream): what Caddy's internal mesh vhost (<service>.mesh.diegonmarcos.com,
// internal_routes) and the probes dial. Pure, so service-upstream.test.ts runs it without the fleet.
//   host: the container's cloud_run_bridge.host (#1686) > its bind_host > the VM's wg0 IP
//   port: the service port. meshUpstream: the same host on the container's mesh_port (undefined when none is declared),
//   used ONLY by the hub's internal mesh vhost (internal_routes); the public vhosts keep svc.upstream.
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
  return ip && port ? `${ip}:${port}` : undefined;
}

/** #2051 the hub mesh vhost's upstream: the container's plain mesh_port on the same host, or undefined (use serviceUpstream). */
export function meshUpstream(primary: UpstreamContainer | undefined, vmWgIp: string | undefined): string | undefined {
  return primary?.mesh_port ? serviceUpstream(primary.mesh_port, primary, vmWgIp) : undefined;
}
