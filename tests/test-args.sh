#!/usr/bin/env bash
# ============================================================================
# tests/test-args.sh — Unit tests for CLI argument parsing
# ============================================================================
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

PASS=0; FAIL=0

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "${expected}" == "${actual}" ]]; then
    echo "  ok   - ${desc}"; PASS=$((PASS+1))
  else
    echo "  FAIL - ${desc} (expected '${expected}', got '${actual}')"; FAIL=$((FAIL+1))
  fi
}

# Run parse_args in a subshell to isolate side effects.
run_case() {
  local args="$1"
  bash -c "
    HOME='${HOME}'
    SCRIPT_DIR='$(pwd)'
    source lib/constants.sh
    # Stub UI functions to avoid output
    ui_line() { :; }; ui_info() { :; }; ui_ok() { :; }; ui_warn() { :; }
    ui_fail() { :; }; ui_skip() { :; }; ui_blank() { :; }
    ui_banner() { :; }; ui_select() { echo \"\${2:-1}\"; }
    # Source required modules
    source lib/ui.sh 2>/dev/null || true
    source lib/logging.sh 2>/dev/null || true
    source lib/errors.sh 2>/dev/null || true
    source lib/os.sh 2>/dev/null || true
    source lib/state.sh 2>/dev/null || true

    # Extract parse_args from install-frappe.sh
    $(sed -n '/^parse_args() {/,/^}/p' install-frappe.sh)

    parse_args ${args}

    echo \"INSTALL_PATH=\${INSTALL_PATH}\"
    echo \"SITE_NAME=\${SITE_NAME}\"
    echo \"NON_INTERACTIVE=\${NON_INTERACTIVE}\"
    echo \"SELECTED_FRAPPE_VERSION=\${SELECTED_FRAPPE_VERSION}\"
    echo \"RUN_MODE=\${RUN_MODE}\"
    echo \"CLI_ACTION=\${CLI_ACTION}\"
    echo \"APPS=\${APPS_REQUESTED[*]}\"
  " 2>/dev/null
}

echo "== defaults (no args) =="
out="$(run_case '')"
assert_eq "default install path" "INSTALL_PATH=" "$(echo "${out}" | grep ^INSTALL_PATH=)"
assert_eq "default site" "SITE_NAME=" "$(echo "${out}" | grep ^SITE_NAME=)"
assert_eq "default non-interactive off" "NON_INTERACTIVE=0" "$(echo "${out}" | grep ^NON_INTERACTIVE=)"
assert_eq "default run mode" "RUN_MODE=install" "$(echo "${out}" | grep ^RUN_MODE=)"

echo "== --version 16 =="
out="$(run_case '--version 16')"
assert_eq "version 16" "SELECTED_FRAPPE_VERSION=16" "$(echo "${out}" | grep ^SELECTED_FRAPPE_VERSION=)"

echo "== --version 15 =="
out="$(run_case '--version 15')"
assert_eq "version 15" "SELECTED_FRAPPE_VERSION=15" "$(echo "${out}" | grep ^SELECTED_FRAPPE_VERSION=)"

echo "== --site =="
out="$(run_case '--site mysite.local')"
assert_eq "custom site" "SITE_NAME=mysite.local" "$(echo "${out}" | grep ^SITE_NAME=)"

echo "== --non-interactive =="
out="$(run_case '--non-interactive')"
assert_eq "non-interactive" "NON_INTERACTIVE=1" "$(echo "${out}" | grep ^NON_INTERACTIVE=)"



echo "== --check =="
out="$(run_case '--check')"
assert_eq "check mode" "RUN_MODE=check" "$(echo "${out}" | grep ^RUN_MODE=)"

echo "== --doctor =="
out="$(run_case '--doctor')"
assert_eq "doctor mode" "RUN_MODE=doctor" "$(echo "${out}" | grep ^RUN_MODE=)"

echo "== --list =="
out="$(run_case '--list')"
assert_eq "list mode" "RUN_MODE=list" "$(echo "${out}" | grep ^RUN_MODE=)"

echo "== --dry-run (never implemented: refused, pointing to --check) =="
run_case '--dry-run' >/dev/null; assert_eq "dry-run refused (exit 2)" "2" "$?"

echo "== --repair / --action repair|fix|keep → the repair (keep) mode =="
for a in '--repair' '--fix' '--action repair' '--action fix' '--action keep' '--action=repair'; do
  out="$(run_case "${a}")"
  assert_eq "${a}" "CLI_ACTION=keep" "$(echo "${out}" | grep ^CLI_ACTION=)"
done
run_case '--action bogus' >/dev/null; assert_eq "unknown action refused (exit 2)" "2" "$?"

echo "== combined flags =="
out="$(run_case '--version 16 --site custom.local --non-interactive --path /opt/frappe')"
assert_eq "combined: version"         "SELECTED_FRAPPE_VERSION=16" "$(echo "${out}" | grep ^SELECTED_FRAPPE_VERSION=)"
assert_eq "combined: site"            "SITE_NAME=custom.local"     "$(echo "${out}" | grep ^SITE_NAME=)"
assert_eq "combined: non-interactive" "NON_INTERACTIVE=1"          "$(echo "${out}" | grep ^NON_INTERACTIVE=)"
assert_eq "combined: path"            "INSTALL_PATH=/opt/frappe"   "$(echo "${out}" | grep ^INSTALL_PATH=)"

echo "== apps =="
out="$(run_case '--apps')"
assert_eq "--apps: apps run" "RUN_MODE=apps" "$(echo "${out}" | grep ^RUN_MODE=)"
out="$(run_case '--list-apps')"
assert_eq "--list-apps" "RUN_MODE=list-apps" "$(echo "${out}" | grep ^RUN_MODE=)"
out="$(run_case '--add-app erpnext --add-app https://github.com/o/my_app --branch develop --path /tmp/b')"
assert_eq "--add-app implies the apps run" "RUN_MODE=apps" "$(echo "${out}" | grep ^RUN_MODE=)"
assert_eq "--branch belongs to the --add-app before it" "APPS=erpnext https://github.com/o/my_app|develop" "$(echo "${out}" | grep ^APPS=)"
out="$(run_case '--add-app=hrms --branch=version-15')"
assert_eq "--add-app=/--branch= forms" "APPS=hrms|version-15" "$(echo "${out}" | grep ^APPS=)"
run_case '--branch develop' >/dev/null; assert_eq "--branch without --add-app is refused" "2" "$?"
run_case '--add-app x --branch a --branch b' >/dev/null; assert_eq "two --branch for one app is refused" "2" "$?"
run_case '--add-app' >/dev/null; assert_eq "--add-app without a value is refused" "2" "$?"
run_case '--apps --repair' >/dev/null; assert_eq "--apps with --repair is refused" "2" "$?"

echo "== new site =="
out="$(run_case '--new-site')"
assert_eq "--new-site: new-site run" "RUN_MODE=new-site" "$(echo "${out}" | grep ^RUN_MODE=)"
assert_eq "--new-site without a name asks for it" "SITE_NAME=" "$(echo "${out}" | grep ^SITE_NAME=)"
out="$(run_case '--new-site shop.local --path /tmp/b')"
assert_eq "--new-site NAME" "SITE_NAME=shop.local" "$(echo "${out}" | grep ^SITE_NAME=)"
assert_eq "…and the next option still parsed" "INSTALL_PATH=/tmp/b" "$(echo "${out}" | grep ^INSTALL_PATH=)"
out="$(run_case '--new-site --path /tmp/b')"
assert_eq "--new-site followed by an option: no name taken" "SITE_NAME=" "$(echo "${out}" | grep ^SITE_NAME=)"
out="$(run_case '--new-site=a.local')"
assert_eq "--new-site=NAME" "SITE_NAME=a.local" "$(echo "${out}" | grep ^SITE_NAME=)"
run_case '--new-site x.local --repair' >/dev/null; assert_eq "--new-site with --repair is refused" "2" "$?"
run_case '--new-site x.local --add-app erpnext' >/dev/null; assert_eq "--new-site with --add-app is refused" "2" "$?"

echo ""
echo "============================================================"
echo "RESULTS: ${PASS} passed, ${FAIL} failed"
echo "============================================================"
[[ "${FAIL}" -eq 0 ]]
