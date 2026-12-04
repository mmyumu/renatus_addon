//! The editor's notes: on members (a trait or an anecdote: "drinks a lot, gets lost") and on
//! the whole guild (an inside joke: "the Depleto gang"), kept in the app's settings only,
//! never sent in game. They are references for insiders, not text to copy: the AI is told
//! to allude to them, never to quote them nor tell them as facts.
//! The AI gets a note now and then, not every time, or the joke wears out: for each issue,
//! each note is drawn with a chance of 1 in `every` (0: never, 1: always); a note drawn goes
//! to ONE place of the issue, and the AI is told to use it only if it fits:
//! - a member's note: the gazette, if the facts kept name them, or one of the cards about
//!   them. Only members who agreed to the AI gazette: the others are never written by AI.
//! - a guild note: the gazette (if it has facts) or any card the AI writes.
//!
//! The draw is seeded by the issue's key, so the preview and the writing agree.

use std::collections::{BTreeMap, HashMap};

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

/// Where the notes drawn for an issue go.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Draw {
    /// (member's name or GUILD, note) given with the gazette's facts.
    pub gazette: Vec<(String, String)>,
    /// Card id -> (member's name or GUILD, note) given with that card.
    pub cards: HashMap<String, (String, String)>,
}

/// splitmix64: small and good enough to draw a few notes.
struct Rng(u64);

impl Rng {
    fn below(&mut self, n: u64) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        (z ^ (z >> 31)) % n.max(1)
    }
}

/// Seed of an issue: FNV-1a of its key.
pub fn seed(key: &str) -> u64 {
    key.bytes().fold(0xcbf2_9ce4_8422_2325, |h, b| {
        (h ^ b as u64).wrapping_mul(0x0100_0000_01b3)
    })
}

/// The notes of `notes` (GUID -> note) and `guild` drawn for an issue whose gazette is
/// `brief` and whose new cards are `cards`.
pub fn draw(
    ch: &Chronicle,
    brief: &Brief,
    cards: &[Candidate],
    notes: &BTreeMap<String, String>,
    guild: &[String],
    every: u32,
    seed: u64,
) -> Draw {
    let mut out = Draw::default();
    if every == 0 {
        return out;
    }
    let members = ch.members();
    let mut rng = Rng(seed);
    for (guid, note) in notes {
        let note = note.trim();
        let Some(name) = members.get(guid) else {
            continue;
        };
        if note.is_empty() || rng.below(every as u64) != 0 {
            continue;
        }
        let named = Names::new([name]);
        let mut places: Vec<Option<&str>> = Vec::new();
        if brief.allowed.contains(name) && brief.facts.iter().any(|f| named.find(&f.text).is_some())
        {
            places.push(None);
        }
        for c in cards {
            if c.ai
                && !out.cards.contains_key(&c.id)
                && (c.guid.as_deref() == Some(guid.as_str()) || named.find(&c.facts).is_some())
            {
                places.push(Some(&c.id));
            }
        }
        if places.is_empty() {
            continue;
        }
        let pair = (name.clone(), note.to_string());
        match places[rng.below(places.len() as u64) as usize] {
            None => out.gazette.push(pair),
            Some(id) => {
                out.cards.insert(id.to_string(), pair);
            }
        }
    }
    // After the members: adding a guild note does not change their draw.
    for note in guild {
        let note = note.trim();
        if note.is_empty() || rng.below(every as u64) != 0 {
            continue;
        }
        let mut places: Vec<Option<&str>> = Vec::new();
        if !brief.facts.is_empty() {
            places.push(None);
        }
        for c in cards {
            if c.ai && !out.cards.contains_key(&c.id) {
                places.push(Some(&c.id));
            }
        }
        if places.is_empty() {
            continue;
        }
        let pair = (GUILD.to_string(), note.to_string());
        match places[rng.below(places.len() as u64) as usize] {
            None => out.gazette.push(pair),
            Some(id) => {
                out.cards.insert(id.to_string(), pair);
            }
        }
    }
    out
}

/// The lines telling the AI about the notes drawn (empty: none).
pub fn gazette_block(traits: &[(String, String)]) -> String {
    if traits.is_empty() {
        return String::new();
    }
    let mut text = String::from(
        "Petits secrets de la rédaction : des notes sur des personnages présents dans les faits, ou sur toute la guilde (traits de caractère, anecdotes, private jokes, références que seuls les membres comprennent). Ce ne sont PAS des faits : ne les raconte jamais comme des événements, ne les cite pas dans « refs ». Ne les recopie pas telles quelles et ne les explique pas : fais-y allusion, comme un clin d'œil aux initiés. Sers-t'en au plus une fois chacune dans tout le numéro, et seulement si ça colle naturellement à un article ; sinon ignore-les.\n",
    );
    for (name, note) in traits {
        text += &format!("- {name} : {note}\n");
    }
    text
}

/// Said with a card that carries a note.
pub fn card_hint(name: &str, note: &str) -> String {
    format!(
        " (note de la rédaction sur {name}, référence pour initiés et pas un fait : « {note} » ; ne la recopie pas, glisses-y une allusion seulement si ça colle, sinon ignore-la)"
    )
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

    #[test]
    fn never_always_and_one_place_per_member() {
        let ch = chronicle();
        let notes: BTreeMap<String, String> = [
            ("P-A".to_string(), "boit beaucoup".to_string()),
            ("P-B".to_string(), "  ".to_string()),
        ]
        .into_iter()
        .collect();
        let b = brief(&ch, "Bis atteint le niveau 56.");
        assert_eq!(
            draw(&ch, &b, &[], &notes, &[], 0, 1),
            Draw::default(),
            "0 = never"
        );
        for s in 0..20 {
            let d = draw(&ch, &b, &[], &notes, &[], 1, s);
            assert_eq!(
                d.gazette,
                vec![("Bis".to_string(), "boit beaucoup".to_string())]
            );
            assert!(d.cards.is_empty());
        }
        // Not named in the facts, no card: nowhere to go.
        assert_eq!(
            draw(&ch, &brief(&ch, "Carol pêche."), &[], &notes, &[], 1, 1),
            Draw::default()
        );
        // 1 in 3: sometimes, not always.
        let hits = (0..300)
            .filter(|s| !draw(&ch, &b, &[], &notes, &[], 3, *s).gazette.is_empty())
            .count();
        assert!((50..150).contains(&hits), "{hits}");
    }

    #[test]
    fn a_card_about_the_member_can_get_the_note_but_never_both() {
        let ch = chronicle();
        let notes: BTreeMap<String, String> = [("P-A".to_string(), "boit beaucoup".to_string())]
            .into_iter()
            .collect();
        let cards = crate::cards::candidates(&ch, &Default::default());
        assert!(cards
            .iter()
            .any(|c| c.ai && c.guid.as_deref() == Some("P-A")));
        let b = brief(&ch, "Bis atteint le niveau 56.");
        let (mut in_gazette, mut on_card) = (0, 0);
        for s in 0..100 {
            let d = draw(&ch, &b, &cards, &notes, &[], 1, s);
            assert_eq!(d.gazette.len() + d.cards.len(), 1, "one place per issue");
            in_gazette += d.gazette.len();
            on_card += d.cards.len();
        }
        assert!(in_gazette > 0 && on_card > 0);
    }

    #[test]
    fn a_guild_note_goes_to_the_gazette_or_any_card_and_leaves_members_alone() {
        let ch = chronicle();
        let notes: BTreeMap<String, String> = [("P-A".to_string(), "boit beaucoup".to_string())]
            .into_iter()
            .collect();
        let guild = vec!["le Depleto gang".to_string(), " ".to_string()];
        let cards = crate::cards::candidates(&ch, &Default::default());
        // About no one: the facts need not name anybody.
        let b = brief(&ch, "Carol pêche.");
        let (mut in_gazette, mut on_card) = (0, 0);
        for s in 0..100 {
            let d = draw(&ch, &b, &cards, &BTreeMap::new(), &guild, 1, s);
            assert_eq!(d.gazette.len() + d.cards.len(), 1, "one place per note");
            let (who, note) = d.gazette.first().or(d.cards.values().next()).unwrap();
            assert_eq!((who.as_str(), note.as_str()), (GUILD, "le Depleto gang"));
            in_gazette += d.gazette.len();
            on_card += d.cards.len();
        }
        assert!(in_gazette > 0 && on_card > 0);
        // No facts, no card: nowhere to go.
        let mut empty = brief(&ch, "");
        empty.facts.clear();
        assert_eq!(
            draw(&ch, &empty, &[], &BTreeMap::new(), &guild, 1, 1),
            Draw::default()
        );
        assert_eq!(draw(&ch, &b, &cards, &notes, &guild, 0, 1), Draw::default());
        // The members' draw does not move when guild notes are added.
        let b = brief(&ch, "Bis atteint le niveau 56.");
        for s in 0..50 {
            let alone = draw(&ch, &b, &[], &notes, &[], 3, s);
            let with = draw(&ch, &b, &[], &notes, &guild, 3, s);
            assert!(alone.gazette.iter().all(|t| with.gazette.contains(t)));
        }
        assert_eq!(cleaned_guild(guild), vec!["le Depleto gang".to_string()]);
    }
}
