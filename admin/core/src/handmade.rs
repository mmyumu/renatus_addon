//! Album cards written by hand by the editor (name, series, rarity, text, picture), outside
//! the rules of cards.rs and without the AI. They wait in Press.lua as their own CARD_SET
//! (not tied to an issue) and an officer publishes them in game like any card set.
//!
//! The picture is one of what the addon's cards already show (Core/Album.lua fromPayload):
//! a member (their GUID: 3D portrait in their own gear, or race portrait and class emblem),
//! a creature (npc id: 3D model), an item (item id: its icon) or an icon by name. A member
//! who asked not to be in the others' album (CARD_PROFILE optOut) cannot be pictured.

use serde::Deserialize;
use serde_json::{json, Value};

use crate::cards::{self, MAX_NAME, MAX_TEXT};
use crate::chronicle::{num_of, str_of, Chronicle};

/// Guild series a hand-made card may go in (Album.SERIES, family "guild").
pub const SERIES: &[(&str, &str)] = &[
    ("faits", "Faits divers"),
    ("legends", "Légendes"),
    ("expeditions", "Exploits"),
    ("members", "Membres"),
    ("une", "À la une"),
    ("sworn", "Avis de recherche"),
    ("butin", "Butin"),
    ("peche", "Pêche"),
    ("artisanat", "Artisanat"),
    ("mobs", "Bestiaire de la guilde"),
    ("terreurs", "Terreurs"),
    ("founders", "Fondateurs"),
];

pub const RARITIES: &[&str] = &["common", "uncommon", "rare", "epic", "legendary"];

/// Series whose cards carry a force and an endurance (cards::Candidate::fighter).
const FIGHTERS: &[&str] = &["members", "founders", "sworn", "mobs", "terreurs"];

/// A card as the editor writes it. `member`: a member's name (or GUID) to picture; else
/// `npc`, `item` or `icon`, the first one given wins. Nothing: the series' default picture.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct HandCard {
    pub name: String,
    pub text: String,
    pub series: String,
    pub rarity: String,
    pub member: Option<String>,
    pub npc: Option<i64>,
    pub item: Option<i64>,
    pub icon: Option<String>,
}

/// A member the editor may picture.
#[derive(Debug, Clone, serde::Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Member {
    pub guid: String,
    pub name: String,
    pub class: Option<String>,
    /// Asked not to be in the others' album: cannot be pictured.
    pub opt_out: bool,
}

/// Members known from the journal (authors), by name, with their latest class.
pub fn members(ch: &Chronicle) -> Vec<Member> {
    let out_of_album = cards::opted_out(ch);
    let mut latest: std::collections::BTreeMap<String, (f64, String, Option<String>)> =
        Default::default();
    for e in ch.all() {
        let (Some(a), Some(n)) = (str_of(e, "a"), str_of(e, "n")) else {
            continue;
        };
        if !a.starts_with("Player-") {
            continue;
        }
        let t = num_of(e, "t");
        let entry = latest
            .entry(a.to_string())
            .or_insert((f64::MIN, n.to_string(), None));
        if t >= entry.0 {
            entry.0 = t;
            entry.1 = n.to_string();
            if let Some(c) = str_of(e, "c") {
                entry.2 = Some(c.to_string());
            }
        } else if entry.2.is_none() {
            entry.2 = str_of(e, "c").map(str::to_string);
        }
    }
    let mut list: Vec<Member> = latest
        .into_iter()
        .map(|(guid, (_, name, class))| Member {
            opt_out: out_of_album.contains(&guid),
            guid,
            name,
            class,
        })
        .collect();
    list.sort_by_key(|m| m.name.to_lowercase());
    list
}

pub fn find_member<'a>(list: &'a [Member], who: &str) -> Option<&'a Member> {
    let who = who.trim();
    list.iter()
        .find(|m| m.guid == who)
        .or_else(|| list.iter().find(|m| m.name.eq_ignore_ascii_case(who)))
        .or_else(|| {
            list.iter()
                .find(|m| m.name.to_lowercase() == who.to_lowercase())
        })
        // the journal keeps the first name: "Bis Milah" is "Bis"
        .or_else(|| {
            let first = who.split_whitespace().next()?.to_lowercase();
            list.iter().find(|m| m.name.to_lowercase() == first)
        })
}

/// One card checked and turned into a CARD_SET entry (without its number).
fn card(c: &HandCard, members: &[Member], id: String) -> Result<Value, String> {
    let name = c.name.trim();
    let text = c.text.trim();
    let label = if name.is_empty() { "(sans nom)" } else { name };
    if name.is_empty() || name.chars().count() > MAX_NAME {
        return Err(format!(
            "« {label} » : nom vide ou de plus de {MAX_NAME} caractères."
        ));
    }
    if text.chars().count() > MAX_TEXT {
        return Err(format!(
            "« {label} » : texte de {} caractères, {MAX_TEXT} au plus.",
            text.chars().count()
        ));
    }
    let series = if c.series.trim().is_empty() {
        "faits"
    } else {
        c.series.trim()
    };
    if !SERIES.iter().any(|(k, _)| *k == series) {
        return Err(format!("« {label} » : série inconnue ({series})."));
    }
    let rarity = if c.rarity.trim().is_empty() {
        "common"
    } else {
        c.rarity.trim()
    };
    if !RARITIES.contains(&rarity) {
        return Err(format!("« {label} » : rareté inconnue ({rarity})."));
    }
    let mut v = json!({"id": id, "s": series, "r": rarity, "n": name, "f": text});
    let mut class = None;
    if let Some(who) = c.member.as_deref().filter(|w| !w.trim().is_empty()) {
        let m = find_member(members, who)
            .ok_or_else(|| format!("« {label} » : membre inconnu ({who})."))?;
        if m.opt_out {
            return Err(format!(
                "« {label} » : {} a demandé à ne pas être dans l'album des autres.",
                m.name
            ));
        }
        v["g"] = json!(m.guid);
        if let Some(cl) = &m.class {
            v["cl"] = json!(cl);
            class = Some(cl.clone());
        }
    } else if let Some(npc) = c.npc.filter(|n| *n > 0) {
        v["npc"] = json!(npc);
    } else if let Some(item) = c.item.filter(|n| *n > 0) {
        v["itm"] = json!(item);
    } else if let Some(icon) = c.icon.as_deref().map(str::trim).filter(|i| !i.is_empty()) {
        let icon = icon
            .trim_start_matches("Interface\\Icons\\")
            .trim_start_matches("interface/icons/");
        if icon.len() > 80
            || !icon
                .chars()
                .all(|ch| ch.is_ascii_alphanumeric() || ch == '_')
        {
            return Err(format!("« {label} » : nom d'icône invalide ({icon})."));
        }
        v["ic"] = json!(icon);
    }
    if FIGHTERS.contains(&series) {
        let (fo, en) = cards::default_stats(rarity, class.as_deref());
        v["fo"] = json!(fo);
        v["en"] = json!(en);
    }
    Ok(v)
}

/// The hand-made cards as one CARD_SET (split if too big), numbered after every card
/// published or waiting; `now` makes their ids and set unique. All or nothing: the first
/// card refused gives its reason and nothing is made.
pub fn items(
    ch: &Chronicle,
    pending: &[Value],
    list: &[HandCard],
    now: i64,
) -> Result<Vec<Value>, String> {
    if list.is_empty() {
        return Err("Aucune carte.".into());
    }
    let members = members(ch);
    let (_, last) = cards::published(ch, pending);
    let mut out = Vec::new();
    for (i, c) in list.iter().enumerate() {
        let mut v = card(c, &members, format!("H:{now}:{}", i + 1))?;
        v["no"] = json!(last + 1 + i as i64);
        out.push(v);
    }
    let set = format!("main-{now}");
    Ok(cards::pack(out, &set, "cards", |n| {
        format!("{n} carte(s) faite(s) main")
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Map;

    fn chronicle() -> Chronicle {
        let events: Map<String, Value> = [
            json!({"id": "Player-1-A:1", "a": "Player-1-A", "n": "Bis Milah", "c": "HUNTER", "k": "LEVEL_UP", "t": 10, "vis": "G", "p": {}}),
            json!({"id": "Player-1-B:1", "a": "Player-1-B", "n": "Carol", "c": "MAGE", "k": "CARD_PROFILE", "t": 10, "vis": "G", "p": {"optOut": true}}),
            json!({"id": "Player-1-A:2", "a": "Player-1-A", "n": "Bis Milah", "k": "CARD_SET", "t": 12, "vis": "G", "p": {"set": "x", "cards": [{"id": "M:1", "no": 41, "s": "members", "r": "common", "n": "x"}]}}),
        ]
        .into_iter()
        .map(|e| (e["id"].as_str().unwrap().to_string(), e))
        .collect();
        let saved = json!({"RenatusDB": {"events": events}});
        Chronicle::from_saved(saved.as_object().unwrap())
    }

    #[test]
    fn numbered_after_published_with_member_art() {
        let ch = chronicle();
        let list = vec![
            HandCard {
                name: "Navigateur".into(),
                text: "A traversé Dun Morogh en ligne droite.".into(),
                series: "expeditions".into(),
                rarity: "rare".into(),
                member: Some("bis milah".into()),
                ..Default::default()
            },
            HandCard {
                name: "Gueule de bois".into(),
                series: "mobs".into(),
                icon: Some("INV_Drink_05".into()),
                ..Default::default()
            },
        ];
        let items = items(&ch, &[], &list, 100).unwrap();
        assert_eq!(items.len(), 1);
        assert_eq!(items[0]["kind"], "CARD_SET");
        assert_eq!(items[0]["p"]["set"], "main-100");
        let cards = items[0]["p"]["cards"].as_array().unwrap();
        assert_eq!(cards[0]["no"], 42);
        assert_eq!(cards[0]["g"], "Player-1-A");
        assert_eq!(cards[0]["cl"], "HUNTER");
        assert!(cards[0].get("fo").is_none(), "not a fighter series");
        assert_eq!(cards[1]["no"], 43);
        assert_eq!(cards[1]["r"], "common");
        assert_eq!(cards[1]["ic"], "INV_Drink_05");
        assert_eq!(
            cards[1]["fo"].as_i64().unwrap() + cards[1]["en"].as_i64().unwrap(),
            4
        );
    }

    #[test]
    fn refuses_opted_out_unknown_and_too_long() {
        let ch = chronicle();
        let one = |c: HandCard| items(&ch, &[], &[c], 1);
        let base = HandCard {
            name: "X".into(),
            ..Default::default()
        };
        assert!(one(HandCard {
            member: Some("Carol".into()),
            ..base.clone()
        })
        .unwrap_err()
        .contains("pas être dans l'album"));
        assert!(one(HandCard {
            member: Some("Personne".into()),
            ..base.clone()
        })
        .is_err());
        assert!(one(HandCard {
            text: "a".repeat(MAX_TEXT + 1),
            ..base.clone()
        })
        .is_err());
        assert!(one(HandCard {
            series: "est".into(),
            ..base.clone()
        })
        .is_err());
        assert!(one(HandCard {
            icon: Some("../x".into()),
            ..base.clone()
        })
        .is_err());
        assert!(one(base).is_ok());
    }
}
