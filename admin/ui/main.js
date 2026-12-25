// Window of Renatus Admin: shows the state pushed by the Rust side ("state" event)
// and calls its commands. All the work happens in Rust (renatus-admin-core).
const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;

const $ = (id) => document.getElementById(id);
const CLASSES = {
  WARRIOR: "Guerrier", PALADIN: "Paladin", HUNTER: "Chasseur", ROGUE: "Voleur", PRIEST: "Prêtre",
  DEATHKNIGHT: "Chevalier de la mort", SHAMAN: "Chaman", MAGE: "Mage", WARLOCK: "Démoniste",
  MONK: "Moine", DRUID: "Druide", DEMONHUNTER: "Chasseur de démons", EVOKER: "Évocateur",
};
let state = null;
let settingsShown = false;
let defaultPrompt = "";
// Ticked facts when the request was last shown: the shown (maybe edited) request is
// sent by « Rédiger » only while they are still the ticked ones.
let previewKeys = null;

function when(t) {
  if (!t) return "—";
  return new Date(t * 1000).toLocaleString("fr-FR", { day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" });
}

function render(s) {
  state = s;
  const st = s.status;
  const busy = !!s.busy;
  $("busy").textContent = busy ? `${s.busy}…` : "";
  for (const id of ["deaths", "refresh-rival", "prepare-gazette", "write-gazette", "install-admin", "check-admin", "app-update", "propose-gazette", "discard-gazette"]) $(id).disabled = busy;

  // Home
  $("app-version").textContent = s.appVersion;
  $("app-update").textContent = s.appUpdate ? `Installer la ${s.appUpdate}` : "Vérifier les mises à jour";
  $("app-hint").textContent = s.appUpdate
    ? `Nouvelle version ${s.appUpdate} disponible : l'application redémarrera.`
    : "Elle se met aussi à jour toute seule à chaque démarrage.";
  $("renatus-version").textContent = st?.renatusVersion ?? "absent";
  $("admin-version").textContent = st?.adminVersion ?? "absent";
  const avail = s.adminAvailable;
  const upToDate = st?.adminVersion && st.adminVersion === avail;
  $("install-admin").textContent = st?.adminVersion ? "Mettre à jour Renatus_Admin" : "Installer Renatus_Admin";
  $("install-admin").hidden = !!upToDate;
  $("admin-hint").textContent = avail ? `Dernière version publiée : ${avail}` : "";
  $("events").textContent = st && !st.error
    ? `${st.events} (${st.shared} partagés${st.archived ? `, dont ${st.archived} seulement dans l'archive de l'application` : ""})`
    : "—";
  $("authors").textContent = st && !st.error ? st.authors : "—";
  $("saved-at").textContent = when(st?.savedAt);
  $("combat-logs").textContent = st ? st.combatLogs : "—";
  $("sv-error").hidden = !st?.error;
  $("sv-error").textContent = st?.error ?? "";
  $("pending").textContent = st?.pending ?? 0;
  renderPending(st?.pendingItems ?? [], busy);
  renderMonitor(st);
  const log = $("log");
  log.textContent = s.log.map((l) => `${when(l.at)}  ${l.text}`).join("\n");
  log.scrollTop = log.scrollHeight;

  // Rival
  if (document.activeElement !== $("rival")) $("rival").value = s.config.rival ?? "";
  $("configured-rival").textContent = st?.configuredRival ?? "aucun";
  const body = $("roster").querySelector("tbody");
  body.textContent = "";
  const r = s.roster;
  $("roster-empty").hidden = !!r;
  $("roster").hidden = !r;
  if (r) {
    $("roster-title").textContent = `${r.name} · ${r.faction ?? ""} · ${r.count} membre(s) · relevé ${when(r.fetchedAt)}`;
    const members = [...r.members].sort((a, b) => b.level - a.level || a.name.localeCompare(b.name));
    for (const m of members) {
      const tr = document.createElement("tr");
      if (m.known) tr.className = "known";
      for (const v of [m.name, m.level, CLASSES[m.class] ?? m.class, m.race, m.rank === 0 ? "Chef" : m.rank, m.known ? "avis de recherche" : ""]) {
        const td = document.createElement("td");
        td.textContent = v;
        tr.appendChild(td);
      }
      body.appendChild(tr);
    }
  }

  // Gazette
  renderSpecials(s);
  renderSelection(s.selection, busy);
  renderDraft(s.draft, busy);
  $("articles-dir").textContent = s.config.articlesDir ?? "non choisi";
  $("open-articles").disabled = !s.config.articlesDir;

  defaultPrompt = s.defaultPrompt;
  $("prompt-state").textContent = s.config.gazettePrompt ? "(personnalisé)" : "(par défaut)";

  // Settings (filled once, so typing is never overwritten)
  $("wow").textContent = s.config.wowPath ?? "introuvable : clique sur « Changer »";
  $("version").textContent = s.appVersion;
  if (!settingsShown) {
    settingsShown = true;
    const sel = $("account");
    sel.length = 1;
    for (const a of s.accounts) sel.add(new Option(a, a));
    sel.value = s.config.account ?? "";
    $("llm-command").value = JSON.stringify(s.config.llmCommand);
    $("llm-timeout").value = s.config.llmTimeoutSecs;
    $("gazette-template").value = s.config.gazetteTemplate || "auto";
    $("max-articles").value = s.config.maxArticles;
    $("gazette-prompt").value = s.config.gazettePrompt || s.defaultPrompt;
    $("auto").checked = s.config.auto;
    $("auto-gazette").checked = s.config.autoGazette;
    $("test-channel").checked = s.config.testChannel;
    $("discord-auto").checked = s.config.discordAuto;
  }
  // Re-draw the issues only when Discord changed (a form being typed in stays intact).
  const discordNow = JSON.stringify([s.discordSet, s.discordPosted ?? {}]);
  const discordChanged = discordNow !== JSON.stringify([discordSet, discordPosted]);
  discordSet = s.discordSet;
  discordPosted = s.discordPosted ?? {};
  $("discord-state").textContent = s.discordSet ? "(réglé)" : "(aucun)";
  $("discord-clear").disabled = !s.discordSet;
  if (published && discordChanged && !editing) renderArchive();
}

// Suivi: members, sync health, recent events (read-only, built in Rust: monitor.rs).
function ago(t) {
  if (!t) return "—";
  const s = Math.max(0, Date.now() / 1000 - t);
  if (s < 90) return "à l'instant";
  if (s < 3600) return `il y a ${Math.round(s / 60)} min`;
  if (s < 86400 * 2) return `il y a ${Math.round(s / 3600)} h`;
  return `il y a ${Math.round(s / 86400)} j`;
}

function duration(d) {
  if (d == null) return "—";
  if (d < 90) return `${d} s`;
  if (d < 5400) return `${Math.round(d / 60)} min`;
  return `${Math.round(d / 3600)} h`;
}

function cell(tr, text, cls) {
  const td = document.createElement("td");
  td.textContent = text ?? "";
  if (cls) td.className = cls;
  tr.appendChild(td);
  return td;
}

function badge(td, text, cls = "") {
  const b = document.createElement("span");
  b.className = `badge ${cls}`;
  b.textContent = text;
  td.appendChild(b);
}

function fillSelect(sel, values, label) {
  const keep = sel.value;
  sel.length = 1;
  for (const v of values) sel.add(new Option(label ? label(v) : v, v));
  sel.value = values.includes(keep) ? keep : "";
}

// Period of the Suivi counters and feed (a key of monitor.periods); null = the default:
// since the last issue when there is one, else today.
let monPeriod = null;

function renderPeriod(m) {
  const sel = $("mon-period");
  const periods = m?.periods ?? [];
  const keys = periods.map((p) => p.key);
  if (!keys.includes(monPeriod)) monPeriod = keys.includes("issue") ? "issue" : keys.includes("today") ? "today" : keys[0] ?? null;
  // Rebuilt only when the periods change, so that an open list is not closed.
  const sig = periods.map((p) => `${p.key}:${p.label}`).join("|");
  if (sel.dataset.sig !== sig) {
    sel.dataset.sig = sig;
    sel.textContent = "";
    for (const p of periods) sel.add(new Option(p.label, p.key));
  }
  sel.value = monPeriod ?? "";
  const i = keys.indexOf(monPeriod);
  const p = periods[i];
  $("mon-period-count").textContent = p ? p.count : "—";
  const active = m ? m.members.filter((x) => x.counts?.[i] > 0).length : 0;
  $("mon-period-hint").textContent = p
    ? (p.since ? `depuis le ${when(p.since)}` : "tout le journal") + ` · ${active} membre(s) actif(s)`
    : "";
  return { i, p };
}

function renderMonitor(st) {
  const m = st && !st.error ? st.monitor : null;
  const h = m?.health;
  const { i: pi, p: period } = renderPeriod(m);
  const others = m ? m.members.filter((x) => x.equipped && !x.mine).length : 0;
  $("mon-equipped").textContent = m ? h.equipped : "—";
  $("mon-equipped-hint").textContent = m
    ? `dont ${others} autre(s) que toi` + (h.rosterSize ? ` · ${h.rosterSize} membre(s) dans la guilde` : "")
    : "";
  $("mon-last-rx").textContent = m ? ago(h.lastReceived) : "—";
  $("mon-delay").textContent = m ? duration(h.medianDelay) : "—";
  $("mon-direct").textContent = m ? `${h.direct} / ${h.relayed}` : "—";
  $("mon-missing").textContent = m ? `${h.missing} · ${h.rejected}` : "—";
  $("mon-missing").className = m && (h.missing || h.rejected) ? "error" : "";
  $("mon-saved-at").textContent = st?.savedAt ? `${when(st.savedAt)} (${ago(st.savedAt)})` : "—";
  $("mon-roster-at").textContent = m?.health.rosterAt ? when(h.rosterAt) : "pas encore";

  const ul = $("mon-alerts");
  ul.textContent = "";
  const alerts = m ? m.alerts : [];
  if (m && !alerts.some((a) => a.level === "warn")) alerts.unshift({ level: "ok", text: "Aucun problème détecté." });
  for (const a of alerts) {
    const li = document.createElement("li");
    li.className = a.level;
    li.textContent = a.text;
    ul.appendChild(li);
  }
  $("mon-alerts-box").hidden = !m;

  // Members
  const filter = $("mon-members-filter").value;
  const body = $("mon-members").querySelector("tbody");
  body.textContent = "";
  for (const x of m?.members ?? []) {
    if (filter === "equipped" && !x.equipped) continue;
    if (filter === "missing" && x.equipped) continue;
    if (filter === "active" && !(x.counts?.[pi] > 0)) continue;
    if (filter === "quiet" && (!x.equipped || x.counts?.[pi] > 0)) continue;
    const tr = document.createElement("tr");
    tr.className = (x.equipped ? "" : "absent") + (x.mine ? " mine" : "");
    const name = cell(tr, x.name);
    if (x.isNew) badge(name, "nouveau");
    if (x.equipped && !x.inRoster && m.health.rosterAt) badge(name, "hors guilde ?", "warn");
    cell(tr, CLASSES[x.class] ?? x.class ?? "");
    cell(tr, x.level ?? "");
    cell(tr, x.rank == null ? "" : x.rank === 0 ? "Chef" : x.rank);
    const addon = cell(tr, x.equipped ? (x.version ?? "oui") : "non");
    if (x.equipped && x.version && st.renatusVersion && x.version !== st.renatusVersion) badge(addon, "ancienne ?", "warn");
    const ai = cell(tr, { yes: "oui", no: "non" }[x.aiConsent] ?? (x.equipped ? "—" : ""));
    if (x.aiConsent === "never") badge(ai, "jamais annoncé", "warn");
    else if (x.equipped && !x.aiConsent) ai.title = "inconnu : aucun événement reçu de ce personnage";
    cell(tr, x.firstSeen ? when(x.firstSeen) : "—");
    const last = cell(tr, x.lastActivity ? ago(x.lastActivity) : "—");
    if (x.lastKind) last.title = `dernier événement : ${x.lastKind}`;
    const n = cell(tr, x.equipped ? (x.counts?.[pi] ?? x.shared) : "");
    if (x.equipped && period?.key !== "all") n.title = `${x.shared} depuis le début`;
    if (x.missingCount) badge(n, `${x.missingCount} manquant(s)`, "warn");
    body.appendChild(tr);
  }

  // Activity
  const act = $("mon-activity");
  act.textContent = "";
  const max = Math.max(1, ...(m?.activity ?? []).map((d) => d.count));
  for (const d of m?.activity ?? []) {
    const b = document.createElement("div");
    b.className = "bar-day" + (d.count ? "" : " zero");
    b.style.height = `${Math.max(2, (d.count / max) * 100)}%`;
    b.title = `${d.day.split("-").reverse().join("/")} : ${d.count} événement(s)`;
    act.appendChild(b);
  }

  $("mon-count-head").textContent = period && period.key !== "all" ? "Événements (période)" : "Événements";

  // Feed: the events of the period only.
  const feed = (m?.feed ?? []).filter((f) => !period || f.t >= period.since);
  fillSelect($("mon-feed-who"), [...new Set(feed.map((f) => f.name))].sort());
  const kinds = new Map(feed.map((f) => [f.kind, f.label]));
  fillSelect($("mon-feed-kind"), [...kinds.keys()].sort((a, b) => kinds.get(a).localeCompare(kinds.get(b))), (k) => kinds.get(k));
  const who = $("mon-feed-who").value;
  const kind = $("mon-feed-kind").value;
  const fb = $("mon-feed").querySelector("tbody");
  fb.textContent = "";
  const rows = feed.filter((f) => !(who && f.name !== who) && !(kind && f.kind !== kind));
  const cut = period && period.count > feed.length ? ` (les ${feed.length} plus récents sur ${period.count})` : "";
  $("mon-feed-title").textContent = m
    ? `Derniers événements · ${rows.length}${rows.length < feed.length ? ` sur ${feed.length}` : ""}${cut}`
    : "Derniers événements";
  for (const f of rows) {
    const tr = document.createElement("tr");
    cell(tr, when(f.t));
    cell(tr, f.name);
    const what = cell(tr, f.label);
    if (!f.shared) badge(what, "privé");
    cell(tr, f.detail);
    cell(tr, f.by ? `${f.direct ? "de" : "relayé par"} ${f.by}${f.delay != null ? ` · ${duration(f.delay)}` : ""}` : "ici", "muted");
    fb.appendChild(tr);
  }
}

$("mon-period").addEventListener("change", () => {
  monPeriod = $("mon-period").value;
  if (state) renderMonitor(state.status);
});
for (const id of ["mon-members-filter", "mon-feed-who", "mon-feed-kind"]) {
  $(id).addEventListener("change", () => state && renderMonitor(state.status));
}

const TEMPLATES = {
  classique: "Classique", grande_une: "Grande une", trois_colonnes: "Trois colonnes", portrait: "Portrait",
};

// Facts offered for the next issue. The ticks live here (render runs at every state
// push); the list is rebuilt only for a new selection.
let selectionKey = null;
let selection = null;
const ticked = new Set();

function day(t) {
  return new Date(t * 1000).toLocaleDateString("fr-FR", { day: "2-digit", month: "2-digit" });
}

// Status of a fact: new since the previous issue, left untold, partly or fully told.
const STATUS_ORDER = { new: 0, left: 1, partly: 2, told: 3 };
function statusOf(c) {
  if (c.used) return "told";
  if (c.partly) return "partly";
  return c.recent ? "new" : "left";
}
function statusLabel(c) {
  return { new: "nouveau", left: "non raconté", partly: "en partie déjà paru" }[statusOf(c)] ?? c.used;
}
// The fact without its leading date (shown in its own column).
function factText(c) {
  const i = c.text.indexOf(" — ");
  return i < 0 ? c.text : c.text.slice(i + 3);
}

let factSort = { key: "when", dir: -1 };

function shownFacts() {
  const q = $("facts-search").value.trim().toLowerCase();
  const status = $("facts-status").value;
  const cat = $("facts-cat").value;
  const who = $("facts-who").value;
  const keep = (c) => {
    const st = statusOf(c);
    if (status === "todo" && st === "told") return false;
    if (status === "new" && st !== "new") return false;
    if (status === "left" && st !== "left") return false;
    if (status === "told" && st !== "told" && st !== "partly") return false;
    if (cat && c.cat !== cat) return false;
    if (who && !c.who.includes(who)) return false;
    return !q || c.text.toLowerCase().includes(q);
  };
  const val = {
    when: (c) => c.when,
    cat: (c) => c.cat,
    who: (c) => c.who.join(", "),
    text: (c) => factText(c).toLowerCase(),
    status: (c) => STATUS_ORDER[statusOf(c)],
  }[factSort.key];
  return selection.candidates.filter(keep).sort((x, y) => {
    const a = val(x), b = val(y);
    const d = a < b ? -1 : a > b ? 1 : 0;
    return d * factSort.dir || y.when - x.when;
  });
}

function factRow(c) {
  const row = document.createElement("tr");
  const st = statusOf(c);
  if (st === "told") row.className = "told";
  const box = document.createElement("input");
  box.type = "checkbox";
  box.checked = ticked.has(c.key);
  box.addEventListener("change", () => {
    if (box.checked) ticked.add(c.key); else ticked.delete(c.key);
    countFacts();
  });
  const cell = (cls, text) => {
    const td = document.createElement("td");
    td.className = cls;
    td.textContent = text;
    row.appendChild(td);
    return td;
  };
  cell("tick", "").appendChild(box);
  cell("date", when(c.when));
  cell("cat", c.cat);
  cell("who", c.who.join(", "));
  cell("text", factText(c));
  cell("status" + (st === "told" || st === "partly" ? " used" : ""), statusLabel(c));
  return row;
}

function countFacts() {
  const shown = shownFacts();
  const n = ticked.size;
  $("facts-count").textContent = `${n} fait(s) coché(s) · ${shown.length} affiché(s) sur ${selection.candidates.length}`;
  const on = shown.filter((c) => ticked.has(c.key)).length;
  $("facts-shown").checked = shown.length > 0 && on === shown.length;
  $("facts-shown").indeterminate = on > 0 && on < shown.length;
  $("preview").disabled = n === 0;
  previewHint();
}

const countsAsTold = () => !!selection?.special && $("special-told").checked;
const tickedKeys = () => [...ticked].sort().join(",") + (countsAsTold() ? "|told" : "");

// The request shown under the facts is the one sent, unless the ticks changed since.
function previewHint() {
  const hint = $("preview-hint");
  if (previewKeys === null) return;
  const fresh = previewKeys === tickedKeys();
  hint.textContent = fresh
    ? "Modifiable : c'est ce texte qui part à l'IA avec « Rédiger »."
    : "Les faits cochés (ou la case du hors-série) ont changé : cette demande ne partira pas. « Voir la demande » pour la refaire.";
  hint.className = fresh ? "hint" : "hint error";
}

function shownRequest() {
  return previewKeys !== null && previewKeys === tickedKeys() ? $("preview-prompt").value : null;
}

function fillOptions(id, all, values) {
  const sel = $(id);
  const prev = sel.value;
  sel.textContent = "";
  for (const [v, label] of [["", all], ...values.map((v) => [v, v])]) {
    const o = document.createElement("option");
    o.value = v;
    o.textContent = label;
    sel.appendChild(o);
  }
  sel.value = values.includes(prev) ? prev : "";
}

function fillFacts() {
  const body = $("facts-rows");
  body.textContent = "";
  const shown = shownFacts();
  for (const c of shown) body.appendChild(factRow(c));
  if (shown.length === 0) {
    const tr = document.createElement("tr");
    tr.className = "empty";
    const td = document.createElement("td");
    td.colSpan = 6;
    td.textContent = "Aucun fait.";
    tr.appendChild(td);
    body.appendChild(tr);
  }
  for (const th of document.querySelectorAll(".facts-table th[data-sort]")) {
    th.classList.toggle("asc", th.dataset.sort === factSort.key && factSort.dir > 0);
    th.classList.toggle("desc", th.dataset.sort === factSort.key && factSort.dir < 0);
  }
  const recent = selection.candidates.filter((c) => c.recent).length;
  const sp = selection.special;
  $("facts-default").textContent = sp ? "Par défaut" : selection.afterIssue ? "Depuis le dernier numéro" : "Par défaut (30 jours)";
  $("facts-since-issue").hidden = !sp || !selection.lastIssue;
  $("special-told-box").hidden = !sp;
  // A previous issue still waiting in game is the last one: said, or "since the last
  // issue" would seem to ignore the one published.
  const last = selection.issuePending
    ? `Depuis le dernier numéro, en attente de validation en jeu (écrit le ${day(selection.since)} ; l'ignorer dans Gazette > Rédaction pour repartir du précédent)`
    : `Depuis le dernier numéro (écrit le ${day(selection.since)})`;
  $("selection-title").textContent = sp
    ? `Hors-série « ${sp.title} » : ${selection.candidates.length} fait(s) du ${day(selection.since)} au ${day(selection.until)}`
    : selection.afterIssue
    ? `${last} : ${recent} fait(s) nouveau(x), plus ${selection.candidates.length - recent} des 30 derniers jours`
    : `30 derniers jours (aucun numéro paru, ou remise à zéro) : ${recent} fait(s)`;
  countFacts();
}

function renderSelection(sel, busy) {
  if (selectionStale) sel = null;
  $("selection").hidden = !sel;
  $("prepare-gazette").textContent = sel ? "Actualiser la liste" : "Choisir les faits";
  if (!sel) { selectionKey = null; return; }
  if (sel.edition !== selectionKey) {
    selectionKey = sel.edition;
    selection = sel;
    ticked.clear();
    for (const c of sel.candidates) if (c.checked) ticked.add(c.key);
    const uniq = (l) => [...new Set(l)].sort((a, b) => a.localeCompare(b, "fr"));
    fillOptions("facts-cat", "Toutes catégories", uniq(sel.candidates.map((c) => c.cat)));
    fillOptions("facts-who", "Tous les membres", uniq(sel.candidates.flatMap((c) => c.who)));
    $("preview-summary").textContent = "";
    $("preview-box").hidden = true;
    previewKeys = null;
    fillFacts();
  }
  $("write-gazette").disabled = busy;
}

// Ticks the facts shown (filters applied) on or off; "default" resets every tick.
function tickShown(on) {
  for (const c of shownFacts()) if (on) ticked.add(c.key); else ticked.delete(c.key);
  fillFacts();
}

// Special issues ("hors-série"): a theme fills the title, the brief and the period, all
// editable; the holidays coming up are recalled as chips that pick their theme.
const SPECIAL_GROUPS = [
  ["Fêtes", (t) => t.kind === "theme" && t.key !== "libre"],
  ["Rétrospectives", (t) => t.kind === "retro"],
  ["Autres", (t) => t.kind === "portrait" || t.kind === "event" || t.key === "libre"],
];
let specials = [];
let specialFilled = null;
let selectionStale = false;

const isSpecial = () => document.querySelector('input[name="issue-kind"]:checked').value === "special";
const theme = () => specials.find((t) => t.key === $("special-theme").value);

// Unix seconds <-> the value of an <input type="datetime-local"> (local time).
function toLocalInput(t) {
  const d = new Date(t * 1000);
  const p = (n) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}`;
}
const fromLocalInput = (v) => (v ? new Date(v).getTime() / 1000 : NaN);

function renderSpecials(s) {
  specials = s.specials ?? [];
  const sel = $("special-theme");
  if (sel.options.length === 0) {
    for (const [label, keep] of SPECIAL_GROUPS) {
      const g = document.createElement("optgroup");
      g.label = label;
      for (const t of specials.filter(keep)) g.appendChild(new Option(t.title.replace("{member}", "un membre (portrait)"), t.key));
      sel.appendChild(g);
    }
  }
  // Members who agreed to appear in the AI gazette, for a portrait.
  const members = (s.status?.monitor?.members ?? [])
    .filter((m) => m.aiConsent === "yes").map((m) => m.name)
    .sort((a, b) => a.localeCompare(b, "fr"));
  const ms = $("special-member");
  const keep = ms.value;
  ms.length = 0;
  for (const n of members) ms.add(new Option(n, n));
  if (members.includes(keep)) ms.value = keep;
  if (!specialFilled) fillSpecial();

  const box = $("special-reminders");
  box.textContent = "";
  for (const t of specials.filter((t) => t.days != null)) {
    const b = document.createElement("button");
    b.className = "small reminder";
    b.textContent = t.days > 1 ? `${t.title} dans ${t.days} j`
      : t.days === 1 ? `${t.title} demain`
      : t.days === 0 ? `${t.title} aujourd'hui` : `${t.title} (hier)`;
    b.title = "Préparer ce hors-série";
    b.addEventListener("click", () => {
      document.querySelector('input[name="issue-kind"][value="special"]').checked = true;
      $("special-theme").value = t.key;
      fillSpecial();
      showIssueKind();
      dropSelection();
    });
    box.appendChild(b);
  }
}

// The facts listed no longer match the form: they are hidden until listed again, or
// « Rédiger » would write the issue prepared before.
function dropSelection() {
  selectionStale = true;
  renderSelection(state?.selection, !!state?.busy);
}

// The theme's title, brief and period, the portrait's member filled in.
function fillSpecial() {
  const t = theme();
  if (!t) return;
  const portrait = t.kind === "portrait";
  $("special-member-box").hidden = !portrait;
  const member = portrait ? $("special-member").value : "";
  const fill = (text) => text.replaceAll("{member}", member || "…");
  $("special-title").value = fill(t.title);
  $("special-brief").value = fill(t.brief);
  $("special-since").value = toLocalInput(t.since);
  $("special-until").value = toLocalInput(Date.now() / 1000);
  specialFilled = t.key;
}

function showIssueKind() {
  $("special-form").hidden = !isSpecial();
}

// The facts just listed replace the ones shown; after an error, nothing changes.
function showPrepared(s) {
  if (!s) return;
  selectionStale = false;
  selectionKey = null;
  renderSelection(s.selection, !!s.busy);
}

async function prepareIssue() {
  if (!isSpecial()) return showPrepared(await call("prepare_gazette"));
  const t = theme();
  const since = fromLocalInput($("special-since").value);
  const until = fromLocalInput($("special-until").value);
  if (!t || Number.isNaN(since) || Number.isNaN(until)) return report("Période du hors-série incomplète.");
  showPrepared(await call("prepare_special", {
    theme: {
      kind: t.kind,
      title: $("special-title").value,
      brief: $("special-brief").value,
      member: t.kind === "portrait" ? $("special-member").value || null : null,
    },
    since,
    until,
  }));
}

// Gazette draft: what came back, what the checks rejected, the articles as written.
function renderDraft(d, busy) {
  $("draft").hidden = !d;
  if (!d) return;
  const articles = d.items.filter((i) => i.kind === "ARTICLE");
  const layout = d.items.find((i) => i.kind === "EDITION");
  const template = layout ? TEMPLATES[layout.p.template] ?? layout.p.template : "aucune";
  const cards = d.items.filter((i) => i.kind === "CARD_SET").flatMap((i) => i.p.cards);
  $("draft-title").textContent = (layout?.p.special ? `Hors-série « ${layout.p.special} » · ` : "") +
    `Brouillon · rédigé le ${when(d.at)} · ${articles.length} article(s) · maquette : ${template} · ${cards.length} carte(s)`;
  renderCards(cards);
  $("draft-notes").textContent = d.notes.join("\n");
  const list = $("draft-articles");
  list.textContent = "";
  for (const a of articles) {
    const p = a.p;
    const div = document.createElement("div");
    div.className = "article";
    const meta = document.createElement("div");
    meta.className = "meta";
    meta.textContent = [`#${p.order}`, p.format, p.style, p.portrait && `portrait : ${p.portrait}`]
      .filter(Boolean).join(" · ");
    const h = document.createElement("h3");
    h.textContent = p.title;
    div.append(meta, h);
    if (p.quote) {
      const q = document.createElement("blockquote");
      q.textContent = `« ${p.quote} »`;
      div.appendChild(q);
    }
    const body = document.createElement("div");
    body.className = "body";
    body.textContent = p.body;
    div.appendChild(body);
    list.appendChild(div);
  }
  $("draft-answer").textContent = d.answer ?? "(aucune réponse)";
  $("propose-gazette").disabled = busy || d.items.length === 0;
}

// Album cards published with the issue: number, rarity, name, text.
const RARITY = { common: "Commune", uncommon: "Peu commune", rare: "Rare", epic: "Épique", legendary: "Légendaire" };
const SERIES = {
  members: "Membres", founders: "Fondateurs", expeditions: "Exploits", une: "À la une",
  faits: "Faits divers", sworn: "Avis de recherche", legends: "Légendes", butin: "Butin", peche: "Pêche", artisanat: "Artisanat",
  mobs: "Bestiaire de la guilde", terreurs: "Terreurs",
  // base set (Renatus/Core/Cards.lua)
  est: "Royaumes de l'Est", kalimdor: "Kalimdor", donjons: "Donjons et raids", personnages: "Personnages",
  heros: "Classes et races", bestiaire: "Bestiaire", tresors: "Trésors et curiosités",
};
function cardMeta(c) {
  return [c.no !== undefined && `N° ${String(c.no).padStart(3, "0")}`, RARITY[c.r] ?? c.r, SERIES[c.s] ?? c.s,
    c.fo !== undefined && `force ${c.fo} · endurance ${c.en}`,
    c.npc && `modèle 3D (créature ${c.npc})`, c.itm && `icône de l'objet ${c.itm}`].filter(Boolean).join(" · ");
}
// onRemove(card): adds a "Retirer" button on each card (pending sets).
function renderCards(cards, box = $("draft-cards"), onRemove = null) {
  box.textContent = "";
  if (cards.length === 0) return;
  const h = document.createElement("div");
  h.className = "label";
  h.textContent = `Cartes de l'album (${cards.length})`;
  box.appendChild(h);
  for (const c of cards) {
    const div = document.createElement("div");
    div.className = `album-card ${c.r ?? ""}`;
    const meta = document.createElement("div");
    meta.className = "meta";
    const name = document.createElement("strong");
    const text = document.createElement("div");
    if (c.del) {
      meta.textContent = "Retrait du catalogue (ceux qui l'ont la gardent)";
      name.textContent = c.id;
    } else {
      meta.textContent = cardMeta(c);
      name.textContent = c.n;
      text.textContent = c.f;
    }
    if (onRemove) {
      const x = document.createElement("button");
      x.className = "small remove";
      x.textContent = "Retirer";
      x.disabled = !!state?.busy;
      x.addEventListener("click", () => onRemove(c));
      div.appendChild(x);
    }
    div.append(meta, name, text);
    box.appendChild(div);
  }
}

// Items waiting in Press.lua: what each one is, its text, and a way to take it out.
const KINDS = {
  ARTICLE: "Article", EDITION: "Mise en page", CARD_SET: "Cartes de l'album", DEATH_CAUSE: "Mort",
  PVP_CLASH: "Combat JcJ", GUILD_CONFIG: "Réglage de guilde", RIVAL_ROSTER: "Effectif rival",
};
function pendingLabel(i) {
  const p = i.p ?? {};
  switch (i.kind) {
    case "ARTICLE":
      if (p.replaces) return `${p.retract ? "Retrait" : "Correction"} : ${p.title ?? p.replaces}`;
      return `${p.title ?? "(sans titre)"}${p.ia ? " · IA" : ""}`;
    case "EDITION": return `${TEMPLATES[p.template] ?? p.template ?? "libre"} · ${(p.titles ?? []).filter(Boolean).join(", ") || "gazette"}`;
    case "CARD_SET":
      if (String(p.set ?? "").startsWith("fix:")) {
        const c = (p.cards ?? [])[0] ?? {};
        return c.del ? `Retrait de la carte ${c.id}` : `Correction : ${c.n ?? c.id}`;
      }
      return `${(p.cards ?? []).length} carte(s)`;
    case "DEATH_CAUSE": return `${p.victim ?? "?"} : ${p.cause ?? "?"}`;
    case "PVP_CLASH": return `${p.member ?? "?"} ${p.result === "win" ? "a vaincu" : "a été vaincu par"} ${p.name ?? "?"}`;
    case "GUILD_CONFIG": {
      const b = p.boosters;
      if (!b) return `guilde rivale : ${p.rival || "aucune"}`;
      const extra = b.src
        ? `${Object.values(b.src).filter((s) => s && s.n > 0 && s.cap > 0).length} source(s)`
        : `+${b.bonus} bonus`;
      const shiny = b.shiny === undefined ? "" : b.shiny > 0 ? `, brillantes 1/${b.shiny}` : ", sans brillantes";
      return `guilde rivale : ${p.rival || "aucune"} ; boosters ${b.day}/jour, ${extra}, ${b.cap} max${shiny}`;
    }
    default: return i.note ?? i.id;
  }
}

function confirmRemove(what, args) {
  if (window.confirm(`Retirer ${what} de Press.lua ? Il ne sera pas proposé en jeu.`)) {
    call("remove_pending", { items: [], cards: [], ...args });
  }
}

function renderPending(items, busy) {
  $("pending-box").hidden = items.length === 0;
  $("pending-title").textContent = `En attente en jeu (${items.length})`;
  const list = $("pending-list");
  list.textContent = "";
  for (const i of items) {
    const div = document.createElement("div");
    div.className = "pending-item";
    const head = document.createElement("div");
    head.className = "head";
    const what = document.createElement("span");
    what.className = "what";
    const kind = document.createElement("span");
    kind.className = "kind";
    kind.textContent = KINDS[i.kind] ?? i.kind;
    what.append(kind, pendingLabel(i));
    const x = document.createElement("button");
    x.className = "small";
    x.textContent = "Retirer";
    x.disabled = busy;
    x.addEventListener("click", () => confirmRemove(`« ${pendingLabel(i)} »`, { items: [i.id] }));
    head.append(what, x);
    div.appendChild(head);
    if (i.kind === "ARTICLE") {
      const d = document.createElement("details");
      const sum = document.createElement("summary");
      sum.textContent = [i.p.format, i.p.style].filter(Boolean).join(" · ") || "Lire";
      const body = document.createElement("div");
      body.className = "body";
      body.textContent = (i.p.quote ? `« ${i.p.quote} »\n\n` : "") + (i.p.body ?? "");
      d.append(sum, body);
      div.appendChild(d);
    } else if (i.kind === "CARD_SET") {
      const box = document.createElement("div");
      box.className = "pending-cards";
      renderCards(i.p.cards ?? [], box, (c) => confirmRemove(`la carte « ${c.n} »`, { cards: [c.id] }));
      div.appendChild(box);
    }
    list.appendChild(div);
  }
}

// Éditeur: the published catalogue and issues, as members see them; a correction or a
// withdrawal goes to Press.lua like any publication (core/src/revise.rs).
let published = null;
// The card or article being edited: { key: "card:<id>" | "article:<id>", values, error }.
let editing = null;
const openIssues = new Set();
let issuesSeen = false;

function dayFr(t) {
  return new Date(t * 1000).toLocaleDateString("fr-FR");
}

async function loadPublished() {
  $("editor-status").textContent = "Lecture du journal…";
  try {
    published = await invoke("published");
    $("editor-status").textContent = `Relu à ${new Date().toLocaleTimeString("fr-FR", { hour: "2-digit", minute: "2-digit" })}. Ce que tu publies en jeu apparaît ici après un /reload.`;
  } catch (e) {
    published = null;
    $("editor-status").textContent = String(e);
  }
  renderEditor();
}

function renderEditor() {
  renderCatalogue();
  renderArchive();
}

// feminine: "corrigée"/"retirée" (a card) or "corrigé"/"retiré" (an article).
function flagLine(x, feminine) {
  const e = feminine ? "e" : "";
  const flags = [
    x.withdrawn && `retiré${e}`,
    x.revised && `corrigé${e} le ${dayFr(x.revised)}`,
    x.pending && "correction en attente en jeu",
  ].filter(Boolean);
  const div = document.createElement("div");
  div.className = "flags";
  div.textContent = flags.join(" · ");
  return div;
}

function button(label, onClick, cls = "small") {
  const b = document.createElement("button");
  b.className = cls;
  b.textContent = label;
  b.addEventListener("click", onClick);
  return b;
}

// Sends a correction; on success the editor closes and the lists are read again.
async function propose(command, args) {
  try {
    render(await invoke(command, args));
    editing = null;
    await loadPublished();
  } catch (e) {
    if (editing) {
      editing.error = String(e);
      renderEditor();
    } else {
      report(e);
      $("editor-status").textContent = String(e);
    }
  }
}

function field(label, input) {
  const l = document.createElement("label");
  l.append(label, input);
  return l;
}

// A text input bound to editing.values[key].
function bound(key, tag = "input", attrs = {}) {
  const el = document.createElement(tag);
  if (tag === "input") el.type = attrs.type ?? "text";
  for (const [k, v] of Object.entries(attrs)) if (k !== "type") el[k] = v;
  el.value = editing.values[key] ?? "";
  el.addEventListener("input", () => { editing.values[key] = el.value; });
  return el;
}

function formButtons(onSubmit) {
  const div = document.createElement("div");
  div.className = "actions";
  const err = document.createElement("p");
  err.className = "error";
  err.textContent = editing.error ?? "";
  div.append(
    button("Proposer en jeu", onSubmit, ""),
    button("Annuler", () => { editing = null; renderEditor(); }, ""),
  );
  const box = document.createElement("div");
  box.append(err, div);
  return box;
}

function cardEdit(c) {
  return {
    id: c.id, name: c.n ?? "", flavor: c.f ?? "", rarity: c.r, icon: c.ic ?? "",
    force: c.fo ?? null, endurance: c.en ?? null,
  };
}

function cardView(pc) {
  const c = pc.card;
  const div = document.createElement("div");
  div.className = `album-card ${c.r}${pc.withdrawn ? " withdrawn" : ""}`;
  const meta = document.createElement("div");
  meta.className = "meta";
  meta.textContent = `${cardMeta(c)} · ${pc.base ? "set de base" : `paru le ${dayFr(pc.t)}`}`;
  const name = document.createElement("strong");
  name.textContent = c.n;
  const text = document.createElement("div");
  text.textContent = c.f ?? "";
  const actions = document.createElement("div");
  actions.className = "actions";
  actions.appendChild(button("Modifier", () => {
    const values = cardEdit(c);
    values.force = values.force ?? "";
    values.endurance = values.endurance ?? "";
    editing = { key: `card:${c.id}`, values, error: null };
    renderEditor();
  }));
  if (pc.withdrawn) {
    actions.appendChild(button("Rétablir", () => {
      if (window.confirm(`Remettre « ${c.n} » au catalogue ?`)) propose("revise_card", { edit: cardEdit(c) });
    }));
  } else {
    actions.appendChild(button("Retirer", () => {
      if (window.confirm(`Retirer « ${c.n} » du catalogue ? Elle ne sortira plus des boosters ; ceux qui l'ont la gardent.`)) {
        propose("withdraw_card", { id: c.id });
      }
    }));
  }
  div.append(meta, name, text, flagLine(pc, true), actions);
  return div;
}

function cardForm(pc) {
  const c = pc.card;
  const div = document.createElement("div");
  div.className = `album-card ${editing.values.rarity}`;
  const meta = document.createElement("div");
  meta.className = "meta";
  meta.textContent = `${cardMeta(c)} · ${c.id}`;
  const form = document.createElement("div");
  form.className = "edit-form";
  const rarity = document.createElement("select");
  for (const [k, label] of Object.entries(RARITY)) rarity.add(new Option(label, k));
  rarity.value = editing.values.rarity;
  rarity.addEventListener("change", () => {
    editing.values.rarity = rarity.value;
    div.className = `album-card ${rarity.value}`;
  });
  const stats = document.createElement("div");
  stats.className = "inline";
  stats.append(
    field(pc.base ? "Force (vide : aucune)" : "Force (vide : règle par rareté)",
      bound("force", "input", { type: "number", min: 0, max: 12 })),
    field("Endurance", bound("endurance", "input", { type: "number", min: 0, max: 12 })),
  );
  form.append(
    field("Nom", bound("name", "input", { maxLength: 60 })),
    field("Texte", bound("flavor", "textarea", { rows: 3, maxLength: 200 })),
    field("Rareté", rarity),
    field(pc.base ? "Icône (Interface\\Icons\\…, vide : celle d'origine)" : "Icône (Interface\\Icons\\…, vide : celle de la série)",
      bound("icon")),
    stats,
    formButtons(() => {
      const v = editing.values;
      const num = (x) => (String(x).trim() === "" ? null : Number(x));
      editing.error = null;
      propose("revise_card", { edit: { ...v, force: num(v.force), endurance: num(v.endurance) } });
    }),
  );
  div.append(meta, form);
  return div;
}

function renderCatalogue() {
  const box = $("catalogue");
  box.textContent = "";
  const cards = published?.cards ?? [];
  const q = $("catalogue-search").value.trim().toLowerCase();
  const r = $("catalogue-rarity").value;
  const origin = $("catalogue-origin").value;
  const shown = cards.filter((pc) => {
    const c = pc.card;
    if (r && c.r !== r) return false;
    if (origin && pc.base !== (origin === "base")) return false;
    if (!q) return true;
    return [c.n, c.f, String(c.no ?? "")].some((v) => (v ?? "").toLowerCase().includes(q));
  });
  $("catalogue-title").textContent = cards.length
    ? `Catalogue de l'album (${shown.length} sur ${cards.length} carte(s))`
    : "Catalogue de l'album";
  if (cards.length === 0) {
    const p = document.createElement("p");
    p.className = "hint";
    p.textContent = published ? "Aucune carte publiée." : "";
    box.appendChild(p);
  }
  shown.sort((a, b) => a.base - b.base);   // guild cards first, then the base set
  for (const pc of shown) {
    box.appendChild(editing?.key === `card:${pc.card.id}` ? cardForm(pc) : cardView(pc));
  }
}

function articleEdit(a) {
  return { id: a.id, title: a.title, body: a.body, quote: a.quote ?? "", format: a.format ?? "", style: a.style ?? "" };
}

function articleView(a) {
  const div = document.createElement("div");
  div.className = `article${a.withdrawn ? " withdrawn" : ""}`;
  const meta = document.createElement("div");
  meta.className = "meta";
  meta.textContent = [a.order && `#${a.order}`, a.format, a.style, a.ia && "IA", `paru le ${dayFr(a.t)}`]
    .filter(Boolean).join(" · ");
  const h = document.createElement("h3");
  h.textContent = a.title;
  div.append(meta, h, flagLine(a, false));
  if (a.quote) {
    const q = document.createElement("blockquote");
    q.textContent = `« ${a.quote} »`;
    div.appendChild(q);
  }
  const more = document.createElement("details");
  const sum = document.createElement("summary");
  sum.textContent = "Lire";
  const body = document.createElement("div");
  body.className = "body";
  body.textContent = a.body;
  more.append(sum, body);
  const actions = document.createElement("div");
  actions.className = "actions";
  actions.appendChild(button("Modifier", () => {
    editing = { key: `article:${a.id}`, values: articleEdit(a), error: null };
    renderEditor();
  }));
  if (a.withdrawn) {
    actions.appendChild(button("Rétablir", () => {
      if (window.confirm(`Remettre « ${a.title} » dans son numéro ?`)) propose("revise_article", { edit: articleEdit(a) });
    }));
  } else {
    actions.appendChild(button("Retirer", () => {
      if (window.confirm(`Retirer « ${a.title} » de son numéro, pour toute la guilde ?`)) {
        propose("retract_article", { id: a.id });
      }
    }));
  }
  div.append(more, actions);
  return div;
}

function articleForm(a) {
  const div = document.createElement("div");
  div.className = "article";
  const form = document.createElement("div");
  form.className = "edit-form";
  const labels = document.createElement("div");
  labels.className = "inline";
  labels.append(
    field("Rubrique (vide : aucune)", bound("format", "input", { maxLength: 40 })),
    field("Style (vide : aucun)", bound("style", "input", { maxLength: 40 })),
  );
  form.append(
    field("Titre", bound("title", "input", { maxLength: 90 })),
    labels,
    field("Citation en exergue (vide : aucune)", bound("quote", "input", { maxLength: 140 })),
    field("Texte", bound("body", "textarea", { rows: 14, maxLength: 3500 })),
    formButtons(() => {
      editing.error = null;
      propose("revise_article", { edit: { ...editing.values } });
    }),
  );
  const meta = document.createElement("div");
  meta.className = "meta";
  meta.textContent = `Correction de l'article paru le ${dayFr(a.t)}${a.ia ? " (IA)" : ""}`;
  div.append(meta, form);
  return div;
}

// Discord: post an issue by hand (older ones, or with the automatic posting off), or
// replace its pages after a correction.
let discordSet = false;
let discordPosted = {};

function discordRow(issue) {
  const row = document.createElement("div");
  row.className = "buttons discord-row";
  const posted = discordPosted[issue.key];
  const info = document.createElement("span");
  info.className = "meta";
  info.textContent = !discordSet
    ? "Discord : aucun webhook (Réglages)."
    : posted
      ? `Sur Discord depuis le ${dayFr(posted)}.`
      : "Pas encore sur Discord.";
  const b = document.createElement("button");
  b.textContent = posted ? "Mettre à jour sur Discord" : "Poster sur Discord";
  b.disabled = !discordSet;
  b.addEventListener("click", async () => {
    b.disabled = true;
    info.textContent = "Envoi à Discord…";
    const s = await call("post_discord", { key: issue.key });
    if (!s) info.textContent = "Échec : voir le journal.";
  });
  row.append(b, info);
  return row;
}

function renderArchive() {
  const box = $("archive");
  box.textContent = "";
  const issues = published?.issues ?? [];
  if (issues.length === 0) {
    const p = document.createElement("p");
    p.className = "hint";
    p.textContent = published ? "Aucun numéro publié." : "";
    box.appendChild(p);
    return;
  }
  if (!issuesSeen) {
    issuesSeen = true;
    openIssues.add(issues[0].key ?? "-");
  }
  for (const issue of issues) {
    const key = issue.key ?? "-";
    const d = document.createElement("details");
    d.className = "issue";
    d.open = openIssues.has(key) || issue.articles.some((a) => editing?.key === `article:${a.id}`);
    d.addEventListener("toggle", () => { if (d.open) openIssues.add(key); else openIssues.delete(key); });
    const sum = document.createElement("summary");
    const live = issue.articles.filter((a) => !a.withdrawn).length;
    sum.textContent = issue.key
      ? `N° ${issue.number} · paru le ${dayFr(issue.t)} · ${live} article(s)`
      : `Articles d'avant les numéros · ${live} article(s)`;
    d.appendChild(sum);
    if (issue.key) d.appendChild(discordRow(issue));
    for (const a of issue.articles) {
      d.appendChild(editing?.key === `article:${a.id}` ? articleForm(a) : articleView(a));
    }
    box.appendChild(d);
  }
}

function report(e) {
  const log = $("log");
  log.textContent += `\n${String(e)}`;
  log.scrollTop = log.scrollHeight;
}

async function call(command, args) {
  try {
    const s = await invoke(command, args);
    if (s && s.config) render(s);
    return s;
  } catch (e) {
    report(e);
  }
}

for (const tab of document.querySelectorAll(".tab")) {
  tab.addEventListener("click", () => {
    for (const t of document.querySelectorAll(".tab")) t.classList.toggle("active", t === tab);
    for (const p of document.querySelectorAll(".page")) p.hidden = p.id !== `page-${tab.dataset.tab}`;
    if (tab.dataset.tab === "editor") loadPublished();
    if (tab.dataset.tab === "members") loadNotes();
  });
}

$("deaths").addEventListener("click", () => call("propose_deaths"));
$("editor-reload").addEventListener("click", () => loadPublished());
for (const sub of document.querySelectorAll(".subtab")) {
  sub.addEventListener("click", () => {
    for (const t of document.querySelectorAll(".subtab")) t.classList.toggle("active", t === sub);
    for (const p of document.querySelectorAll(".subpage")) p.hidden = p.id !== `sub-${sub.dataset.sub}`;
  });
}
// Notes on members (Membres tab): notes.rs in the core.
const CLASS_FR = {
  WARRIOR: "Guerrier", PALADIN: "Paladin", HUNTER: "Chasseur", ROGUE: "Voleur", PRIEST: "Prêtre", SHAMAN: "Chaman",
  MAGE: "Mage", WARLOCK: "Démoniste", DRUID: "Druide", DEATHKNIGHT: "Chevalier de la mort", MONK: "Moine",
  DEMONHUNTER: "Chasseur de démons", EVOKER: "Évocateur",
};

async function loadNotes() {
  $("notes-status").textContent = "Lecture du journal…";
  let data;
  try {
    data = await invoke("member_notes");
  } catch (e) {
    $("notes-status").textContent = String(e);
    return;
  }
  $("notes-every").value = data.every;
  const list = $("notes-list");
  list.textContent = "";
  for (const m of data.members) {
    const row = document.createElement("div");
    row.className = "note-row";
    const who = document.createElement("div");
    who.className = "who";
    const name = document.createElement("strong");
    name.textContent = m.name;
    const info = document.createElement("small");
    info.textContent = [CLASS_FR[m.class] ?? m.class, !m.ai && "refuse l'IA : la note ne servira pas"].filter(Boolean).join(" · ");
    who.append(name, info);
    const note = document.createElement("textarea");
    note.rows = 1;
    note.placeholder = "Pas de note";
    note.value = m.note;
    note.dataset.guid = m.guid;
    row.append(who, note);
    list.appendChild(row);
  }
  const guild = $("guild-notes");
  guild.textContent = "";
  for (const n of data.guild) addGuildNote(n);
  if (!data.guild.length) addGuildNote("");
  $("notes-status").textContent = `${data.members.filter((m) => m.note).length} note(s) sur les membres, ${data.guild.length} sur la guilde.`;
}

function addGuildNote(text) {
  const note = document.createElement("textarea");
  note.rows = 2;
  note.placeholder = "Une anecdote, un private joke de la guilde…";
  note.value = text;
  $("guild-notes").appendChild(note);
  return note;
}

$("guild-note-add").addEventListener("click", () => addGuildNote("").focus());

$("notes-reload").addEventListener("click", loadNotes);
$("notes-save").addEventListener("click", async () => {
  const notes = {};
  for (const t of document.querySelectorAll("#notes-list textarea")) notes[t.dataset.guid] = t.value;
  const guild = [...document.querySelectorAll("#guild-notes textarea")].map((t) => t.value);
  const every = Math.max(0, Math.floor(Number($("notes-every").value) || 0));
  try {
    await invoke("save_member_notes", { notes, guild, every });
    $("notes-status").textContent = `Enregistré à ${new Date().toLocaleTimeString("fr-FR", { hour: "2-digit", minute: "2-digit" })}.`;
  } catch (e) {
    $("notes-status").textContent = String(e);
  }
});

// New hand-made card (Éditeur > Nouvelle carte): handmade.rs in the core.
const HAND_SERIES = ["faits", "legends", "expeditions", "members", "une", "sworn", "butin", "peche", "artisanat",
  "mobs", "terreurs", "founders"];
let cardMembers = null;
for (const k of HAND_SERIES) $("nc-series").add(new Option(SERIES[k], k));

async function loadCardMembers() {
  try {
    cardMembers = await invoke("card_members");
  } catch (e) {
    cardMembers = [];
    $("nc-status").textContent = String(e);
  }
  const sel = $("nc-member");
  const keep = sel.value;
  sel.textContent = "";
  for (const m of cardMembers) {
    const o = new Option(m.optOut ? `${m.name} (ne veut pas être dans l'album)` : m.name, m.guid);
    o.disabled = m.optOut;
    sel.add(o);
  }
  if (keep) sel.value = keep;
  renderNewCard();
}

function newCardValues() {
  const art = $("nc-art").value;
  const num = (id) => (art === id && $(`nc-${id}`).value ? Number($(`nc-${id}`).value) : null);
  return {
    name: $("nc-name").value, text: $("nc-text").value, series: $("nc-series").value, rarity: $("nc-rarity").value,
    member: art === "member" ? $("nc-member").value || null : null,
    npc: num("npc"), item: num("item"),
    icon: art === "icon" ? $("nc-icon").value.trim() || null : null,
  };
}

function renderNewCard() {
  const art = $("nc-art").value;
  for (const k of ["member", "npc", "item", "icon"]) $(`nc-${k}-box`).hidden = art !== k;
  $("nc-name-count").textContent = `${[...$("nc-name").value].length}/40`;
  $("nc-text-count").textContent = `${[...$("nc-text").value].length}/140`;
  const v = newCardValues();
  const who = (cardMembers ?? []).find((m) => m.guid === v.member);
  const div = document.createElement("div");
  div.className = `album-card ${v.rarity}`;
  const meta = document.createElement("div");
  meta.className = "meta";
  meta.textContent = [RARITY[v.rarity], SERIES[v.series],
    who && `portrait de ${who.name}`, v.npc && `modèle 3D (créature ${v.npc})`, v.item && `icône de l'objet ${v.item}`,
    v.icon && `icône ${v.icon}`].filter(Boolean).join(" · ");
  const name = document.createElement("strong");
  name.textContent = v.name || "(nom)";
  const text = document.createElement("div");
  text.textContent = v.text;
  div.append(meta, name, text);
  $("nc-preview").replaceChildren(div);
}

for (const id of ["nc-name", "nc-text", "nc-icon", "nc-npc", "nc-item"]) $(id).addEventListener("input", renderNewCard);
for (const id of ["nc-series", "nc-rarity", "nc-art", "nc-member"]) $(id).addEventListener("change", renderNewCard);
$("nc-submit").addEventListener("click", async () => {
  const v = newCardValues();
  $("nc-status").textContent = "";
  try {
    render(await invoke("hand_cards", { cards: [v] }));
    $("nc-status").textContent = `« ${v.name.trim()} » proposée en jeu : /reload, puis Rédaction.`;
    $("nc-name").value = "";
    $("nc-text").value = "";
    renderNewCard();
  } catch (e) {
    $("nc-status").textContent = String(e);
  }
});
document.querySelector('.subtab[data-sub="new-card"]').addEventListener("click", () => {
  if (!cardMembers) loadCardMembers();
});
renderNewCard();
$("catalogue-search").addEventListener("input", () => renderCatalogue());
$("catalogue-rarity").addEventListener("change", () => renderCatalogue());
$("catalogue-origin").addEventListener("change", () => renderCatalogue());
$("reload").addEventListener("click", () => call("reload"));
$("install-admin").addEventListener("click", () => call("install_admin_addon"));
$("check-admin").addEventListener("click", () => call("check_admin_addon"));
$("app-update").addEventListener("click", () => call("update_app"));
$("refresh-rival").addEventListener("click", () => call("refresh_rival", { rival: $("rival").value }));
$("prepare-gazette").addEventListener("click", prepareIssue);
for (const r of document.querySelectorAll('input[name="issue-kind"]')) r.addEventListener("change", () => { showIssueKind(); dropSelection(); });
$("special-told").addEventListener("change", previewHint);
$("special-form").addEventListener("input", dropSelection);
$("special-theme").addEventListener("change", fillSpecial);
$("special-member").addEventListener("change", fillSpecial);
$("facts-all").addEventListener("click", () => tickShown(true));
$("facts-none").addEventListener("click", () => tickShown(false));
$("facts-shown").addEventListener("change", () => tickShown($("facts-shown").checked));
$("facts-default").addEventListener("click", () => {
  ticked.clear();
  for (const c of selection.candidates) if (c.checked) ticked.add(c.key);
  fillFacts();
});
// Presets: tick only the facts of a period (all of them, whatever the filters), never
// the ones already fully told.
for (const b of document.querySelectorAll(".facts-presets [data-preset]")) {
  b.addEventListener("click", () => {
    const now = Date.now() / 1000;
    const midnight = new Date().setHours(0, 0, 0, 0) / 1000;
    const since = { today: midnight, day: now - 86400, week: now - 7 * 86400, untold: -Infinity, issue: selection.lastIssue }[b.dataset.preset];
    ticked.clear();
    if (since !== undefined) {
      for (const c of selection.candidates) if (statusOf(c) !== "told" && c.when >= since) ticked.add(c.key);
    }
    fillFacts();
  });
}
for (const id of ["facts-search", "facts-status", "facts-cat", "facts-who"]) {
  $(id).addEventListener("input", () => fillFacts());
}
for (const th of document.querySelectorAll(".facts-table th[data-sort]")) {
  th.addEventListener("click", () => {
    const key = th.dataset.sort;
    factSort = factSort.key === key ? { key, dir: -factSort.dir } : { key, dir: key === "when" ? -1 : 1 };
    fillFacts();
  });
}
$("write-gazette").addEventListener("click", () => call("write_gazette", { keys: [...ticked], told: countsAsTold(), request: shownRequest() }));
$("propose-gazette").addEventListener("click", () => call("propose_gazette"));
$("discard-gazette").addEventListener("click", () => call("discard_gazette"));
$("pick-articles").addEventListener("click", () => call("pick_articles_dir"));
$("open-articles").addEventListener("click", () => call("open_folder", { which: "articles" }));
$("pick-wow").addEventListener("click", () => { settingsShown = false; call("pick_wow_folder"); });
$("open-addons").addEventListener("click", () => call("open_folder", { which: "addons" }));
$("preview").addEventListener("click", async () => {
  try {
    const p = await invoke("preview_gazette", { keys: [...ticked], told: countsAsTold() });
    $("preview-summary").textContent = p.summary.join("\n");
    $("preview-prompt").value = p.prompt;
    $("preview-box").hidden = false;
    previewKeys = tickedKeys();
    previewHint();
  } catch (e) {
    report(e);
  }
});
$("default-prompt").addEventListener("click", () => {
  $("gazette-prompt").value = defaultPrompt;
  const msg = $("settings-message");
  msg.textContent = "Prompt par défaut remis : « Enregistrer » pour l'appliquer.";
  msg.className = "";
});
$("save-settings").addEventListener("click", async () => {
  const msg = $("settings-message");
  try {
    const s = await invoke("save_settings", {
      settings: {
        account: $("account").value || null,
        llmCommand: $("llm-command").value,
        llmTimeoutSecs: Number($("llm-timeout").value) || 600,
        gazetteTemplate: $("gazette-template").value,
        maxArticles: Number($("max-articles").value) || 5,
        gazettePrompt: $("gazette-prompt").value,
        auto: $("auto").checked,
        autoGazette: $("auto-gazette").checked,
        testChannel: $("test-channel").checked,
        discordWebhook: $("discord-webhook").value,
        discordClear: false,
        discordAuto: $("discord-auto").checked,
      },
    });
    $("discord-webhook").value = "";
    render(s);
    msg.textContent = "Enregistré.";
    msg.className = "ok";
  } catch (e) {
    msg.textContent = String(e);
    msg.className = "error";
  }
});

$("discord-clear").addEventListener("click", async () => {
  if (!confirm("Retirer le webhook Discord ? Plus rien ne sera posté.")) return;
  const msg = $("settings-message");
  try {
    const s = await invoke("save_settings", {
      settings: {
        account: $("account").value || null,
        llmCommand: $("llm-command").value,
        llmTimeoutSecs: Number($("llm-timeout").value) || 600,
        gazetteTemplate: $("gazette-template").value,
        maxArticles: Number($("max-articles").value) || 5,
        gazettePrompt: $("gazette-prompt").value,
        auto: $("auto").checked,
        autoGazette: $("auto-gazette").checked,
        testChannel: $("test-channel").checked,
        discordWebhook: "",
        discordClear: true,
        discordAuto: $("discord-auto").checked,
      },
    });
    render(s);
    msg.textContent = "Webhook retiré.";
    msg.className = "ok";
  } catch (e) {
    msg.textContent = String(e);
    msg.className = "error";
  }
});

listen("state", (event) => render(event.payload));
call("get_state");
