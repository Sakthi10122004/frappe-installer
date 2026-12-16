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
assert_eq "token inside the link refused (saved in plain text otherwise)" "ERR" "$(parsed https://ghp_abc@github.com/a/b)"
assert_eq "user:password inside the link refused" "ERR" "$(parsed https://me:pw@gitlab.com/a/b)"
assert_eq "ssh host can't be an option" "ERR" "$(parsed 'git@-oProxyCommand=x:a/b')"
assert_eq "ssh:// host can't be an option" "ERR" "$(parsed 'ssh://-oProxyCommand=x/a/b')"
assert_eq "ssh:// with port"         "ssh://git@host.example:2222/a/b.git||b" "$(parsed ssh://git@host.example:2222/a/b.git)"
assert_eq "https with port"          "https://git.example:8443/team/app||app" "$(parsed https://git.example:8443/team/app)"
assert_eq "ext:: transport refused"  "ERR" "$(parsed 'ext::sh')"
assert_eq "git:// refused"           "ERR" "$(parsed git://github.com/a/b)"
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
apps_spec_source '../../$(x)' 15 >/dev/null; assert_eq "odd requirement name refused" "1" "$?"
assert_eq "a requirement can't point at a local folder" "https://github.com/frappe/local_app|version-{V} @default|local_app" "$(apps_spec_source "${TMP}/local_app" 15)"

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
mkdir -p "${TMP}/fb/apps" "${TMP}/fb/sites" "${TMP}/fb/env/bin"
printf '#!/bin/sh\nexit 0\n' > "${TMP}/fb/env/bin/python"; chmod +x "${TMP}/fb/env/bin/python"
echo frappe > "${TMP}/fb/sites/apps.txt"
BENCH_DIR="${TMP}/fb"; SELECTED_FRAPPE_VERSION=15
GETS=()
run_step() { shift 2; "$@"; }
_apps_bench() {
  if [[ "$1" == "get-app" ]]; then
    local url="$4" name; name="$(basename "${url%.git}" | tr '-' '_')"
    GETS+=("${name}@$3")
    mkdir -p "apps/${name}/${name}"
    echo "${name}" >> sites/apps.txt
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

echo "== a retry after a failed download starts clean =="
(
  cd "${BENCH_DIR}"
  mkdir -p apps/half_cloned apps/kept_in_use
  echo kept_in_use >> sites/apps.txt
  _apps_bench() { echo "get-app $*"; }
  _apps_get_app https://github.com/acme/half_cloned main frappe erpnext hrms helpdesk telephony >/dev/null
  echo "half=$([[ -d apps/half_cloned ]] && echo kept || echo removed) inuse=$([[ -d apps/kept_in_use ]] && echo kept || echo removed)"
) > "${TMP}/out2"
assert_eq "leftover folder removed, an app the bench uses kept" "half=removed inuse=kept" "$(cat "${TMP}/out2")"

echo "== an app downloaded half-way is finished, not skipped =="
(
  cd "${BENCH_DIR}"
  mkdir -p apps/halfway/halfway
  CALLS=()
  _apps_bench() { CALLS+=("$*"); }
  run_step() { shift 2; "$@"; }
  APPS_ORDER=(); APPS_FETCHED=()
  _apps_fetch https://github.com/acme/halfway main halfway 0
  echo "calls=${CALLS[*]}"
  echo "listed=$(grep -cx halfway sites/apps.txt)"
) > "${TMP}/out3"
assert_eq "packages installed and assets built" "calls=setup requirements halfway build --app halfway" "$(grep ^calls= "${TMP}/out3")"
assert_eq "added to sites/apps.txt" "listed=1" "$(grep ^listed= "${TMP}/out3")"

echo "== which Frappe an app needs =="
sat() { if apps_frappe_satisfies "$1" "$2"; then echo yes; else echo no; fi; }
assert_eq "16.33.0 vs >=16.60.0,<17.0.0 (the reported case)" "no"  "$(sat 16.33.0 '>=16.60.0,<17.0.0')"
assert_eq "16.65.0 vs >=16.60.0,<17.0.0"                     "yes" "$(sat 16.65.0 '>=16.60.0,<17.0.0')"
assert_eq "17.0.0 vs <17.0.0"                                "no"  "$(sat 17.0.0 '>=16.60.0,<17.0.0')"
assert_eq "16.0.0 vs >=15.0.0-dev,<=17.0.0-dev"              "yes" "$(sat 16.0.0 '>=15.0.0-dev,<=17.0.0-dev')"
assert_eq "17.0.0 vs <=17.0.0-dev (dev comes before)"        "no"  "$(sat 17.0.0 '>=15.0.0-dev,<=17.0.0-dev')"
assert_eq "15.111.0 vs >=15.111.0"                           "yes" "$(sat 15.111.0 '>=15.111.0')"
assert_eq "15.20.0 vs ~=15.0"                                "yes" "$(sat 15.20.0 '~=15.0')"
assert_eq "16.1.0 vs ~=15.0"                                 "no"  "$(sat 16.1.0 '~=15.0')"
assert_eq "unknown requirement never blocks"                 "yes" "$(sat 16.33.0 '')"
assert_eq "garbage requirement never blocks"                 "yes" "$(sat 16.33.0 'whatever')"
cat > "${TMP}/pyproject.toml" <<'EOF'
[project]
name = "erpnext"
dependencies = ["frappe-whatever"]

[tool.bench.frappe-dependencies]
frappe = ">=16.60.0,<17.0.0"

[tool.other]
frappe = "not this one"
EOF
assert_eq "requirement read from pyproject.toml" ">=16.60.0,<17.0.0" "$(apps_pyproject_frappe_req "${TMP}/pyproject.toml")"
printf '[project]\nname = "x"\n' > "${TMP}/none.toml"
assert_eq "no requirement → empty" "" "$(apps_pyproject_frappe_req "${TMP}/none.toml")"
mkdir -p "${TMP}/vb/apps/frappe/frappe"
printf 'import os\n__version__ = "16.33.0"\n' > "${TMP}/vb/apps/frappe/frappe/__init__.py"
assert_eq "bench's Frappe version" "16.33.0" "$(apps_bench_frappe_version "${TMP}/vb")"
assert_eq "only GitHub links are checked remotely" "" "$(apps_remote_frappe_req https://gitlab.com/a/b main)"

echo "== too old Frappe: stop before downloading, offer the update =="
(
  BENCH_DIR="${TMP}/vb"; SELECTED_FRAPPE_VERSION=16; NON_INTERACTIVE=0
  spinner_start() { :; }; spinner_stop() { :; }
  apps_remote_frappe_req() { case "$1" in *erpnext) echo ">=16.60.0,<17.0.0" ;; *) echo ">=16.0.0" ;; esac; }
  ui_confirm() { echo "ASKED: $1"; return 0; }
  _apps_check_frappe_version "https://github.com/frappe/hrms|version-16|hrms"
  echo "UPDATE_FIRST=${APPS_UPDATE_FIRST}"
) > "${TMP}/out4" 2>&1
assert_eq "HR's requirement ERPNext is checked too, and the update is offered" "ASKED: Update this bench's Frappe first, then install the apps?" "$(grep ^ASKED "${TMP}/out4")"
assert_eq "update planned before installing" "UPDATE_FIRST=1" "$(grep ^UPDATE_FIRST "${TMP}/out4")"
(
  BENCH_DIR="${TMP}/vb"; SELECTED_FRAPPE_VERSION=16; NON_INTERACTIVE=1
  trap 'echo "FATAL=${FATAL:-}"' EXIT
  spinner_start() { :; }; spinner_stop() { :; }
  apps_remote_frappe_req() { echo ">=16.60.0,<17.0.0"; }
  _apps_check_frappe_version "https://github.com/frappe/erpnext|version-16|erpnext"
  echo "NOT REACHED"
) > "${TMP}/out5" 2>&1
assert_eq "scripts stop with a clear message instead of failing part-way" "FATAL=The bench's Frappe 16.33.0 is too old for the chosen apps." "$(grep ^FATAL= "${TMP}/out5")"
assert_eq "…and never start downloading" "0" "$(grep -c 'NOT REACHED' "${TMP}/out5")"
(
  BENCH_DIR="${TMP}/vb"; SELECTED_FRAPPE_VERSION=16
  spinner_start() { :; }; spinner_stop() { :; }
  apps_remote_frappe_req() { echo ">=16.0.0,<17.0.0"; }
  ui_confirm() { echo "ASKED"; }
  _apps_check_frappe_version "https://github.com/frappe/crm|version-16|crm"
  echo "UPDATE_FIRST=${APPS_UPDATE_FIRST}"
) > "${TMP}/out6" 2>&1
assert_eq "new enough: no question, no update" "UPDATE_FIRST=0" "$(cat "${TMP}/out6")"

echo "== a failed setup is reported as such, and finished next time =="
(
  cd "${BENCH_DIR}"
  FATAL=""
  _failed_step_log() { printf '%s\n' "Installed frappe-dependency 'frappe' version '16.33.0' does not satisfy required version '>=16.60.0,<17.0.0'. App x might not work"; }
  apps_bench_frappe_version() { echo 16.33.0; }
  run_step() { shift 2; [[ "$1" == "_apps_get_app" ]] && { mkdir -p apps/shiny/shiny; return 1; }; "$@"; }
  APPS_ORDER=()
  _apps_fetch https://github.com/acme/shiny version-16 shiny 0
  echo "rc=$?"
  echo "FATAL=${FATAL}"
  echo "pending=$(cat .installer-apps-pending 2>/dev/null)"
) > "${TMP}/out7" 2>&1
assert_eq "download worked but setup failed: not called a download failure" \
  "FATAL=shiny needs Frappe >=16.60.0,<17.0.0, but this bench has Frappe 16.33.0. Its build failed." "$(grep ^FATAL= "${TMP}/out7")"
assert_eq "remembered as half set up" "pending=shiny" "$(grep ^pending= "${TMP}/out7")"
(
  cd "${BENCH_DIR}"
  echo shiny >> sites/apps.txt            # bench had already listed it
  CALLS=()
  _apps_bench() { CALLS+=("$*"); }
  run_step() { shift 2; "$@"; }
  APPS_ORDER=(); APPS_FETCHED=()
  _apps_fetch https://github.com/acme/shiny version-16 shiny 0
  echo "calls=${CALLS[*]}"
  echo "pending=$(cat .installer-apps-pending 2>/dev/null)"
) > "${TMP}/out8" 2>&1
assert_eq "next run finishes it (even though importable and listed)" "calls=setup requirements shiny build --app shiny" "$(grep ^calls= "${TMP}/out8")"
assert_eq "…and forgets it once done" "pending=" "$(grep ^pending= "${TMP}/out8")"

echo "== the bench is always run through ./with-node, without a terminal =="
assert_eq "git limited to https, ssh and local repos" "1" "$(grep -c '^APPS_GIT_PROTOCOLS="https:ssh:file"$' lib/apps.sh)"
assert_eq "bench gets the same git limits" "1" "$(grep -c 'GIT_ALLOW_PROTOCOL="${APPS_GIT_PROTOCOLS}"$' lib/apps.sh)"
assert_eq "_apps_bench uses ./with-node, stdin closed" "1" "$(grep -c 'env "${env_vars\[@\]}" ./with-node bench "\$@" </dev/null' lib/apps.sh)"

echo ""
echo "============================================================"
echo "RESULTS: ${PASS} passed, ${FAIL} failed"
echo "============================================================"
[[ "${FAIL}" -eq 0 ]]
