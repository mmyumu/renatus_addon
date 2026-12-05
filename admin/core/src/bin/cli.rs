//! `renatus-admin`: the admin app's command line (replaces `python -m companion`).
//! Handy from WSL or Linux; the Windows window does the same things.

use std::path::PathBuf;
use std::process::ExitCode;

use renatus_admin_core::chronicle::{num_of, str_of};
use renatus_admin_core::config::Config;
use renatus_admin_core::paths::{local_path, WowPaths};
use renatus_admin_core::{addon, discord, gazette, ops, print};

const HELP: &str = "Renatus admin : renatus-admin [options] <commande>

Commandes :
  status            ce que l'app voit (journal de l'addon, journaux de combat, presse en attente)
  monitor [json]    suivi : membres équipés, santé de la synchro, alertes, derniers événements
  facts [jours]     faits partagés de la période, avec leurs identifiants (défaut : 7 jours)
  deaths [fichier]  causes de mort et affrontements PvP des journaux de combat -> Press.lua
  articles [dossier] articles .md écrits à la main -> Press.lua, hors numéro
  gazette [--show]  nouveau numéro : faits pas encore parus + articles .md -> Press.lua
                    (--show : affiche les faits et la demande, n'appelle rien)
  print [n°] [dossier]  pages du numéro en images JPEG, comme pour Discord (n° : 12, hs2 ou
                    sa clé ; défaut : le dernier numéro régulier ; list : les numéros parus)
  discord [n°] [encore]  poste le numéro sur Discord (webhook discordWebhook du fichier de
                    réglages) ; un numéro déjà posté ne l'est pas deux fois : « encore » remplace
                    ses pages dans le même message (--dry-run : affiche le message, n'envoie rien)
  rarete            cartes déjà publiées dont la rareté ne suit plus les règles -> Press.lua
                    (sinon, la correction part avec le prochain numéro)
  carte <fichier.json>  cartes de l'album faites main -> Press.lua (liste JSON :
                    name, text, series, rarity, et l'image : member (nom), npc, item ou icon)
  membres           membres connus, leur note et s'ils acceptent l'IA
  note <nom> [texte]  note sur un membre, que l'IA reçoit de temps en temps (sans texte :
                    efface la note) ; fréquence : config noteEvery N (1 fois sur N, 0 = jamais)
  guilde [texte]    notes sur la guilde (private jokes, anecdotes), données à l'IA comme celles
                    des membres ; avec un texte : en ajoute une ; guilde suppr <n°> : en efface une
  rival [guilde]    guilde rivale depuis l'armurerie (nom ou lien) -> Press.lua
  run               deaths (+ rival une fois par jour, + gazette chaque semaine si autoGazette)
  install-admin     installe ou met à jour l'addon Renatus_Admin depuis GitHub
  config [clé valeur]  affiche ou change un réglage (wowPath, account, rival, articlesDir,
                    llmCommand (JSON), llmTimeoutSecs, autoGazette, testChannel)

Options : --wow <dossier _forever_>  --account <compte>  --config <fichier>  --dry-run

Rien n'est publié tout seul : en jeu, /reload puis Gazette > Rédaction (addon Renatus_Admin).";

struct Args {
    wow: Option<String>,
    account: Option<String>,
    config: PathBuf,
    dry_run: bool,
    show: bool,
    rest: Vec<String>,
}

fn default_config() -> PathBuf {
    if let Ok(p) = std::env::var("RENATUS_ADMIN_CONFIG") {
        return PathBuf::from(p);
    }
    let base = std::env::var_os("APPDATA")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".config")))
        .unwrap_or_else(|| PathBuf::from("."));
    base.join("renatus-admin").join("config.json")
}

fn parse_args() -> Result<Args, String> {
    let mut args = Args {
        wow: None,
        account: None,
        config: default_config(),
        dry_run: false,
        show: false,
        rest: Vec::new(),
    };
    let mut it = std::env::args().skip(1);
    while let Some(a) = it.next() {
        match a.as_str() {
            "--wow" => args.wow = Some(it.next().ok_or("--wow sans dossier")?),
            "--account" => args.account = Some(it.next().ok_or("--account sans nom")?),
            "--config" => args.config = PathBuf::from(it.next().ok_or("--config sans fichier")?),
            "--dry-run" => args.dry_run = true,
            "--show" => args.show = true,
            "-h" | "--help" => return Err(HELP.into()),
            _ => args.rest.push(a),
        }
    }
    Ok(args)
}

fn paths(args: &Args, cfg: &Config) -> Result<WowPaths, String> {
    let root = args
        .wow
        .as_deref()
        .map(local_path)
        .or_else(|| cfg.wow_path.as_ref().map(|p| local_path(&p.to_string_lossy())))
        .ok_or("Indique le dossier du jeu : --wow \"C:/…/World of Warcraft/_forever_\" (ou renatus-admin config wowPath …).")?;
    Ok(WowPaths::new(
        root,
        args.account.clone().or_else(|| cfg.account.clone()),
    ))
}

fn print_notes(notes: &[String]) {
    for n in notes {
        println!("{n}");
    }
}

fn publish(
    paths: &WowPaths,
    ch: &renatus_admin_core::chronicle::Chronicle,
    p: ops::Proposal,
    dry_run: bool,
) -> Result<(), String> {
    print_notes(&p.notes);
    if dry_run {
        println!(
            "(simulation) {} élément(s) proposé(s), rien n'est écrit.",
            p.items.len()
        );
        return Ok(());
    }
    let n = ops::publish(paths, ch, p.items)?;
    println!("{n} élément(s) en attente dans {}", paths.press().display());
    println!("En jeu : /reload, puis Gazette > Rédaction pour publier ou ignorer.");
    Ok(())
}

fn set_config(cfg: &mut Config, key: &str, value: &str) -> Result<(), String> {
    let opt = |v: &str| (!v.trim().is_empty()).then(|| v.trim().to_string());
    let flag = |v: &str| match v {
        "true" | "oui" | "1" => Ok(true),
        "false" | "non" | "0" => Ok(false),
        _ => Err(format!("{key} : true ou false")),
    };
    match key {
        "wowPath" => cfg.wow_path = opt(value).map(PathBuf::from),
        "account" => cfg.account = opt(value),
        "rival" => cfg.rival = value.trim().to_string(),
        "noteEvery" => {
            cfg.note_every = value
                .trim()
                .parse()
                .map_err(|_| "noteEvery : un nombre entier (0 = jamais).".to_string())?
        }
        "articlesDir" => cfg.articles_dir = opt(value).map(PathBuf::from),
        "llmCommand" => {
            cfg.llm_command = serde_json::from_str(value).map_err(|e| {
                format!("llmCommand : liste JSON attendue, ex. [\"ssh\", \"pi5\", \"…\"] ({e})")
            })?
        }
        "llmTimeoutSecs" => {
            cfg.llm_timeout_secs = value.parse().map_err(|_| "llmTimeoutSecs : un nombre")?
        }
        "autoGazette" => cfg.auto_gazette = flag(value)?,
        "auto" => cfg.auto = flag(value)?,
        "testChannel" => cfg.test_channel = flag(value)?,
        _ => return Err(format!("réglage inconnu : {key}")),
    }
    Ok(())
}

fn articles_dir(cfg: &Config, arg: Option<&String>) -> Option<PathBuf> {
    arg.map(PathBuf::from).or_else(|| {
        cfg.articles_dir
            .as_ref()
            .map(|p| local_path(&p.to_string_lossy()))
    })
}

fn run() -> Result<(), String> {
    let args = parse_args()?;
    let mut cfg = Config::load(&args.config);
    let cmd = args.rest.first().map(String::as_str).unwrap_or("help");
    let arg1 = args.rest.get(1);
    match cmd {
        "help" => println!("{HELP}"),
        "config" => {
            if let (Some(key), Some(value)) = (arg1, args.rest.get(2)) {
                set_config(&mut cfg, key, value)?;
                cfg.save(&args.config)?;
            }
            println!("{}", args.config.display());
            // The webhook is a secret: shown as set or not, never printed.
            let mut shown = serde_json::to_value(&cfg).map_err(|e| e.to_string())?;
            if !cfg.discord_webhook.is_empty() {
                shown["discordWebhook"] = serde_json::json!("(réglé)");
            }
            println!(
                "{}",
                serde_json::to_string_pretty(&shown).map_err(|e| e.to_string())?
            );
        }
        "status" => {
            let p = paths(&args, &cfg)?;
            let st = ops::status(&p);
            println!("Dossier du jeu : {}", st.wow_path);
            println!(
                "Addons : Renatus {} ; Renatus_Admin {}",
                st.renatus_version.as_deref().unwrap_or("absent"),
                st.admin_version
                    .as_deref()
                    .unwrap_or("absent (renatus-admin install-admin)")
            );
            if let Some(e) = &st.error {
                println!("{e}");
                return Ok(());
            }
            println!(
                "Journal de l'addon : {}",
                st.saved_variables.as_deref().unwrap_or("?")
            );
            println!(
                "  {} événement(s), dont {} partagé(s) ; {} auteur(s)",
                st.events, st.shared, st.authors
            );
            if st.archived > 0 {
                println!(
                    "  dont {} seulement dans l'archive de l'application (résumés en jeu)",
                    st.archived
                );
            }
            println!("Journaux de combat : {}", st.combat_logs);
            println!(
                "Guilde rivale (réglage de guilde) : {}",
                st.configured_rival.as_deref().unwrap_or("aucune")
            );
            println!(
                "Avis de recherche ouverts : {}",
                if st.wanted.is_empty() {
                    "aucun".into()
                } else {
                    st.wanted.join(", ")
                }
            );
            println!("Presse en attente de validation en jeu : {}", st.pending);
        }
        "monitor" => {
            let p = paths(&args, &cfg)?;
            let st = ops::status(&p);
            if let Some(e) = &st.error {
                println!("{e}");
                return Ok(());
            }
            if arg1.map(String::as_str) == Some("json") {
                println!(
                    "{}",
                    serde_json::to_string_pretty(&st).map_err(|e| e.to_string())?
                );
                return Ok(());
            }
            let Some(m) = st.monitor else { return Ok(()) };
            let when = |t: Option<i64>| {
                t.and_then(|t| chrono::DateTime::from_timestamp(t, 0))
                    .map(|d| {
                        d.with_timezone(&chrono::Local)
                            .format("%d/%m %H:%M")
                            .to_string()
                    })
                    .unwrap_or_else(|| "—".into())
            };
            let h = &m.health;
            println!(
                "Synchro : {} membre(s) vu(s) sur le canal, {} équipé(s), {} reçu(s), {} rejeté(s), {} manquant(s)",
                h.peers, h.equipped, h.received, h.rejected, h.missing
            );
            println!(
                "  dernier reçu {} ; délai médian {} ; directs {} / relayés {} ; roster de {} membre(s) relevé {}",
                when(h.last_received),
                h.median_delay.map_or("—".into(), |d| format!("{d} s")),
                h.direct,
                h.relayed,
                h.roster_size,
                when(h.roster_at)
            );
            println!("\nAlertes :");
            for a in &m.alerts {
                println!("  [{}] {}", a.level, a.text);
            }
            println!("\nMembres :");
            for x in &m.members {
                println!(
                    "  {:<22} {:<8} addon {:<8} {:>4} év.  premier {}  dernier {}{}{}",
                    x.name,
                    x.class.as_deref().unwrap_or(""),
                    if x.equipped {
                        x.version.as_deref().unwrap_or("oui")
                    } else {
                        "non"
                    },
                    x.shared,
                    when(x.first_seen),
                    when(x.last_activity),
                    if x.is_new { "  NOUVEAU" } else { "" },
                    if x.missing_count > 0 {
                        format!("  {} manquant(s)", x.missing_count)
                    } else {
                        String::new()
                    }
                );
            }
            println!("\nDerniers événements :");
            for f in m.feed.iter().take(30) {
                println!(
                    "  {}  {:<10} {:<18} {}{}",
                    when(Some(f.t)),
                    f.name,
                    f.label,
                    f.detail,
                    match (&f.by, f.direct) {
                        (Some(b), true) => format!("  (reçu de {b})"),
                        (Some(b), false) => format!("  (relayé par {b})"),
                        _ => String::new(),
                    }
                );
            }
        }
        "facts" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let days: u32 = arg1.and_then(|d| d.parse().ok()).unwrap_or(7);
            let since = (ops::now() - i64::from(days) * 86400) as f64;
            let mut events: Vec<_> = ch
                .all()
                .filter(|e| {
                    str_of(e, "vis") == Some("G")
                        && num_of(e, "t") >= since
                        && str_of(e, "k") != Some("VOTE")
                })
                .collect();
            events.sort_by(|a, b| num_of(a, "t").total_cmp(&num_of(b, "t")));
            for (i, e) in events.iter().enumerate() {
                let when = chrono::DateTime::from_timestamp(num_of(e, "t") as i64, 0)
                    .map(|d| {
                        d.with_timezone(&chrono::Local)
                            .format("%d/%m %H:%M")
                            .to_string()
                    })
                    .unwrap_or_default();
                println!(
                    "{:3}. {when}  {} {}  [{}]  id={}",
                    i + 1,
                    str_of(e, "n").unwrap_or("?"),
                    str_of(e, "k").unwrap_or("?"),
                    str_of(e, "prov").unwrap_or("OBS"),
                    str_of(e, "id").unwrap_or("?")
                );
            }
            if events.is_empty() {
                println!("Aucun événement partagé sur les {days} derniers jours.");
            }
        }
        "deaths" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let only = arg1.map(|f| local_path(f));
            publish(&p, &ch, ops::deaths(&p, &ch, only.as_deref()), args.dry_run)?;
        }
        "carte" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let file =
                arg1.ok_or("Indique le fichier JSON des cartes (renatus-admin carte <fichier>).")?;
            let file = local_path(file);
            let data =
                std::fs::read_to_string(&file).map_err(|e| format!("{} : {e}", file.display()))?;
            let list: Vec<renatus_admin_core::handmade::HandCard> =
                serde_json::from_str(&data).map_err(|e| format!("{} : {e}", file.display()))?;
            let prop = ops::hand_cards(&p, &ch, &list)?;
            for c in prop
                .items
                .iter()
                .flat_map(|i| i["p"]["cards"].as_array().cloned().unwrap_or_default())
            {
                println!(
                    "N° {}  {}  [{} / {}]",
                    c["no"],
                    c["n"].as_str().unwrap_or(""),
                    c["s"].as_str().unwrap_or(""),
                    c["r"].as_str().unwrap_or("")
                );
            }
            publish(&p, &ch, prop, args.dry_run)?;
        }
        "membres" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let out: std::collections::HashSet<String> = renatus_admin_core::handmade::members(&ch)
                .into_iter()
                .filter(|m| m.opt_out)
                .map(|m| m.guid)
                .collect();
            for m in renatus_admin_core::notes::members(&ch, &cfg.member_notes) {
                let flags = [
                    (!m.ai).then_some("refuse l'IA"),
                    out.contains(&m.guid).then_some("hors album"),
                ];
                let flags: Vec<&str> = flags.into_iter().flatten().collect();
                println!(
                    "{}  {}{}{}",
                    m.name,
                    m.class.as_deref().unwrap_or("?"),
                    if flags.is_empty() {
                        String::new()
                    } else {
                        format!("  ({})", flags.join(", "))
                    },
                    if m.note.is_empty() {
                        String::new()
                    } else {
                        format!("\n    note : {}", m.note)
                    }
                );
            }
            println!(
                "Une note utilisée par l'IA revient au plus 1 numéro sur {} (noteEvery ; 0 = jamais, 1 = dès que ça colle).",
                cfg.note_every
            );
        }
        "note" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let who = arg1.ok_or("Indique le membre (renatus-admin note <nom> [texte]).")?;
            let list = renatus_admin_core::handmade::members(&ch);
            let m = renatus_admin_core::handmade::find_member(&list, who)
                .ok_or_else(|| format!("Membre inconnu : {who}."))?;
            let text = args.rest.get(2..).unwrap_or_default().join(" ");
            let mut notes = cfg.member_notes.clone();
            notes.insert(m.guid.clone(), text.clone());
            cfg.member_notes = renatus_admin_core::notes::cleaned(notes);
            cfg.save(&args.config)?;
            if text.trim().is_empty() {
                println!("Note de {} effacée.", m.name);
            } else {
                println!("Note de {} : {}", m.name, text.trim());
            }
        }
        "guilde" => {
            let words = args.rest.get(1..).unwrap_or_default();
            let mut notes = cfg.guild_notes.clone();
            match words {
                [] => {}
                [cmd, n] if cmd == "suppr" => {
                    let i = n
                        .parse::<usize>()
                        .ok()
                        .filter(|i| (1..=notes.len()).contains(i))
                        .ok_or_else(|| {
                            format!("Pas de note n° {n} (voir renatus-admin guilde).")
                        })?;
                    let gone = notes.remove(i - 1);
                    println!("Note effacée : {gone}");
                }
                _ => {
                    let text = words.join(" ");
                    println!("Note ajoutée : {}", text.trim());
                    notes.push(text);
                }
            }
            if !words.is_empty() {
                cfg.guild_notes = renatus_admin_core::notes::cleaned_guild(notes);
                cfg.save(&args.config)?;
            }
            for (i, n) in cfg.guild_notes.iter().enumerate() {
                println!("{}. {n}", i + 1);
            }
            if cfg.guild_notes.is_empty() {
                println!("Aucune note sur la guilde.");
            }
            println!(
                "Une note utilisée par l'IA revient au plus 1 numéro sur {} (noteEvery ; 0 = jamais, 1 = dès que ça colle).",
                cfg.note_every
            );
        }
        "rarete" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let prop = ops::rerate(&p, &ch);
            if args.show {
                for c in prop
                    .items
                    .iter()
                    .flat_map(|i| i["p"]["cards"].as_array().cloned().unwrap_or_default())
                {
                    println!(
                        "{} -> {}  {}",
                        c["id"].as_str().unwrap_or("?"),
                        c["r"].as_str().unwrap_or("?"),
                        c["n"].as_str().unwrap_or("")
                    );
                }
            }
            publish(&p, &ch, prop, args.dry_run)?;
        }
        "articles" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let dir = articles_dir(&cfg, arg1)
                .ok_or("Indique le dossier des articles (renatus-admin articles <dossier>).")?;
            publish(&p, &ch, ops::articles(&dir, &ch), args.dry_run)?;
        }
        "gazette" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let sel = ops::prepare(&p, &ch);
            let keys = sel.checked_keys();
            if args.show {
                for c in &sel.candidates {
                    let mark = if c.checked { "[x]" } else { "[ ]" };
                    let used = c
                        .used
                        .as_deref()
                        .map(|u| format!("  ({u})"))
                        .unwrap_or_default();
                    println!("{mark} {}. {}{used}", c.key, c.text);
                }
                let opts = cfg.gazette_options();
                let (b, pool) = ops::issue_brief(&ch, &sel, &keys, &opts);
                print_notes(&ops::brief_summary(&b, ch.members().len()));
                print_notes(&ops::notes_summary(&b, &pool));
                println!(
                    "\n----- demande qui serait envoyée à l'IA -----\n{}",
                    gazette::prompt_in(opts.prompt, &b, opts.max_articles)
                );
                return Ok(());
            }
            println!("Rédaction en cours (une ou deux minutes)…");
            let dir = articles_dir(&cfg, None);
            let prop = ops::gazette(&ch, &sel, &keys, dir.as_deref(), &cfg.gazette_options());
            cfg.record_notes(&prop);
            publish(&p, &ch, prop, args.dry_run)?;
            if !args.dry_run {
                cfg.save(&args.config)?;
            }
        }
        "print" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let list = print::editions(&ch);
            if arg1.map(String::as_str) == Some("list") {
                for e in &list {
                    let title = e.articles.first().map_or("", |a| a.title.as_str());
                    println!(
                        "{:<16} {}  {}  « {title} »",
                        e.name(),
                        print::date_label(e.t),
                        e.key
                    );
                }
                return Ok(());
            }
            let ed = print::find(&list, arg1.map(String::as_str))
                .ok_or("numéro introuvable (renatus-admin print list)")?;
            let dir = PathBuf::from(
                args.rest
                    .get(2)
                    .cloned()
                    .unwrap_or_else(|| format!("gazette-{}", ed.key.replace(':', "-"))),
            );
            std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
            let pages = print::render(&ch, ed)?;
            for (i, png) in pages.iter().enumerate() {
                let f = dir.join(format!("page-{}.jpg", i + 1));
                std::fs::write(&f, png).map_err(|e| e.to_string())?;
                println!("{}", f.display());
            }
        }
        "discord" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let list = print::editions(&ch);
            let ed = print::find(&list, arg1.map(String::as_str).filter(|a| *a != "encore"))
                .ok_or("numéro introuvable (renatus-admin print list)")?;
            let again = args.rest.iter().any(|a| a == "encore");
            let log_path = args.config.with_file_name("discord.json");
            let mut log = discord::Log::load(&log_path);
            if log.posted.contains_key(&ed.key) && !again {
                println!(
                    "{} déjà posté. « encore » pour remplacer ses pages sur Discord.",
                    ed.name()
                );
                return Ok(());
            }
            if args.dry_run {
                let pages = print::render(&ch, ed)?;
                let size: usize = pages.iter().map(Vec::len).sum();
                println!(
                    "{} : {} page(s), {} Ko",
                    ed.name(),
                    pages.len(),
                    size / 1024
                );
                println!("\n{}", discord::content(ed, pages.len()));
                return Ok(());
            }
            discord::check_webhook(&cfg.discord_webhook)?;
            let done = discord::publish(&cfg.discord_webhook, &ch, ed, &mut log, ops::now());
            log.save(&log_path)?;
            println!("{}", done?);
        }
        "rival" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let rival = arg1.cloned().unwrap_or_else(|| cfg.rival.clone());
            let (_, prop) = ops::rival(&rival, &ch)?;
            if arg1.is_some() && !args.dry_run {
                cfg.rival = rival;
            }
            cfg.last_armory = Some(ops::now());
            publish(&p, &ch, prop, args.dry_run)?;
            if !args.dry_run {
                cfg.save(&args.config)?;
            }
        }
        "run" => {
            let p = paths(&args, &cfg)?;
            let (_, ch) = ops::load(&p)?;
            let mut prop = ops::deaths(&p, &ch, None);
            let stale = cfg.last_armory.is_none_or(|t| ops::now() - t > 86400);
            if !cfg.rival.trim().is_empty() && stale {
                match ops::rival(&cfg.rival, &ch) {
                    Ok((_, r)) => {
                        prop.extend(r);
                        cfg.last_armory = Some(ops::now());
                    }
                    Err(e) => prop.notes.push(format!("Armurerie : {e}")),
                }
            }
            if cfg.auto_gazette && ops::issue_due(&p, &ch) {
                let sel = ops::prepare(&p, &ch);
                let dir = articles_dir(&cfg, None);
                let gazette = ops::gazette(
                    &ch,
                    &sel,
                    &sel.checked_keys(),
                    dir.as_deref(),
                    &cfg.gazette_options(),
                );
                cfg.record_notes(&gazette);
                prop.extend(gazette);
            }
            publish(&p, &ch, prop, args.dry_run)?;
            if !args.dry_run {
                cfg.save(&args.config)?;
            }
        }
        "install-admin" => {
            let p = paths(&args, &cfg)?;
            let release = addon::latest(cfg.test_channel)?
                .ok_or("Aucune release ne contient encore Renatus_Admin.")?;
            let before = addon::installed_version(&p.addons(), "Renatus_Admin");
            if before.as_deref() == Some(release.version.as_str()) {
                println!("Renatus_Admin {} est déjà installé.", release.version);
                return Ok(());
            }
            let bytes = addon::download(&release)?;
            let v = addon::install_zip(&p.addons(), &bytes)?;
            println!(
                "Renatus_Admin {v} installé dans {}. {}",
                p.addons().display(),
                if before.is_none() {
                    "Redémarre le jeu une fois."
                } else {
                    "En jeu : /reload"
                }
            );
        }
        other => return Err(format!("commande inconnue : {other}\n\n{HELP}")),
    }
    Ok(())
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e}");
            ExitCode::FAILURE
        }
    }
}
