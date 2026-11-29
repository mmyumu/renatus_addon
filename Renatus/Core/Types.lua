-- Core/Types.lua: registry of event types, categories and provenances.
-- Adding a type = adding an entry to TYPES.
local _, ns = ...

local Types = {}
ns.Types = Types

Types.CATEGORIES = {
    { key = "progression", label = "Progression" },
    { key = "combat", label = "Combat" },
    { key = "exploration", label = "Exploration" },
    { key = "social", label = "Vie sociale" },
    { key = "pvp", label = "PvP" },
    { key = "anecdote", label = "Anecdotes" },
    { key = "gazette", label = "Gazette (courrier)" },
    { key = "album", label = "Album (boosters ouverts)" },
}

-- Provenance: never conflated (see docs/ARCHITECTURE.md §4.2).
Types.PROVENANCE = {
    OBS = { label = "Observé", color = { 0.55, 0.85, 0.55 }, help = "Détecté automatiquement par l'addon." },
    LOG = { label = "Journal de combat", color = { 0.45, 0.7, 1 }, help = "Issu d'un fichier de journal de combat (application Renatus Admin)." },
    MAN = { label = "Déclaré", color = { 1, 0.75, 0.3 }, help = "Déclaré manuellement par un membre, non vérifié automatiquement." },
    DED = { label = "Supposé", color = { 0.75, 0.75, 0.75 }, help = "Déduit par une règle : ce n'est pas un fait confirmé." },
    EXT = { label = "Armurerie", color = { 0.6, 0.8, 0.8 }, help = "Relevé sur l'armurerie publique du jeu par un officier (application d'administration)." },
    GEN = { label = "Rédaction", color = { 0.85, 0.6, 0.85 }, help = "Texte écrit par la rédaction de la gazette ; seuls les faits cités en sources font foi." },
}

-- Labels for deduced (ev.ded) and missing (ev.miss) fields.
Types.DEDUCED = {
    enemies = "Les « ennemis présents » sont ceux aperçus dans les 30 secondes avant la mort, pas forcément les tueurs.",
    finish = "Fin estimée : la session s'est terminée pendant l'expédition.",
}

local function zoneOf(ev) return ev.loc and (ev.loc.i or ev.loc.z) or nil end

local function resultText(p)
    local enemy = p.enemy or p.name or "un ennemi"
    if p.result == "win" then return "l'emporte face à " .. enemy
    elseif p.result == "loss" then return "tombe face à " .. enemy
    end
    return "affronte " .. enemy
end

local TYPES = {
    LEVEL_UP = { cat = "progression", icon = "Interface\\Icons\\Spell_Holy_SurgeOfLight", importance = 3,
        text = function(ev) return ("atteint le niveau %s"):format(tostring(ev.p.lvl or "?")) end },
    DEATH = { cat = "combat", icon = "Interface\\Icons\\Ability_Rogue_FeignDeath", importance = 2,
        text = function(ev)
            local s = "meurt"
            if ev.p.lvl then s = s .. " au niveau " .. ev.p.lvl end
            if ev.p.cause then s = s .. " (" .. ev.p.cause .. ")" end
            local k = ev.p.killer
            if type(k) == "table" and k.n then
                if k.env then
                    s = s .. ", victime de " .. k.n
                else
                    local who = k.n
                    local bits = {}
                    if k.cl then table.insert(bits, string.lower(k.cl)) end
                    if k.ra then table.insert(bits, string.lower(k.ra)) end
                    if #bits > 0 then who = who .. " (" .. table.concat(bits, " ") .. ")" end
                    s = s .. ", tué par " .. who
                    if k.sp then s = s .. " — " .. k.sp end
                end
            end
            if ev.p.enemies and #ev.p.enemies > 0 then
                s = s .. " — ennemis présents : " .. table.concat(ev.p.enemies, ", ")
            end
            return s
        end },
    BOSS_KILL = { cat = "combat", icon = "Interface\\Icons\\INV_Misc_Head_Dragon_01", importance = 4,
        text = function(ev) return "triomphe de " .. (ev.p.name or ("la rencontre n°" .. tostring(ev.p.enc or "?"))) end },
    QUEST_DONE = { cat = "progression", icon = "Interface\\Icons\\INV_Misc_Note_01", importance = 1,
        text = function(ev)
            if ev.p.title then return "termine la quête « " .. ev.p.title .. " »" end
            return "termine une quête (n°" .. tostring(ev.p.q or "?") .. ")"
        end },
    ZONE_FIRST_VISIT = { cat = "exploration", icon = "Interface\\Icons\\INV_Misc_Map_01", importance = 2,
        text = function(ev) return "découvre " .. (zoneOf(ev) or "une nouvelle contrée") end },
    EXPEDITION = { cat = "social", icon = "Interface\\Icons\\INV_Misc_Map02", importance = 4,
        text = function(ev)
            local p = ev.p
            local where = p.inst or zoneOf(ev) or "?"
            local default = (p.type == "RAID" and ("raid : " .. where))
                or (p.type == "DUNGEON" and ("expédition dans " .. where))
                or (p.type == "PVP" and ("bataille : " .. where))
                or ("expédition en " .. where)
            local s = p.title or default
            local bits = {}
            if p.duration then table.insert(bits, math.floor(p.duration / 60) .. " min") end
            if p.bosses and p.bosses > 0 then table.insert(bits, p.bosses .. " boss") end
            if p.hk and p.hk > 0 then table.insert(bits, p.hk .. " victoire(s) honorable(s)") end
            if p.deaths and p.deaths > 0 then table.insert(bits, p.deaths .. " mort(s)") end
            if #bits > 0 then s = s .. " (" .. table.concat(bits, ", ") .. ")" end
            return s
        end },
    GUILD_JOIN = { cat = "social", icon = "Interface\\Icons\\INV_Shirt_GuildTabard_01", importance = 4,
        text = function(ev) return "rejoint la guilde " .. tostring(ev.p.guild or "?") end },
    PROFESSION = { cat = "progression", icon = "Interface\\Icons\\Trade_BlackSmithing", importance = 2,
        text = function(ev) return ("atteint %s en %s"):format(tostring(ev.p.rank or "?"), tostring(ev.p.skill or "?")) end },
    -- Collectors/Crafts.lua: an odd catch, junk (q 0) or better than a fish (q 2+).
    FISH_CATCH = { cat = "progression", icon = "Interface\\Icons\\Trade_Fishing", importance = 2,
        text = function(ev)
            if tonumber(ev.p.q) == 0 then return "repêche " .. tostring(ev.p.item or "un drôle d'objet") end
            return "pêche " .. tostring(ev.p.item or "une prise rare")
        end },
    -- Collectors/Crafts.lua: a masterpiece, the first rare item of its kind this character makes.
    CRAFT = { cat = "progression", icon = "Interface\\Icons\\Trade_BlackSmithing", importance = 3,
        text = function(ev) return "fabrique de ses mains " .. tostring(ev.p.item or "un chef-d'œuvre") end },
    -- Collectors/Crafts.lua: what this character made, handed over to a guild member
    -- (p.items), or their item enchanted (p.enchant, p.on); p.money paid in the trade.
    CRAFT_ORDER = { cat = "social", icon = "Interface\\Icons\\INV_Misc_Bag_10", importance = 2,
        text = function(ev)
            local p, to = ev.p, tostring(ev.p.to or "?")
            local s
            if type(p.items) == "table" and #p.items > 0 then
                local names = {}
                for _, it in ipairs(p.items) do
                    local n = tonumber(it.n) or 1
                    names[#names + 1] = tostring(it.item) .. (n > 1 and (" x" .. n) or "")
                end
                s = ("remet à %s, fait de ses mains : %s"):format(to, table.concat(names, ", "))
                if p.enchant then s = s .. ", et lui enchante " .. tostring(p.on or "un objet") .. " (" .. tostring(p.enchant) .. ")" end
            else
                s = ("enchante %s pour %s (%s)"):format(tostring(p.on or "un objet"), to, tostring(p.enchant))
            end
            local c = tonumber(p.money)
            if c and c > 0 then
                local g, sv = math.floor(c / 10000), math.floor(c / 100) % 100
                s = s .. " (payé " .. (g > 0 and (g .. " po " .. sv .. " pa") or (sv .. " pa")) .. ")"
            end
            return s
        end },
    RARE_ITEM = { cat = "progression", icon = "Interface\\Icons\\INV_Misc_Gem_01", importance = 3,
        text = function(ev) return "obtient " .. tostring(ev.p.item or "un objet rare") end },
    ANECDOTE = { cat = "anecdote", icon = "Interface\\Icons\\INV_Scroll_03", importance = 3,
        text = function(ev) return ev.p.title or "anecdote" end },
    ENEMY_SEEN = { cat = "pvp", icon = "Interface\\Icons\\Ability_Hunter_SniperShot", importance = 1,
        text = function(ev)
            local g = ev.p.guild and (" <" .. ev.p.guild .. ">") or ""
            return "aperçoit " .. tostring(ev.p.name) .. g
        end },
    PVP_CLASH = { cat = "pvp", icon = "Interface\\Icons\\Ability_DualWield", importance = 3,
        text = function(ev)
            -- published by the editor on behalf of another member (combat log)
            if ev.p.member and ev.p.member ~= ev.n then
                return "rapporte : " .. ev.p.member .. " " .. resultText(ev.p)
            end
            return resultText(ev.p)
        end },
    -- Honorable kill (Collectors/Enemies.lua): p.name and p.guild only for the rival guild,
    -- else p.race, p.class, p.className, p.level of an unnamed enemy. prov DED: the game
    -- counted a kill without naming the victim.
    PVP_KILL = { cat = "pvp", icon = "Interface\\Icons\\INV_BannerPVP_02", importance = 3,
        text = function(ev)
            local p = ev.p
            if p.name then
                return "remporte une victoire honorable sur " .. p.name .. (p.guild and (" <" .. p.guild .. ">") or "")
            end
            local who = table.concat({ p.race or "", p.className and string.lower(p.className) or "" }, " "):gsub("^%s+", ""):gsub("%s+$", "")
            if who == "" then who = "ennemi" end
            local s = "remporte une victoire honorable sur un " .. who
            if p.level then s = s .. " de niveau " .. p.level end
            return s
        end },
    ENEMY_NOTE = { cat = "pvp", icon = "Interface\\Icons\\INV_Misc_Note_02", importance = 1,
        text = function(ev)
            if ev.p.nickname then return "surnomme " .. tostring(ev.p.name) .. " « " .. ev.p.nickname .. " »" end
            return "annote la fiche de " .. tostring(ev.p.name)
        end },
    WANTED = { cat = "pvp", icon = "Interface\\Icons\\INV_Misc_Note_06", importance = 3,
        text = function(ev) return "placarde un avis de recherche contre " .. tostring(ev.p.name) end },
    WANTED_CLOSE = { cat = "pvp", icon = "Interface\\Icons\\INV_Misc_Note_06", importance = 2,
        text = function(ev) return "lève l'avis de recherche contre " .. tostring(ev.p.name) end },
    ARTICLE = { cat = "gazette", icon = "Interface\\Icons\\INV_Misc_Note_06", importance = 3,
        text = function(ev) return "publie dans la gazette : « " .. tostring(ev.p.title) .. " »" end },
    -- Page layout of a gazette edition (UI/Newsprint.lua), published with its articles.
    EDITION = { cat = "gazette", icon = "Interface\\Icons\\INV_Misc_Note_06", importance = 0, hidden = true,
        text = function() return "met en page la gazette" end },
    -- Front-page vote: no longer offered, kept so that old events stay hidden.
    VOTE = { cat = "gazette", icon = "Interface\\Icons\\INV_Misc_Coin_01", importance = 0, hidden = true,
        text = function() return "vote pour la une" end },
    AI_CONSENT = { cat = "gazette", icon = "Interface\\Icons\\INV_Misc_Note_06", importance = 0, hidden = true,
        text = function(ev)
            return ev.p.ok and "accepte que la gazette IA parle de lui/elle" or "refuse que la gazette IA parle de lui/elle"
        end },
    -- Guild settings published by an officer (Core/GuildConfig.lua); never displayed.
    GUILD_CONFIG = { cat = "social", icon = "Interface\\Icons\\INV_Misc_Note_06", importance = 0, hidden = true,
        text = function(ev) return "modifie les réglages de la guilde" end },
    -- Rival guild roster from the armory (Core/GuildConfig.lua); never displayed.
    RIVAL_ROSTER = { cat = "pvp", icon = "Interface\\Icons\\INV_Misc_Book_09", importance = 0, hidden = true,
        text = function(ev) return "relève l'effectif de " .. tostring(ev.p.guild) .. " sur l'armurerie" end },
    -- First kill of a kind of creature by this character (Collectors/Kills.lua): p.npc, p.name,
    -- p.cls, p.lvl. The guild's bestiary in the album; never displayed.
    MOB_KILL = { cat = "album", icon = "Interface\\Icons\\Ability_Hunter_Pet_Wolf", importance = 0, hidden = true,
        text = function(ev) return "tue pour la première fois : " .. tostring(ev.p.name) end },
    -- Opening of a booster: p.n (number), p.cards (card ids), p.cv (catalogue version).
    BOOSTER_OPEN = { cat = "album", icon = "Interface\\Icons\\INV_Misc_Ticket_Tarot_Stack_01", importance = 0, hidden = true,
        text = function(ev) return "ouvre un booster" end },
    -- Card trade between members (Core/Trade.lua): p.to, p.toName, p.give, p.want (empty = gift).
    TRADE_OFFER = { cat = "album", icon = "Interface\\Icons\\INV_Misc_Ticket_Tarot_Stack_01", importance = 0, hidden = true,
        text = function(ev) return "propose un échange de cartes" end },
    -- Answer to a TRADE_OFFER (refs[1]): p.ok. From the giver, a withdrawal.
    TRADE_REPLY = { cat = "album", icon = "Interface\\Icons\\INV_Misc_Ticket_Tarot_Stack_01", importance = 0, hidden = true,
        text = function(ev) return "répond à une offre de cartes" end },
    -- Published cards of the album (Core/Album.lua): p.set (issue key), p.cards = { { id, no, s, r, n, f,
    -- cl, g, ic, npc }, ... }. Counts only if an officer published it; never displayed.
    CARD_SET = { cat = "album", icon = "Interface\\Icons\\INV_Misc_Ticket_Tarot_Stack_01", importance = 0, hidden = true,
        text = function(ev) return "publie des cartes de l'album" end },
    -- A member's card profile (Collectors/Profile.lua): race, sex, worn items (portrait on their
    -- cards), optOut (not in the others' album). Never displayed.
    CARD_PROFILE = { cat = "album", icon = "Interface\\Icons\\INV_Misc_Ticket_Tarot_Stack_01", importance = 0, hidden = true,
        text = function(ev) return "met à jour son profil de carte" end },
    -- Deletion of one of the author's own events (refs[1]); never displayed.
    TOMBSTONE = { cat = "anecdote", icon = "Interface\\Icons\\INV_Misc_QuestionMark", importance = 0, hidden = true,
        text = function() return "supprime un de ses événements" end },
    DEATH_CAUSE = { cat = "combat", icon = "Interface\\Icons\\INV_Misc_Bone_HumanSkull_01", importance = 1, hidden = true,
        text = function(ev)
            return ("rapporte, d'après son journal de combat, la mort de %s : %s"):format(
                tostring(ev.p.victim), tostring(ev.p.cause))
        end },
    -- Collectors/Feats.lua: small feats and mishaps, mostly for the gazette.
    DUEL = { cat = "pvp", icon = "Interface\\Icons\\INV_Sword_04", importance = 2,
        text = function(ev)
            local p = ev.p
            if p.fled then return ("duel : %s prend la fuite devant %s"):format(tostring(p.loser), tostring(p.winner)) end
            return ("duel : %s bat %s"):format(tostring(p.winner), tostring(p.loser))
        end },
    NEAR_DEATH = { cat = "combat", icon = "Interface\\Icons\\Spell_Holy_GuardianSpirit", importance = 2,
        text = function(ev) return ("survit de justesse (%s %% de vie)"):format(tostring(ev.p.pct or "?")) end },
    RESCUED = { cat = "combat", icon = "Interface\\Icons\\Spell_Holy_Resurrection", importance = 2,
        text = function(ev) return "revient à la vie grâce à " .. tostring(ev.p.by or "?") end },
    ROLL_EXTREME = { cat = "social", icon = "Interface\\Icons\\INV_Misc_Dice_01", importance = 1,
        text = function(ev)
            local s = "fait " .. tostring(ev.p.roll) .. " aux dés"
            if ev.p.item then s = s .. " (" .. (ev.p.kind == "need" and "besoin" or "cupidité") .. " sur " .. ev.p.item .. ")" end
            return s
        end },
    REPUTATION = { cat = "progression", icon = "Interface\\Icons\\INV_Misc_Token_ArgentDawn", importance = 2,
        text = function(ev) return ("devient %s auprès de %s"):format(tostring(ev.p.standing), tostring(ev.p.faction)) end },
    MONEY = { cat = "progression", icon = "Interface\\Icons\\INV_Misc_Coin_02", importance = 2,
        text = function(ev) return ("possède pour la première fois %s pièces d'or"):format(tostring(ev.p.gold)) end },
    MOUNT = { cat = "progression", icon = "Interface\\Icons\\Ability_Mount_RidingHorse", importance = 3,
        text = function(ev) return "obtient une monture : " .. tostring(ev.p.name) end },
    HEARTH_BIND = { cat = "exploration", icon = "Interface\\Icons\\INV_Misc_Rune_01", importance = 1,
        text = function(ev) return "lie sa pierre de foyer à " .. tostring(ev.p.place) end },
    -- Daily trivia (Collectors/Counters.lua): jumps, drunk, emotes... For the gazette only.
    COUNTERS = { cat = "social", icon = "Interface\\Icons\\INV_Misc_Note_01", importance = 0, hidden = true,
        text = function() return "tient ses compteurs du jour" end },
    -- Old facts of a member summed up (Core/Compact.lua): counts, booster snapshot, and
    -- which numbers of their log are gone for good. Never displayed.
    BILAN = { cat = "social", icon = "Interface\\Icons\\INV_Misc_Book_09", importance = 0, hidden = true,
        text = function() return "résume ses faits anciens" end },
    LETTER = { cat = "anecdote", icon = "Interface\\Icons\\INV_Letter_15", importance = 1,
        text = function(ev) return "écrit au courrier des lecteurs : « " .. tostring(ev.p.title) .. " »" end },
}
Types.TYPES = TYPES

local UNKNOWN = { cat = "social", icon = "Interface\\Icons\\INV_Misc_QuestionMark", importance = 0,
    text = function(ev) return "événement inconnu (" .. tostring(ev.k) .. ")" end }

function Types.Get(kind) return TYPES[kind] or UNKNOWN end

function Types.CategoryLabel(key)
    for _, c in ipairs(Types.CATEGORIES) do if c.key == key then return c.label end end
    return key
end

-- Raw text, without subject: "atteint le niveau 20".
function Types.Raw(ev)
    local def = Types.Get(ev.k)
    local ok, text = pcall(def.text, ev)
    if not ok or type(text) ~= "string" then text = "événement illisible (" .. tostring(ev.k) .. ")" end
    return text
end

-- Descriptive sentence. withName: "Brisépée atteint le niveau 20"; otherwise "Atteint le niveau 20".
-- Author name to display (full roster name on WoW Forever, see Store.DisplayName).
function Types.Who(ev)
    if not ev or not ev.n then return "?" end
    return ns.Store and ns.Store.DisplayName and ns.Store.DisplayName(ev.a, ev.n) or ev.n
end

function Types.Describe(ev, withName)
    local text = Types.Raw(ev)
    if withName then return Types.Who(ev) .. " " .. text end
    return (text:gsub("^%l", string.upper))
end

function Types.Zone(ev) return zoneOf(ev) end
