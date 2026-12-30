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

rotate: one NEW value per group, generated here, goes to the group's `file#key` targets and to every other sops leaf
within the group's scope that held one of their old values (copies and consumers). Names and fingerprints only.
sweep: compares the values removed from public history (vault-leaked-values.py) with every vault file. The list of
matching names is written only age-encrypted to the caller's recipient, because the log of this repository is public
and a live match names a credential that is still exposed. The log carries counts only.

Environment: SOPS_AGE_KEY_FILE, VAULT_DIR.
"""
import hashlib
import importlib.util
import json
import os
import re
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


def rotate(vault, groups_json):
    """groups_json: [{"targets": ["file#KEY", ...], "scope": "regex", "format": "password"}], one NEW value per group.
    Another sops leaf follows its group when it held a target's previous value AND "file#key" matches the group's scope
    (no scope = every such leaf), so accounts that shared a value come out with different ones. With "hash_scope", every
    argon2 hash of an old value whose "file#key" matches gets the argon2id hash of the new one."""
    store = vault_secrets(vault)
    changed, olds, done = [], set(), {}
    for group in json.loads(groups_json):
        wanted = []
        for t in group['targets']:
            rel, _, key = t.partition('#')
            if not rel.startswith('Linux-Containers/') or '..' in rel or not key:
                sys.exit('::error::a target is Linux-Containers/<service>/src/<file>#KEY')
            wanted.append((rel, tuple(key.split('.'))))
        old = set()
        for rel, index in wanted:
            current = dict(store.get(rel, [])).get(index)
            if current is None:
                sys.exit('::error::no such secret: %s#%s' % (rel, name(index)))
            old.add(current)
        scope = re.compile(group.get('scope') or '')
        new = generate(group.get('format', 'password'))
        print('::add-mask::%s' % new)
        for rel, items in store.items():
            for index, value in items:
                label = '%s#%s' % (rel, name(index))
                hashed = None
                if (group.get('hash_scope') and value.startswith('$argon2') and re.search(group['hash_scope'], label)
                        and any(hash_matches(o, value) for o in old)):
                    from argon2 import PasswordHasher
                    hashed = PasswordHasher().hash(new)
                if hashed or (rel, index) in wanted or (value in old and len(value) >= MIN_PROPAGATE
                                                        and scope.search(label)):
                    if (rel, index) in done:
                        sys.exit('::error::two groups claim %s#%s' % (rel, name(index)))
                    done[(rel, index)] = hashed or new
                    changed.append((rel, index))
                    print('rotated %s#%s -> %s' % (rel, name(index), fingerprint(new)))
        olds |= old
    for (rel, index), new in done.items():
        sops_set(os.path.join(vault, rel), index, new)
    for rel in sorted({r for r, _ in changed}):
        after = dict(leaves(decrypt(os.path.join(vault, rel))))
        with open(os.path.join(vault, rel), 'rb') as f:
            data = f.read()
        for (r, index), new in done.items():
            if r != rel:
                continue
            if after.get(index) != new:
                sys.exit('::error::round trip failed: %s#%s' % (rel, name(index)))
            if new.encode() in data:
                sys.exit('::error::plaintext in %s' % rel)
    # Copies outside sops are reported, never rewritten: that would commit the new value in plaintext.
    for rel in tracked(vault):
        path = os.path.join(vault, rel)
        if rel not in store and os.path.isfile(path) and not os.path.islink(path):
            with open(path, 'rb') as f:
                data = f.read()
            if any(len(v) >= MIN_PROPAGATE and v.encode() in data for v in olds):
                print('::warning::stale plaintext copy of a previous value (not rewritten): %s' % rel)
    with open(os.environ['CHANGED_FILE'], 'w') as f:
        f.write(''.join(r + '\n' for r in sorted({r for r, _ in changed})))


def copy(vault, groups_json):
    """#2491 groups_json: [{"source": "file#KEY", "targets": ["file#KEY", ...], "remove": ["file#KEY", ...]}]. Each target
    takes the source's value (never generated, never printed); a missing top-level target key is created. A target that
    already holds it is left untouched. "remove" retires a key, only when it holds the source's value (a key with any other
    value is another secret and is refused). Names only in the log."""
    changed = []
    for group in json.loads(groups_json):
        def leaf(ref, may_create=False):
            rel, _, key = ref.partition('#')
            if not rel.startswith('Linux-Containers/') or '..' in rel or not key:
                sys.exit('::error::a source or target is Linux-Containers/<service>/src/<file>#KEY')
            doc = decrypt(os.path.join(vault, rel))
            index = tuple(key.split('.'))
            current = dict(leaves(doc or {})).get(index)
            if not current and not (may_create and len(index) == 1 and doc is not None):
                sys.exit('::error::no such secret: %s' % ref)
            return rel, index, current
        _, _, value = leaf(group['source'])
        print('::add-mask::%s' % value)
        for target in group['targets']:
            rel, index, current = leaf(target, may_create=True)
            if current == value:
                print('unchanged %s' % target)
                continue
            path = os.path.join(vault, rel)
            sops_set(path, index, value)
            with open(path, 'rb') as f:
                if value.encode() in f.read():
                    sys.exit('::error::plaintext in %s' % rel)
            if dict(leaves(decrypt(path))).get(index) != value:
                sys.exit('::error::round trip failed: %s' % target)
            changed.append(rel)
            print('copied %s -> %s' % (group['source'], target))
        for ref in group.get('remove', []):
            rel, index, current = leaf(ref)
            if current != value:
                sys.exit('::error::not removed, it holds another value: %s' % ref)
            path = os.path.join(vault, rel)
            subprocess.run(['sops', 'unset', path, sops_index(index)], check=True, capture_output=True)
            if index in dict(leaves(decrypt(path))):
                sys.exit('::error::still present: %s' % ref)
            changed.append(rel)
            print('removed %s' % ref)
    with open(os.environ['CHANGED_FILE'], 'w') as f:
        f.write(''.join(r + '\n' for r in sorted(set(changed))))


def hash_matches(value, stored):
    """True when `stored` is an argon2 or bcrypt hash of `value` (a password that survives only as its hash)."""
    try:
        if stored.startswith('$argon2'):
            from argon2 import PasswordHasher
            return PasswordHasher().verify(stored, value)
        if stored.startswith(('$2a$', '$2b$', '$2y$')):
            import bcrypt
            return bcrypt.checkpw(value.encode()[:72], stored.encode())
    except Exception:
        return False
    return False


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
                if value == current or (len(value) >= MIN_PROPAGATE and value in current) or hash_matches(value, current):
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
        rotate(vault, sys.argv[2])
    elif sys.argv[1] == 'copy':
        copy(vault, sys.argv[2])
    elif sys.argv[1] == 'sweep':
        sweep(vault, sys.argv[4:], sys.argv[2], sys.argv[3])
    else:
        sys.exit('usage: rotate GROUPS_JSON | copy GROUPS_JSON | sweep RECIPIENT OUT REPO@COMMIT...')


if __name__ == '__main__':
    main()
