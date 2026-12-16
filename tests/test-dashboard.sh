#!/usr/bin/env bash
# ============================================================================
# tests/test-dashboard.sh — The bench manager web page (python unit tests)
# ============================================================================
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec </dev/null
out="$(python3 tests/dashboard_test.py 2>&1)"; rc=$?
printf '%s\n' "${out}" | grep -E "\.\.\. (ok|FAIL|ERROR)" | sed -E 's/^(test_[a-z_]+) \(([^)]*)\) \.\.\. ok$/  ok   - \2.\1/; s/^(test_[a-z_]+) \(([^)]*)\) \.\.\. (FAIL|ERROR)$/  FAIL - \2.\1/'
[[ "${rc}" -ne 0 ]] && printf '%s\n' "${out}" | tail -n 25
pass="$(printf '%s\n' "${out}" | grep -c '\.\.\. ok$' || true)"
fail="$(printf '%s\n' "${out}" | grep -cE '\.\.\. (FAIL|ERROR)$' || true)"
echo ""
echo "============================================================"
echo "RESULTS: ${pass} passed, ${fail} failed"
echo "============================================================"
[[ "${rc}" -eq 0 ]]
