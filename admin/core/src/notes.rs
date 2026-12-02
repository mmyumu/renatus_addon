//! The editor's notes on members (a character trait: "drinks a lot, gets lost"), kept in
//! the app's settings only, never sent in game. The AI gets a note now and then, not every
//! time, or the joke wears out: for each issue, each noted member is drawn with a chance of
//! 1 in `every` (0: never, 1: always); a member drawn gives their note to ONE place of the
//! issue (the gazette, if the facts kept name them, or one of the cards about them), and
//! the AI is told to use it only if it fits.
//! Only members who agreed to the AI gazette: the others are never written by the AI.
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
    /// (member's name, note) given with the gazette's facts.
    pub gazette: Vec<(String, String)>,
    /// Card id -> (member's name, note) given with that card.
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

/// The notes of `notes` (GUID -> note) drawn for an issue whose gazette is `brief` and
/// whose new cards are `cards`.
pub fn draw(
    ch: &Chronicle,
    brief: &Brief,
    cards: &[Candidate],
    notes: &BTreeMap<String, String>,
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
    out
}

/// The lines telling the AI about the notes drawn (empty: none).
pub fn gazette_block(traits: &[(String, String)]) -> String {
    if traits.is_empty() {
        return String::new();
    }
    let mut text = String::from(
        "Petits secrets de la rédaction : des traits de caractère de personnages présents dans les faits. Ce ne sont PAS des faits : ne les raconte jamais comme des événements, ne les cite pas dans « refs ». Sers-t'en au plus une fois dans tout le numéro, en clin d'œil, et seulement si ça colle naturellement à un article ; sinon ignore-les.\n",
    );
    for (name, note) in traits {
        text += &format!("- {name} : {note}\n");
    }
    text
}

/// Said with a card that carries a note.
pub fn card_hint(name: &str, note: &str) -> String {
    format!(
        " (trait de caractère de {name}, pas un fait : « {note} » ; à glisser seulement si ça colle, sinon ignore-le)"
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
            draw(&ch, &b, &[], &notes, 0, 1),
            Draw::default(),
            "0 = never"
        );
        for s in 0..20 {
            let d = draw(&ch, &b, &[], &notes, 1, s);
            assert_eq!(
                d.gazette,
                vec![("Bis".to_string(), "boit beaucoup".to_string())]
            );
            assert!(d.cards.is_empty());
        }
        // Not named in the facts, no card: nowhere to go.
        assert_eq!(
            draw(&ch, &brief(&ch, "Carol pêche."), &[], &notes, 1, 1),
            Draw::default()
        );
        // 1 in 3: sometimes, not always.
        let hits = (0..300)
            .filter(|s| !draw(&ch, &b, &[], &notes, 3, *s).gazette.is_empty())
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
            let d = draw(&ch, &b, &cards, &notes, 1, s);
            assert_eq!(d.gazette.len() + d.cards.len(), 1, "one place per issue");
            in_gazette += d.gazette.len();
            on_card += d.cards.len();
        }
        assert!(in_gazette > 0 && on_card > 0);
    }
}
