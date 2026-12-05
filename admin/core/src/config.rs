//! Admin app settings, saved as JSON (app config folder, or --config for the CLI).

use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

/// Bounds of `max_articles`: below 2 there is no edition, above 10 the AI's answer gets
/// long enough to hit the timeout.
pub const ARTICLES_RANGE: (usize, usize) = (2, 10);

/// Settings used to write an edition (articles, layout, album cards).
#[derive(Debug, Clone)]
pub struct GazetteOptions<'a> {
    pub command: &'a [String],
    pub timeout: std::time::Duration,
    pub template: &'a str,
    pub max_articles: usize,
    /// Gazette prompt template (gazette::PROMPT unless the settings replace it).
    pub prompt: &'a str,
    /// The exact request to send instead of building it from `prompt` (edited by hand
    /// in the window's preview).
    pub request: Option<&'a str>,
    /// The editor's notes on members (GUID -> note), given to the AI where they may fit,
    /// resting `note_every` - 1 issues after being used (notes.rs).
    pub notes: &'a std::collections::BTreeMap<String, String>,
    /// The editor's notes on the whole guild (inside jokes), with the same rest.
    pub guild_notes: &'a [String],
    pub note_every: u32,
    /// Note id -> the issue that last used it (notes.rs).
    pub note_uses: &'a std::collections::BTreeMap<String, String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Config {
    /// The `_forever_` folder.
    pub wow_path: Option<PathBuf>,
    /// Account folder under WTF/Account (None: the only one with Renatus data).
    pub account: Option<String>,
    /// Rival guild: armory link or guild name (EU PvP realm).
    pub rival: String,
    /// Folder of hand-written .md articles.
    pub articles_dir: Option<PathBuf>,
    /// Command reading the prompt on stdin and printing the answer.
    pub llm_command: Vec<String>,
    pub llm_timeout_secs: u64,
    /// Write the week's AI gazette by itself (once per week).
    pub auto_gazette: bool,
    /// Gazette layout: a name from edition::TEMPLATES, or "auto" (the AI chooses).
    pub gazette_template: String,
    /// Most articles the AI may write for one edition (bounded: see `gazette_options`).
    pub max_articles: usize,
    /// Custom gazette prompt template; empty: the built-in gazette::PROMPT (which then
    /// follows the app's updates).
    pub gazette_prompt: String,
    /// After each /reload: combat-log deaths, then the armory once a day.
    pub auto: bool,
    /// Last armory refresh (Unix seconds).
    pub last_armory: Option<i64>,
    /// Also install test versions of Renatus_Admin.
    pub test_channel: bool,
    /// Discord webhook the gazette is posted to (empty: none). A secret: whoever has it
    /// can post under the gazette's name, so it is never printed.
    pub discord_webhook: String,
    /// Post by itself to Discord each issue published in game (and update it when an
    /// article is corrected or withdrawn).
    pub discord_auto: bool,
    /// The editor's notes on members, by GUID (a character trait the AI may use now and
    /// then: notes.rs). Kept here only, never sent in game.
    pub member_notes: std::collections::BTreeMap<String, String>,
    /// The editor's notes on the whole guild (inside jokes, anecdotes: notes.rs). Kept here
    /// only, never sent in game.
    pub guild_notes: Vec<String>,
    /// A note the AI used rests during the N - 1 regular issues after it: at most once
    /// in N issues (0: never given, 1: never resting).
    pub note_every: u32,
    /// Note id -> the issue that last used it (notes.rs).
    pub note_uses: std::collections::BTreeMap<String, String>,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            wow_path: None,
            account: None,
            rival: String::new(),
            articles_dir: None,
            llm_command: crate::llm::default_command(),
            llm_timeout_secs: 600,
            auto_gazette: false,
            gazette_template: "auto".into(),
            max_articles: crate::gazette::MAX_ARTICLES,
            gazette_prompt: String::new(),
            auto: true,
            last_armory: None,
            test_channel: false,
            discord_webhook: String::new(),
            discord_auto: true,
            member_notes: Default::default(),
            guild_notes: Vec::new(),
            note_every: 3,
            note_uses: Default::default(),
        }
    }
}

impl Config {
    /// Missing or unreadable file: defaults (the app must always start).
    pub fn load(path: &Path) -> Self {
        fs::read_to_string(path)
            .ok()
            .and_then(|text| serde_json::from_str(&text).ok())
            .unwrap_or_default()
    }

    /// Writes through a temporary file so a crash never leaves a truncated file.
    pub fn save(&self, path: &Path) -> Result<(), String> {
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        let tmp = path.with_extension("json.tmp");
        let text = serde_json::to_string_pretty(self).map_err(|e| e.to_string())?;
        fs::write(&tmp, text).map_err(|e| e.to_string())?;
        fs::rename(&tmp, path).map_err(|e| e.to_string())
    }

    /// What writing an edition needs from the settings, with the limits kept in bounds
    /// (the file can be edited by hand).
    pub fn gazette_options(&self) -> GazetteOptions<'_> {
        GazetteOptions {
            command: &self.llm_command,
            timeout: std::time::Duration::from_secs(self.llm_timeout_secs),
            template: &self.gazette_template,
            max_articles: self.max_articles.clamp(ARTICLES_RANGE.0, ARTICLES_RANGE.1),
            prompt: self.gazette_prompt(),
            request: None,
            notes: &self.member_notes,
            guild_notes: &self.guild_notes,
            note_every: self.note_every,
            note_uses: &self.note_uses,
        }
    }

    /// Records the editor's notes a gazette issue used (notes.rs: they rest).
    pub fn record_notes(&mut self, proposal: &crate::ops::Proposal) {
        if let Some((edition, used)) = &proposal.note_uses {
            crate::notes::record(&mut self.note_uses, edition, used);
        }
    }

    /// The gazette prompt template in use. A custom one without `{facts}` (edited by hand
    /// in the file) falls back to the built-in one.
    pub fn gazette_prompt(&self) -> &str {
        if self.gazette_prompt.trim().is_empty()
            || crate::gazette::check_template(&self.gazette_prompt).is_err()
        {
            crate::gazette::PROMPT
        } else {
            &self.gazette_prompt
        }
    }

    pub fn paths(&self) -> Option<crate::paths::WowPaths> {
        self.wow_path
            .as_ref()
            .map(|p| crate::paths::WowPaths::new(p.clone(), self.account.clone()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gazette_limits_stay_in_bounds() {
        let mut c = Config::default();
        assert_eq!(
            c.gazette_options().max_articles,
            crate::gazette::MAX_ARTICLES
        );
        c.max_articles = 0;
        assert_eq!(c.gazette_options().max_articles, ARTICLES_RANGE.0);
        c.max_articles = 99;
        assert_eq!(c.gazette_options().max_articles, ARTICLES_RANGE.1);
        // An older settings file without the new field keeps the default.
        let old: Config = serde_json::from_str(r#"{"rival": "X"}"#).unwrap();
        assert_eq!(old.max_articles, crate::gazette::MAX_ARTICLES);
    }

    #[test]
    fn custom_gazette_prompt_needs_the_facts() {
        let mut c = Config::default();
        assert_eq!(c.gazette_options().prompt, crate::gazette::PROMPT);
        c.gazette_prompt = "Numéro spécial Noël.\n{facts}".into();
        assert_eq!(c.gazette_options().prompt, c.gazette_prompt);
        c.gazette_prompt = "Sans les faits".into();
        assert_eq!(c.gazette_options().prompt, crate::gazette::PROMPT);
    }
}
