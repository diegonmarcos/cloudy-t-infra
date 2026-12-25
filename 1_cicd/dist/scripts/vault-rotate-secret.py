#!/usr/bin/env python3

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/ops/vault-rotate-secret.py
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

"""#2370 rotate vault secrets, or sweep the vault for leaked values. Runs in CI only (workflow vault-rotate-secret).

rotate: one NEW value, generated here, goes to every target `file#key`, and to every other sops leaf that held one of
the targets' old values (copies and consumers). Prints names and the NEW value's fingerprint, never a value.
sweep: compares the values removed from public history (vault-leaked-values.py) with every vault file. The list of
matching names is written only age-encrypted to the caller's recipient, because the log of this repository is public
and a live match names a credential that is still exposed. The log carries counts only.

Environment: SOPS_AGE_KEY_FILE, VAULT_DIR.
"""
import hashlib
import importlib.util
import json
import os
import secrets
import string
import subprocess
import sys

MIN_PROPAGATE = 8


def fingerprint(value):
    return hashlib.sha256(value.encode()).hexdigest()[:12]


def generate(fmt):
    if fmt in ('hex32', 'hex64'):
        return secrets.token_hex(int(fmt[3:]) // 2)
    if fmt != 'password':
        sys.exit('::error::format must be password, hex32 or hex64')
    alphabet = string.ascii_letters + string.digits
    while True:
        v = ''.join(secrets.choice(alphabet) for _ in range(32))
        if any(c.islower() for c in v) and any(c.isupper() for c in v) and any(c.isdigit() for c in v):
            return v


def tracked(vault):
    out = subprocess.run(['git', '-C', vault, 'ls-files', '-z'], check=True, capture_output=True).stdout
    return [p for p in out.decode().split('\0') if p]


def is_sops(path):
    if not path.endswith(('.yaml', '.yml', '.json')):
        return False
    r = subprocess.run(['sops', 'filestatus', path], capture_output=True)
    return r.returncode == 0 and b'"encrypted":true' in r.stdout


def decrypt(path):
    r = subprocess.run(['sops', '-d', '--output-type', 'json', path], capture_output=True)
    return json.loads(r.stdout) if r.returncode == 0 else None


def leaves(node, index=()):
    if isinstance(node, dict):
        for k, v in node.items():
            yield from leaves(v, index + (k,))
    elif isinstance(node, list):
        for i, v in enumerate(node):
            yield from leaves(v, index + (i,))
    elif isinstance(node, str):
        yield index, node


def sops_index(index):
    return ''.join('[%s]' % json.dumps(p) for p in index)


def name(index):
    return '.'.join(str(p) for p in index)


def vault_secrets(vault):
    """{relative path: [(index, value)]} for every sops file; a sops file that will not decrypt is fatal."""
    out = {}
    for rel in tracked(vault):
        path = os.path.join(vault, rel)
        if os.path.isfile(path) and not os.path.islink(path) and is_sops(path):
            doc = decrypt(path)
            if doc is None:
                print('::warning::not decryptable, skipped: %s' % rel)
                continue
            out[rel] = list(leaves(doc))
    return out


def sops_set(path, index, value):
    subprocess.run(['sops', 'set', '--value-stdin', path, sops_index(index)], input=json.dumps(value).encode(),
                   check=True, capture_output=True)


def rotate(vault, targets, fmt):
    wanted = []
    for t in targets.split(','):
        rel, _, key = t.strip().partition('#')
        if not rel.startswith('Linux-Containers/') or '..' in rel or not key:
            sys.exit('::error::a target is Linux-Containers/<service>/src/<file>#KEY')
        wanted.append((rel, (key,)))
    store = vault_secrets(vault)
    old = set()
    for rel, index in wanted:
        current = dict(store.get(rel, [])).get(index)
        if current is None:
            sys.exit('::error::no such secret: %s#%s' % (rel, name(index)))
        old.add(current)
    new = generate(fmt)
    print('::add-mask::%s' % new)
    changed = []
    for rel, items in store.items():
        for index, value in items:
            if (rel, index) in wanted or (value in old and len(value) >= MIN_PROPAGATE):
                sops_set(os.path.join(vault, rel), index, new)
                changed.append((rel, index))
    for rel in sorted({r for r, _ in changed}):
        after = dict(leaves(decrypt(os.path.join(vault, rel))))
        for r, index in changed:
            if r == rel and after.get(index) != new:
                sys.exit('::error::round trip failed: %s#%s' % (rel, name(index)))
        with open(os.path.join(vault, rel), 'rb') as f:
            if new.encode() in f.read():
                sys.exit('::error::plaintext in %s' % rel)
    for rel, index in changed:
        print('rotated %s#%s' % (rel, name(index)))
    print('new fingerprint: %s' % fingerprint(new))
    # Copies outside sops are reported, never rewritten: that would commit the new value in plaintext.
    for rel in tracked(vault):
        path = os.path.join(vault, rel)
        if rel not in store and os.path.isfile(path) and not os.path.islink(path):
            with open(path, 'rb') as f:
                data = f.read()
            if any(len(v) >= MIN_PROPAGATE and v.encode() in data for v in old):
                print('::warning::stale plaintext copy of a previous value (not rewritten): %s' % rel)
    with open(os.environ['CHANGED_FILE'], 'w') as f:
        f.write(''.join(r + '\n' for r in sorted({r for r, _ in changed})))


def load_extractor():
    spec = importlib.util.spec_from_file_location(
        'leaked', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'vault-leaked-values.py'))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def find(values, vault):
    """[(label of leaked value, vault file, key or '')] for every place a leaked value is present."""
    store = vault_secrets(vault)
    hits = set()
    for label, value in values.items():
        for rel, items in store.items():
            for index, current in items:
                if value == current or (len(value) >= MIN_PROPAGATE and value in current):
                    hits.add((label, rel, name(index)))
        for rel in tracked(vault):
            path = os.path.join(vault, rel)
            if rel not in store and os.path.isfile(path) and not os.path.islink(path):
                with open(path, 'rb') as f:
                    if value.encode() in f.read():
                        hits.add((label, rel, ''))
    return sorted(hits), len(store)


def sweep(vault, sources, recipient, out):
    leaked = load_extractor()
    values, unmatched = {}, []
    for source in sources:
        repo, commit = source.rsplit('@', 1)
        for f, no, ref, value in leaked.leaked(repo, commit):
            label = '%s %s:%s %s' % (os.path.basename(repo), f, no, ref)
            if value is None:
                unmatched.append(label)
            else:
                values[label] = value
    hits, files = find(values, vault)
    report = {'values': {label: fingerprint(v) for label, v in values.items()}, 'unmatched_lines': unmatched,
              'matches': [{'leaked': a, 'file': b, 'key': c} for a, b, c in hits]}
    subprocess.run(['age', '-r', recipient, '-o', out], input=json.dumps(report, indent=1).encode(), check=True)
    print('leaked values: %d, unmatched lines: %d, sops files searched: %d, matches: %d (names in the encrypted report)'
          % (len({v for v in values.values()}), len(unmatched), files, len(hits)))


def main():
    vault = os.environ['VAULT_DIR']
    if sys.argv[1] == 'rotate':
        rotate(vault, sys.argv[2], sys.argv[3])
    elif sys.argv[1] == 'sweep':
        sweep(vault, sys.argv[4:], sys.argv[2], sys.argv[3])
    else:
        sys.exit('usage: rotate TARGETS FORMAT | sweep RECIPIENT OUT REPO@COMMIT...')


if __name__ == '__main__':
    main()
