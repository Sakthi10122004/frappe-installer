#!/usr/bin/env bash
# ============================================================================
# lib/apps.sh — Install Frappe apps into an existing bench and site
# ============================================================================
# Sourced by install-frappe.sh. Never executed directly.
#
# Two ways to pick an app:
#   1. the catalog below (ERPNext, HRMS, CRM, Helpdesk, …)
#   2. any Git link (GitHub, GitLab, a self-hosted server, or a local repo)
#      with the branch to use
#
# For each app: `bench get-app` (skipped when the bench already has it), then
# the apps it lists in its hooks.py `required_apps` (fetched the same way),
# then `bench --site SITE install-app` in dependency order. Everything runs
# through the bench's ./with-node, so the bench's own Node.js and Yarn are
# used, whatever the terminal has.
#
# Branches: an app is fetched from the first branch of its list that exists.
# "version-{V}" is the Frappe major (version-15 / version-16); "@default" is
# the repository's default branch. A catalog app with no matching branch is
# not offered for that Frappe version.

# name|repo|title|description|branches|needs (display only)|kind
# kind "dep" = only installed as another app's requirement, not offered.
APPS_CATALOG="\
erpnext|frappe/erpnext|ERPNext|Accounting, stock, sales, buying, manufacturing|version-{V}||app
hrms|frappe/hrms|Frappe HR|HR, attendance, leave and payroll|version-{V}|erpnext|app
crm|frappe/crm|Frappe CRM|Leads, deals and sales pipeline|version-{V}||app
helpdesk|frappe/helpdesk|Helpdesk|Customer support tickets and SLAs|version-{V}|telephony|app
lms|frappe/lms|Frappe LMS|Courses, quizzes and certificates|version-{V}|payments|app
insights|frappe/insights|Insights|Reports, queries and dashboards|version-{V} main||app
builder|frappe/builder|Builder|Drag-and-drop website builder|version-{V} master||app
wiki|frappe/wiki|Wiki|Knowledge base and documentation|version-{V} master||app
drive|frappe/drive|Drive|File storage and sharing|version-{V} main||app
print_designer|frappe/print_designer|Print Designer|Visual print format designer|version-{V} main||app
payments|frappe/payments|Payments|Payment gateways (Stripe, Razorpay, PayPal…)|version-{V}||app
webshop|frappe/webshop|Webshop|Online shop on top of ERPNext|version-{V}|erpnext payments|app
lending|frappe/lending|Lending|Loan management|version-{V}|erpnext|app
ecommerce_integrations|frappe/ecommerce_integrations|E-commerce Integrations|Shopify, Amazon and Unicommerce for ERPNext|version-{V}|erpnext|app
education|frappe/education|Education|Students, programs, fees and assessments|version-{V}|erpnext|app
india_compliance|resilient-tech/india-compliance|India Compliance|GST, e-invoice and e-waybill for ERPNext|version-{V}|erpnext|app
raven|The-Commit-Company/raven|Raven|Team chat and messaging|version-{V} main||app
telephony|frappe/telephony|Telephony|Call integrations (needed by Helpdesk)|version-{V} @default||dep
"

# Branches tried for a custom app or an unknown requirement.
APPS_DEFAULT_BRANCHES="version-{V} @default"

# APPS_REQUESTED (constants.sh): --add-app/--branch, as "SPEC" or "SPEC|BRANCH".

# Set by apps_parse_source.
APP_SRC_URL=""; APP_SRC_BRANCH=""; APP_SRC_NAME=""; APP_SRC_ERROR=""

# ---- Catalog --------------------------------------------------------------------

# apps_catalog_field NAME FIELD — one field of a catalog entry (empty if the
# app isn't in the catalog). FIELD: repo title desc branches needs kind.
apps_catalog_field() {
  local want="$1" field="$2" name repo title desc branches needs kind
  while IFS='|' read -r name repo title desc branches needs kind; do
    [[ "${name}" == "${want}" ]] || continue
    case "${field}" in
      repo)     echo "${repo}" ;;
      title)    echo "${title}" ;;
      desc)     echo "${desc}" ;;
      branches) echo "${branches}" ;;
      needs)    echo "${needs}" ;;
      kind)     echo "${kind}" ;;
    esac
    return 0
  done <<< "${APPS_CATALOG}"
  return 1
}

# apps_catalog_names offered|all — catalog app names: the ones offered in the
# menu, or all of them (including apps only installed as a requirement).
apps_catalog_names() {
  local which="$1" name repo title desc branches needs kind
  while IFS='|' read -r name repo title desc branches needs kind; do
    [[ -n "${name}" ]] || continue
    if [[ "${kind}" == "app" || "${which}" == "all" ]]; then echo "${name}"; fi
  done <<< "${APPS_CATALOG}"
}

# ---- Sources: links, names, branches ---------------------------------------------

# apps_parse_source TEXT — understand what the user pasted. Sets APP_SRC_URL
# (what git clones), APP_SRC_BRANCH (from a …/tree/BRANCH link, else empty),
# APP_SRC_NAME (the repository's name as an app name guess). Returns 1 with
# APP_SRC_ERROR set when TEXT isn't a usable Git source.
apps_parse_source() {
  local s="$1"
  APP_SRC_URL=""; APP_SRC_BRANCH=""; APP_SRC_NAME=""; APP_SRC_ERROR=""
  # Trim surrounding whitespace (pasted links often carry some).
  s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"

  if [[ -z "${s}" ]]; then
    APP_SRC_ERROR="No link given."; return 1
  fi
  # Never let a value turn into a git/bench option, or carry shell surprises.
  if [[ "${s}" == -* || "${s}" =~ [[:space:]] || "${s}" =~ [\;\|\&\$\`\<\>\"\'\\] ]]; then
    APP_SRC_ERROR="That doesn't look like a Git link."; return 1
  fi

  case "${s}" in
    http://*)
      APP_SRC_ERROR="Use the https:// link (plain http isn't safe for downloading code)."; return 1 ;;
    https://*)
      s="${s%%\?*}"; s="${s%%#*}"; s="${s%/}"
      # A browser link to a branch: …/tree/BRANCH (GitHub) or …/-/tree/BRANCH (GitLab).
      if [[ "${s}" == */-/tree/* ]]; then
        APP_SRC_BRANCH="${s#*/-/tree/}"; s="${s%%/-/tree/*}"
      elif [[ "${s}" =~ ^https://[^/]+/[^/]+/[^/]+/tree/.+ ]]; then
        APP_SRC_BRANCH="${s#*/tree/}"; s="${s%%/tree/*}"
      fi
      # A token or password inside the link would be saved in plain text in
      # the app's .git/config and shown in the process list.
      if [[ "${s}" =~ ^https://[^/]*@ ]]; then
        APP_SRC_ERROR="Links with a password or token inside aren't accepted (they would be saved in plain text). For a private repository use its SSH link (git@github.com:owner/app.git), or set up a git credential helper (e.g. 'gh auth setup-git') and paste the link without the token."
        return 1
      fi
      # host/owner/repo at least (GitLab subgroups add more parts).
      if [[ ! "${s}" =~ ^https://[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]+)?/[^/]+/[^/]+ ]]; then
        APP_SRC_ERROR="The link needs the owner and repository, e.g. https://github.com/owner/app"; return 1
      fi
      APP_SRC_URL="${s}"
      ;;
    git@*:*/*|ssh://*)
      # The host must be a host name: one starting with "-" would reach ssh
      # as an option (e.g. -oProxyCommand=…).
      local host="${s#ssh://}"; host="${host#*@}"; host="${host%%[:/]*}"
      if [[ ! "${host}" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]]; then
        APP_SRC_ERROR="That SSH link has an invalid host name."; return 1
      fi
      APP_SRC_URL="${s%/}" ;;
    /*)
      if [[ ! -d "${s}/.git" ]]; then
        APP_SRC_ERROR="${s} is not a Git repository."; return 1
      fi
      APP_SRC_URL="${s%/}" ;;
    *)
      # owner/repo shorthand for GitHub.
      if [[ "${s}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
        APP_SRC_URL="https://github.com/${s%.git}"
      else
        APP_SRC_ERROR="Paste a Git link (https://github.com/owner/app, git@github.com:owner/app.git) or owner/app."
        return 1
      fi
      ;;
  esac

  local base="${APP_SRC_URL##*/}"
  base="${base##*:}"; base="${base%.git}"
  base="$(echo "${base}" | tr '[:upper:]-' '[:lower:]_')"
  APP_SRC_NAME="${base}"
  return 0
}

# apps_valid_branch NAME — a branch name that is safe to hand to git/bench.
apps_valid_branch() {
  [[ -n "$1" && "$1" != -* && "$1" =~ ^[A-Za-z0-9._/+-]+$ && "$1" != *..* ]]
}

# apps_url_key URL — the same repository written different ways gives the
# same key: scheme, credentials, .git and case don't matter, and
# git@host:owner/repo equals https://host/owner/repo.
apps_url_key() {
  local u="$1"
  u="${u%/}"; u="${u%.git}"
  case "${u}" in
    git@*:*) u="${u#git@}"; u="${u/://}" ;;
    *://*)   u="${u#*://}"; u="${u#*@}" ;;
  esac
  echo "${u}" | tr '[:upper:]' '[:lower:]'
}

# apps_mask_url URL — hide a token or password written into a link.
apps_mask_url() {
  echo "$1" | sed -E 's#(://)[^/@]+@#\1***@#'
}

# _apps_git ARGS… — git that never stops to ask for a password or a host key
# confirmation (a private repo fails with a clear message instead of hanging).
# GIT_ALLOW_PROTOCOL: only https, ssh and local repositories — never git://
# (unencrypted) or ext:: (runs commands), also for submodules.
APPS_GIT_PROTOCOLS="https:ssh:file"
_apps_git() {
  GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL="${APPS_GIT_PROTOCOLS}" \
  GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new}" \
    timeout 60 git "$@"
}

# apps_remote_branches URL — the branches of a remote repository, one per
# line; the first line is "@default BRANCH" (the default branch). Fails when
# the repository can't be reached.
apps_remote_branches() {
  local out
  # Only HEAD and branches: GitHub also lists every pull request otherwise.
  out="$(_apps_git ls-remote --symref "$1" HEAD 'refs/heads/*' 2>/dev/null)" || return 1
  printf '%s\n' "${out}" | awk '
    $1 == "ref:" && $3 == "HEAD" { sub("refs/heads/", "", $2); print "@default " $2 }
    $2 ~ /^refs\/heads\// { sub("refs/heads/", "", $2); print $2 }'
}

# apps_pick_branch BRANCH_LIST VERSION POLICY… — the first POLICY entry
# ("version-{V}", a name, or "@default") present in BRANCH_LIST (the output
# of apps_remote_branches). Empty when none is.
apps_pick_branch() {
  local list="$1" version="$2" p want default
  shift 2
  default="$(printf '%s\n' "${list}" | awk '$1 == "@default" {print $2; exit}')"
  for p in "$@"; do
    want="${p//\{V\}/${version}}"
    if [[ "${want}" == "@default" ]]; then
      [[ -n "${default}" ]] && { echo "${default}"; return 0; }
      continue
    fi
    if printf '%s\n' "${list}" | grep -xF -- "${want}" >/dev/null; then
      echo "${want}"; return 0
    fi
  done
  return 0
}

# apps_spec_source SPEC VERSION — where a requirement comes from: prints
# "URL|BRANCHES|NAME". SPEC is a catalog name, owner/repo, or a link (the
# forms Frappe apps use in required_apps).
apps_spec_source() {
  local spec="$1" name repo
  name="${spec##*/}"; name="${name%.git}"
  name="$(echo "${name}" | tr '[:upper:]-' '[:lower:]_')"
  # It comes from a downloaded app's hooks.py: only plain app names.
  if [[ ! "${name}" =~ ^[a-z][a-z0-9_]*$ ]]; then
    return 1
  fi
  if repo="$(apps_catalog_field "${name}" repo)"; then
    echo "https://github.com/${repo}|$(apps_catalog_field "${name}" branches)|${name}"
  elif [[ "${spec}" != /* ]] && apps_parse_source "${spec}"; then
    echo "${APP_SRC_URL}|${APP_SRC_BRANCH:-${APPS_DEFAULT_BRANCHES}}|${APP_SRC_NAME}"
  else
    # A bare name outside the catalog: bench's own convention, frappe/<name>.
    echo "https://github.com/frappe/${name}|${APPS_DEFAULT_BRANCHES}|${name}"
  fi
}

# ---- Which Frappe an app needs ------------------------------------------------------
# Apps declare it in pyproject.toml ([tool.bench.frappe-dependencies] frappe =
# ">=16.60.0,<17.0.0"). bench only warns when the bench's Frappe is too old
# and goes on — and the app's build or install then fails half-way. So it is
# checked before anything is downloaded.

# apps_bench_frappe_version BENCH — e.g. 16.33.0 (empty if unknown).
apps_bench_frappe_version() {
  sed -n 's/^__version__ = ["'"'"']\([^"'"'"']*\)["'"'"'].*/\1/p' "$1/apps/frappe/frappe/__init__.py" 2>/dev/null | head -n1
}

# apps_pyproject_frappe_req FILE — the frappe requirement in a pyproject.toml.
apps_pyproject_frappe_req() {
  awk '
    /^\[/ { on = ($0 ~ /^\[tool\.bench\.frappe-dependencies\]/) ; next }
    on && $1 == "frappe" { sub(/^[^=]*=[ \t]*/, ""); gsub(/["'"'"' \t]/, ""); print; exit }' "$1" 2>/dev/null || true
}

# apps_remote_frappe_req URL BRANCH — the requirement of a GitHub app's
# branch, read from GitHub without downloading the app. Empty when unknown
# (another Git host, no pyproject.toml, no network): then bench's own check
# is all there is.
apps_remote_frappe_req() {
  local url="$1" branch="$2" path tmp req=""
  [[ "${url}" =~ ^https://github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$ ]] || return 0
  path="${BASH_REMATCH[1]}/${BASH_REMATCH[2]%.git}"
  tmp="$(mktemp)"
  if curl -fsSL --max-time 20 -o "${tmp}" \
      "https://raw.githubusercontent.com/${path}/refs/heads/${branch}/pyproject.toml" 2>/dev/null; then
    req="$(apps_pyproject_frappe_req "${tmp}")"
  fi
  rm -f "${tmp}"
  echo "${req}"
}

# apps_frappe_satisfies VERSION SPEC — VERSION meets SPEC (">=16.60.0,<17.0.0",
# "~=15.0", ">=15.0.0-dev"). Unknown or unparsable → yes (don't block on a guess).
apps_frappe_satisfies() {
  [[ -n "$1" && -n "$2" ]] || return 0
  python3 - "$1" "$2" <<'PYEOF'
import re, sys
def parse(v):
    v = v.strip()
    core = re.split(r"[-+]", v)[0]
    nums = [int(x) for x in re.findall(r"\d+", core)][:3]
    if not nums:
        raise ValueError(v)
    nums += [0] * (3 - len(nums))
    # A -dev / pre-release comes before the release itself.
    return (tuple(nums), 0 if re.search(r"dev|alpha|beta|rc|-", v) else 1)
try:
    have = parse(sys.argv[1])
    for part in sys.argv[2].split(","):
        part = part.strip()
        if not part:
            continue
        m = re.match(r"(>=|<=|==|!=|~=|>|<)?\s*(.+)", part)
        op, want = m.group(1) or "==", parse(m.group(2))
        ok = {">=": have >= want, "<=": have <= want, ">": have > want, "<": have < want,
              "==": have[0] == want[0], "!=": have[0] != want[0]}.get(op)
        if op == "~=":
            n = want[0]
            ok = have >= want and have[0][0] == n[0] and (have[0][1] == n[1] if m.group(2).count(".") >= 2 else True)
        if not ok:
            sys.exit(1)
except Exception:
    sys.exit(0)
PYEOF
}

# ---- Apps left half set up ------------------------------------------------------------
# When bench get-app fails after cloning (packages or the asset build), the
# app's folder stays and may already be in sites/apps.txt. It is remembered
# here, so the next run finishes it instead of taking it for ready.

_apps_pending_file() { echo "${BENCH_DIR}/.installer-apps-pending"; }
_apps_pending_has() { grep -xF -- "$1" "$(_apps_pending_file)" >/dev/null 2>&1; }
_apps_pending_add() { _apps_pending_has "$1" || printf '%s\n' "$1" >> "$(_apps_pending_file)"; }
_apps_pending_remove() {
  local f; f="$(_apps_pending_file)"
  [[ -f "${f}" ]] || return 0
  grep -vxF -- "$1" "${f}" > "${f}.tmp" 2>/dev/null || true
  if [[ -s "${f}.tmp" ]]; then mv -f "${f}.tmp" "${f}"; else rm -f "${f}" "${f}.tmp"; fi
}

# ---- The bench's apps -------------------------------------------------------------

# apps_bench_app_for_url BENCH URL — the bench app cloned from URL's repository.
apps_bench_app_for_url() {
  local bench="$1" key dir remote
  key="$(apps_url_key "$2")"
  for dir in "${bench}"/apps/*/; do
    [[ -d "${dir}.git" ]] || continue
    while IFS= read -r remote; do
      [[ -n "${remote}" ]] || continue
      if [[ "$(apps_url_key "$(git -C "${dir}" remote get-url "${remote}" 2>/dev/null)")" == "${key}" ]]; then
        basename "${dir}"; return 0
      fi
    done < <(git -C "${dir}" remote 2>/dev/null)
  done
  return 1
}

# apps_required BENCH APP — the apps APP needs (hooks.py required_apps), one per line.
apps_required() {
  local hooks="$1/apps/$2/$2/hooks.py"
  if [[ ! -f "${hooks}" ]]; then
    hooks="$(find "$1/apps/$2" -mindepth 2 -maxdepth 2 -name hooks.py 2>/dev/null | head -n1)"
  fi
  [[ -n "${hooks}" && -f "${hooks}" ]] || return 0
  python3 - "${hooks}" <<'PYEOF' 2>/dev/null || true
import ast, sys
tree = ast.parse(open(sys.argv[1]).read())
for node in tree.body:
    if isinstance(node, ast.Assign) and any(getattr(t, "id", "") == "required_apps" for t in node.targets):
        try:
            for app in ast.literal_eval(node.value):
                if isinstance(app, str) and app.strip():
                    print(app.strip())
        except Exception:
            pass
PYEOF
}

# apps_on_site SITE — apps installed on SITE (run inside the bench), one per line.
apps_on_site() {
  _apps_bench --site "$1" list-apps 2>/dev/null \
    | awk '/^[a-z][a-z0-9_]*([[:space:]]|$)/ {print $1}' || true
}

# _apps_bench ARGS… — bench with this bench's Node.js/Yarn; never prompts
# (a question bench would ask fails the step instead of hanging the spinner).
_apps_bench() {
  local -a env_vars=(GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL="${APPS_GIT_PROTOCOLS}"
    GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new}")
  if [[ -x ./with-node ]]; then
    env "${env_vars[@]}" ./with-node bench "$@" </dev/null
  else
    env "${env_vars[@]}" bench "$@" </dev/null
  fi
}

# ---- Installing --------------------------------------------------------------------

APPS_ORDER=()       # bench apps to install on the site, requirements first
APPS_FETCHED=()     # apps downloaded in this run

_apps_in() { local x="$1" e; shift; for e in "$@"; do [[ "${e}" == "${x}" ]] && return 0; done; return 1; }

# _apps_fetch URL BRANCH NAME_GUESS DEPTH — make sure the bench has the app
# (and, recursively, what it requires); append it to APPS_ORDER.
_apps_fetch() {
  local url="$1" branch="$2" guess="$3" depth="$4" name=""
  if [[ "${depth}" -gt 6 ]]; then
    fail_fatal "Apps require each other in a loop (stopped at ${guess})."
    return 1
  fi

  if name="$(apps_bench_app_for_url "${BENCH_DIR}" "${url}")"; then
    _apps_ensure_ready "${name}" || return 1
  elif [[ -n "${guess}" && -d "${BENCH_DIR}/apps/${guess}" ]]; then
    name="${guess}"
    local origin
    origin="$(git -C "apps/${name}" remote 2>/dev/null | head -n1 || true)"
    origin="$(git -C "apps/${name}" remote get-url "${origin:-origin}" 2>/dev/null || true)"
    _apps_ensure_ready "${name}" "${origin}" || return 1
  else
    local -a before=() after=()
    local d
    for d in apps/*/; do before+=("$(basename "${d}")"); done
    if ! run_step "Downloading and setting up ${guess:-the app} ($(apps_mask_url "${url}"), branch ${branch})" "bench get-app" \
        _apps_get_app "${url}" "${branch}" "${before[@]}"; then
      # Did the clone itself work? Then the app is in the bench, half set up.
      local left=""
      for d in apps/*/; do
        d="$(basename "${d}")"
        _apps_in "${d}" "${before[@]}" || left="${d}"
      done
      if [[ -n "${left}" ]]; then
        _apps_pending_add "${left}"
        _apps_explain_setup_failure "${left}" "bench get-app"
      else
        fail_fatal "Could not download ${guess:-the app} from $(apps_mask_url "${url}") (branch ${branch})."
        ui_line "  ${C_DIM}Check the link and branch. A private repository needs its SSH link and a key"
        ui_line "  added to your Git host. Or the network dropped — running this again usually works.${C_RESET}"
      fi
      return 1
    fi
    for d in apps/*/; do
      d="$(basename "${d}")"
      _apps_in "${d}" "${before[@]}" || after+=("${d}")
    done
    name="${after[0]:-}"
    if [[ -z "${name}" ]]; then
      # bench may have named it after the package, which already existed.
      name="$(apps_bench_app_for_url "${BENCH_DIR}" "${url}" || true)"
    fi
    if [[ -z "${name}" ]]; then
      fail_fatal "bench get-app finished, but no new app appeared in $(ui_short_path "${BENCH_DIR}")/apps."
      return 1
    fi
    APPS_FETCHED+=("${name}")
  fi

  # Requirements first.
  local req src r_url r_branches r_name r_branch list
  while IFS= read -r req; do
    [[ -n "${req}" ]] || continue
    if ! src="$(apps_spec_source "${req}" "${SELECTED_FRAPPE_VERSION}")"; then
      fail_fatal "${name} lists a required app the installer can't use: '${req}'."
      return 1
    fi
    IFS='|' read -r r_url r_branches r_name <<< "${src}"
    _apps_in "${r_name}" "${APPS_ORDER[@]}" && continue
    if [[ -d "${BENCH_DIR}/apps/${r_name}" ]]; then
      _apps_fetch "${r_url}" "" "${r_name}" $((depth + 1)) || return 1
      continue
    fi
    list="$(apps_remote_branches "${r_url}")" || {
      fail_fatal "${name} needs ${req}, but $(apps_mask_url "${r_url}") can't be reached."
      return 1
    }
    # shellcheck disable=SC2086  # the branch list is space-separated on purpose
    r_branch="$(apps_pick_branch "${list}" "${SELECTED_FRAPPE_VERSION}" ${r_branches})"
    if [[ -z "${r_branch}" ]]; then
      fail_fatal "${name} needs ${r_name}, which has no branch for Frappe ${SELECTED_FRAPPE_VERSION}."
      return 1
    fi
    ui_info "${name} needs ${r_name} — adding it too"
    _apps_fetch "${r_url}" "${r_branch}" "${r_name}" $((depth + 1)) || return 1
  done < <(apps_required "${BENCH_DIR}" "${name}")

  _apps_in "${name}" "${APPS_ORDER[@]}" || APPS_ORDER+=("${name}")
}

# _apps_get_app URL BRANCH EXISTING_APP… — bench get-app, after removing a
# folder a failed earlier attempt of this same step left behind (a retry
# after a network error would otherwise stop at "app already exists").
# Only folders that weren't there before this download and that the bench
# doesn't use (not in sites/apps.txt) are removed.
_apps_get_app() {
  local url="$1" branch="$2" d
  shift 2
  for d in apps/*/; do
    d="$(basename "${d}")"
    _apps_in "${d}" "$@" && continue
    grep -xF -- "${d}" sites/apps.txt >/dev/null 2>&1 && continue
    echo "Removing ${d}, left by the failed attempt before"
    rm -rf -- "apps/${d}"
  done
  _apps_bench get-app --branch "${branch}" "${url}"
}

# _apps_explain_setup_failure APP STEP — the app is downloaded but setting it
# up failed: say what the log shows, and how to go on.
_apps_explain_setup_failure() {
  local app="$1" step="$2" section="" need=""
  section="$(_failed_step_log "${step}" 2>/dev/null || true)"
  need="$(printf '%s\n' "${section}" | sed -n "s/.*does not satisfy required version '\([^']*\)'.*/\1/p" | head -n1)"
  if [[ -n "${need}" ]]; then
    fail_fatal "${app} needs Frappe ${need}, but this bench has Frappe $(apps_bench_frappe_version "${BENCH_DIR}"). Its build failed."
    ui_line "  Update this bench's Frappe, then add the app again:"
    ui_line "    ${INSTALLER_RERUN} --action update --path $(ui_short_path "$(dirname "${BENCH_DIR}")")"
    ui_line "    ${INSTALLER_RERUN} --apps"
  else
    fail_fatal "${app} was downloaded, but setting it up failed (installing its packages or building its assets)."
    ui_line "  ${C_DIM}The log shows bench's error. Running this again finishes ${app} instead of downloading it again.${C_RESET}"
  fi
}

# _apps_bench_has APP — APP is fully set up in the bench: listed in
# sites/apps.txt and importable from the bench's Python environment.
_apps_bench_has() {
  [[ "$1" =~ ^[a-z][a-z0-9_]*$ ]] || return 1
  grep -xF -- "$1" sites/apps.txt >/dev/null 2>&1 \
    && env/bin/python -c "import $1" >/dev/null 2>&1
}

# _apps_ensure_ready APP [ORIGIN] — an app folder that's already there: use
# it, finishing its setup first when an earlier download stopped half-way
# (cloned, but its Python/JS packages never installed).
_apps_ensure_ready() {
  local app="$1" origin="${2:-}"
  if _apps_bench_has "${app}" && ! _apps_pending_has "${app}"; then
    ui_skip "${app} is already in this bench${origin:+ (from $(apps_mask_url "${origin}"))}"
    return 0
  fi
  ui_info "${app} was downloaded before but never finished setting up — finishing it"
  _apps_pending_add "${app}"
  if ! run_step "Installing ${app}'s packages" "bench setup requirements ${app}" \
      _apps_bench setup requirements "${app}"; then
    fail_fatal "Could not install ${app}'s packages."
    return 1
  fi
  grep -xF -- "${app}" sites/apps.txt >/dev/null 2>&1 || printf '%s\n' "${app}" >> sites/apps.txt
  if ! run_step "Building ${app}'s assets" "bench build --app ${app}" _apps_bench build --app "${app}"; then
    _apps_explain_setup_failure "${app}" "bench build --app ${app}"
    return 1
  fi
  _apps_pending_remove "${app}"
  APPS_FETCHED+=("${app}")
}

# _apps_lock — one app installation per bench at a time.
_apps_lock() {
  local dir="${INSTALLER_HOME}/locks" file
  mkdir -p "${dir}"
  file="${dir}/apps-$(echo -n "${BENCH_DIR}" | md5sum | cut -c1-12).lock"
  exec {APPS_LOCK_FD}> "${file}"
  if ! flock -n "${APPS_LOCK_FD}"; then
    fail_fatal "Another installer run is already installing apps into $(ui_short_path "${BENCH_DIR}")."
    ui_line "  Wait for it to finish, then run this again."
    exit 1
  fi
}

# _apps_disk_ok — room for the downloads (ERPNext with its packages and
# built assets takes about 1.5 GB).
_apps_disk_ok() {
  local avail
  avail="$(df -BM --output=avail "${BENCH_DIR}" 2>/dev/null | tail -n1 | tr -d ' M' || echo 0)"
  if [[ "${avail:-0}" =~ ^[0-9]+$ && "${avail}" -lt 2048 ]]; then
    fail_fatal "Only ${avail} MB free where the bench is — apps need at least 2 GB."
    ui_line "  Free some space on $(df --output=target "${BENCH_DIR}" 2>/dev/null | tail -n1), then run this again."
    exit 1
  fi
}

# _apps_site_ready SITE — the site's database answers and the site is
# complete; starts this environment's private MariaDB when it's stopped.
_apps_site_ready() {
  local site="$1"
  if ! _verify_site_db_connection "${site}"; then
    local entry id slot w s rc rq dbp mode
    entry="$(registry_env_get "${BENCH_DIR}")"
    IFS=$'\x1f' read -r id slot w s rc rq dbp mode <<< "${entry}"
    if [[ "${mode}" == "instance" && "${id}" =~ ^[A-Za-z0-9_.-]+$ ]]; then
      ui_info "Starting this environment's database (frappe-db@${id})"
      priv db-start "${id}" >> "${LOG_FILE}" 2>&1 || \
        ui_warn "Starting it needs root and no sudo was available. Run: $(priv_manual_hint db-start "${id}")"
      local i
      for i in $(seq 1 30); do
        _verify_site_db_connection "${site}" && break
        sleep 1
      done
    fi
  fi
  if ! _verify_site_db_connection "${site}"; then
    fail_fatal "Can't connect to ${site}'s database."
    ui_line "  Run: ${INSTALLER_RERUN} --repair --path $(ui_short_path "$(dirname "${BENCH_DIR}")")"
    return 1
  fi
  if ! site_install_complete "${site}"; then
    fail_fatal "${site} was never finished (its database has no users)."
    ui_line "  Run: ${INSTALLER_RERUN} --repair --path $(ui_short_path "$(dirname "${BENCH_DIR}")")"
    return 1
  fi
}

# _apps_is_production — this bench is served by supervisor.
_apps_is_production() {
  local link
  for link in /etc/supervisor/conf.d/*.conf; do
    [[ -L "${link}" && "$(readlink -f "${link}")" == "${BENCH_DIR}/config/supervisor.conf" ]] && return 0
  done
  return 1
}

# apps_install SITE ITEM… — ITEM is "URL|BRANCH|NAME_GUESS". Run inside the
# bench (BENCH_DIR, SELECTED_FRAPPE_VERSION set).
apps_install() {
  local site="$1"; shift
  cd "${BENCH_DIR}"
  export PATH="${HOME}/.local/bin:${PATH}"
  nvm_load

  _apps_site_ready "${site}" || return 1
  if [[ "${APPS_UPDATE_FIRST:-0}" -eq 1 ]]; then
    update_bench || return 1
    ui_ok "Frappe on this bench: $(apps_bench_frappe_version "${BENCH_DIR}")"
    cd "${BENCH_DIR}"
  fi
  bench_redis_start

  APPS_ORDER=(); APPS_FETCHED=()
  local item url branch guess
  for item in "$@"; do
    IFS='|' read -r url branch guess <<< "${item}"
    _apps_fetch "${url}" "${branch}" "${guess}" 0 || return 1
  done

  local -a on_site=() added=() todo=()
  mapfile -t on_site < <(apps_on_site "${site}")
  local app
  for app in "${APPS_ORDER[@]}"; do
    if _apps_in "${app}" "${on_site[@]}"; then
      ui_skip "${app} is installed on ${site}"
    else
      todo+=("${app}")
    fi
  done

  # A backup of the site first: installing an app changes its database.
  APPS_BACKUP=""
  if [[ "${#todo[@]}" -gt 0 ]]; then
    if run_step "Backing up ${site} first" "bench backup" _apps_bench --site "${site}" backup; then
      APPS_BACKUP="$(ls -t "sites/${site}/private/backups/"*-database.sql.gz 2>/dev/null | head -n1 || true)"
    else
      ui_warn "The backup failed — continuing without one (see the log)."
    fi
  fi

  for app in "${todo[@]}"; do
    if ! run_step "Installing ${app} on ${site}" "bench install-app" \
        _apps_bench --site "${site}" install-app "${app}"; then
      fail_fatal "${app} was downloaded but could not be installed on ${site}."
      [[ "${#added[@]}" -gt 0 ]] && ui_line "  Installed before the error: ${added[*]}"
      if [[ -n "${APPS_BACKUP}" ]]; then
        ui_line "  Backup taken before installing: ${BENCH_DIR}/${APPS_BACKUP}"
        ui_line "  ${C_DIM}To undo everything: cd $(ui_short_path "${BENCH_DIR}") && bench --site ${site} restore ${APPS_BACKUP}${C_RESET}"
      fi
      return 1
    fi
    added+=("${app}")
  done
  bench_redis_stop

  if [[ "${#added[@]}" -gt 0 ]] && _apps_is_production; then
    if [[ "${NON_INTERACTIVE}" -ne 1 ]] || sudo -n true 2>/dev/null; then
      check_sudo
      run_step "Restarting Frappe so the new apps load" "bench restart" _apps_bench restart || true
    else
      APPS_RESTART_NEEDED=1
      ui_warn "Restart Frappe so the new apps load (needs root): sudo supervisorctl restart all"
    fi
  fi

  APPS_ADDED=("${added[@]}")
}

# ---- Interactive: pick bench, site, apps ------------------------------------------

# apps_pick_site — SITE_NAME from --site, the only site, or a menu.
apps_pick_site() {
  local -a sites=()
  read -r -a sites <<< "$(bench_site_names "${BENCH_DIR}")"
  if [[ "${#sites[@]}" -eq 0 ]]; then
    fail_fatal "$(ui_short_path "${BENCH_DIR}") has no sites yet."
    ui_line "  Create one first: ${INSTALLER_RERUN} --repair --path $(ui_short_path "$(dirname "${BENCH_DIR}")")"
    exit 2
  fi
  if [[ -n "${SITE_NAME}" ]]; then
    if ! _apps_in "${SITE_NAME}" "${sites[@]}"; then
      fail_fatal "There is no site ${SITE_NAME} in $(ui_short_path "${BENCH_DIR}") (sites: ${sites[*]})."
      exit 2
    fi
    return 0
  fi
  if [[ "${#sites[@]}" -eq 1 || "${NON_INTERACTIVE}" -eq 1 ]]; then
    SITE_NAME="$(bench_default_site "${BENCH_DIR}")"
    return 0
  fi
  local -a cards=() s
  for s in "${sites[@]}"; do
    cards+=("${s}|$( [[ "${s}" == "$(bench_default_site "${BENCH_DIR}")" ]] && echo "Default site" || echo "Site")")
  done
  cards+=("Exit")
  local pick
  pick="$(ui_select "Install apps on which site?" 1 "${cards[@]}")"
  if [[ "${pick}" -eq "${#cards[@]}" ]]; then
    user_cancel "You chose Exit when picking the site for the apps."
  fi
  SITE_NAME="${sites[pick-1]}"
}

# _apps_catalog_offer — catalog apps for this Frappe version, checked against
# their repositories (in parallel). Prints "name|branch" for each available one.
_apps_catalog_offer() {
  local tmp name
  tmp="$(mktemp -d)"
  for name in $(apps_catalog_names offered); do
    (
      list="$(apps_remote_branches "https://github.com/$(apps_catalog_field "${name}" repo)")" || exit 0
      # shellcheck disable=SC2046
      b="$(apps_pick_branch "${list}" "${SELECTED_FRAPPE_VERSION}" $(apps_catalog_field "${name}" branches))"
      [[ -n "${b}" ]] && echo "${name}|${b}" > "${tmp}/${name}"
    ) &
  done
  wait
  for name in $(apps_catalog_names offered); do
    [[ -f "${tmp}/${name}" ]] && cat "${tmp}/${name}"
  done
  rm -rf "${tmp}"
}

# _apps_ask_custom — ask for a Git link and branch; prints "URL|BRANCH|NAME".
# Empty output when the user gives up (blank link).
_apps_ask_custom() {
  local input list branch suggestion tries=0
  while true; do
    input="$(ui_ask "Git link of the app (blank to cancel)" "")"
    [[ -n "${input}" ]] || return 0
    if ! apps_parse_source "${input}"; then
      ui_warn "${APP_SRC_ERROR}"
      tries=$((tries + 1)); [[ "${tries}" -lt 5 ]] && continue
      return 0
    fi
    spinner_start "Checking $(apps_mask_url "${APP_SRC_URL}")"
    if list="$(apps_remote_branches "${APP_SRC_URL}")"; then
      spinner_stop ok "Found $(apps_mask_url "${APP_SRC_URL}")"
      break
    fi
    spinner_stop fail "Can't reach $(apps_mask_url "${APP_SRC_URL}")"
    ui_line "  ${C_DIM}Check the link. For a private repository use its SSH link"
    ui_line "  (git@github.com:owner/app.git) with an SSH key added to your account.${C_RESET}"
    tries=$((tries + 1)); [[ "${tries}" -lt 5 ]] || return 0
  done

  suggestion="${APP_SRC_BRANCH}"
  if [[ -z "${suggestion}" ]]; then
    # shellcheck disable=SC2086
    suggestion="$(apps_pick_branch "${list}" "${SELECTED_FRAPPE_VERSION}" ${APPS_DEFAULT_BRANCHES})"
  fi
  while true; do
    branch="$(ui_ask "Branch" "${suggestion}")"
    if ! apps_valid_branch "${branch}"; then
      ui_warn "That isn't a valid branch name."
      continue
    fi
    if printf '%s\n' "${list}" | grep -xF -- "${branch}" >/dev/null; then
      break
    fi
    ui_warn "No branch '${branch}' in that repository."
    local some
    some="$(printf '%s\n' "${list}" | grep -v '^@default ' \
      | grep -E '^(version-[0-9]+|main|master|develop|stable)$' | head -n 6 | tr '\n' ' ' || true)"
    [[ -n "${some}" ]] && ui_line "  ${C_DIM}Branches there include: ${some}${C_RESET}"
  done
  if [[ "${branch}" != "version-${SELECTED_FRAPPE_VERSION}" && "${branch}" == version-* ]]; then
    ui_warn "Branch ${branch} is usually for another Frappe version (this bench is Frappe ${SELECTED_FRAPPE_VERSION})."
  fi
  echo "${APP_SRC_URL}|${branch}|${APP_SRC_NAME}"
}

# apps_manager — pick site and apps, then install them (BENCH_DIR set).
apps_manager() {
  APPS_RUNNING=1                 # the failure screen speaks about apps, not install stages
  TASK_FAIL_TITLE="APP INSTALLATION FAILED"
  TASK_RERUN="--apps"
  CURRENT_STAGE="Installing apps"
  SELECTED_FRAPPE_VERSION="$(detect_bench_frappe_version "${BENCH_DIR}")"
  case "${SELECTED_FRAPPE_VERSION}" in
    15|16) _apply_version_config "${SELECTED_FRAPPE_VERSION}" ;;
    *)
      fail_fatal "Apps can be added to Frappe 15 and 16 benches; $(ui_short_path "${BENCH_DIR}") is '${SELECTED_FRAPPE_VERSION}'."
      exit 2 ;;
  esac
  INSTALL_PATH="$(dirname "${BENCH_DIR}")"
  BENCH_SUBDIR="$(basename "${BENCH_DIR}")"
  export PATH="${HOME}/.local/bin:${PATH}"
  apps_pick_site
  _apps_lock
  cd "${BENCH_DIR}"
  _apps_site_ready "${SITE_NAME}" || exit 1

  local -a on_site=()
  spinner_start "Reading the apps on ${SITE_NAME}"
  read -r -a on_site <<< "$(apps_on_site "${SITE_NAME}" | tr '\n' ' ')"
  spinner_stop ok "Apps on ${SITE_NAME}: ${on_site[*]:-none found}"

  local -a items=()
  if [[ "${#APPS_REQUESTED[@]}" -gt 0 ]]; then
    _apps_items_from_cli || exit 2
  else
    [[ "${NON_INTERACTIVE}" -eq 1 ]] && { fail_fatal "--non-interactive needs --add-app NAME_OR_LINK."; exit 2; }
    _apps_items_interactive
  fi
  if [[ "${#items[@]}" -eq 0 ]]; then
    ui_info "Nothing to install."
    return 0
  fi

  ui_blank
  ui_line "  ${C_BOLD}To install on ${SITE_NAME}${C_RESET} ${C_DIM}($(ui_short_path "${BENCH_DIR}"), Frappe ${SELECTED_FRAPPE_VERSION})${C_RESET}"
  local it u b g
  for it in "${items[@]}"; do
    IFS='|' read -r u b g <<< "${it}"
    ui_line "    ${C_CYAN}•${C_RESET} ${g:-app}  ${C_DIM}$(apps_mask_url "${u}") · ${b}${C_RESET}"
  done
  ui_line "  ${C_DIM}Apps they require are added too. The site is backed up first; your existing apps and data stay.${C_RESET}"
  ui_line "  ${C_DIM}Each app takes a few minutes (ERPNext about 5) — downloads, packages and a build.${C_RESET}"
  local custom=0
  for it in "${items[@]}"; do
    IFS='|' read -r u b g <<< "${it}"
    apps_catalog_field "${g}" repo >/dev/null && [[ "${u}" == "https://github.com/$(apps_catalog_field "${g}" repo)" ]] || custom=1
  done
  if [[ "${custom}" -eq 1 ]]; then
    ui_warn "A custom app runs its own code on this machine and inside your site. Install only apps you trust."
  fi
  _apps_disk_ok
  _apps_check_frappe_version "${items[@]}"
  if ! ui_confirm "Install now?" 0; then
    user_cancel "You chose not to install the apps."
  fi

  APPS_ADDED=()
  apps_install "${SITE_NAME}" "${items[@]}" || exit 1

  local -a now=()
  read -r -a now <<< "$(apps_on_site "${SITE_NAME}" | tr '\n' ' ')"
  local -a lines=()
  if [[ "${#APPS_ADDED[@]}" -gt 0 ]]; then
    lines+=("✔ Installed on ${SITE_NAME}: ${APPS_ADDED[*]}")
  else
    lines+=("✔ Everything was already installed on ${SITE_NAME}")
  fi
  lines+=("Apps on ${SITE_NAME}: ${now[*]}")
  if _apps_is_production; then
    lines+=("Frappe was restarted — the apps are live.")
  else
    lines+=("Restart Frappe to load them: stop ./start (Ctrl+C), then cd $(ui_short_path "${BENCH_DIR}") && ./start")
  fi
  ui_blank
  ui_box "${C_GREEN}" "${lines[@]}"
}

# _apps_check_frappe_version ITEM… — do the chosen apps (and the catalog apps
# they need) support the bench's Frappe? If not, offer to update Frappe first.
APPS_UPDATE_FIRST=0
_apps_check_frappe_version() {
  local have it u b g req n
  have="$(apps_bench_frappe_version "${BENCH_DIR}")"
  [[ -n "${have}" ]] || return 0
  local -a checks=() too_old=()
  for it in "$@"; do
    IFS='|' read -r u b g <<< "${it}"
    checks+=("${g}|${u}|${b}")
    for n in $(apps_catalog_field "${g}" needs 2>/dev/null || true); do
      checks+=("${n}|https://github.com/$(apps_catalog_field "${n}" repo)|${b}")
    done
  done
  spinner_start "Checking which Frappe version the apps need"
  for it in "${checks[@]}"; do
    IFS='|' read -r g u b <<< "${it}"
    req="$(apps_remote_frappe_req "${u}" "${b}")"
    if [[ -n "${req}" ]] && ! apps_frappe_satisfies "${have}" "${req}"; then
      _apps_in "${g} needs Frappe ${req}" "${too_old[@]}" || too_old+=("${g} needs Frappe ${req}")
    fi
  done
  spinner_stop ok "Frappe on this bench: ${have}"
  [[ "${#too_old[@]}" -gt 0 ]] || return 0

  ui_blank
  ui_warn "This bench's Frappe (${have}) is too old for:"
  for it in "${too_old[@]}"; do ui_line "    ${C_YELLOW}•${C_RESET} ${it}"; done
  ui_line "  ${C_DIM}Installing anyway would fail part-way. Updating first backs up every site, then runs${C_RESET}"
  ui_line "  ${C_DIM}'bench update': Frappe and the bench's other apps get their latest ${SELECTED_FRAPPE_VERSION}.x fixes and every site is migrated.${C_RESET}"
  if [[ "${NON_INTERACTIVE}" -eq 1 ]]; then
    fail_fatal "The bench's Frappe ${have} is too old for the chosen apps."
    ui_line "  Update it first: ${INSTALLER_RERUN} --non-interactive --action update --path $(ui_short_path "$(dirname "${BENCH_DIR}")")"
    exit 1
  fi
  if ui_confirm "Update this bench's Frappe first, then install the apps?" 0; then
    APPS_UPDATE_FIRST=1
  else
    user_cancel "You chose not to update Frappe; the apps need a newer Frappe than this bench has."
  fi
}

# _apps_items_from_cli — items[] from --add-app (and --branch).
_apps_items_from_cli() {
  local req spec branch name url branches list
  for req in "${APPS_REQUESTED[@]}"; do
    spec="${req%%|*}"; branch=""
    [[ "${req}" == *"|"* ]] && branch="${req#*|}"
    if [[ "${spec}" != */* ]] && apps_catalog_field "${spec}" repo >/dev/null; then
      url="https://github.com/$(apps_catalog_field "${spec}" repo)"
      branches="$(apps_catalog_field "${spec}" branches)"; name="${spec}"
    elif apps_parse_source "${spec}"; then
      url="${APP_SRC_URL}"; name="${APP_SRC_NAME}"; branches="${APPS_DEFAULT_BRANCHES}"
      [[ -n "${APP_SRC_BRANCH}" && -z "${branch}" ]] && branch="${APP_SRC_BRANCH}"
    else
      fail_fatal "--add-app ${spec}: not an app from the list (see --list-apps) and not a Git link. ${APP_SRC_ERROR}"
      return 1
    fi
    if [[ -n "${branch}" ]] && ! apps_valid_branch "${branch}"; then
      fail_fatal "--branch ${branch}: not a valid branch name."; return 1
    fi
    list="$(apps_remote_branches "${url}")" || {
      fail_fatal "Can't reach $(apps_mask_url "${url}") (private? use its SSH link)."; return 1; }
    if [[ -n "${branch}" ]]; then
      if ! printf '%s\n' "${list}" | grep -xF -- "${branch}" >/dev/null; then
        fail_fatal "No branch '${branch}' in $(apps_mask_url "${url}")."; return 1
      fi
    else
      # shellcheck disable=SC2086
      branch="$(apps_pick_branch "${list}" "${SELECTED_FRAPPE_VERSION}" ${branches})"
      if [[ -z "${branch}" ]]; then
        fail_fatal "${name} has no branch for Frappe ${SELECTED_FRAPPE_VERSION}; pick one with --branch."; return 1
      fi
    fi
    items+=("${url}|${branch}|${name}")
  done
}

# _apps_items_interactive — items[] from the catalog menu and/or Git links.
_apps_items_interactive() {
  local choice
  choice="$(ui_select "What do you want to install on ${SITE_NAME}?" 1 \
    "Apps from the list|ERPNext, HR, CRM, Helpdesk, LMS…|Right branch for Frappe ${SELECTED_FRAPPE_VERSION}" \
    "Custom app|Paste a Git link|GitHub, GitLab, any Git server|You choose the branch" \
    "Exit")"
  case "${choice}" in
    3) user_cancel "You chose Exit at the app menu." ;;
    1)
      spinner_start "Checking which apps support Frappe ${SELECTED_FRAPPE_VERSION}"
      local -a offer=()
      mapfile -t offer < <(_apps_catalog_offer)
      spinner_stop ok "${#offer[@]} apps available for Frappe ${SELECTED_FRAPPE_VERSION}"
      local -a names=() branches=() labels=() installed=()
      local row n b needs
      for row in "${offer[@]}"; do
        n="${row%%|*}"; b="${row#*|}"
        if _apps_in "${n}" "${on_site[@]}"; then installed+=("${n}"); continue; fi
        needs="$(apps_catalog_field "${n}" needs)"
        names+=("${n}"); branches+=("${b}")
        labels+=("$(apps_catalog_field "${n}" title)|$(apps_catalog_field "${n}" desc)${needs:+ · needs ${needs// /, }}")
      done
      [[ "${#installed[@]}" -gt 0 ]] && ui_info "Already on ${SITE_NAME}: ${installed[*]}"
      if [[ "${#names[@]}" -eq 0 ]]; then
        ui_info "Every app in the list is already installed on ${SITE_NAME}."
      else
        local picks i
        picks="$(ui_multiselect "Pick apps for ${SITE_NAME}" "${labels[@]}")"
        for i in ${picks}; do
          items+=("https://github.com/$(apps_catalog_field "${names[i-1]}" repo)|${branches[i-1]}|${names[i-1]}")
        done
      fi
      if ui_confirm "Also add a custom app from a Git link?" 1; then
        _apps_items_custom_loop
      fi
      ;;
    2) _apps_items_custom_loop ;;
  esac
}

_apps_items_custom_loop() {
  local one
  while true; do
    one="$(_apps_ask_custom)"
    [[ -n "${one}" ]] && items+=("${one}")
    ui_confirm "Add another custom app?" 1 || break
  done
}

# ---- Entry points --------------------------------------------------------------------

# run_list_apps — print the catalog (no changes, no network).
run_list_apps() {
  ui_banner
  ui_line "${C_BOLD}Frappe apps you can install${C_RESET}  ${C_DIM}(${INSTALLER_RERUN} --apps)${C_RESET}"
  ui_blank
  local name repo title desc branches needs kind
  while IFS='|' read -r name repo title desc branches needs kind; do
    [[ -n "${name}" && "${kind}" == "app" ]] || continue
    printf '  %s%-24s%s %-26s %s\n' "${C_CYAN}" "${name}" "${C_RESET}" "${title}" "${desc}${needs:+ (needs ${needs// /, })}"
  done <<< "${APPS_CATALOG}"
  ui_blank
  ui_line "  Any other app: ${INSTALLER_RERUN} --add-app https://github.com/owner/app --branch BRANCH"
  ui_line "  ${C_DIM}Branch: version-15 / version-16 to match the bench, else the app's main branch.${C_RESET}"
  exit 0
}

# run_apps — the `--apps` / `--add-app` run.
run_apps() {
  ui_banner
  log_init
  ui_line "${C_DIM}Log: ${LOG_FILE}${C_RESET}"
  detect_os >/dev/null
  registry_init
  ui_blank
  discover_environments

  pick_existing_bench "Install apps into which Frappe bench?"
  apps_manager
  exit 0
}
