#!/usr/bin/env bash
# ============================================================================
# tests/test-lint.sh — Guards against a crash class shellcheck doesn't see
# ============================================================================
# Under `set -Eeuo pipefail`, `x="$(… | grep …)"` aborts the whole installer
# when grep finds nothing — silently, with no failure screen. This has caused
# three separate bugs. Every such assignment must end in `|| true` (or
# `|| echo …`) — wherever grep sits in the pipeline (pipefail), and
# including `grep -c`, which also exits 1 when it counts zero.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

findings="$(python3 - <<'PYEOF'
import glob, re
for path in sorted(glob.glob("lib/*.sh")) + ["install-frappe.sh"]:
    lines = open(path).read().split("\n")
    i = 0
    while i < len(lines):
        start, stmt = i, lines[i]
        while stmt.rstrip().endswith("\\") and i + 1 < len(lines):
            i += 1
            stmt = stmt.rstrip()[:-1] + " " + lines[i].strip()
        s = stmt.strip()
        if (re.search(r'^(local\s+)?[A-Za-z_][A-Za-z0-9_]*="?\$\(', s)
                and re.search(r"\bgrep\b", s)
                and "|| true" not in s and "|| echo" not in s):
            print(f"{path}:{start + 1}: {s[:110]}")
        i += 1
    # `cmd | grep -q …` under pipefail: grep quits at the first match, cmd
    # gets SIGPIPE (exit 141) and the whole test reads as false — this hid
    # tzdata-legacy (and could make a used port look free). Use
    # `grep … >/dev/null`, which reads all input. (`bash -c "…"` strings run
    # without pipefail; `echo/printf … |` and here-strings can't SIGPIPE.)
    for n, line in enumerate(lines):
        if (re.search(r"\|\s*grep\s+(-[A-Za-z]*q[A-Za-z]*|-q)\b", line)
                and not re.search(r"bash -c|^\s*#|(echo|printf)\s[^|]*\|\s*grep", line)):
            print(f"{path}:{n + 1}: '| grep -q' under pipefail can fail with SIGPIPE — use 'grep … >/dev/null'")
    # `x=$?` right after `fi`: $? is then the if's status (0 when the
    # condition was false) — this once made failed steps report success.
    for n in range(1, len(lines)):
        if re.match(r"^\s*(local\s+)?\w+=\$\?\s*$", lines[n]) and lines[n - 1].strip() == "fi":
            print(f"{path}:{n + 1}: exit code read after 'fi' (always 0) — read it in an else branch")
PYEOF
)"

if [[ -z "${findings}" ]]; then
  echo "  ok   - every \$(… | grep …) assignment has a fallback"
  echo ""
  echo "RESULTS: 1 passed, 0 failed"
  exit 0
fi
echo "  FAIL - unguarded \$(… | grep …) assignments (add '|| true'):"
printf '         %s\n' "${findings}"
echo ""
echo "RESULTS: 0 passed, 1 failed"
exit 1
