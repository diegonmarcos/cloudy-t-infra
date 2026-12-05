// bun test 1_cloud-configs/src/derive/service-upstream.test.ts  (#2051: the hub mesh vhost reaches a TLS service on its plain mesh port)
import { describe, expect, test } from "bun:test";
import { readFileSync } from "fs";
import { join } from "path";
import { serviceUpstream } from "./service-upstream";

describe("service upstream", () => {
  test("the service port on the VM wg0 IP by default", () => {
    expect(serviceUpstream(8081, { port: 8081 }, "10.0.0.6")).toBe("10.0.0.6:8081");
  });
  test("mesh_port wins over the service port (Stalwart: TLS 2443 -> plain mesh 2080)", () => {
    expect(serviceUpstream(2443, { port: 2443, mesh_port: 2080 }, "10.0.0.6")).toBe("10.0.0.6:2080");
  });
  test("bind_host and the Cloud Run bridge still choose the host", () => {
    expect(serviceUpstream(80, { bind_host: "10.1.0.1" }, "10.0.0.6")).toBe("10.1.0.1:80");
    expect(serviceUpstream(80, { bind_host: "10.1.0.1", cloud_run_bridge: { host: "10.0.0.1" } }, "10.0.0.6")).toBe("10.0.0.1:80");
  });
  test("no host or no port: no upstream", () => {
    expect(serviceUpstream(undefined, {}, "10.0.0.6")).toBeUndefined();
    expect(serviceUpstream(80, {}, undefined)).toBeUndefined();
  });
  test("the generated hub routes carry stalwart.mesh on its plain mesh port (after gen-configs)", () => {
    const caddy = JSON.parse(readFileSync(join(import.meta.dir, "../../dist/build-caddy.json"), "utf8"));
    const r = (caddy.internal_routes ?? []).find((x: any) => x.service === "stalwart.mesh.diegonmarcos.com");
    expect(r?.upstream).toBe("10.0.0.6:2080");
  });
});
