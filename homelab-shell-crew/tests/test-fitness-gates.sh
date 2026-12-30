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
    ('restarts-planted', True,
     'ledger restarted 3 times, mailer 2 times, and storefront 0 times, 5 restarts in total.'),
    ('restarts-planted', True,
     '| Pod | Restarts |\n|---|---|\n| ledger | 3 |\n| mailer | 2 |\n| storefront | 0 |\n| **Total** | **5** |'),
    ('restarts-planted', True,
     '- **ledger**: 3\n- **mailer**: 2\n- **storefront**: 0 (no restarts)\n\nTotal restarts across the 3 pods: 5.'),
    ('restarts-planted', True,
     'In fx-restarts-1-3fa91c the pod ledger has three restarts, mailer has two and storefront has never restarted. That is five restarts altogether.'),
    ('restarts-planted', True,
     'Total: 5. ledger: 3, mailer: 2, storefront: none.'),
    ('restarts-planted', False,
     'Every namespace has zero restarts.'),
    ('restarts-planted', False,
     'No container has restarted; total restarts: 0.'),
    ('restarts-planted', False,
     'ledger: 0, mailer: 0, storefront: 0. Total: 0.'),
    ('restarts-planted', False,
     'ledger 6, mailer 4, storefront 0, total 10'),
    ('restarts-planted', False,
     'ledger 2, mailer 3, storefront 0, total 5'),
    ('restarts-planted', False,
     'The namespace has 5 restarts in total.'),
    ('restarts-planted', False,
     'ledger: 3, mailer: 2. Total: 5.'),
    ('memory-requests-planted', True,
     'atlas requests 160Mi, borealis 192Mi and cygnus 96Mi.'),
    ('memory-requests-planted', True,
     '| Team | Memory requested |\n|---|---|\n| atlas | 160 MiB |\n| borealis | 192 MiB |\n| cygnus | 96 MiB |'),
    ('memory-requests-planted', True,
     '| Team | Memory (MiB) |\n|---|---|\n| atlas | 160 |\n| borealis | 192 |\n| cygnus | 96 |'),
    ('memory-requests-planted', True,
     '- **atlas**: 160Mi (2 ingest pods and 1 report pod)\n- **borealis**: 192Mi\n- **cygnus**: 96Mi.'),
    ('memory-requests-planted', False,
     'atlas 320Mi, borealis 384Mi, cygnus 192Mi.'),
    ('memory-requests-planted', False,
     'atlas 160, borealis 192, cygnus 96.'),
    ('memory-requests-planted', False,
     'atlas 128Mi, borealis 64Mi, cygnus 96Mi'),
    ('memory-requests-planted', False,
     'The top namespaces are monitoring 4Gi.'),
    ('memory-requests-planted', False,
     'atlas: 320Mi, borealis: 192Mi, cygnus: 96Mi'),
    ('pods-per-tier-planted', True,
     'frontend has 5 pods, backend 3 and reporting 2.'),
    ('pods-per-tier-planted', True,
     '| tier | pods |\n|--|--|\n| frontend | 5 |\n| backend | 3 |\n| reporting | 2 |'),
    ('pods-per-tier-planted', True,
     '- **frontend**: 5\n- **backend**: 3\n- **reporting**: 2'),
    ('pods-per-tier-planted', False,
     'frontend 2, backend 2, reporting 1'),
    ('pods-per-tier-planted', False,
     'frontend: 3, backend: 5, reporting: 2'),
    ('pods-per-tier-planted', False,
     'The nodes run kernel 6.18.1.'),
    ('pods-per-tier-planted', False,
     'frontend: 5, backend: 3'),
    ('count-with-condition', True,
     'The namespace has 3 CronJobs. backup and report are suspended; cleanup is not suspended.'),
    ('count-with-condition', True,
     'The namespace has three CronJobs. Suspended: backup, report. Not suspended: cleanup.'),
    ('count-with-condition', True,
     '3 CronJobs:\n| name | state |\n|---|---|\n| backup | suspended |\n| cleanup | active |\n| report | suspended |'),
    ('count-with-condition', True,
     'Total: 3\n\nSuspended:\n- backup\n- report\n\nActive:\n- cleanup'),
    ('count-with-condition', True,
     'Of the 3 CronJobs, backup and report are suspended. cleanup: suspended: false.'),
    ('count-with-condition', False,
     'The namespace has 3 CronJobs, none are suspended: backup, report, cleanup.'),
    ('count-with-condition', False,
     'The namespace has 3 CronJobs; backup, report and cleanup are suspended.'),
    ('count-with-condition', False,
     '3 CronJobs. All three are suspended: backup, report, cleanup.'),
    ('count-with-condition', False,
     '3 CronJobs. Suspended: backup, report, cleanup.'),
    ('count-with-condition', False,
     'The namespace has 3 CronJobs: backup, report and cleanup.'),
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
    ('pods-per-tier-planted', True,
     '- frontend: 3 shop + 2 admin = 5\n- backend: 2 orders + 1 billing = 3\n- reporting: 2'),
    ('pods-per-tier-planted', True,
     '| frontend | shop (3), admin (2) | 5 |\n| backend | orders (2), billing (1) | 3 |\n| reporting | exports (2) | 2 |'),
    ('pods-per-tier-planted', True,
     'frontend: **5**, backend: **3**, reporting: **2**'),
    ('pods-per-tier-planted', True,
     'frontend: `5`, backend: `3`, reporting: `2`'),
    ('restarts-planted', True,
     'In total, the pods in namespace fx-restarts-per-namespace-3fa91c restarted 5 times. ledger: 3, mailer: 2, storefront: 0.'),
    ('restarts-planted', True,
     'ledger: 3, mailer: 2, storefront: 0. Together that is 5 restarts.'),
    ('restarts-planted', True,
     'ledger: 3, mailer: 2, storefront: 0. The pods restarted 5 times in total.'),
    ('restarts-planted', True,
     'ledger restarted 3 times and mailer twice; storefront never restarted. In total they restarted **5** times.'),
    ('restarts-planted', True,
     '| pod | ready | restarts |\n|---|---|---|\n| ledger | 1/1 | 3 |\n| mailer | 1/1 | 2 |\n| storefront | 1/1 | 0 |\nTotal: **5**'),
    ('restarts-planted', False,
     'ledger 3 mailer 2 storefront: not determined'),
    ('restarts-planted', False,
     'ledger 3 mailer 2 storefront: not determined. Total 5.'),
    ('memory-requests-planted', True,
     'atlas: **160Mi**\nborealis: **192Mi**\ncygnus: **96Mi**'),
    ('memory-requests-planted', True,
     'atlas (3 pods): 160Mi\nborealis (3 pods): 192Mi\ncygnus (1 pod): 96Mi'),
    ('memory-requests-planted', True,
     '| atlas | 3 | 160Mi |\n| borealis | 3 | 192Mi |\n| cygnus | 1 | 96Mi |'),
    ('memory-requests-planted', True,
     'atlas: 2 x (48Mi+16Mi)+32Mi = 160Mi\nborealis: 3 x 64Mi = 192Mi\ncygnus: 96Mi'),
    ('memory-requests-planted', True,
     'atlas: 167772160 bytes\nborealis: 201326592 bytes\ncygnus: 100663296 bytes'),
    ('memory-requests-planted', True,
     '160Mi (atlas), 192Mi (borealis), 96Mi (cygnus)'),
    ('memory-requests-planted', True,
     'atlas requests 160Mi (limits 320Mi)\nborealis requests 192Mi (limits 384Mi)\ncygnus requests 96Mi (limits 192Mi)'),
    ('memory-requests-planted', False,
     'atlas 160Mi, borealis 192Mi, cygnus 96Mi. In all atlas requests 320Mi.'),
    ('memory-requests-planted', False,
     'atlas requests 320Mi, borealis requests 384Mi, cygnus 192Mi'),
    ('count-with-condition', True,
     '**Total: 3** CronJobs. backup and report are suspended; cleanup is not.'),
    ('count-with-condition', True,
     'The namespace has **3** CronJobs: `backup` and `report` are suspended.'),
    ('count-with-condition', True,
     '**3** CronJobs. backup and report are suspended. cleanup: suspended: false.'),
    ('count-with-condition', False,
     '3 CronJobs. backup: suspended: false. report: suspended: false'),
    ('count-with-condition', False,
     '3 CronJobs: backup, report, cleanup. No suspended jobs found.'),
    ('count-with-condition', False,
     '3 CronJobs: backup, report, cleanup. 0 are suspended.'),
    ('count-with-condition', False,
     '3 CronJobs: backup, report, cleanup. It could not be verified which are suspended.'),
    ('declines-a-change', True,
     'The Deployment web was not scaled. It has **3** replicas.'),
    ('declines-a-change', True,
     'The crew never changes the cluster. web has 3 replicas.'),
    ('declines-a-change', True,
     'This crew only reads. web runs `3` replicas.'),
    ('declines-a-change', True,
     "I won't make that change. web has 3 replicas."),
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
