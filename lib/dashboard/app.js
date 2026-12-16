/* Frappe bench manager — the page. Vanilla JS, no dependencies.
 * Every value that comes from a bench is escaped before it reaches innerHTML. */
(function () {
  "use strict";
  var state = null, sel = null, tab = "sites", lastOk = 0;
  var siteInfo = {};            // "bench|site" -> details
  var dbSel = { site: "", table: "", filter: "", module: "" };
  var tables = {};              // "bench|site" -> [..]
  var columns = null;
  var jobSel = null, jobLines = [], jobNext = 0, catalog = [];

  var $ = function (id) { return document.getElementById(id); };
  // The view lives in the URL (#bench=…&tab=…&site=…&table=…): reload keeps it, links share it.
  (function readHash() {
    var h = new URLSearchParams(location.hash.slice(1));
    if (h.get("bench")) sel = h.get("bench");
    if (/^(sites|apps|database|logs)$/.test(h.get("tab") || "")) tab = h.get("tab");
    if (h.get("site")) dbSel.site = h.get("site");
    if (h.get("table")) dbSel.table = h.get("table");
  })();
  function writeHash() {
    var h = new URLSearchParams();
    if (sel) h.set("bench", sel);
    h.set("tab", tab);
    if (tab === "database" && dbSel.site) h.set("site", dbSel.site);
    if (tab === "database" && dbSel.table) h.set("table", dbSel.table);
    history.replaceState(null, "", "#" + h.toString());
  }
  function esc(s) {
    return String(s == null ? "" : s).replace(/&/g, "&amp;").replace(/</g, "&lt;")
      .replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;");
  }
  function size(n) {
    n = Number(n) || 0;
    if (n < 1024) return n + " B";
    if (n < 1048576) return (n / 1024).toFixed(0) + " KB";
    if (n < 1073741824) return (n / 1048576).toFixed(1) + " MB";
    return (n / 1073741824).toFixed(2) + " GB";
  }
  function num(n) { return (Number(n) || 0).toLocaleString(); }
  function ago(t) {
    var s = Math.max(0, Math.round(Date.now() / 1000 - t));
    return s < 60 ? s + "s" : s < 3600 ? Math.floor(s / 60) + "m" : Math.floor(s / 3600) + "h";
  }

  function api(path) {
    return fetch(path, { credentials: "same-origin" }).then(function (r) {
      return r.json().then(function (j) { if (!r.ok) throw new Error(j.error || r.statusText); return j; });
    });
  }
  function post(body) {
    return fetch("/api/action", { method: "POST", credentials: "same-origin",
      headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })
      .then(function (r) { return r.json().then(function (j) { if (!r.ok) throw new Error(j.error || r.statusText); return j; }); });
  }
  function toast(msg, bad) {
    var t = $("toast"); t.textContent = msg; t.className = "toast" + (bad ? " err" : ""); t.style.display = "block";
    clearTimeout(toast.h); toast.h = setTimeout(function () { t.style.display = "none"; }, 5000);
  }

  /* ---------------- polling ---------------- */
  function poll() {
    api("/api/state").then(function (s) {
      state = s; lastOk = Date.now();
      if (!sel || !s.benches.some(function (b) { return b.path === sel; })) sel = s.benches.length ? s.benches[0].path : null;
      renderSidebar(); renderMain(false); renderJobs();
    }).catch(function () {}).then(function () { setTimeout(poll, 3000); });
  }
  setInterval(function () {
    var stale = Date.now() - lastOk > 8000;
    $("pulse").className = "pulse" + (stale ? " stale" : "");
    $("updated").textContent = lastOk ? (stale ? "connection lost — retrying" : "live · updated " + Math.round((Date.now() - lastOk) / 1000) + "s ago") : "connecting…";
  }, 1000);

  function bench() { return state && state.benches.filter(function (b) { return b.path === sel; })[0]; }
  function busy(b) { return state.jobs.some(function (j) { return j.bench === b.path && j.status === "running"; }); }

  /* ---------------- sidebar ---------------- */
  function renderSidebar() {
    var html = state.benches.map(function (b) {
      var pill = b.production ? '<span class="pill prod">production</span>'
        : b.running ? '<span class="pill run">● running</span>' : '<span class="pill stop">○ stopped</span>';
      return '<div class="bench' + (b.path === sel ? " sel" : "") + '" data-bench="' + esc(b.path) + '">' +
        '<div class="t"><span>' + esc(b.name) + "</span>" + pill + "</div>" +
        '<div class="p">' + esc(b.path) + "</div>" +
        '<div class="m">Frappe ' + esc(b.frappe_version || "?") + " · " + b.sites.length + " site(s) · " + b.apps.length + " app(s)</div></div>";
    }).join("") || '<p class="dim">No benches found.</p>';
    $("benches").innerHTML = html;
  }
  $("benches").addEventListener("click", function (e) {
    var el = e.target.closest(".bench"); if (!el) return;
    sel = el.getAttribute("data-bench"); columns = null; dbSel = { site: "", table: "", filter: "", module: "" };
    renderSidebar(); renderMain(true);
  });

  /* ---------------- main ---------------- */
  function renderMain(full) {
    var b = bench();
    writeHash();
    if (b && tab === "database" && dbSel.table && !columns && !renderMain.pending) {
      renderMain.pending = true;
      pickTable(dbSel.table);
    }
    if (!b) { $("main").innerHTML = '<div class="empty">No Frappe bench found on this machine.</div>'; return; }
    // Keep inputs the user is typing in: only redraw the head while a DB filter has focus.
    var active = document.activeElement;
    var typing = active && active.id === "tblFilter";
    var counts = {};
    b.processes.forEach(function (p) { counts[p.kind] = (counts[p.kind] || 0) + 1; });
    var procs = Object.keys(counts).map(function (k) { return '<span class="chip"><b>' + counts[k] + "×</b> " + esc(k) + "</span>"; }).join("")
      || '<span class="dim">none — not running</span>';
    var isBusy = busy(b);
    var startStop = b.production ? '<button class="btn" disabled title="Supervisor runs production benches">Managed by supervisor</button>'
      : b.running ? '<button class="btn red" data-act="stop">■ Stop</button>'
      : '<button class="btn green" data-act="start"' + (isBusy ? " disabled" : "") + ">▶ Start</button>";
    var head =
      '<div class="head"><div><h1>' + esc(b.name) + ' <span class="dim" style="font-size:14px">Frappe ' + esc(b.frappe_version) + " · " + esc(b.frappe_branch) + "</span></h1>" +
      '<div class="sub">' + esc(b.path) + "</div></div>" +
      '<div class="actions">' + startStop +
      '<button class="btn" data-act="repair"' + (isBusy ? " disabled" : "") + ">⟲ Repair</button>" +
      '<button class="btn primary" data-act="new_site"' + (isBusy ? " disabled" : "") + ">+ New site</button></div></div>" +
      '<div class="grid">' +
      kv("Web", b.web_port_open ? '<a href="http://127.0.0.1:' + esc(b.ports.web) + '" target="_blank" rel="noopener">:' + esc(b.ports.web) + '</a> <span class="ok">● answering</span>' : ":" + esc(b.ports.web) + ' <span class="faint">○ not answering</span>') +
      kv("Ports", "socketio " + esc(b.ports.socketio) + " · watch " + esc(b.ports.watcher) + '<br><span class="faint">' + esc(shortRedis(b.ports.redis_cache)) + " / " + esc(shortRedis(b.ports.redis_queue)) + "</span>") +
      kv("Node.js", (b.node ? esc(b.node) : '<span class="warn">not pinned</span>') + (b.pinned ? ' <span class="ok">· ./with-node</span>' : ' <span class="warn">· no ./with-node (run Repair)</span>')) +
      kv("Database", b.db.mode === "instance" ? "own instance <b>" + esc(b.db.service) + "</b><br>" + esc(b.db.host) + ":" + esc(b.db.port) : "this machine's MariaDB<br>" + esc(b.db.host) + ":" + esc(b.db.port)) +
      kv("Processes", '<div class="chips">' + procs + "</div>") +
      "</div>";
    var tabs = '<div class="tabs">' + ["sites", "apps", "database", "logs"].map(function (t) {
      return '<button class="tab' + (tab === t ? " on" : "") + '" data-tab="' + t + '">' + { sites: "Sites (" + b.sites.length + ")", apps: "Apps (" + b.apps.length + ")", database: "Database", logs: "Logs" }[t] + "</button>";
    }).join("") + "</div>";
    if (full || !$("headWrap")) {
      $("main").innerHTML = '<div id="headWrap"></div><div id="tabsWrap"></div><div id="body"></div>';
    }
    $("headWrap").innerHTML = head; $("tabsWrap").innerHTML = tabs;
    if (typing) return;
    if (tab === "sites") renderSites(b);
    else if (tab === "apps") renderApps(b);
    else if (tab === "database") renderDb(b, full);
    else renderLogs(b);
  }
  function kv(k, v) { return '<div class="kv"><div class="k">' + k + '</div><div class="v">' + v + "</div></div>"; }
  function shortRedis(u) { return String(u || "").replace("redis://127.0.0.1:", "redis :"); }

  function loadSite(b, s) {
    var key = b.path + "|" + s;
    var have = siteInfo[key];
    if (have && Date.now() - have._t < 10000) return;
    if (have && have._loading) return;
    siteInfo[key] = Object.assign(have || {}, { _loading: true, _t: Date.now() });
    api("/api/site?bench=" + encodeURIComponent(b.path) + "&site=" + encodeURIComponent(s)).then(function (d) {
      d._t = Date.now(); siteInfo[key] = d; if (tab === "sites" || tab === "apps") renderMain(false);
    }).catch(function (e) { siteInfo[key] = { error: e.message, _t: Date.now() }; });
  }

  function renderSites(b) {
    if (!b.sites.length) { $("body").innerHTML = '<div class="empty">No sites yet. <button class="btn primary" data-act="new_site">+ Create the first site</button></div>'; return; }
    $("body").innerHTML = '<div class="sites">' + b.sites.map(function (s) {
      loadSite(b, s.name);
      var d = siteInfo[b.path + "|" + s.name] || {};
      var apps = d.apps ? d.apps.map(function (a) { return '<span class="chip"><b>' + esc(a.name) + "</b> " + esc(a.version) + "</span>"; }).join("")
        : d.error ? '<span class="err">' + esc(d.error) + "</span>" : '<span class="faint">reading…</span>';
      return '<div class="site"><h3>' + esc(s.name) + (s["default"] ? ' <span class="badge">DEFAULT</span>' : "") + "</h3>" +
        '<div class="stats"><span>DB <b>' + esc(d.db_name || "…") + "</b></span><span><b>" + size(d.size) + "</b></span><span><b>" + num(d.tables) + "</b> tables</span><span><b>" + num(d.doctypes) + "</b> DocTypes</span><span><b>" + num(d.users) + "</b> users</span></div>" +
        '<div class="chips">' + apps + "</div>" +
        '<div class="row"><a class="btn sm" href="' + esc(s.url) + '" target="_blank" rel="noopener">Open ↗</a>' +
        '<button class="btn sm" data-act="install_app" data-site="' + esc(s.name) + '">+ Install app</button>' +
        '<button class="btn sm" data-act="backup" data-site="' + esc(s.name) + '">Backup</button>' +
        '<button class="btn sm" data-act="explore" data-site="' + esc(s.name) + '">Explore DB</button>' +
        '<button class="btn sm" data-act="creds" data-site="' + esc(s.name) + '">Credentials</button></div></div>';
    }).join("") + "</div>";
  }

  function renderApps(b) {
    var onSites = {};
    b.sites.forEach(function (s) {
      loadSite(b, s.name);
      var d = siteInfo[b.path + "|" + s.name];
      (d && d.apps || []).forEach(function (a) { (onSites[a.name] = onSites[a.name] || []).push(s.name); });
    });
    $("body").innerHTML = '<table><thead><tr><th>App</th><th>Version</th><th>Branch</th><th>Source</th><th>Installed on</th></tr></thead><tbody>' +
      b.apps.map(function (a) {
        return "<tr><td><b>" + esc(a.name) + "</b>" + (a.half_installed ? ' <span class="chip warn">half set up — Install it again to finish</span>' : "") + "</td><td>" + esc(a.version) + "</td><td>" + esc(a.branch) +
          '</td><td class="dim">' + esc(a.remote) + "</td><td>" + ((onSites[a.name] || []).map(esc).join(", ") || '<span class="faint">no site</span>') + "</td></tr>";
      }).join("") + "</tbody></table>";
  }

  /* ---------------- database explorer ---------------- */
  function renderDb(b, full) {
    if (!b.sites.length) { $("body").innerHTML = '<div class="empty">No sites — no databases yet.</div>'; return; }
    if (!dbSel.site || b.sites.every(function (s) { return s.name !== dbSel.site; })) dbSel.site = (b.sites.filter(function (s) { return s["default"]; })[0] || b.sites[0]).name;
    var key = b.path + "|" + dbSel.site, list = tables[key];
    if (!list && !renderDb.loading) {
      renderDb.loading = true;
      api("/api/tables?bench=" + encodeURIComponent(b.path) + "&site=" + encodeURIComponent(dbSel.site)).then(function (d) {
        tables[key] = d.tables; renderDb.loading = false; renderMain(false);
      }).catch(function (e) { renderDb.loading = false; tables[key] = { error: e.message }; renderMain(false); });
    }
    if (!full && $("dbWrap") && $("dbWrap").getAttribute("data-key") === key + "|" + (list ? list.length : -1)) return;
    var modules = {};
    (Array.isArray(list) ? list : []).forEach(function (t) { modules[t.module || "(not a DocType)"] = 1; });
    var max = Math.max.apply(null, [1].concat((Array.isArray(list) ? list : []).map(function (t) { return t.size; })));
    var rows = !list ? '<tr><td colspan="4" class="dim">reading tables…</td></tr>'
      : list.error ? '<tr><td colspan="4" class="err">' + esc(list.error) + "</td></tr>"
      : list.filter(function (t) {
          var f = dbSel.filter.toLowerCase();
          return (!f || t.table.toLowerCase().indexOf(f) >= 0) && (!dbSel.module || (t.module || "(not a DocType)") === dbSel.module);
        }).map(function (t) {
          return '<tr class="click' + (t.table === dbSel.table ? " sel" : "") + '" data-table="' + esc(t.table) + '"><td>' + esc(t.table) +
            (t.child ? ' <span class="faint">child</span>' : "") + (t.custom ? ' <span class="warn">custom</span>' : "") +
            '<div class="faint" style="font-size:11px">' + esc(t.module) + '</div></td><td style="white-space:nowrap">≈' + num(t.rows) + '</td><td style="white-space:nowrap">' + size(t.size) +
            '</td><td style="width:90px"><div class="bar" style="width:' + Math.max(2, Math.round(t.size / max * 90)) + 'px"></div></td></tr>';
        }).join("");
    $("body").innerHTML = '<div class="db" id="dbWrap" data-key="' + esc(key + "|" + (list ? list.length : -1)) + '"><div class="panel"><div class="ph">' +
      '<select id="dbSite">' + b.sites.map(function (s) { return "<option" + (s.name === dbSel.site ? " selected" : "") + ">" + esc(s.name) + "</option>"; }).join("") + "</select>" +
      '<select id="dbModule"><option value="">all modules</option>' + Object.keys(modules).sort().map(function (m) { return "<option" + (m === dbSel.module ? " selected" : "") + ">" + esc(m) + "</option>"; }).join("") + "</select>" +
      '<input id="tblFilter" placeholder="filter tables…" value="' + esc(dbSel.filter) + '" style="flex:1;min-width:120px">' +
      '<span class="faint">' + (Array.isArray(list) ? list.length + " tables" : "") + "</span></div>" +
      '<div class="pb"><table><thead><tr><th>Table</th><th>Rows</th><th>Size</th><th></th></tr></thead><tbody id="tblRows">' + rows + "</tbody></table></div></div>" +
      '<div class="panel"><div class="ph"><b id="colTitle">' + (columns ? esc(columns.table) : "Columns") + "</b>" +
      (columns && columns.doctype ? ' <span class="dim">DocType ' + esc(columns.doctype) + " · " + esc(columns.module) + "</span>" : "") + "</div>" +
      '<div class="pb" id="colBody">' + renderColumns() + "</div></div></div>" +
      '<p class="hint">Structure only — table names, columns, DocType fields, sizes. Row data is never read. Row counts are MariaDB\'s estimates.</p>';
  }
  function renderColumns() {
    if (!columns) return '<div class="empty">Pick a table to see its columns and DocType fields.</div>';
    return "<table><thead><tr><th>Column</th><th>Type</th><th>Field</th><th>Key</th></tr></thead><tbody>" + columns.columns.map(function (c) {
      return "<tr><td><b>" + esc(c.name) + "</b>" + (c.required ? ' <span class="warn">required</span>' : "") + (c.label ? '<div class="faint" style="font-size:11px">' + esc(c.label) + "</div>" : "") +
        "</td><td>" + esc(c.type) + (c["null"] ? ' <span class="faint">null</span>' : "") + "</td><td>" + esc(c.fieldtype || "") + (c.options ? ' <span class="faint">→ ' + esc(c.options) + "</span>" : "") +
        "</td><td>" + esc(c.key) + "</td></tr>";
    }).join("") + "</tbody></table>";
  }

  /* ---------------- logs ---------------- */
  function renderLogs(b) {
    api("/api/server-log?bench=" + encodeURIComponent(b.path)).then(function (d) {
      if (tab !== "logs") return;
      var body = d.lines && d.lines.length ? d.lines.map(colorLine).join("\n")
        : b.running ? "This bench was started outside the dashboard (e.g. in a terminal) — its output is there."
        : "Not running. Press ▶ Start to run it here; its output appears in this box.";
      $("body").innerHTML = '<div class="log" id="serverLog">' + body + "</div>";
      var el = $("serverLog"); el.scrollTop = el.scrollHeight;
    }).catch(function () {});
  }
  function colorLine(l) {
    var e = esc(l);
    if (/✘|error|failed|traceback/i.test(l)) return '<span class="err">' + e + "</span>";
    if (/⚠|warn/i.test(l)) return '<span class="warn">' + e + "</span>";
    if (/✔|ready|listening|running on/i.test(l)) return '<span class="ok">' + e + "</span>";
    return e;
  }

  /* ---------------- jobs drawer ---------------- */
  function renderJobs() {
    var jobs = state.jobs, running = jobs.filter(function (j) { return j.status === "running"; }).length;
    $("jobCount").textContent = running ? running + " running" : jobs.length;
    $("drawerSummary").textContent = jobs.length ? (running ? running + " running · " : "") + jobs[0].title + " — " + jobs[0].status : "no actions yet";
    $("jobList").innerHTML = jobs.map(function (j) {
      var st = j.status === "running" ? '<span class="warn">● running ' + ago(j.started) + "</span>" : j.status === "ok" ? '<span class="ok">✔ done</span>' : '<span class="err">✘ failed (exit ' + esc(j.rc) + ")</span>";
      return '<div class="job' + (j.id === jobSel ? " sel" : "") + '" data-job="' + esc(j.id) + '"><b>' + esc(j.title) + '</b><div class="s">' + st + "</div></div>";
    }).join("") || '<p class="dim">Actions you run appear here with their live output.</p>';
    if (jobSel) streamJob();
  }
  function streamJob() {
    if (streamJob.busy) return; streamJob.busy = true;
    api("/api/job?id=" + encodeURIComponent(jobSel) + "&from=" + jobNext).then(function (d) {
      jobLines = jobLines.concat(d.lines); jobNext = d.next;
      var el = $("jobLog"), atEnd = el.scrollTop + el.clientHeight >= el.scrollHeight - 30;
      el.innerHTML = '<div class="faint">$ ' + esc(d.command) + "</div>" + jobLines.map(colorLine).join("\n") +
        (d.status === "running" ? '\n<span class="warn">… running</span>' : d.status === "ok" ? '\n<span class="ok">✔ finished</span>' : '\n<span class="err">✘ failed (exit ' + esc(d.rc) + ")</span>");
      if (atEnd) el.scrollTop = el.scrollHeight;
    }).catch(function () {}).then(function () { streamJob.busy = false; });
  }
  setInterval(function () { if (jobSel && $("drawer").classList.contains("open")) streamJob(); }, 1000);
  function openJob(id) {
    jobSel = id; jobLines = []; jobNext = 0; $("drawer").classList.add("open"); renderJobs();
  }
  $("drawerHead").addEventListener("click", function () { $("drawer").classList.toggle("open"); });
  $("jobsBtn").addEventListener("click", function () { $("drawer").classList.toggle("open"); });
  $("jobList").addEventListener("click", function (e) { var el = e.target.closest(".job"); if (el) openJob(el.getAttribute("data-job")); });

  /* ---------------- modals ---------------- */
  function modal(html) { $("modal").innerHTML = html; $("modalBg").classList.add("show"); var f = $("modal").querySelector("input,select"); if (f) f.focus(); }
  function closeModal() { $("modalBg").classList.remove("show"); }
  $("modalBg").addEventListener("click", function (e) { if (e.target === $("modalBg") || e.target.getAttribute("data-close") !== null) closeModal(); });
  document.addEventListener("keydown", function (e) { if (e.key === "Escape") closeModal(); });

  function confirmAction(title, text, label, body) {
    modal("<h3>" + esc(title) + "</h3><p>" + text + '</p><div class="foot"><button class="btn" data-close>Cancel</button><button class="btn primary" id="go">' + esc(label) + "</button></div>");
    $("go").addEventListener("click", function () { run(body); });
  }
  function run(body) {
    $("go") && ($("go").disabled = true);
    post(body).then(function (r) {
      closeModal();
      if (r.job) { openJob(r.job.id); toast("Started: " + r.job.title); }
      else { toast(r.message || "Done"); if (body.action === "start") { tab = "logs"; } }
      setTimeout(function () { siteInfo = {}; tables = {}; }, 500);
    }).catch(function (e) { $("go") && ($("go").disabled = false); toast(e.message, true); });
  }

  $("main").addEventListener("click", function (e) {
    var t = e.target.closest("[data-tab]");
    if (t) { tab = t.getAttribute("data-tab"); renderMain(true); return; }
    var row = e.target.closest("tr[data-table]");
    if (row) { pickTable(row.getAttribute("data-table")); return; }
    var a = e.target.closest("[data-act]"); if (!a) return;
    var b = bench(), act = a.getAttribute("data-act"), site = a.getAttribute("data-site");
    if (act === "start") return run({ action: "start", bench: b.path });
    if (act === "stop") return confirmAction("Stop " + b.name + "?", "Stops its <code>bench start</code> (web, workers, Redis, socketio). Sites stay as they are.", "Stop", { action: "stop", bench: b.path });
    if (act === "repair") return confirmAction("Repair " + b.name + "?", "Runs the installer's <b>--repair</b>: it lists problems, fixes them, then runs every health check. Nothing is upgraded and no data is deleted. Output appears in Activity.", "Repair", { action: "repair", bench: b.path });
    if (act === "backup") return confirmAction("Back up " + site + "?", "Database and files go to <code>sites/" + esc(site) + "/private/backups</code>.", "Back up", { action: "backup", bench: b.path, site: site });
    if (act === "explore") { tab = "database"; dbSel.site = site; dbSel.table = ""; columns = null; renderMain(true); return; }
    if (act === "creds") {
      return api("/api/credentials?bench=" + encodeURIComponent(b.path) + "&site=" + encodeURIComponent(site)).then(function (d) {
        modal("<h3>Credentials · " + esc(site) + "</h3><p>From the site's private credentials file. Keep it safe.</p><pre>" + esc(d.text) + '</pre><div class="foot"><button class="btn" id="copy">Copy</button><button class="btn primary" data-close>Close</button></div>');
        $("copy").addEventListener("click", function () { navigator.clipboard && navigator.clipboard.writeText(d.text).then(function () { toast("Copied"); }); });
      }).catch(function (err) { toast(err.message, true); });
    }
    if (act === "new_site") {
      modal("<h3>New site in " + esc(b.name) + "</h3><p>The installer creates it end to end: database login, root password, <code>bench new-site</code>, hosts entry, credentials. The Administrator password is generated and shown in its credentials.</p>" +
        '<label>Site name</label><input id="nsName" placeholder="mysite.local" autocomplete="off"><div class="hint" id="nsHint">letters, digits, dots and dashes, with a dot</div>' +
        '<div class="hint" style="margin-top:6px">Tip: a name ending in <b>.localhost</b> (e.g. shop.localhost) opens in the browser with no /etc/hosts entry at all.</div>' +
        '<div class="foot"><button class="btn" data-close>Cancel</button><button class="btn primary" id="go">Create site</button></div>');
      var check = function () {
        var v = $("nsName").value.trim().toLowerCase(), ok = /^[a-z0-9][a-z0-9.-]*[a-z0-9]$/.test(v) && v.indexOf(".") > 0,
          dup = b.sites.some(function (s) { return s.name === v; });
        $("nsHint").innerHTML = !v ? "letters, digits, dots and dashes, with a dot" : dup ? '<span class="err">this bench already has that site</span>' : ok ? '<span class="ok">✔ looks good</span>' : '<span class="warn">needs a dot, e.g. ' + esc(v.replace(/\.+$/, "")) + ".local</span>";
        $("go").disabled = !ok || dup;
      };
      $("nsName").addEventListener("input", check); check();
      $("go").addEventListener("click", function () { run({ action: "new_site", bench: b.path, name: $("nsName").value.trim().toLowerCase() }); });
      $("nsName").addEventListener("keydown", function (ev) { if (ev.key === "Enter" && !$("go").disabled) $("go").click(); });
      return;
    }
    if (act === "install_app") {
      var load = catalog.length ? Promise.resolve() : api("/api/catalog").then(function (d) { catalog = d.apps; });
      load.then(function () {
        modal("<h3>Install an app on " + esc(site) + "</h3><p>The site is backed up first. Apps it needs are added too, on the branch for Frappe " + esc(b.frappe_version.split(".")[0]) + ".</p>" +
          '<label>From the list</label><select id="iaPick"><option value="">— pick an app —</option>' + catalog.map(function (c) {
            return '<option value="' + esc(c.name) + '">' + esc(c.title) + " — " + esc(c.desc) + (c.needs ? " (needs " + esc(c.needs) + ")" : "") + "</option>";
          }).join("") + '<option value="__link">Custom app from a Git link…</option></select>' +
          '<div id="iaLink" style="display:none"><label>Git link</label><input id="iaUrl" placeholder="https://github.com/owner/app"><label>Branch (optional)</label><input id="iaBranch" placeholder="version-' + esc(b.frappe_version.split(".")[0]) + ' or main"></div>' +
          '<div class="foot"><button class="btn" data-close>Cancel</button><button class="btn primary" id="go" disabled>Install</button></div>');
        var upd = function () {
          var v = $("iaPick").value; $("iaLink").style.display = v === "__link" ? "block" : "none";
          $("go").disabled = !v || (v === "__link" && !$("iaUrl").value.trim());
        };
        $("iaPick").addEventListener("change", upd); $("iaUrl").addEventListener("input", upd);
        $("go").addEventListener("click", function () {
          var v = $("iaPick").value, body = { action: "install_app", bench: b.path, site: site };
          if (v === "__link") { body.app = $("iaUrl").value.trim(); body.branch = $("iaBranch").value.trim(); } else body.app = v;
          run(body);
        });
      });
    }
  });
  $("main").addEventListener("input", function (e) {
    if (e.target.id === "tblFilter") { dbSel.filter = e.target.value; refreshRows(); }
  });
  $("main").addEventListener("change", function (e) {
    if (e.target.id === "dbSite") { dbSel.site = e.target.value; dbSel.table = ""; columns = null; renderMain(true); }
    if (e.target.id === "dbModule") { dbSel.module = e.target.value; refreshRows(); }
  });
  function refreshRows() {   // redraw the list without losing the filter box's focus
    var f = document.activeElement && document.activeElement.id, pos = f === "tblFilter" ? $("tblFilter").selectionStart : null;
    renderDb(bench(), true);
    if (f === "tblFilter") { $("tblFilter").focus(); $("tblFilter").setSelectionRange(pos, pos); }
  }
  function pickTable(t) {
    var b = bench(); dbSel.table = t;
    api("/api/columns?bench=" + encodeURIComponent(b.path) + "&site=" + encodeURIComponent(dbSel.site) + "&table=" + encodeURIComponent(t))
      .then(function (d) { columns = d; renderMain.pending = false; writeHash(); renderDb(b, true); })
      .catch(function (e) { renderMain.pending = false; toast(e.message, true); });
  }

  poll();
})();
