#!/usr/bin/env bash
# ============================================================================
# tests/test-apps.sh — Installing Frappe apps (no network, no root, no bench)
# ============================================================================
# Links are understood the way people paste them, branches are chosen for the
# bench's Frappe version, requirements come first, and an app already in the
# bench is never downloaded again.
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

source lib/constants.sh
ui_info() { :; }; ui_warn() { :; }; ui_line() { :; }; ui_ok() { :; }; ui_skip() { SKIPPED+=("$*"); }
ui_short_path() { echo "$1"; }
fail_fatal() { FATAL="$1"; }
source lib/apps.sh

parsed() { if apps_parse_source "$1"; then echo "${APP_SRC_URL}|${APP_SRC_BRANCH}|${APP_SRC_NAME}"; else echo "ERR"; fi; }

echo "== links as people paste them =="
assert_eq "GitHub link"              "https://github.com/acme/my_app||my_app"        "$(parsed https://github.com/acme/my_app)"
assert_eq "trailing .git and slash"  "https://github.com/acme/my-app.git||my_app"    "$(parsed 'https://github.com/acme/my-app.git/')"
assert_eq "browser link to a branch" "https://github.com/acme/my_app|develop|my_app" "$(parsed https://github.com/acme/my_app/tree/develop)"
assert_eq "branch with a slash"      "https://github.com/acme/x|release/v2|x"        "$(parsed https://github.com/acme/x/tree/release/v2)"
assert_eq "GitLab branch link"       "https://gitlab.com/g/sub/app|main|app"         "$(parsed https://gitlab.com/g/sub/app/-/tree/main)"
assert_eq "owner/repo shorthand"     "https://github.com/acme/Shop||shop"            "$(parsed acme/Shop)"
assert_eq "SSH link"                 "git@github.com:acme/app.git||app"              "$(parsed git@github.com:acme/app.git)"
assert_eq "spaces around are trimmed" "https://github.com/a/b||b"                    "$(parsed '  https://github.com/a/b  ')"
assert_eq "plain http refused"       "ERR" "$(parsed http://github.com/a/b)"
assert_eq "no repository part"       "ERR" "$(parsed https://github.com/acme)"
assert_eq "option-looking value"     "ERR" "$(parsed --upload-pack=evil)"
assert_eq "shell characters"         "ERR" "$(parsed 'https://github.com/a/b;rm')"
assert_eq "a plain word"             "ERR" "$(parsed erpnext)"
assert_eq "empty"                    "ERR" "$(parsed '')"
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP}"' EXIT
mkdir -p "${TMP}/local_app/.git"
assert_eq "a local repository"       "${TMP}/local_app||local_app" "$(parsed "${TMP}/local_app")"
assert_eq "a folder that isn't a repo" "ERR" "$(parsed "${TMP}")"

echo "== branch names =="
apps_valid_branch "version-15"; assert_eq "version-15 ok" "0" "$?"
apps_valid_branch "feature/x.1"; assert_eq "feature/x.1 ok" "0" "$?"
apps_valid_branch "-x";  assert_eq "leading dash refused" "1" "$?"
apps_valid_branch "a..b"; assert_eq "'..' refused" "1" "$?"
apps_valid_branch "a b"; assert_eq "space refused" "1" "$?"

echo "== the same repository written differently =="
assert_eq "https = ssh" "$(apps_url_key https://github.com/Acme/App.git)" "$(apps_url_key git@github.com:acme/app)"
assert_eq "token in link ignored" "github.com/acme/app" "$(apps_url_key https://x:tok@github.com/acme/app/)"
assert_eq "token hidden on screen" "https://***@github.com/a/b" "$(apps_mask_url https://user:secret@github.com/a/b)"

echo "== branch for the bench's Frappe version =="
list=$'@default develop\ndevelop\nmain\nversion-15\nversion-16'
assert_eq "version-15 bench"  "version-15" "$(apps_pick_branch "${list}" 15 'version-{V}' main)"
assert_eq "version-16 bench"  "version-16" "$(apps_pick_branch "${list}" 16 'version-{V}' main)"
list2=$'@default develop\ndevelop\nmain'
assert_eq "no version branch → main"         "main"    "$(apps_pick_branch "${list2}" 15 'version-{V}' main)"
assert_eq "no version branch → default"      "develop" "$(apps_pick_branch "${list2}" 15 'version-{V}' '@default')"
assert_eq "nothing suitable → not offered"   ""        "$(apps_pick_branch "${list2}" 16 'version-{V}')"
assert_eq "exact names only (no 'main' in 'x/main')" "" "$(apps_pick_branch $'@default d\nx/main' 15 main)"

echo "== catalog =="
dupes="$(apps_catalog_names all | sort | uniq -d)"
assert_eq "no duplicate names" "" "${dupes}"
bad=""
while IFS='|' read -r name repo title desc branches needs kind; do
  [[ -n "${name}" ]] || continue
  [[ "${name}" =~ ^[a-z][a-z0-9_]*$ && "${repo}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ \
     && -n "${title}" && -n "${desc}" && "${branches}" == *version-\{V\}* && "${kind}" =~ ^(app|dep)$ ]] || bad+=" ${name}"
  for n in ${needs}; do apps_catalog_field "${n}" repo >/dev/null || bad+=" ${name}->${n}"; done
done <<< "${APPS_CATALOG}"
assert_eq "every entry complete; every 'needs' is in the catalog" "" "${bad}"
assert_eq "ERPNext is offered" "frappe/erpnext" "$(apps_catalog_field erpnext repo)"
assert_eq "dependency-only apps are not offered" "" "$(apps_catalog_names offered | grep -x telephony || true)"

echo "== where a requirement comes from =="
assert_eq "catalog name"           "https://github.com/frappe/erpnext|version-{V}|erpnext" "$(apps_spec_source erpnext 15)"
assert_eq "owner/repo of the catalog" "https://github.com/frappe/erpnext|version-{V}|erpnext" "$(apps_spec_source frappe/erpnext 15)"
assert_eq "dash/underscore and case" "https://github.com/resilient-tech/india-compliance|version-{V}|india_compliance" "$(apps_spec_source resilient-tech/India-Compliance 15)"
assert_eq "unknown owner/repo"     "https://github.com/acme/tool|version-{V} @default|tool" "$(apps_spec_source acme/tool 15)"
assert_eq "unknown bare name → frappe/<name>" "https://github.com/frappe/zzz|version-{V} @default|zzz" "$(apps_spec_source zzz 15)"

echo "== requirements from hooks.py =="
B="${TMP}/bench"
mkdir -p "${B}/apps/hrms/hrms" "${B}/apps/plain/plain"
cat > "${B}/apps/hrms/hrms/hooks.py" <<'EOF'
app_name = "hrms"
required_apps = ["frappe/erpnext", "payments"]
EOF
echo 'app_name = "plain"' > "${B}/apps/plain/plain/hooks.py"
assert_eq "required_apps read"    "frappe/erpnext payments" "$(apps_required "${B}" hrms | tr '\n' ' ' | sed 's/ $//')"
assert_eq "none listed"           "" "$(apps_required "${B}" plain)"
assert_eq "app without hooks.py"  "" "$(apps_required "${B}" missing)"

echo "== an app already in the bench is found by its link =="
mkdir -p "${B}/apps/erpnext"
git -C "${B}/apps/erpnext" init -q && git -C "${B}/apps/erpnext" remote add upstream https://github.com/frappe/erpnext
mkdir -p "${B}/apps/fork"
git -C "${B}/apps/fork" init -q && git -C "${B}/apps/fork" remote add origin git@github.com:acme/my-fork.git
assert_eq "same repo, other spelling" "erpnext" "$(apps_bench_app_for_url "${B}" git@github.com:frappe/erpnext.git)"
assert_eq "SSH remote, https link"    "fork"    "$(apps_bench_app_for_url "${B}" https://github.com/acme/my-fork)"
apps_bench_app_for_url "${B}" https://github.com/frappe/crm >/dev/null
assert_eq "not there"                 "1" "$?"

echo "== install order: requirements first, nothing fetched twice =="
# A fake bench: get-app creates apps/<name> with the hooks we describe.
mkdir -p "${TMP}/fb/apps" "${TMP}/fb/sites"
BENCH_DIR="${TMP}/fb"; SELECTED_FRAPPE_VERSION=15
GETS=()
run_step() { shift 2; "$@"; }
_apps_bench() {
  if [[ "$1" == "get-app" ]]; then
    local url="$4" name; name="$(basename "${url%.git}" | tr '-' '_')"
    GETS+=("${name}@$3")
    mkdir -p "apps/${name}/${name}"
    case "${name}" in
      helpdesk) echo 'required_apps = ["telephony"]' > "apps/${name}/${name}/hooks.py" ;;
      hrms)     echo 'required_apps = ["frappe/erpnext"]' > "apps/${name}/${name}/hooks.py" ;;
      *)        echo '' > "apps/${name}/${name}/hooks.py" ;;
    esac
  fi
}
apps_remote_branches() { printf '%s\n' "@default develop" develop version-15 version-16; }
(
  cd "${BENCH_DIR}"
  APPS_ORDER=(); FATAL=""
  _apps_fetch https://github.com/frappe/hrms version-15 hrms 0
  _apps_fetch https://github.com/frappe/helpdesk version-15 helpdesk 0
  _apps_fetch https://github.com/frappe/erpnext version-15 erpnext 0
  echo "ORDER=${APPS_ORDER[*]}"
  echo "GETS=${GETS[*]}"
  echo "FATAL=${FATAL}"
) > "${TMP}/out"
assert_eq "requirements come before the app" "ORDER=erpnext hrms telephony helpdesk" "$(grep ^ORDER= "${TMP}/out")"
assert_eq "each app downloaded once, on the version branch" \
  "GETS=hrms@version-15 erpnext@version-15 helpdesk@version-15 telephony@version-15" "$(grep ^GETS= "${TMP}/out")"
assert_eq "no errors" "FATAL=" "$(grep ^FATAL= "${TMP}/out")"

echo "== picking several apps without arrow keys (typed numbers) =="
pick() { echo "$1" | bash -c 'source lib/constants.sh; source lib/ui.sh; UI_COLOR_DEPTH=none; ui_multiselect "Pick" "A|a" "B|b" "C|c"' 2>/dev/null; }
assert_eq "commas/spaces; out-of-range, repeats and junk ignored" "3 1" "$(pick "3, 1 9 1 x")"
assert_eq "blank = none" "" "$(pick "")"

echo "== the bench is always run through ./with-node, without a terminal =="
assert_eq "_apps_bench uses ./with-node" "1" "$(grep -c 'GIT_TERMINAL_PROMPT=0 ./with-node bench "\$@" </dev/null' lib/apps.sh)"

echo ""
echo "============================================================"
echo "RESULTS: ${PASS} passed, ${FAIL} failed"
echo "============================================================"
[[ "${FAIL}" -eq 0 ]]
