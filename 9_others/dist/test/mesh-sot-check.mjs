// ╔══════════════════════════════════════════════════════════════════╗
// ║                                                                  ║
// ║   GENERATED FILE — DO NOT EDIT                                   ║
// ║                                                                  ║
// ║   Source : 9_others/src/../test/mesh-sot-check.mjs
// ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
// ║   Rebuild: ./9_others/build.sh
// ║                                                                  ║
// ║   Manual edits will be overwritten on next build.                ║
// ║                                                                  ║
// ╚══════════════════════════════════════════════════════════════════╝

// mesh-sot-check.mjs (#2166): the structural guards of mesh.json and everything generated from it.
// Usage: node mesh-sot-check.mjs <repo-root> [vault-wireguard-dir] [c3-mirror-path]
// Exits 1 and prints one line per violation. Used by test_mesh_sot.sh (which also mutates a copy to prove it bites).
import { readFileSync, existsSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const root = process.argv[2];
const vaultDir = process.argv[3] || "";
const c3Mirror = process.argv[4] || "";
const imp = (rel) => import(pathToFileURL(join(root, rel)).href);
const { loadMesh, entryIndex, keysFromMesh, checkVaultAgainstMesh, renderWg0, renderWgPublic, CLASSES, STATUSES } = await imp("1_cloud-configs/src/derive/mesh-decl.mjs");
const { derive } = await imp("1_cloud-configs/src/derive/derive-mesh-peers.mjs");
const bad = [];
const fail = (m) => bad.push(m);

const meshPath = join(root, "mesh.json");
const raw = readFileSync(meshPath);
const mesh = loadMesh(meshPath);
const cfg = JSON.parse(readFileSync(join(root, "config.json"), "utf8"));
const cons = JSON.parse(readFileSync(join(root, "1_cloud-configs/dist/_cloud-data-consolidated.json"), "utf8"));

// class / status / ids
let idx;
try { idx = entryIndex(mesh); } catch (e) { fail(String(e.message)); idx = new Map(); }
for (const e of mesh.entries) {
  if (!CLASSES.includes(e.class)) fail(`entry ${e.id}: class ${JSON.stringify(e.class)} not in ${CLASSES}`);
  if (!STATUSES.includes(e.status)) fail(`entry ${e.id}: status ${JSON.stringify(e.status)} not in ${STATUSES}`);
}
// per-VM reconcile mode: keys must be wg0 VM members, values report|enforce, the mesh-wide default is still declared
{
  const g0 = mesh.meshes.wg0;
  if (!["report", "enforce"].includes(g0.peer_reconcile)) fail(`wg0.peer_reconcile must be report|enforce, got ${JSON.stringify(g0.peer_reconcile)}`);
  for (const [vm, v] of Object.entries(g0.peer_reconcile_vms ?? {})) {
    const en = mesh.entries.find((x) => x.id === vm);
    if (!en || !["vm", "hub"].includes(en.class) || !g0.members.includes(vm)) fail(`wg0.peer_reconcile_vms: ${vm} is not a wg0 VM member`);
    if (!["report", "enforce"].includes(v)) fail(`wg0.peer_reconcile_vms.${vm}: ${JSON.stringify(v)} is not report|enforce`);
  }
}
// aliases unique across ids and aliases
const names = new Map();
for (const e of mesh.entries) for (const n of [e.id, ...(e.aliases ?? [])]) {
  if (names.has(n) && names.get(n) !== e.id) fail(`name ${n} claimed by ${names.get(n)} and ${e.id}`);
  names.set(n, e.id);
}
// per mesh: members == entries with the block, no duplicate key or IP, addresses in range
const ipv4 = (a) => a.split(".").reduce((n, x) => n * 256 + Number(x), 0);
const inNet = (ip, net) => { const [b, l] = net.split("/"); const s = 32 - Number(l); return (ipv4(ip) >>> s) === (ipv4(b) >>> s); };
for (const [mname, field] of [["wg0", "wg0"], ["wg-public", "wg_public"]]) {
  const g = mesh.meshes[mname];
  const have = mesh.entries.filter((e) => e[field]).map((e) => e.id);
  const mem = g.members;
  const stat = (id) => mesh.entries.find((e) => e.id === id).status;
  for (const id of have) { if (stat(id) !== "retired" && !mem.includes(id)) fail(`${mname}: entry ${id} (${stat(id)}) has a ${field} block but is not in members (an entry outside members would never render)`);
    if (stat(id) === "retired" && mem.includes(id)) fail(`${mname}: retired entry ${id} is still a member (the hubs would keep its key)`); }
  for (const id of mem) if (!have.includes(id)) fail(`${mname}: members lists ${id} without a ${field} block`);
  if (new Set(mem).size !== mem.length) fail(`${mname}: duplicate members`);
  const keys = new Map(), ips = new Map(), ip6s = new Map();
  for (const e of mesh.entries.filter((x) => x[field])) {
    const b = e[field];
    if (!b.wg_public_key) fail(`${mname}/${e.id}: no public key`);
    else if (!/^[A-Za-z0-9+/]{43}=$/.test(b.wg_public_key)) fail(`${mname}/${e.id}: public key is not a base64 X25519 key`);
    if (keys.has(b.wg_public_key)) fail(`${mname}: duplicate key on ${keys.get(b.wg_public_key)} and ${e.id}`); keys.set(b.wg_public_key, e.id);
    if (b.wg_ip && (b.wg_ip === g.hub_address)) fail(`${mname}/${e.id}: ${b.wg_ip} is the hub address (carried by the hub, never an entry's own address)`);
    if (b.wg_ip && ips.has(b.wg_ip)) fail(`${mname}: duplicate IP ${b.wg_ip} on ${ips.get(b.wg_ip)} and ${e.id}`); if (b.wg_ip) ips.set(b.wg_ip, e.id);
    if (b.wg_ipv6) { if (ip6s.has(b.wg_ipv6)) fail(`${mname}: duplicate IPv6 ${b.wg_ipv6}`); ip6s.set(b.wg_ipv6, e.id); }
    if (b.wg_ip === null || b.wg_ip === undefined) { if (e.status !== "standby") fail(`${mname}/${e.id}: no address (only a standby entry may have none)`); continue; }
    if (!inNet(b.wg_ip, g.subnet)) fail(`${mname}/${e.id}: ${b.wg_ip} outside ${g.subnet}`);
    const last = Number(b.wg_ip.split(".")[3]);
    if (last >= 100 && !e.legacy_ci_identity) fail(`${mname}/${e.id}: ${b.wg_ip} is in the rejected .100-.254 range (only a legacy_ci_identity may be there)`);
    if (e.legacy_ci_identity && e.class !== "device") fail(`${e.id}: legacy CI identity must be class device`);
  }
}
for (const e of mesh.entries) if (["hub", "vm"].includes(e.class) && !e.vm_id) fail(`entry ${e.id}: class ${e.class} needs vm_id`);
if (mesh.entries.filter((e) => e.class === "hub" && e.status === "active").length !== 1) fail("exactly one active hub entry required");
// the hub every consumer reads
const hubEntry = mesh.entries.find((e) => e.class === "hub");
if (hubEntry && mesh.meshes.wg0.hub !== hubEntry.vm_id) fail(`wg0 hub ${mesh.meshes.wg0.hub} != hub entry vm_id ${hubEntry.vm_id}`);
const standby = mesh.entries.filter((e) => e.status === "standby").map((e) => e.id);
for (const vmId of Object.keys(cfg.vms)) { const v = cfg.vms[vmId]; const e = mesh.entries.find((x) => x.vm_id === vmId);
  if (e && v.wg_ip && e.wg0 && v.wg_ip !== e.wg0.wg_ip) fail(`config.json vms.${vmId}.wg_ip ${v.wg_ip} != mesh.json ${e.wg0.wg_ip}`);
  if (e && v.wg_role && e.wg0 && v.wg_role !== e.wg0.role) fail(`config.json vms.${vmId}.wg_role ${v.wg_role} != mesh.json role ${e.wg0.role}`);
}
// CI lanes may be enabled only when every profile client is a live wg-public member
{
  const ct = cfg.native?.ci_transport ?? {};
  for (const [pn, pv] of Object.entries(ct.profiles ?? {})) {
    if (pn.startsWith("_") || !pv?.client) continue;
    const e = mesh.entries.find((x) => x.id === pv.client);
    if (!e) fail(`ci_transport profile ${pn}: client ${pv.client} is not declared in mesh.json`);
    else if (e.status === "retired" && ct.lanes?.enabled === true) fail(`ci_transport lanes are enabled but profile ${pn} uses the RETIRED client ${pv.client}`);
  }
}
// old declarations are pointers
if (cfg.native?.wireguard?._pointer !== "mesh.json" || Object.keys(cfg.native.wireguard).some((k) => !k.startsWith("_"))) fail("config.json native.wireguard must be only a pointer to mesh.json");

// wording: nothing may say the mesh enrolls anyone. Membership is declared in mesh.json, WireGuard drops every other key.
{
  const { readdirSync, statSync } = await import("node:fs");
  const files = ["mesh.json", "config.json", "c_vps/vps_oci/src/terraform.json"];
  for (const v of existsSync(join(root, "b_infra")) ? readdirSync(join(root, "b_infra")) : []) if (v.startsWith("nixhm-sudo-")) files.push(`b_infra/${v}/build.json`);
  const walk = (rel) => { const d = join(root, rel); if (!existsSync(d)) return; for (const n of readdirSync(d)) { const r = `${rel}/${n}`; if (statSync(join(root, r)).isDirectory()) walk(r); else files.push(r); } };
  walk("b_infra/_shared/vm-pilot/src");
  for (const f of files) if (existsSync(join(root, f)) && /open[\s_-]*enrol/i.test(readFileSync(join(root, f), "utf8"))) fail(`${f}: wording implies open enrollment (no peer enrolls itself; membership is declared in mesh.json)`);
}
// one generator only: the second, divergent one (b_infra/_shared/wireguard.nix) stays archived and nothing parses peers from nix
if (existsSync(join(root, "b_infra/_shared/wireguard.nix"))) fail("b_infra/_shared/wireguard.nix is back: a second WireGuard generator is not allowed (archived in b_infra/z_archive)");
{
  const { readdirSync, statSync } = await import("node:fs");
  const bad2 = [];
  const scan = (rel) => { const d = join(root, rel); if (!existsSync(d)) return; for (const n of readdirSync(d)) {
    if (["node_modules", "dist", "z_archive", ".git", "a_solutions", "test"].includes(n)) continue;
    const r = `${rel}/${n}`; const st = statSync(join(root, r));
    if (st.isDirectory()) scan(r); else if (/\.(nix|ts|mjs|sh|yml)$/.test(n) && /_shared\/wireguard\.nix|parseNixTopology|parseWireGuard\b/.test(readFileSync(join(root, r), "utf8"))) bad2.push(r); } };
  scan("b_infra"); scan("1_cloud-configs/src"); scan("1_cicd/src");
  for (const f of bad2) fail(`${f}: refers to the archived second generator or parses peers from nix`);
}
// dist/mesh-snapshot.json (the topology the C3 panels read) is derived from mesh.json: its nodes are exactly the active wg0 VM members,
// the hub is the declared hub, standby entries are listed as standby and are never spokes, non-members are absent
{
  const f = join(root, "1_cloud-configs/dist/mesh-snapshot.json");
  if (existsSync(f)) {
    const snap = JSON.parse(readFileSync(f, "utf8"));
    const active = mesh.entries.filter((e) => e.vm_id && e.wg0 && e.status === "active" && mesh.meshes.wg0.members.includes(e.id)).map((e) => e.id).sort();
    const nodes = snap.nodes.map((n) => n.alias).sort();
    if (JSON.stringify(nodes) !== JSON.stringify(active)) fail(`mesh-snapshot nodes ${nodes} != active wg0 members ${active} (a standby or non-member is listed as a node, or a member is missing)`);
    const hubs = snap.nodes.filter((n) => n.role === "hub").map((n) => n.alias);
    if (JSON.stringify(hubs) !== JSON.stringify([hubEntry?.id])) fail(`mesh-snapshot hub ${hubs} != declared hub ${hubEntry?.id}`);
    const sb = mesh.entries.filter((e) => e.status === "standby" && e.wg0).map((e) => e.id).sort();
    if (JSON.stringify([...(snap.standby ?? [])].sort()) !== JSON.stringify(sb)) fail(`mesh-snapshot standby ${snap.standby} != declared standby ${sb}`);
    for (const n of snap.nodes) if (n.wg_ip === mesh.meshes.wg0.hub_address) fail(`mesh-snapshot: node ${n.alias} carries the hub address ${n.wg_ip}`);
  } else fail("dist/mesh-snapshot.json is missing");
}
// the hub's floating address (10.0.0.1) is reachable only under the hub's own names: no ssh alias, VM row, peer or client may
// point at it unless it names the hub; a standby member gets no ssh alias at all
{
  const hubAddr = mesh.meshes.wg0.hub_address; const hubNames = new Set([hubEntry?.id, ...(hubEntry?.aliases ?? []), hubEntry?.vm_id]);
  for (const s of cons._home_manager?.ssh_config ?? []) {
    const base = String(s.host).replace(/-dropbear$/, "");
    if (s.hostname === hubAddr && !hubNames.has(base)) fail(`ssh alias ${s.host} points at the hub address ${hubAddr}`);
    if (standby.includes(base)) fail(`ssh alias ${s.host}: a standby member (${base}) gets no ssh alias`);
  }
  for (const [id, v] of Object.entries(cons.vms ?? {})) if (v.wg_ip === hubAddr && !hubNames.has(v.ssh_alias) && !hubNames.has(id)) fail(`vm ${id} (${v.ssh_alias}) carries the hub address ${hubAddr}`);
  for (const p of [...(cons.native.wireguard.peers ?? []), ...Object.values(cons.native.wireguard.clients ?? {})]) if (p.wg_ip === hubAddr && !hubNames.has(p.name)) fail(`native.wireguard ${p.name} carries the hub address ${hubAddr}`);
}
// rendered key set == SoT, and consolidated == fresh render (byte-level on the JSON value)
const r0 = renderWg0(mesh, cfg.vms), rp = renderWgPublic(mesh, cfg.vms);
const cw0 = cons.native.wireguard, cwp = cons.native.wireguard_public;
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
if (!same(cw0.peers, r0.peers) || !same(cw0.clients, r0.clients)) fail("consolidated native.wireguard peers/clients differ from mesh.json (regenerate dist)");
if (!same(cwp.peers, rp.peers) || !same(cwp.clients, rp.clients)) fail("consolidated native.wireguard_public peers/clients differ from mesh.json (regenerate dist)");
const retiredKeys = new Set(mesh.entries.filter((e) => e.status === "retired").flatMap((e) => [e.wg0?.wg_public_key, e.wg_public?.wg_public_key].filter(Boolean)));
const sotKeys = new Set(mesh.entries.filter((e) => e.status !== "retired").flatMap((e) => [e.wg0?.wg_public_key, e.wg_public?.wg_public_key].filter(Boolean)));
const renderedKeys = new Set([...cw0.peers, ...Object.values(cw0.clients), ...cwp.peers, ...Object.values(cwp.clients)].map((p) => p.wg_public_key));
for (const k of renderedKeys) if (retiredKeys.has(k) && !sotKeys.has(k)) fail(`a RETIRED key ${String(k).slice(0, 8)}... is still rendered into the hub config`);
for (const k of renderedKeys) if (!sotKeys.has(k)) fail(`rendered key ${String(k).slice(0, 8)}... is not in mesh.json`);
for (const k of sotKeys) if (!renderedKeys.has(k)) fail(`mesh.json key ${k.slice(0, 8)}... is not rendered`);

// dist/mesh-peers.json byte-equal to a fresh derive
const want = JSON.stringify(derive(mesh, raw, cfg.vms), null, 1) + "\n";
const haveDist = readFileSync(join(root, "1_cloud-configs/dist/mesh-peers.json"), "utf8");
if (want !== haveDist) fail("dist/mesh-peers.json is not byte-equal to a fresh derive from mesh.json");
if (!same(cons.native.mesh_peers, JSON.parse(want))) fail("consolidated native.mesh_peers differs from a fresh derive of mesh.json (regenerate dist)");
// mirror byte-equal and stamped with the SoT sha
if (c3Mirror) {
  if (!existsSync(c3Mirror)) fail(`mirror ${c3Mirror} missing`);
  else {
    const m = readFileSync(c3Mirror, "utf8");
    if (m !== haveDist) fail(`mirror ${c3Mirror} is not byte-equal to dist/mesh-peers.json`);
    try { if (JSON.parse(m).sot?.sha256 !== JSON.parse(want).sot.sha256) fail(`mirror ${c3Mirror} is not stamped with the SoT sha`); } catch { fail(`mirror ${c3Mirror} is not JSON`); }
  }
}
// vault publickey == SoT (only when a vault checkout is present)
if (vaultDir) { try { const r = checkVaultAgainstMesh(mesh, vaultDir); console.log(`vault: ${r.skipped ? "absent, skipped" : r.checked + " keys equal"}`); } catch (e) { fail(String(e.message)); } }

if (bad.length) { for (const b of bad) console.log("VIOLATION " + b); process.exit(1); }
console.log(`mesh-sot ok: ${mesh.entries.length} entries, ${sotKeys.size} keys, classes ${[...new Set(mesh.entries.map((e) => e.class))]}`);
