#!/usr/bin/env bash
# ============================================================================
# tests/check-upstream-pins.sh — Are the pinned Python/Node still what Frappe
# requires? (network; run weekly by .github/workflows/upstream-pins.yml)
# ============================================================================
# Frappe raises requirements inside a major version: version-15 moved from
# requires-python >=3.10 to >=3.11 in Dec 2026, and every fresh Frappe 15
# install failed until the pin in lib/constants.sh was changed. This compares
# the pins with frappe's pyproject.toml / package.json on each branch, so
# such a change shows up as a failed scheduled job, not as broken installs.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source lib/constants.sh
source lib/os.sh   # version_ge

fail=0
check() {
  local ver="$1" branch="$2" python="$3" node="$4" py_spec node_spec lo hi
  local base="https://raw.githubusercontent.com/frappe/frappe/${branch}"
  py_spec="$(curl -fsSL --max-time 30 "${base}/pyproject.toml" | sed -nE 's/^requires-python *= *"([^"]+)".*/\1/p' || true)"
  node_spec="$(curl -fsSL --max-time 30 "${base}/package.json" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("engines",{}).get("node",""))' 2>/dev/null || true)"
  echo "Frappe ${ver} (${branch}): requires-python '${py_spec}', node '${node_spec}' — pinned Python ${python}, Node ${node}"

  if [[ -z "${py_spec}" ]]; then
    echo "  FAIL - could not read requires-python"; fail=1
  else
    lo="$(sed -nE 's/.*>= *([0-9]+\.[0-9]+).*/\1/p' <<< "${py_spec}")"
    hi="$(sed -nE 's/.*< *([0-9]+\.[0-9]+).*/\1/p' <<< "${py_spec}")"
    if [[ -n "${lo}" ]] && ! version_ge "${python}" "${lo}"; then
      echo "  FAIL - pinned Python ${python} is below Frappe's minimum ${lo}"; fail=1
    elif [[ -n "${hi}" ]] && version_ge "${python}" "${hi}"; then
      echo "  FAIL - pinned Python ${python} is not below Frappe's limit ${hi}"; fail=1
    else
      echo "  ok   - Python ${python} satisfies ${py_spec}"
    fi
  fi

  lo="$(sed -nE 's/.*>= *([0-9]+).*/\1/p' <<< "${node_spec}")"
  if [[ -n "${lo}" ]] && [[ "${node}" -lt "${lo}" ]]; then
    echo "  FAIL - pinned Node ${node} is below Frappe's minimum ${lo}"; fail=1
  else
    echo "  ok   - Node ${node} satisfies '${node_spec:-no engines field}'"
  fi
}

check 15 "${FRAPPE_15_CONFIG[branch]}" "${FRAPPE_15_CONFIG[python]}" "${FRAPPE_15_CONFIG[node]}"
check 16 "${FRAPPE_16_CONFIG[branch]}" "${FRAPPE_16_CONFIG[python]}" "${FRAPPE_16_CONFIG[node]}"

if [[ "${fail}" -ne 0 ]]; then
  echo ""
  echo "Update config/versions.yaml and lib/constants.sh (tests/test-version-matrix.sh keeps them equal)."
fi
exit "${fail}"
