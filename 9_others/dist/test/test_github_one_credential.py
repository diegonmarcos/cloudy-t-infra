#!/usr/bin/env python3

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 9_others/src/../test/test_github_one_credential.py
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

"""#2491 one GitHub credential. Red when a file embeds a GitHub token, or references a GitHub credential name that is
neither the declared one nor a declared exception of 9_others/github-credential-policy.json (its retire list holds only
what is left and only shrinks). Scans the git-tracked files of every root given (default: this repo, a_solutions)."""
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOKEN = re.compile(r'(?<![A-Za-z0-9_])(gh[pousr]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9]{22}_[A-Za-z0-9]{59})')
NAME = re.compile(r'(?<![A-Za-z0-9_])('
                  r'(?:[A-Z0-9]+_)*(?:GH|GHCR|GITHUB)_(?:[A-Z0-9]+_)*(?:TOKEN|PAT|SECRET)(?:_[A-Z0-9]+)*'
                  r'|(?:[A-Z0-9]+_)*(?:DEPLOY_KEY|DISPATCH_TOKEN)(?:_[A-Z0-9]+)*|(?:[A-Z0-9]+_)+VAULT_TOKEN(?:_[A-Z0-9]+)*)(?![A-Za-z0-9_])')
SKIP = re.compile(r'(^|/)(dist|vendor|node_modules|z_archive|a0_tasks|\.claude|_dotfiles|0_hub|I_cloud)(/|$)|\.md$'
                  r'|_cloud-data-consolidated\.json$')
TOKEN_SKIP = re.compile(r'(^|/)(\.claude|_dotfiles|0_hub|I_cloud)(/|$)')  # mirrors of the hook's own fixtures
POLICY = 'github-credential-policy.json'


def scan(path, text, policy):
    bad = []
    if not TOKEN_SKIP.search(path) and TOKEN.search(text):
        bad.append('%s: embeds a GitHub token' % path)
    if SKIP.search(path) or path.endswith((POLICY, 'test_github_one_credential.py')):
        return bad
    known = set(policy['declared']['names']) | set(policy['retire']) | set(policy['exceptions'])
    bad += ['%s: undeclared GitHub credential name %s' % (path, n) for n in sorted({n[4:] if n.startswith('SRC_') else n for n in NAME.findall(text)} - known)]
    return bad


def files(root):
    out = subprocess.run(['git', '-C', root, 'ls-files', '-z'], check=True, capture_output=True).stdout.decode()
    for rel in filter(None, out.split('\0')):
        path = os.path.join(root, rel)
        if os.path.isfile(path) and not os.path.islink(path):
            with open(path, 'rb') as f:
                data = f.read()
            if b'\0' not in data[:4096]:
                yield rel, data.decode('utf-8', 'replace')


def mutants(policy):
    red = {
        'new secret name in a workflow': ('.github/workflows/x.yml', 'T: ${{ secrets.MY_GITHUB_TOKEN }}'),
        'new pull token in a declaration': ('svc/build.json', '{"env":["GHCR_READ_TOKEN"]}'),
        'new vault checkout token': ('.github/workflows/x.yml', 'token: ${{ secrets.X_SIGNING_VAULT_TOKEN }}'),
        'new deploy key': ('a/b.sh', 'echo "$X_DEPLOY_KEY_2"'),
        'new source binding': ('.github/workflows/x.yml', 'SRC_OTHER_GH_TOKEN: x'),
        'embedded classic token': ('a/b.json', 'x ghp_' + 'a' * 36),
        'embedded fine-grained token in dist': ('svc/dist/x', 'github_pat_' + 'a' * 22 + '_' + 'b' * 59),
    }
    ok = [('.github/workflows/x.yml', 'T: ${{ secrets.%s }}' % n) for n in policy['declared']['names']]
    failed = [k for k, (p, t) in red.items() if not scan(p, t, policy)]
    failed += ['declared name refused: ' + t for p, t in ok if scan(p, t, policy)]
    failed += ['retire list only shrinks: ' + n for n in policy['retire'] if n != 'GITHUB_MIRROR_TOKEN']
    failed += ['exception without a reason: ' + n for n, why in policy['exceptions'].items() if len(why) < 40]
    if list(policy['exceptions']) != ['AUTH_BROKER_GITHUB_APP_CLIENT_SECRET']:
        failed.append('exceptions: only the user sign-in client secret is allowed')
    both = set(policy['declared']['names']) & set(policy['retire'])
    failed += ['declared and retiring: ' + n for n in sorted(both)]
    for k in failed:
        print('FAIL mutant/' + k)
    if not failed:
        print('ok   %d mutants red, declared names pass' % len(red))
    return not failed


def main():
    with open(os.path.join(HERE, '..', POLICY)) as f:
        policy = json.load(f)
    top = os.path.abspath(os.path.join(HERE, '..', '..'))
    roots = sys.argv[1:] or [top] + [p for p in [os.path.join(top, 'a_solutions')] if os.path.exists(os.path.join(p, '.git'))]
    good = mutants(policy)
    bad = [b for r in roots for rel, text in files(r) for b in scan(rel, text, policy)]
    for b in bad:
        print('FAIL ' + b)
    print('roots: %d, violations: %d, names still to retire: %d' % (len(roots), len(bad), len(policy['retire'])))
    sys.exit(0 if good and not bad else 1)


if __name__ == '__main__':
    main()
