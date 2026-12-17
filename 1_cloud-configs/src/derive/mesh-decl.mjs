// mesh-decl.mjs (#2166) -- reads mesh.json (schema wg-mesh-decl/v2), the ONLY declaration of WireGuard mesh
// members, and renders the legacy consolidated shapes native.wireguard / native.wireguard_public from it.
// Nothing else decides who is a peer: no vault scan, no carry-forward from earlier output, no nix parsing,
// no VM-list fallback. A key comes from the entry or the build fails.
import { readFileSync, existsSync, readdirSync } from "node:fs";
import { join } from "node:path";

export const CLASSES = ["hub", "vm", "device"];
export const STATUSES = ["active", "standby", "retired"];

export function loadMesh(path) {
  const m = JSON.parse(readFileSync(path, "utf8"));
  if (m.schema !== "wg-mesh-decl/v2") throw new Error(`${path}: schema must be wg-mesh-decl/v2`);
  return m;
}

/** id -> entry, plus the key an emitted client dict uses (legacy_key keeps today's dict keys byte-stable). */
export function entryIndex(m) {
  const idx = new Map();
  for (const e of m.entries) {
    if (idx.has(e.id)) throw new Error(`mesh.json: duplicate entry id ${e.id}`);
    idx.set(e.id, e);
  }
  return idx;
}

/** Public keys by the legacy lookup names the consolidator uses: "<alias>" (wg0) and "<alias>-public" (wg-public). */
export function keysFromMesh(m) {
  const out = {};
  for (const e of m.entries) {
    const k0 = e.legacy_key ?? e.id;
    if (e.wg0?.wg_public_key) out[k0] = e.wg0.wg_public_key;
    if (e.wg_public?.wg_public_key) out[`${k0}-public`] = e.wg_public.wg_public_key;
  }
  return out;
}

/** The vault's publickey files are a CHECK, never a source: a mismatch fails the build. */
export function checkVaultAgainstMesh(m, vaultDir) {
  if (!existsSync(vaultDir)) return { checked: 0, skipped: true };
  const want = keysFromMesh(m);
  let checked = 0;
  const bad = [];
  for (const d of readdirSync(vaultDir, { withFileTypes: true })) {
    if (!d.isDirectory()) continue;
    const f = join(vaultDir, d.name, "publickey");
    if (!existsSync(f)) continue;
    const v = readFileSync(f, "utf8").trim();
    if (!(d.name in want)) continue; // vault dirs for keys that are not mesh members (e.g. ws-tunnel) are not compared
    checked++;
    if (want[d.name] !== v) bad.push(d.name);
  }
  if (bad.length) throw new Error(`mesh.json public key differs from the vault publickey for: ${bad.join(", ")}. mesh.json is the source of truth; fix the entry in a reviewed commit or rotate the vault key.`);
  return { checked, skipped: false };
}

function member(m, idx, mesh, id, field) {
  const e = idx.get(id);
  if (!e || !e[field]) throw new Error(`mesh.json: ${mesh}.members lists ${id} but the entry has no ${field} block`);
  return e;
}

/** native.wireguard peers/clients in the exact legacy shape and order. `vms` supplies the endpoint (host inventory). */
export function renderWg0(m, vms) {
  const idx = entryIndex(m);
  const g = m.meshes.wg0;
  const peers = [];
  const clients = {};
  for (const id of g.members) {
    const e = member(m, idx, "wg0", id, "wg0");
    const b = e.wg0;
    if (e.vm_id) {
      const vm = vms[e.vm_id];
      peers.push({ name: e.id, wg_ip: b.wg_ip, wg_public_key: b.wg_public_key ?? null,
        endpoint: vm?.ip ? `${vm.ip}:${vm.wg_port ?? 51820}` : "dynamic", role: b.role, wg_ipv6: b.wg_ipv6 });
    } else {
      clients[e.legacy_key ?? e.id] = { ...b, wg_public_key: b.wg_public_key ?? null };
    }
  }
  return { g, peers, clients };
}

export function renderWgPublic(m, vms) {
  const idx = entryIndex(m);
  const g = m.meshes["wg-public"];
  const peers = [];
  const clients = {};
  for (const id of g.members) {
    const e = member(m, idx, "wg-public", id, "wg_public");
    const b = e.wg_public;
    if (e.vm_id || ["hub", "vm"].includes(e.class)) {
      const vmEntry = Object.values(vms).find((v) => v.ssh_alias === e.id);
      peers.push({ name: e.id, wg_ip: b.wg_ip, wg_ipv6: b.wg_ipv6 ?? null, role: b.role ?? "spoke",
        endpoint: vmEntry?.ip ? `${vmEntry.ip}:${g.port ?? 51821}` : "dynamic", wg_public_key: b.wg_public_key ?? null });
    } else {
      clients[e.legacy_key ?? e.id] = { ...b, wg_public_key: b.wg_public_key ?? null };
    }
  }
  return { g, peers, clients };
}
