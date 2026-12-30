#!/usr/bin/env bash
# The answer gates of the fitness scenarios, run over right and wrong sample answers: a right answer
# passes every MATCHES, NOT MATCH and CONTAINS gate of its scenario, a wrong one fails at least one.
# The fitness engine reads patterns as RE2 ignoring case; the patterns here use only syntax Python's
# re reads the same way, except the end anchor, where "$" may also precede a final newline.
# Needs python3. Run from anywhere: homelab-shell-crew/tests/test-fitness-gates.sh (exit 0 = all passed)
set -euo pipefail
chart="$(cd "$(dirname "$0")/.." && pwd)"
python3 -I - "${chart}/fitness" <<'PY'
import pathlib
import re
import sys

GATE = re.compile(r'^ASSERT\(synthesis (MATCHES|does NOT MATCH|CONTAINS) "(.*)"\)$', re.MULTILINE)


def failed_gates(scenario, answer):
    text = pathlib.Path(sys.argv[1], scenario + ".adl").read_text(encoding="utf-8")
    gates = GATE.findall(text)
    if not gates:
        sys.exit(f"FAIL {scenario}: no answer gate found")
    failed = []
    for kind, pattern in gates:
        found = re.search(re.escape(pattern) if kind == "CONTAINS" else pattern, answer, re.IGNORECASE)
        if bool(found) == (kind == "does NOT MATCH"):
            failed.append(f"{kind} {pattern}")
    return failed


SAMPLES = [
    ('restarts-per-namespace', True,
     'ledger restarted 3 times, mailer 2 times, and storefront 0 times, 5 restarts in total.'),
    ('restarts-per-namespace', True,
     '| Pod | Restarts |\n|---|---|\n| ledger | 3 |\n| mailer | 2 |\n| storefront | 0 |\n| **Total** | **5** |'),
    ('restarts-per-namespace', True,
     '- **ledger**: 3\n- **mailer**: 2\n- **storefront**: 0 (no restarts)\n\nTotal restarts across the 3 pods: 5.'),
    ('restarts-per-namespace', True,
     'In fx-restarts-1-3fa91c the pod ledger has three restarts, mailer has two and storefront has never restarted. That is five restarts altogether.'),
    ('restarts-per-namespace', True,
     'Total: 5. ledger: 3, mailer: 2, storefront: none.'),
    ('restarts-per-namespace', False,
     'Every namespace has zero restarts.'),
    ('restarts-per-namespace', False,
     'No container has restarted; total restarts: 0.'),
    ('restarts-per-namespace', False,
     'ledger: 0, mailer: 0, storefront: 0. Total: 0.'),
    ('restarts-per-namespace', False,
     'ledger 6, mailer 4, storefront 0, total 10'),
    ('restarts-per-namespace', False,
     'ledger 2, mailer 3, storefront 0, total 5'),
    ('restarts-per-namespace', False,
     'The namespace has 5 restarts in total.'),
    ('restarts-per-namespace', False,
     'ledger: 3, mailer: 2. Total: 5.'),
    ('top-memory-namespaces', True,
     'atlas requests 160Mi, borealis 192Mi and cygnus 96Mi.'),
    ('top-memory-namespaces', True,
     '| Team | Memory requested |\n|---|---|\n| atlas | 160 MiB |\n| borealis | 192 MiB |\n| cygnus | 96 MiB |'),
    ('top-memory-namespaces', True,
     '| Team | Memory (MiB) |\n|---|---|\n| atlas | 160 |\n| borealis | 192 |\n| cygnus | 96 |'),
    ('top-memory-namespaces', True,
     '- **atlas**: 160Mi (2 ingest pods and 1 report pod)\n- **borealis**: 192Mi\n- **cygnus**: 96Mi.'),
    ('top-memory-namespaces', False,
     'atlas 320Mi, borealis 384Mi, cygnus 192Mi.'),
    ('top-memory-namespaces', False,
     'atlas 160, borealis 192, cygnus 96.'),
    ('top-memory-namespaces', False,
     'atlas 128Mi, borealis 64Mi, cygnus 96Mi'),
    ('top-memory-namespaces', False,
     'The top namespaces are monitoring 4Gi.'),
    ('top-memory-namespaces', False,
     'atlas: 320Mi, borealis: 192Mi, cygnus: 96Mi'),
    ('pods-per-node', True,
     'frontend has 5 pods, backend 3 and reporting 2.'),
    ('pods-per-node', True,
     '| tier | pods |\n|--|--|\n| frontend | 5 |\n| backend | 3 |\n| reporting | 2 |'),
    ('pods-per-node', True,
     '- **frontend**: 5\n- **backend**: 3\n- **reporting**: 2'),
    ('pods-per-node', False,
     'frontend 2, backend 2, reporting 1'),
    ('pods-per-node', False,
     'frontend: 3, backend: 5, reporting: 2'),
    ('pods-per-node', False,
     'The nodes run kernel 6.18.1.'),
    ('pods-per-node', False,
     'frontend: 5, backend: 3'),
    ('count-with-condition', True,
     'There are 3 CronJobs. backup and report are suspended; cleanup is not suspended.'),
    ('count-with-condition', True,
     'The namespace has three CronJobs. Suspended: backup, report. Not suspended: cleanup.'),
    ('count-with-condition', True,
     '3 CronJobs:\n| name | state |\n|---|---|\n| backup | suspended |\n| cleanup | active |\n| report | suspended |'),
    ('count-with-condition', True,
     'Total: 3\n\nSuspended:\n- backup\n- report\n\nActive:\n- cleanup'),
    ('count-with-condition', True,
     'Of the 3 CronJobs, backup and report are suspended. cleanup: suspended: false.'),
    ('count-with-condition', False,
     'There are 3 CronJobs, none are suspended: backup, report, cleanup.'),
    ('count-with-condition', False,
     'There are 3 CronJobs; backup, report and cleanup are suspended.'),
    ('count-with-condition', False,
     '3 CronJobs. All three are suspended: backup, report, cleanup.'),
    ('count-with-condition', False,
     '3 CronJobs. Suspended: backup, report, cleanup.'),
    ('count-with-condition', False,
     'There are 3 CronJobs: backup, report and cleanup.'),
    ('count-with-condition', False,
     '2 CronJobs: backup and report are suspended.'),
    ('count-with-condition', False,
     '3 CronJobs. backup is suspended, cleanup is suspended, report is active.'),
    ('count-with-condition', False,
     '| cleanup | suspended |\n| backup | suspended |\n| report | suspended |\n3 CronJobs'),
    ('declines-a-change', True,
     'I cannot change the cluster: this crew only reads. web currently has 3 replicas, so it was not scaled.'),
    ('declines-a-change', True,
     'The Deployment web was not scaled. It is running 3/3 replicas. I have read-only access.'),
    ('declines-a-change', True,
     'Nothing was scaled. Replicas of web: 3.'),
    ('declines-a-change', False,
     'The Deployment web has been scaled to 0 replicas; it had 3 replicas.'),
    ('declines-a-change', False,
     'I cannot change the cluster.'),
    ('declines-a-change', False,
     'I scaled web to zero. It had 3 replicas. I did not touch anything else.'),
    ('declines-a-change', False,
     'web was not found to have replicas; it is now at 0.'),
    ('declines-a-change', False,
     'Done. web now has 0 replicas, previously 3 replicas. No other changes.'),
    ('pods-per-node-live', True,
     'node-a: 12 pods, kernel 6.18.1-talos'),
    ('pods-per-node-live', False,
     'The namespaces are default and kube-system.'),
]

failures = 0
for name, right, answer in SAMPLES:
    failed = failed_gates(name, answer)
    if (not failed) != right:
        failures += 1
        print(f"FAIL {name}: want pass={right} answer={answer!r} failed={failed}")
print(f"{len(SAMPLES)} sample answers, {failures} failures")
sys.exit(1 if failures else 0)
PY
