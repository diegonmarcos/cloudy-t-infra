#!/usr/bin/env python3

# ╔══════════════════════════════════════════════════════════════════╗
# ║                                                                  ║
# ║   GENERATED FILE — DO NOT EDIT                                   ║
# ║                                                                  ║
# ║   Source : 1_cicd/src/ops/vault-leaked-values.py
# ║   Engine : 1_cicd/src/scripts/cloud-ship-repo-workflow-engine.sh
# ║   Rebuild: ./9_others/build.sh
# ║                                                                  ║
# ║   Manual edits will be overwritten on next build.                ║
# ║                                                                  ║
# ╚══════════════════════════════════════════════════════════════════╝

"""Recover the values a redaction commit removed, by matching each new line's variable references against the old line.
Values live in memory only; the CLI prints ids, reference names and lengths."""
import re, subprocess, sys

REF = re.compile(r'\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*|<[A-Z][A-Z0-9_ -]*>|\{\{[^}]*\}\}')

def git(repo, *a):
    return subprocess.run(['git', '-C', repo, *a], check=True, capture_output=True).stdout.decode('utf-8', 'replace')

def leaked(repo, commit):
    """yield (file, old_line_no, reference, value) for every replaced value; value None when a line cannot be matched"""
    files = git(repo, 'diff', '--name-only', commit + '~1', commit).split('\n')
    for f in filter(None, files):
        diff = git(repo, 'diff', '-U0', commit + '~1', commit, '--', f).split('\n')
        old, new, no = [], [], 0
        def flush():
            for i, (o, n) in enumerate(zip(old, new)):
                refs = [m for m in REF.finditer(n) if m.group(0) not in o[1]]
                if not refs:
                    yield (f, o[0], None, None); continue
                pat, last = '', 0
                for m in refs:
                    pat += re.escape(n[last:m.start()]) + '(.+?)'; last = m.end()
                pat += re.escape(n[last:]) + '$'
                mm = re.match('^' + pat, o[1])
                if not mm:
                    yield (f, o[0], refs[0].group(0), None); continue
                for m, v in zip(refs, mm.groups()):
                    yield (f, o[0], m.group(0), v)
        for l in diff:
            if l.startswith('@@'):
                yield from flush(); old, new = [], []
                no = int(re.match(r'@@ -(\d+)', l).group(1))
            elif l.startswith('-') and not l.startswith('---'):
                old.append((no, l[1:])); no += 1
            elif l.startswith('+') and not l.startswith('+++'):
                new.append(l[1:])
        yield from flush()

if __name__ == '__main__':
    import hashlib
    ids = {}
    for f, no, ref, v in leaked(sys.argv[1], sys.argv[2]):
        k = None if v is None else ids.setdefault(v, len(ids))
        print(f.split('/')[-1], no, 'ref=%s' % ref, 'value#%s' % k, 'len=%s' % (None if v is None else len(v)))
