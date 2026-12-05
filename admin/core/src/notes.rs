//! The editor's notes: on members (a trait or an anecdote: "drinks a lot, gets lost") and on
//! the whole guild (an inside joke: "the Depleto gang"), kept in the app's settings only,
//! never sent in game. They are references for insiders, not text to copy: the AI is told
//! to allude to them, never to quote them nor tell them as facts.
//!
//! A joke only works where a fact lends itself to it ("falls asleep while playing" on one of
//! their deaths), so the AI chooses: every note that is not resting goes with each place of
//! the issue where it could fit, and the AI uses it only if a precise fact calls for it,
//! at most once in the issue, and says which one it used ("clin"):
//! - a member's note: the gazette, if the facts kept name them, and the cards about them.
//!   Only members who agreed to the AI gazette: the others are never written by AI.
//! - a guild note: the gazette (if it has facts) and the cards the AI writes.
//!
//! The gazette is written first; a note it used is not given with the cards.
//! Not too often, or the joke wears out: a note used in an issue rests during the
//! `every` - 1 regular issues after it (0: never given, 1: never resting). A note the AI
//! did not use stays free, for the next issue where it fits.

use std::collections::BTreeMap;

use serde_json::Value;

use crate::cards::Candidate;
use crate::chronicle::Chronicle;
use crate::gazette::{Brief, Names};

/// A member as the notes screen shows them.
#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NotedMember {
    pub guid: String,
    pub name: String,
    pub class: Option<String>,
    /// Agreed to the AI gazette: only then does the AI write about them (and get the note).
    pub ai: bool,
    pub note: String,
}

/// Every known member, with their note (empty if none).
pub fn members(ch: &Chronicle, notes: &BTreeMap<String, String>) -> Vec<NotedMember> {
    let consent = crate::gazette::consent(ch);
    crate::handmade::members(ch)
        .into_iter()
        .map(|m| NotedMember {
            ai: consent.get(&m.guid).copied().unwrap_or(false),
            note: notes.get(&m.guid).cloned().unwrap_or_default(),
            guid: m.guid,
            name: m.name,
            class: m.class,
        })
        .collect()
}

/// Who a guild note is about, as the AI reads it.
pub const GUILD: &str = "la guilde";

/// The guild notes, trimmed, without the empty ones.
pub fn cleaned_guild(notes: Vec<String>) -> Vec<String> {
    notes
        .into_iter()
        .map(|n| n.trim().to_string())
        .filter(|n| !n.is_empty())
        .collect()
}

/// The notes without the empty ones.
pub fn cleaned(notes: BTreeMap<String, String>) -> BTreeMap<String, String> {
    notes
        .into_iter()
        .map(|(g, n)| (g, n.trim().to_string()))
        .filter(|(_, n)| !n.is_empty())
        .collect()
}

/// A note as given to the AI.
#[derive(Debug, Clone, Default, PartialEq, serde::Serialize)]
pub struct Note {
    /// Key of its rest in the settings (`note_uses`): "m:" + the member's GUID, or "g:" +
    /// the guild note's text.
    pub id: String,
    /// The member's name, or GUILD for a guild note.
    pub who: String,
    /// The member's GUID (None: a guild note).
    pub guid: Option<String>,
    pub text: String,
}

/// The notes for an issue: free ones go to the AI, resting ones (with the number of
/// regular issues left) are only shown to the editor.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Pool {
    pub free: Vec<Note>,
    pub resting: Vec<(Note, usize)>,
}

/// Order of an issue key: special issues ("hs:" + date) sort with the regular ones.
fn order(edition: &str) -> &str {
    edition
        .strip_prefix(crate::special::PREFIX)
        .unwrap_or(edition)
}

/// Regular issues left before a note used in `used` is free again for the issue
/// `current`, given the issues `known` (published or waiting in Press.lua). An issue
/// never published (the draft was dropped) or written again does not count.
pub fn rest_left(used: &str, current: &str, known: &[String], every: u32) -> usize {
    if used == current || !known.iter().any(|k| k == used) {
        return 0;
    }
    let after = known
        .iter()
        .filter(|k| !crate::special::is_special(k) && order(k) > order(used))
        .count();
    (every.saturating_sub(1) as usize).saturating_sub(after)
}

/// The notes of `notes` (GUID -> note) and `guild` for the issue `current`, after the
/// rests of `uses` (note id -> issue that used it). Members who refuse the AI get none.
pub fn pool(
    ch: &Chronicle,
    notes: &BTreeMap<String, String>,
    guild: &[String],
    every: u32,
    uses: &BTreeMap<String, String>,
    current: &str,
    known: &[String],
) -> Pool {
    let mut out = Pool::default();
    if every == 0 {
        return out;
    }
    let members = ch.members();
    let consent = crate::gazette::consent(ch);
    let member_notes = notes.iter().filter_map(|(guid, note)| {
        let name = members.get(guid)?;
        consent.get(guid).copied().unwrap_or(false).then(|| Note {
            id: format!("m:{guid}"),
            who: name.clone(),
            guid: Some(guid.clone()),
            text: note.trim().to_string(),
        })
    });
    let guild_notes = guild.iter().map(|n| Note {
        id: format!("g:{}", n.trim()),
        who: GUILD.to_string(),
        guid: None,
        text: n.trim().to_string(),
    });
    for note in member_notes.chain(guild_notes) {
        if note.text.is_empty() {
            continue;
        }
        let left = uses
            .get(&note.id)
            .map_or(0, |used| rest_left(used, current, known, every));
        if left == 0 {
            out.free.push(note);
        } else {
            out.resting.push((note, left));
        }
    }
    out
}

/// The notes given with the gazette: members named in its facts, and the guild's.
pub fn for_gazette(brief: &Brief, free: &[Note]) -> Vec<Note> {
    if brief.facts.is_empty() {
        return Vec::new();
    }
    free.iter()
        .filter(|n| match n.guid {
            None => true,
            Some(_) => {
                let named = Names::new([&n.who]);
                brief.allowed.contains(&n.who)
                    && brief.facts.iter().any(|f| named.find(&f.text).is_some())
            }
        })
        .cloned()
        .collect()
}

/// The notes given with a batch of cards: members a card the AI writes is about or names,
/// and the guild's (if the AI writes any card).
pub fn for_cards(cards: &[Candidate], free: &[Note]) -> Vec<Note> {
    let written: Vec<&Candidate> = cards.iter().filter(|c| c.ai).collect();
    if written.is_empty() {
        return Vec::new();
    }
    free.iter()
        .filter(|n| match &n.guid {
            None => true,
            Some(guid) => {
                let named = Names::new([&n.who]);
                written.iter().any(|c| {
                    c.guid.as_deref() == Some(guid.as_str()) || named.find(&c.facts).is_some()
                })
            }
        })
        .cloned()
        .collect()
}

/// Label of the i-th note given ("N1").
fn label(i: usize) -> String {
    format!("N{}", i + 1)
}

const RULES: &str = "Ce ne sont PAS des faits : ne les raconte jamais comme des événements et ne les cite pas dans les sources. N'y fais allusion que si un fait précis s'y prête vraiment, par un lien concret avec ce qui s'est passé : pour un membre qui « s'endort en jouant », une de ses morts où il se serait assoupi, ou un ennemi qui l'aurait endormi ; jamais plaquée sur un fait qui n'a rien à voir. Une note peut contenir plusieurs traits : ne prends que celui qui colle. Ne la recopie pas et ne l'explique pas : un clin d'œil que seuls les initiés comprennent. Chaque note sert au plus une fois. Aucun clin d'œil est une très bonne réponse : la plupart du temps, il n'y en a pas, ou un seul.";

/// The lines telling the gazette's AI about its notes (empty: none).
pub fn gazette_block(notes: &[Note]) -> String {
    if notes.is_empty() {
        return String::new();
    }
    let mut text = format!(
        "Clins d'œil possibles (facultatifs) : des notes de la rédaction sur des personnages présents dans les faits, ou sur toute la guilde (traits de caractère, anecdotes, private jokes). {RULES} Un article qui fait un clin d'œil le signale par « clin » : le numéro de la note (\"clin\": \"N1\").\n"
    );
    for (i, n) in notes.iter().enumerate() {
        text += &format!("- {} ({}) : {}\n", label(i), n.who, n.text);
    }
    text
}

/// The lines telling the cards' AI about its notes (empty: none).
pub fn cards_block(notes: &[Note]) -> String {
    if notes.is_empty() {
        return String::new();
    }
    let mut text = format!(
        "Clins d'œil possibles (facultatifs) : des notes de la rédaction sur des membres de ces cartes, ou sur toute la guilde (traits de caractère, anecdotes, private jokes). {RULES} Une note va sur une seule carte : celle dont les faits s'y prêtent. La carte qui fait un clin d'œil le signale par « clin » : le numéro de la note (\"clin\": \"N1\").\n"
    );
    for (i, n) in notes.iter().enumerate() {
        text += &format!("- {} ({}) : {}\n", label(i), n.who, n.text);
    }
    text + "\n"
}

/// The notes the AI says it used ("clin" on the items of its answer's list `list`), among
/// `given`, for the items `kept` (an article or card rejected uses nothing), each once.
pub fn used(answer: &str, list: &str, given: &[Note], kept: impl Fn(&Value) -> bool) -> Vec<Note> {
    let mut out: Vec<Note> = Vec::new();
    let Ok(data) = crate::gazette::extract_json(answer) else {
        return out;
    };
    for item in data
        .get(list)
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        let Some(clin) = item.get("clin").and_then(Value::as_str) else {
            continue;
        };
        let clin = clin.trim().to_uppercase();
        let Some(note) = given
            .iter()
            .enumerate()
            .find(|(i, _)| label(*i) == clin)
            .map(|(_, n)| n)
        else {
            continue;
        };
        if kept(item) && !out.contains(note) {
            out.push(note.clone());
        }
    }
    out
}

/// Records in `uses` the notes `used` by the issue `edition`; a note the same issue used
/// before (a draft written again) and not now is free again.
pub fn record(uses: &mut BTreeMap<String, String>, edition: &str, used: &[String]) {
    uses.retain(|_, e| e != edition);
    for id in used {
        uses.insert(id.clone(), edition.to_string());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn chronicle() -> Chronicle {
        let events = json!({
            "P-A:1": {"id": "P-A:1", "a": "P-A", "n": "Bis", "c": "HUNTER", "k": "LEVEL_UP", "t": 1, "s": 1, "vis": "G", "p": {"lvl": 56}},
            "P-A:2": {"id": "P-A:2", "a": "P-A", "n": "Bis", "k": "AI_CONSENT", "t": 1, "s": 2, "vis": "G", "p": {"ok": true}},
            "P-B:1": {"id": "P-B:1", "a": "P-B", "n": "Carol", "k": "LEVEL_UP", "t": 1, "s": 1, "vis": "G", "p": {}},
        });
        Chronicle::from_saved(
            json!({"RenatusDB": {"events": events}})
                .as_object()
                .unwrap(),
        )
    }

    fn brief(ch: &Chronicle, text: &str) -> Brief {
        let mut b = crate::gazette::build(ch, 0.0, 1.0);
        b.allowed = ["Bis".to_string()].into_iter().collect();
        b.facts = vec![crate::gazette::Fact {
            key: "F1".into(),
            when: 1.0,
            text: text.into(),
            refs: Vec::new(),
            cat: "",
            who: Vec::new(),
        }];
        b
    }

    fn notes() -> BTreeMap<String, String> {
        [
            ("P-A".to_string(), " s'endort en jouant ".to_string()),
            ("P-B".to_string(), "pêche tout le temps".to_string()),
            ("P-Z".to_string(), "parti".to_string()),
        ]
        .into_iter()
        .collect()
    }

    fn known(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn a_used_note_rests_every_minus_one_regular_issues() {
        // 1 in 3: used in E1, it skips E2 and E3, and is free again for E4.
        assert_eq!(rest_left("E1", "E2", &known(&["E1"]), 3), 2);
        assert_eq!(rest_left("E1", "E3", &known(&["E1", "E2"]), 3), 1);
        assert_eq!(rest_left("E1", "E4", &known(&["E1", "E2", "E3"]), 3), 0);
        // Special issues do not count, but one can use a note.
        assert_eq!(rest_left("E1", "E3", &known(&["E1", "hs:E15", "E2"]), 3), 1);
        assert_eq!(
            rest_left("hs:E15", "E3", &known(&["E1", "hs:E15", "E2"]), 3),
            1
        );
        // The same issue written again, or a draft never published: free.
        assert_eq!(rest_left("E2", "E2", &known(&["E1"]), 3), 0);
        assert_eq!(rest_left("E0", "E2", &known(&["E1"]), 3), 0);
        // 1: never resting.
        assert_eq!(rest_left("E1", "E2", &known(&["E1"]), 1), 0);
    }

    #[test]
    fn the_pool_keeps_consenting_members_and_the_rests() {
        let ch = chronicle();
        let guild = vec!["le Depleto gang".to_string(), " ".to_string()];
        assert_eq!(
            pool(&ch, &notes(), &guild, 0, &BTreeMap::new(), "E2", &[]),
            Pool::default(),
            "0 = never"
        );
        let p = pool(&ch, &notes(), &guild, 3, &BTreeMap::new(), "E2", &[]);
        // Carol refuses the AI, P-Z is unknown; the empty guild note is dropped.
        let ids: Vec<&str> = p.free.iter().map(|n| n.id.as_str()).collect();
        assert_eq!(ids, ["m:P-A", "g:le Depleto gang"]);
        assert_eq!(p.free[0].text, "s'endort en jouant");
        assert_eq!(p.free[1].who, GUILD);
        let uses: BTreeMap<String, String> = [("m:P-A".to_string(), "E1".to_string())]
            .into_iter()
            .collect();
        let p = pool(&ch, &notes(), &guild, 3, &uses, "E2", &known(&["E1"]));
        assert_eq!(p.free.len(), 1);
        assert_eq!(p.resting.len(), 1);
        assert_eq!((p.resting[0].0.who.as_str(), p.resting[0].1), ("Bis", 2));
    }

    #[test]
    fn notes_go_where_their_member_is() {
        let ch = chronicle();
        let guild = vec!["le Depleto gang".to_string()];
        let free = pool(&ch, &notes(), &guild, 1, &BTreeMap::new(), "E", &[]).free;
        let who = |l: Vec<Note>| l.into_iter().map(|n| n.who).collect::<Vec<_>>();
        assert_eq!(
            who(for_gazette(
                &brief(&ch, "Bis meurt contre un démoniste."),
                &free
            )),
            ["Bis", GUILD]
        );
        assert_eq!(
            who(for_gazette(&brief(&ch, "Carol pêche."), &free)),
            [GUILD]
        );
        let mut empty = brief(&ch, "");
        empty.facts.clear();
        assert!(for_gazette(&empty, &free).is_empty());
        let cards = crate::cards::candidates(&ch, &Default::default());
        let mine: Vec<Candidate> = cards
            .iter()
            .filter(|c| c.guid.as_deref() == Some("P-A"))
            .cloned()
            .collect();
        assert!(!mine.is_empty());
        assert_eq!(who(for_cards(&mine, &free)), ["Bis", GUILD]);
        let theirs: Vec<Candidate> = cards
            .iter()
            .filter(|c| c.ai && c.guid.as_deref() != Some("P-A"))
            .cloned()
            .collect();
        assert!(for_cards(&theirs, &free).iter().all(|n| n.guid.is_none()));
        assert!(for_cards(&[], &free).is_empty());
    }

    #[test]
    fn the_ai_says_which_note_it_used() {
        let given = vec![
            Note {
                id: "m:P-A".into(),
                who: "Bis".into(),
                guid: Some("P-A".into()),
                text: "s'endort en jouant".into(),
            },
            Note {
                id: "g:x".into(),
                who: GUILD.into(),
                guid: None,
                text: "x".into(),
            },
        ];
        let block = gazette_block(&given);
        assert!(block.contains("- N1 (Bis) : s'endort en jouant"));
        assert!(block.contains("- N2 (la guilde) : x"));
        assert!(gazette_block(&[]).is_empty() && cards_block(&[]).is_empty());
        let answer = r#"Voici {"articles": [
            {"title": "A", "clin": "n1"},
            {"title": "B", "clin": "N1"},
            {"title": "C", "clin": "N7"},
            {"title": "D"},
            {"title": "Rejeté", "clin": "N2"}]}"#;
        let used = used(answer, "articles", &given, |a| {
            a["title"].as_str() != Some("Rejeté")
        });
        assert_eq!(used, vec![given[0].clone()], "once, known, kept");
        assert!(super::used("pas de JSON", "articles", &given, |_| true).is_empty());
    }

    #[test]
    fn writing_an_issue_again_frees_what_it_used() {
        let mut uses = BTreeMap::new();
        record(&mut uses, "E1", &["m:P-A".into()]);
        record(&mut uses, "E2", &["g:x".into(), "m:P-B".into()]);
        record(&mut uses, "E2", &["m:P-B".into()]);
        let want: BTreeMap<String, String> = [
            ("m:P-A".to_string(), "E1".to_string()),
            ("m:P-B".to_string(), "E2".to_string()),
        ]
        .into_iter()
        .collect();
        assert_eq!(uses, want);
    }
}
