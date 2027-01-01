#!/usr/bin/env python3

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/scripts/github-secrets-sync.py
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

"""#2080 / #2220 apply the vault's github-actions-secrets.json (names and sources, never values) to the target repos.

Moved out of github-secrets-sync.yml (#2220) so the planning part is unit-tested (9_others/test/github-secrets-sync.test.sh);
the behaviour of schema 1 is unchanged. Schema 2 adds, for the fleet credential of #2220:
  fleet_repos             the ONE list of repos in the fleet trust domain; a binding whose repo is "@fleet_repos" expands to
                          one binding per listed repo (the declaration's own test ties the list to the mirror list).
  inert_until_source      a vault path: while that file does not exist in the vault, the binding is skipped with a notice
                          (the key is not minted yet); once it exists, every failure of the binding is red as before.
  decl:fleet_signals      a source kind: the declared switch, rendered "off" | "on" | "<event>,<event>" (fleet-signal.sh switch).
Subcommands
  paths <decl>                  the vault paths to check out (the sops files and the inert_until_source files)
  plan  <decl> <vault-dir>      one JSON line per expanded binding: repo, name, from, state (apply | inert); no value, no API
  apply <decl> <vault-dir>      decrypt (sops, the fleet age key by environment only), seal to the target repo, PUT
Sources are read from SRC_<NAME> environment variables (each named explicitly by the workflow, never the whole secrets map).
No value is printed, passed as an argument or written to disk.
"""
import base64
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request

REPO_RE = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
EVENT_RE = re.compile(r"_?[a-z0-9][a-z0-9-]{0,62}")


class DeclError(Exception):
    pass


def load(path):
    d = json.load(open(path))
    if d.get("schema_version") not in (1, 2):
        raise DeclError(f"unsupported schema_version {d.get('schema_version')!r}")
    return d


def expand(d):
    """Every binding with @fleet_repos expanded; a duplicate (repo, name) is an error (two sources for one secret)."""
    out, seen = [], set()
    for b in d["bindings"]:
        repos = [b["repo"]]
        if b["repo"] == "@fleet_repos":
            repos = d.get("fleet_repos") or []
            if not repos:
                raise DeclError(f"{b['name']}: @fleet_repos but the declaration has no fleet_repos list")
        for r in repos:
            if not REPO_RE.fullmatch(r):
                raise DeclError(f"{b['name']}: not an owner/repo: {r!r}")
            if (r, b["name"]) in seen:
                raise DeclError(f"{r} {b['name']}: declared twice")
            seen.add((r, b["name"]))
            out.append({**b, "repo": r})
    return out


def signals_value(d):
    s = d.get("fleet_signals") or {}
    if not s.get("enabled"):
        return "off"
    ev = s.get("events") or []
    for e in ev:
        if not EVENT_RE.fullmatch(e) or e in ("on", "off", "all"):
            raise DeclError(f"fleet_signals: not an event name {e!r}")
    return ",".join(ev) if ev else "on"


def spellings(p):
    """#2517 the vault's Shared/ is becoming Secrets/: a declared path under either name, the new one first."""
    m = re.match(r"(?:Shared|Secrets)/(.*)", p)
    return [f"Secrets/{m[1]}", f"Shared/{m[1]}"] if m else [p]


def resolve(vault, p):
    return next((q for q in spellings(p) if os.path.exists(os.path.join(vault, q))), p)


def paths(d):
    p = set()
    for b in d["bindings"]:
        if b["from"].startswith("sops:"):
            p.update(spellings(b["from"][5:].split("#")[0]))
        if b.get("inert_until_source"):
            p.update(spellings(b["inert_until_source"]))
    return sorted(p)


def plan(d, vault):
    rows = []
    for b in expand(d):
        inert = b.get("inert_until_source")
        state = "inert" if inert and not os.path.exists(os.path.join(vault, resolve(vault, inert))) else "apply"
        rows.append({"repo": b["repo"], "name": b["name"], "from": b["from"], "state": state})
    return rows


def value_of(b, d, vault, sec):
    """(value, error). The value never leaves memory."""
    kind, _, src = b["from"].partition(":")
    if kind == "sops":
        # sops:<path>#<KEY>: top-level key KEY of the sops file <path> in the vault, decrypted here with the fleet age key
        # (passed to sops by environment only), read from stdout into memory and sealed to the target repo; never printed.
        path, _, ptr = src.partition("#")
        r = subprocess.run(["sops", "-d", "--extract", json.dumps([ptr]), os.path.join(vault, resolve(vault, path))],
                           env={**os.environ, "SOPS_AGE_KEY": sec.get("SOPS_AGE_KEY", "")}, capture_output=True)
        # the trailing newline is stripped (as since #2080): an OpenSSH key consumer writes it back with printf '%s\n'
        value = r.stdout.decode().rstrip("\n") if r.returncode == 0 else ""
        if not value:
            return "", (f"sops file {path} key {ptr} did not decrypt (rc {r.returncode}); the key may not be minted yet "
                        "(run its keygen workflow in the vault)")
        return value, None
    if kind == "ci":
        value = sec.get(src, "")
        return value, (None if value else f"source secret {src} is empty here")
    if kind == "decl" and src == "fleet_signals":
        return signals_value(d), None
    return "", f"unsupported source kind {kind}"


def apply(d, vault):
    sec = {k[4:]: os.environ.pop(k) for k in list(os.environ) if k.startswith("SRC_")}
    token = sec.get(d["reconciler_token"], "")
    if not token:
        sys.exit(f"::error::reconciler token {d['reconciler_token']} is not set in this repo")

    def api(method, path, body=None):
        req = urllib.request.Request("https://api.github.com/" + path, method=method,
                                     data=None if body is None else json.dumps(body).encode(),
                                     headers={"Authorization": "Bearer " + token, "Accept": "application/vnd.github+json",
                                              "X-GitHub-Api-Version": "2022-11-28"})
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, (json.loads(r.read() or b"{}") if r.status != 204 else {})

    bad = 0
    states = {(p["repo"], p["name"]): p["state"] for p in plan(d, vault)}
    for b in expand(d):
        if states[(b["repo"], b["name"])] == "inert":
            print(f"::notice::{b['repo']} {b['name']}: inert until {b['inert_until_source']} exists in the vault (not minted yet)")
            continue
        value, err = value_of(b, d, vault, sec)
        if err:
            print(f"::error::{b['repo']} {b['name']}: {err}"); bad += 1; continue
        try:
            from nacl import encoding, public  # imported at the first real write: an all-inert run needs no PyNaCl
            _, key = api("GET", f"repos/{b['repo']}/actions/secrets/public-key")
            box = public.SealedBox(public.PublicKey(key["key"].encode(), encoding.Base64Encoder()))
            enc = base64.b64encode(box.encrypt(value.encode())).decode()
            status, _ = api("PUT", f"repos/{b['repo']}/actions/secrets/{b['name']}", {"encrypted_value": enc, "key_id": key["key_id"]})
            print(f"{b['repo']} {b['name']}: {'created' if status == 201 else 'updated'}")
        except urllib.error.HTTPError as e:
            print(f"::error::{b['repo']} {b['name']}: HTTP {e.code} (the reconciler token cannot write this repo's secrets)"); bad += 1
    return 1 if bad else 0


def main(argv):
    if len(argv) < 2 or argv[0] not in ("paths", "plan", "apply"):
        sys.exit(__doc__)
    try:
        d = load(argv[1])
        if argv[0] == "paths":
            print(" ".join(paths(d)))
            return 0
        if argv[0] == "plan":
            for row in plan(d, argv[2]):
                print(json.dumps(row, sort_keys=True))
            return 0
        return apply(d, argv[2])
    except DeclError as e:
        print(f"::error::github-actions-secrets.json: {e}")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
