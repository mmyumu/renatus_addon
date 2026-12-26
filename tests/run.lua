-- tests/run.lua: run from the repository root with `lua tests/run.lua`.
package.path = "./tests/?.lua;" .. package.path
local Stub = require("wow_stub")
local print = print -- the stub replaces the print global

local ROOT, NAME = "Renatus", "Renatus"
local passed, failed = 0, 0

local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("  ok   " .. name)
    else
        failed = failed + 1
        print("  FAIL " .. name .. "\n       " .. tostring(err))
    end
end

-- Separate deaths: two PLAYER_DEAD within Store.DEATH_TWIN seconds are one (pet classes).
local function die(n)
    for i = 1, n or 1 do
        if i > 1 then Stub.advance(6) end
        Stub.fire("PLAYER_DEAD")
    end
end

local function eq(actual, expected, msg)
    if actual ~= expected then
        error((msg or "") .. " attendu=" .. tostring(expected) .. " obtenu=" .. tostring(actual), 2)
    end
end

-- The AI consent is on by default and announced at login (one shared event). Tests that
-- are not about it start with a character who said no, so event numbering stays simple;
-- opts.consent = "default" keeps the real default.
local function withConsent(opts)
    opts = opts or {}
    if opts.consent ~= "default" and opts.savedChar == nil then
        opts.savedChar = { schema = 1, exportConsent = false, consentChosen = true }
    end
    return opts
end

-- A member already said what they hold of this character (Store.Confirm), unless
-- opts.alone: its shared events are numbered and sent at once, as before pending events.
local function confirmed(ns, opts)
    if not (opts and opts.alone) then ns.Sync.Confirm() end
    return ns
end

local function boot(opts)
    local S = Stub.reset(withConsent(opts))
    local ns = confirmed(Stub.loadAddon(ROOT, NAME), opts)
    for _, line in ipairs(S.printed) do
        if line:find("erreur") then error("erreur au chargement : " .. line, 2) end
    end
    return ns, S
end

-- Renatus + Renatus_Admin (officers' addon). Returns ns, admin namespace, stub state.
local function bootAdmin(opts)
    local S = Stub.reset(withConsent(opts))
    local ns, A = Stub.loadAddon(ROOT, NAME, { { "Renatus_Admin", "Renatus_Admin" } })
    confirmed(ns, opts)
    for _, line in ipairs(S.printed) do
        if line:find("erreur") then error("erreur au chargement : " .. line, 2) end
    end
    return ns, A, S
end

local function soundName(entry) return entry.path:match("([%w_]+)%.ogg$") end

local function familyOf(ns, sound)
    for family, list in pairs(ns.Voice.FAMILIES) do
        for _, s in ipairs(list) do if s == sound then return family end end
    end
end

print("Voice / Renacoach")

test("les 34 sons references existent sur disque", function()
    local ns = boot({ specIndex = 1 })
    local count = 0
    for _, list in pairs(ns.Voice.FAMILIES) do
        for _, s in ipairs(list) do
            count = count + 1
            local f = io.open(ROOT .. "/Voice/Sounds/" .. s .. ".ogg", "rb")
            assert(f, "fichier manquant : " .. s)
            f:close()
        end
    end
    eq(count, 34, "nombre de sons")
end)

test("desactive par defaut : aucun son en combat", function()
    local ns, S = boot({ specIndex = 1 })
    eq(ns.char.voice.enabled, false)
    S.inCombat = true
    Stub.fire("PLAYER_REGEN_DISABLED")
    Stub.advance(10)
    eq(#S.played, 0, "sons joues")
end)

test("guerrier protection (Retail) : memes familles que Renacoach", function()
    local ns = boot({ class = "WARRIOR", specIndex = 3, specRole = "TANK" })
    eq(table.concat(ns.Voice:GetCombatFamilies(), ","), "fightGeneric,fightTank,fightMelee")
    eq(#ns.Voice:CollectSounds(ns.Voice:GetCombatFamilies()), 18)
end)

test("chasseur Precision : distance (correction du bug)", function()
    local ns = boot({ class = "HUNTER", specIndex = 2, specRole = "DAMAGER" })
    eq(ns.Voice.characterType, "ranged")
end)

test("Forever sans specialisations : repli generique + type de classe", function()
    local ns = boot({ class = "HUNTER", specIndex = nil,
        unknownEvents = { PLAYER_SPECIALIZATION_CHANGED = true, ACTIVE_TALENT_GROUP_CHANGED = true } })
    eq(table.concat(ns.Voice:GetCombatFamilies(), ","), "fightGeneric,fightRanged")
    assert(ns.unsupportedEvents.PLAYER_SPECIALIZATION_CHANGED, "evenement absent non signale")
end)

test("GetSpecialization qui plante : pas d'erreur, repli sur le role de groupe", function()
    local ns = boot({ class = "DRUID", specIndex = "error", groupRole = "HEALER" })
    eq(table.concat(ns.Voice:GetCombatFamilies(), ","), "fightGeneric,fightHealer")
end)

test("entree en combat puis repliques periodiques (proba 1)", function()
    local ns, S = boot({ class = "WARRIOR", specIndex = 1 })
    ns.Voice:SetEnabled(true)
    S.inCombat = true
    S.randomValue = 0 -- math.random() < probability always true
    Stub.fire("PLAYER_REGEN_DISABLED")
    eq(familyOf(ns, soundName(S.played[1])), "startFight")
    Stub.advance(3.05)
    eq(#S.played, 2, "une replique de combat apres 3 s")
    assert(familyOf(ns, soundName(S.played[2])):match("^fight"), "famille de combat attendue")
    eq(S.played[2].channel, "Ambience")
end)

test("bouton Tester : jamais au hasard, la derniere replique entendue en combat", function()
    local ns, S = boot({ class = "WARRIOR", specIndex = 1 })
    -- Before any fight: always the same sample line, even when spammed, module off or on.
    for _ = 1, 5 do ns.UI.Options.PlaySample() end
    SlashCmdList.RENATUS("voice test")
    eq(#S.played, 6)
    for _, p in ipairs(S.played) do eq(soundName(p), ns.Voice.SAMPLE, "toujours la replique d'exemple") end
    -- A line heard in combat becomes the one the button replays.
    ns.Voice:SetEnabled(true)
    S.inCombat = true
    S.randomValue = 0
    Stub.fire("PLAYER_REGEN_DISABLED")
    Stub.advance(3.05)
    local heard = soundName(S.played[#S.played])
    eq(ns.char.voice.lastHeard, heard)
    S.inCombat = false
    ns.UI.Options.PlaySample()
    ns.UI.Options.PlaySample()
    eq(soundName(S.played[#S.played]), heard)
    eq(soundName(S.played[#S.played - 1]), heard)
end)

test("tirage au-dessus de la probabilite : pas de replique periodique", function()
    local ns, S = boot({ specIndex = 1 })
    ns.Voice:SetEnabled(true)
    S.inCombat = true
    S.randomValue = 0.995
    Stub.fire("PLAYER_REGEN_DISABLED")
    Stub.advance(9.1)
    eq(#S.played, 1, "seulement startFight")
end)

test("mort : la replique de fin de combat ne coupe pas celle de mort", function()
    local ns, S = boot({ specIndex = 1 })
    ns.Voice:SetEnabled(true)
    S.inCombat = true
    Stub.fire("PLAYER_REGEN_DISABLED")
    S.dead = true
    Stub.fire("PLAYER_DEAD")
    S.inCombat = false
    Stub.fire("PLAYER_REGEN_ENABLED")
    eq(#S.played, 2)
    eq(familyOf(ns, soundName(S.played[2])), "death")
end)

test("hors combat : plus de repliques periodiques", function()
    local ns, S = boot({ specIndex = 1 })
    ns.Voice:SetEnabled(true)
    S.randomValue = 0
    S.inCombat = true
    Stub.fire("PLAYER_REGEN_DISABLED")
    S.inCombat = false
    Stub.fire("PLAYER_REGEN_ENABLED")
    local n = #S.played
    Stub.advance(10)
    eq(#S.played, n)
end)

test("famille coupee : jamais jouee", function()
    local ns, S = boot({ specIndex = 1 })
    ns.Voice:SetEnabled(true)
    ns.char.voice.families.startFight = false
    S.inCombat = true
    Stub.fire("PLAYER_REGEN_DISABLED")
    eq(#S.played, 0)
end)

test("ducking : volume abaisse puis restaure", function()
    local ns, S = boot({ specIndex = 1, cvars = { Sound_SFXVolume = "0.8" } })
    ns.Voice:SetEnabled(true)
    ns.Voice:Play("death")
    eq(S.cvars.Sound_SFXVolume, "0.25")
    eq(ns.db.voiceDuck.previous, "0.8")
    Stub.advance(5)
    eq(tonumber(S.cvars.Sound_SFXVolume), 0.8)
    eq(ns.db.voiceDuck.previous, nil)
end)

test("crash pendant un ducking : volume restaure au chargement suivant", function()
    local _, S = boot({ specIndex = 1, cvars = { Sound_SFXVolume = "0.25" },
        savedAccount = { schema = 1, voiceDuck = { previous = "0.7" } } })
    eq(S.cvars.Sound_SFXVolume, "0.7")
end)

test("reglages conserves entre deux sessions", function()
    local ns = boot({ specIndex = 1 })
    ns.char.voice.enabled = true
    ns.char.voice.probability = 0.2
    local saved = RenatusCharDB
    local ns2 = boot({ specIndex = 1, savedChar = saved })
    eq(ns2.char.voice.enabled, true)
    eq(ns2.char.voice.probability, 0.2)
    eq(ns2.char.voice.interval, 3, "valeur par defaut completee")
end)

test("/renacoach on et /renatus voice off", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENACOACH("on")
    eq(ns.char.voice.enabled, true)
    SlashCmdList.RENATUS("voice off")
    eq(ns.char.voice.enabled, false)
    SlashCmdList.RENATUS("voice prob 0.3")
    eq(ns.char.voice.probability, 0.3)
end)

print("Core")

test("EventBus : un abonne qui plante n'empeche pas les autres", function()
    local ns = boot({ specIndex = 1 })
    local got = 0
    Renatus.Subscribe("X", function() error("boom") end)
    Renatus.Subscribe("X", function(v) got = v end)
    eq(ns.EventBus.Publish("X", 42), 2)
    eq(got, 42)
end)

test("une seule globale exposee en dehors des commandes slash", function()
    boot({ specIndex = 1 })
    for _, name in ipairs({ "OnLoad", "UpdateCombat", "PlayRandomSound", "DuckCombatSounds",
        "RestoreCombatSounds", "GetSpecInfos", "ConcatenateLists", "GetCharacterType", "playerClassID" }) do
        eq(rawget(_G, name), nil, "globale " .. name)
    end
    assert(type(Renatus) == "table")
end)


print("Collecteurs")

local function eventsOf(ns, kind)
    local out = {}
    for _, ev in pairs(ns.db.events) do if ev.k == kind then table.insert(out, ev) end end
    return out
end

-- Same, newest first (sequence number).
local function newestOf(ns, kind)
    local out = eventsOf(ns, kind)
    table.sort(out, function(a, b) return a.s > b.s end)
    return out
end

test("passage de niveau : un evenement prive, observe, avec lieu", function()
    local ns = boot({ specIndex = 1 })
    ns.char.privacy.progression = "P"
    Stub.fire("PLAYER_LEVEL_UP", 21)
    local list = eventsOf(ns, "LEVEL_UP")
    eq(#list, 1)
    local ev = list[1]
    eq(ev.p.lvl, 21)
    eq(ev.prov, "OBS")
    eq(ev.vis, "P")
    eq(ev.id, "Player-1-ABC:p1")
    eq(ev.loc.z, "Forêt d'Elwynn")
    eq(ev.loc.xy[1], 500)
    eq(ev.g, "Les Testeurs-Forever")
end)

test("confidentialite : partage avec la guilde par defaut, anciens personnages migres", function()
    local ns = boot({ specIndex = 1 })
    for _, cat in ipairs(ns.Types.CATEGORIES) do eq(ns.char.privacy[cat.key], "G", cat.key) end
    Stub.fire("PLAYER_LEVEL_UP", 21)
    eq(eventsOf(ns, "LEVEL_UP")[1].vis, "G")
    -- character saved before the new default: "P" becomes "G", "OFF" is kept, told once
    local ns2, S = boot({ specIndex = 1, savedChar = { schema = 1, exportConsent = false, consentChosen = true,
        privacy = { progression = "P", combat = "OFF", pvp = "G" } } })
    eq(ns2.char.privacy.progression, "G"); eq(ns2.char.privacy.combat, "OFF"); eq(ns2.char.privacy.pvp, "G")
    eq(ns2.char.privacy.album, "G", "categorie absente : nouveau defaut")
    eq(ns2.char.schema, 2)
    local told = false
    for _, line in ipairs(S.printed) do if line:find("partagés avec la guilde par défaut") then told = true end end
    assert(told, "message au chargement")
    -- next login: no migration, no message, a private choice is kept
    ns2.char.privacy.progression = "P"
    local _, S3 = boot({ specIndex = 1, savedAccount = RenatusDB, savedChar = RenatusCharDB })
    eq(RenatusCharDB.privacy.progression, "P")
    for _, line in ipairs(S3.printed) do assert(not line:find("par défaut"), "message une seule fois") end
end)

test("categorie desactivee : rien n'est enregistre", function()
    local ns = boot({ specIndex = 1 })
    ns.char.privacy.progression = "OFF"
    Stub.fire("PLAYER_LEVEL_UP", 21)
    eq(#eventsOf(ns, "LEVEL_UP"), 0)
end)

test("categorie Guilde : sequence publique", function()
    local ns = boot({ specIndex = 1 })
    ns.char.privacy.combat = "G"
    Stub.fire("PLAYER_DEAD")
    local ev = eventsOf(ns, "DEATH")[1]
    eq(ev.id, "Player-1-ABC:1")
    eq(ev.vis, "G")
    eq(ev.miss[1], "killer")
end)

test("evenements persistants apres rechargement, sans doublon", function()
    local ns = boot({ specIndex = 1 })
    Stub.fire("PLAYER_LEVEL_UP", 21)
    local savedA, savedC = RenatusDB, RenatusCharDB
    local ns2 = boot({ specIndex = 1, savedAccount = savedA, savedChar = savedC })
    eq(#eventsOf(ns2, "LEVEL_UP"), 1)
    Stub.fire("PLAYER_LEVEL_UP", 22)
    eq(#eventsOf(ns2, "LEVEL_UP"), 2)
    eq(ns2.Store.Insert(eventsOf(ns2, "LEVEL_UP")[1]), false, "reinsertion refusee")
end)

test("boss : seulement en cas de victoire, nom secret ignore", function()
    local ns = boot({ specIndex = 1 })
    Stub.fire("ENCOUNTER_END", 1094, "Edwin VanCleef", 1, 5, 0)
    eq(#eventsOf(ns, "BOSS_KILL"), 0)
    Stub.fire("ENCOUNTER_END", 1094, { secret = true }, 1, 5, 1)
    local ev = eventsOf(ns, "BOSS_KILL")[1]
    eq(ev.p.enc, 1094)
    eq(ev.p.name, nil)
    assert(ev.occ:match("^ENC:1094:"), "cle d'occurrence")
end)

test("premiere visite de zone : la zone de connexion ne compte pas", function()
    local ns, S = boot({ specIndex = 1 })
    eq(#eventsOf(ns, "ZONE_FIRST_VISIT"), 0)
    S.mapID, S.zone = 1436, "Marche de l'Ouest"
    Stub.fire("ZONE_CHANGED_NEW_AREA")
    Stub.fire("ZONE_CHANGED_NEW_AREA")
    eq(#eventsOf(ns, "ZONE_FIRST_VISIT"), 1)
end)

test("entree en guilde : pas a l'installation, oui ensuite", function()
    local ns, S = boot({ specIndex = 1 })
    Stub.advance(11)
    Stub.fire("PLAYER_GUILD_UPDATE")
    eq(#eventsOf(ns, "GUILD_JOIN"), 0)
    S.guild = "Les Nouveaux"
    Stub.fire("PLAYER_GUILD_UPDATE")
    eq(#eventsOf(ns, "GUILD_JOIN"), 1)
end)

print("Vues (donnees de demo)")

local function demo()
    local ns = boot({ specIndex = 1 })
    ns.char.ui.demo = true
    return ns, ns.Store.Dataset()
end

test("agregation : VanCleef = une seule ligne, 3 membres confirmes", function()
    local ns, ds = demo()
    local items = ns.Views.Aggregate(ns.Views.Filter(ds.events, { kind = "BOSS_KILL" }))
    eq(#items, 1)
    eq(#items[1].authors, 3)
end)

test("agregation : meme boss a 2 jours d'ecart = deux lignes", function()
    local ns = boot({ specIndex = 1 })
    local a = { id = "A:1", a = "A", n = "A", t = 1000, k = "BOSS_KILL", occ = "ENC:1:x", p = {} }
    local b = { id = "B:1", a = "B", n = "B", t = 1000 + 2 * 86400, k = "BOSS_KILL", occ = "ENC:1:x", p = {} }
    eq(#ns.Views.Aggregate({ b, a }), 2)
end)

test("titres officieux selon des regles explicites", function()
    local ns, ds = demo()
    local members = ns.Views.Members(ds)
    local titles = {}
    for _, m in ipairs(members) do
        for _, t in ipairs(m.titles) do titles[m.name .. ":" .. t.title] = true end
    end
    assert(titles["Tobias:Habitué du cimetière"], "Tobias")
    assert(titles["Vespérine:Explorateur infatigable"], "Vesperine")
end)

test("Wanted : bilan ventile par provenance, ennemi jure", function()
    local ns, ds = demo()
    local posters, enemies = ns.Views.Wanted(ds)
    eq(#posters, 3)
    local gorbash
    for _, e in ipairs(enemies) do if e.name == "Gorbash" then gorbash = e end end
    eq(gorbash.losses.LOG, 3)
    eq(gorbash.losses.MAN, 1)
    eq(gorbash.sworn, true)
    eq(gorbash.presentAtDeaths, 1)
end)

test("aventures partagees", function()
    local ns, ds = demo()
    local _, byGuid = ns.Views.Members(ds)
    local bri
    for guid, m in pairs(byGuid) do if m.name == "Brisépée" then bri = guid end end
    local shared = ns.Views.Shared(ds, ds.me, bri)
    eq(shared.bosses, 1)
    eq(shared.expeditions, 1)
end)

test("album : booster deterministe, 10 cartes", function()
    local ns, ds = demo()
    local cards = ns.Album.Catalogue(ds)
    local a = ns.Album.BoosterContents(cards, "X:booster:1")
    local b = ns.Album.BoosterContents(cards, "X:booster:1")
    local c = ns.Album.BoosterContents(cards, "X:booster:2")
    eq(#a, 10)
    local same, differs = true, false
    for i = 1, 10 do
        if a[i].id ~= b[i].id then same = false end
        if a[i].id ~= c[i].id then differs = true end
    end
    assert(same, "meme identifiant -> meme contenu")
    assert(differs, "identifiants differents -> contenus differents")
end)

test("album : booster, une rarete minimum par emplacement, parfois plus haut", function()
    local ns, ds = demo()
    local A = ns.Album
    local cards = A.Catalogue(ds)
    local R = A.RARITY_INDEX
    local min = { 1, 1, 1, 1, 1, 1, 1, R.uncommon, R.uncommon, R.rare }
    local got, lucky, upgraded = { 0, 0, 0, 0, 0 }, 0, 0
    local n = 2000
    for b = 1, n do
        local rares = 0
        for i, c in ipairs(A.BoosterContents(cards, "X:booster:" .. b)) do
            local idx = R[c.rarity]
            assert(idx >= min[i], ("booster %d, carte %d : %s"):format(b, i, c.rarity))
            got[idx] = got[idx] + 1
            if idx >= R.rare then rares = rares + 1 end
            if i <= 7 and idx >= R.rare then upgraded = upgraded + 1 end
        end
        if rares >= 2 then lucky = lucky + 1 end
    end
    -- per booster: ~6 commons, ~2.5 uncommons, ~1.25 rare, ~0.3 epic, ~0.05 legendary
    local per = function(i) return got[i] / n end
    assert(per(1) > 5.6 and per(1) < 6.3, "communes " .. per(1))
    assert(per(2) > 2.2 and per(2) < 2.8, "peu communes " .. per(2))
    assert(per(3) > 1.1 and per(3) < 1.45, "rares " .. per(3))
    assert(per(4) > 0.22 and per(4) < 0.37, "epiques " .. per(4))
    assert(per(5) > 0.03 and per(5) < 0.09, "legendaires " .. per(5))
    assert(lucky > n * 0.38 and lucky < n * 0.55, "environ 46 % avec deux rares ou mieux : " .. lucky)
    assert(upgraded > 0, "une rare peut sortir a la place d'une commune")
end)

test("album : cartes brillantes (tirage, identifiants, regle, orphelines)", function()
    local ns, ds = demo()
    local A = ns.Album
    local cards = A.Catalogue(ds)
    -- the rate never changes which cards come out, only their finish
    local shinies, seen = 0, 0
    for n = 1, 400 do
        local plain = A.BoosterContents(cards, "X:booster:" .. n)
        local none = A.BoosterContents(cards, "X:booster:" .. n, 0)
        local some = A.BoosterContents(cards, "X:booster:" .. n, 20)
        local again = A.BoosterContents(cards, "X:booster:" .. n, 20)
        for i = 1, #plain do
            assert(not plain[i].shiny and not none[i].shiny, "sans taux : aucune brillante")
            eq(A.BaseId(some[i].id), plain[i].id, "meme carte")
            eq(some[i].id, again[i].id, "deterministe")
            seen = seen + 1
            if some[i].shiny then
                shinies = shinies + 1
                eq(some[i].id, plain[i].id .. "+"); eq(some[i].rarity, plain[i].rarity); eq(some[i].name, plain[i].name)
                assert(not plain[i].shiny, "la carte du catalogue reste normale")
            end
        end
    end
    assert(shinies > seen / 40 and shinies < seen / 10, ("environ 1 sur 20 : %d / %d"):format(shinies, seen))
    for _, card in ipairs(A.BoosterContents(cards, "X:booster:1", 1)) do assert(card.shiny, "1 sur 1 : toutes") end
    -- ids
    eq(A.BaseId("B-001+"), "B-001"); eq(select(2, A.BaseId("B-001+")), true); eq(select(2, A.BaseId("B-001")), false)
    eq(select(1, A.Copies({ ["B-001"] = 2, ["B-001+"] = 1 }, "B-001+")), 2)
    eq(select(2, A.Copies({ ["B-001"] = 2, ["B-001+"] = 1 }, "B-001")), 1)
    -- a shiny id is known wherever its card is
    local id = cards[1].id
    local shiny = A.Find(ds, id .. "+")
    assert(shiny and shiny.shiny, "trouvee"); eq(shiny.name, cards[1].name); eq(shiny.baseId, id)
    assert(not A.Find(ds, "inconnue+"), "carte inconnue")
    assert(not A.Find(ds, id).shiny, "la normale reste normale")
    -- a shiny copy is never an orphan of its own; an orphan shows once with its shiny copy
    eq(#A.Orphans(ds, cards, { [id .. "+"] = 1 }), 0)
    local orphans = A.Orphans(ds, cards, { ["Z:gone"] = 1, ["Z:gone+"] = 2 })
    eq(#orphans, 1); eq(orphans[1].id, "Z:gone")
    -- rule: default 1 in 20, 0 = none, kept by both forms, described
    eq(A.Rule(nil).shiny, 20); eq(A.Rule({ day = 1, bonus = 1, cap = 5 }).shiny, 20, "regle d'avant les brillantes")
    eq(A.Rule({ day = 1, cap = 5, src = {}, shiny = 0 }).shiny, 0, "0 = 0")
    eq(A.Rule({ day = 1, cap = 5, src = {}, shiny = 500 }).shiny, 500, "pas de limite haute")
    eq(A.Expand({ day = 1, bonus = 1, cap = 5, shiny = 7 }).shiny, 7)
    assert(A.DescribeRule({ day = 1, cap = 5, src = {}, shiny = 7 }):find("1 carte sur 7"))
    assert(A.DescribeRule({ day = 1, cap = 5, src = {}, shiny = 0 }):find("Pas de carte brillante"))
end)

test("recherche dans le journal", function()
    local ns, ds = demo()
    eq(#ns.Views.Filter(ds.events, { search = "vancleef" }), 3)
end)

print("Interface")

local function openAllTabs(ns)
    for _, tab in ipairs(ns.UI.tabs) do
        ns.UI.Open(tab.key)
        eq(ns.UI.current, tab.key)
    end
end

test("tous les onglets s'ouvrent (donnees reelles vides)", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("")
    assert(RenatusMainFrame:IsShown(), "fenetre ouverte")
    openAllTabs(ns)
    eq(#ns.UI.tabs, 5, "gazette, album + 3 journaux (pas de journal de guilde) ; les reglages sont dans les Options")
    eq(ns.UI.tabs[1].key, "gazette"); eq(ns.UI.tabs[2].key, "album"); eq(ns.UI.tabs[3].key, "wanted")
    eq(ns.UI.tabs[3].group, "main", "tableau de chasse en grand, sous l'album")
    assert(RenatusMainFrame.journalsLabel, "section journaux")
end)

test("tous les onglets s'ouvrent (demo) et se remplissent", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    openAllTabs(ns)
    local f = RenatusMainFrame
    assert(#f.containers.journal.list.items > 5, "journal rempli")
    eq(f.containers.guild, nil, "pas de journal de guilde : les faits des autres passent par la gazette")
    assert(#f.containers.members.list.items >= 9, "membres")
end)

test("membres : morts et victoires honorables separees entre monde ouvert et champs de bataille", function()
    local ns = boot({ specIndex = 1, roster = { { name = "Testeur", rank = 1 }, { name = "Bob", rank = 5 } } })
    local guid, s = "Player-1-BOB", 0
    local function death(p, loc)
        s = s + 1
        ns.Store.Insert({ v = 1, id = guid .. ":" .. s, a = guid, n = "Bob", s = s, k = "DEATH", t = 1000 + s, vis = "G",
            g = ns.Context.GuildKey(), p = p, loc = loc })
    end
    death({ lvl = 30, killer = { n = "Loup affamé", npc = 299 } })
    death({ lvl = 30 })
    death({ lvl = 30, killer = { n = "Gorbash", pl = true } })
    death({ lvl = 30, enemies = { "Ladou" } })
    death({ lvl = 30, killer = { n = "Gorbash", pl = true } }, { z = "Goulet des Chanteguerres", it = "pvp" })
    death({ lvl = 30 }, { z = "Arène", it = "arena" })
    death({ lvl = 30, killer = { n = "Ours", npc = 1 } }, { z = "Goulet des Chanteguerres", it = "pvp" })
    local function fact(k, p)
        s = s + 1
        ns.Store.Insert({ v = 1, id = guid .. ":" .. s, a = guid, n = "Bob", s = s, k = k, t = 1000 + s, vis = "G",
            g = ns.Context.GuildKey(), p = p })
    end
    fact("PVP_KILL", { race = "Orc" })
    fact("EXPEDITION", { type = "PVP", inst = "Goulet des Chanteguerres", hk = 7 })
    fact("EXPEDITION", { type = "PVP", inst = "Goulet des Chanteguerres", hk = 3 })
    fact("PVP_CLASH", { name = "Gorbash", enemy = "Gorbash", result = "win" })
    fact("PVP_CLASH", { name = "Gorbash", enemy = "Gorbash", result = "loss" })
    local bob
    for _, m in ipairs(ns.Views.Members(ns.Store.Dataset())) do if m.name == "Bob" then bob = m end end
    eq(bob.stats.pvp, 2, "victoires PvP : victoire honorable et affrontement gagne")
    eq(bob.stats.pvpBg, 10, "victoires honorables en champ de bataille")
    eq(bob.stats.deaths, 2, "PvE"); eq(bob.stats.deathsPvp, 2, "PvP"); eq(bob.stats.deathsBg, 3, "BG")
    ns.UI.Open("members")
    local c = RenatusMainFrame.containers.members
    c.selected = "Bob"; c:Refresh()
    local st = c.profile.stats
    eq(st.pvpBg.value:GetText(), 10); eq(st.deaths.value:GetText(), 2); eq(st.deathsPvp.value:GetText(), 2); eq(st.deathsBg.value:GetText(), 3)
    eq(c.profile.recent, nil, "plus de derniers faits marquants")
    -- open-world PvP history: no battleground, newest first
    local items = c.profile.pvp.items
    eq(#items, 5, "2 morts PvP, 1 victoire honorable, 2 affrontements")
    for _, ev in ipairs(items) do assert(not (ev.loc and ev.loc.it), "pas de champ de bataille") end
    eq(items[1].k, "PVP_CLASH"); eq(items[#items].k, "DEATH")
    local row = c.profile.pvp.rows[#items].text:GetText()
    assert(row:find("Tué par Gorbash"), row)
    assert(c.profile.pvpTitle:GetText():find("2 victoire%(s%), 3 défaite%(s%)"), c.profile.pvpTitle:GetText())
end)

test("tableau de chasse : affiches, registre, fiche", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    ns.UI.Open("wanted")
    local c = RenatusMainFrame.containers.wanted
    -- overview first: rival guild, score, most feared, news, shortcut to the posters
    eq(c.view, "home")
    assert(c.home:IsShown() and not c.posters:IsShown(), "accueil par defaut")
    eq(c.home.guild:GetText(), "<Les Crocs de Sang>")
    assert(c.home.hordeScore.score:GetText():find("–"), "score contre la Horde")
    assert(c.home.rivalScore.score:GetText():find("–"), "score contre la guilde rivale")
    local top = c.home.rivals.list.rows[1]
    assert(top:IsShown() and top.item and top.item.rival, "le plus redoute de la guilde rivale")
    local killer = c.home.killers.list.rows[1]
    assert(killer:IsShown() and ns.Views.Total(killer.item.losses) > 0, "ceux qui nous ont vaincus")
    assert(c.home.news.list.rows[1].line:GetText() ~= "", "nouvelles du front")
    -- our honorable kills show too, named (rival guild) or anonymous
    local named, anonymous = {}, 0
    for _, item in ipairs(c.home.news.list.items) do
        if item.ev.k == "PVP_KILL" then
            if item.e then named[item.e.key] = true else anonymous = anonymous + 1 end
        end
    end
    assert(named.lysandra and named.brisecorne, "victoires nommees, guilde rivale ou non")
    eq(anonymous, 1, "victoire comptee sans nom")
    local first = c.home.news.list.rows[1].line:GetText()
    assert(first:find("Tobias a tué |c%x+un ennemi|r"), first)
    top:Click()
    assert(c.detailFrame:IsShown() and not c.home:IsShown(), "fiche depuis l'accueil")
    c.detail = nil; c:Refresh()
    -- a mini poster opens that very poster on the board, framed
    local mini = c.home.wanted.minis[1]
    assert(mini:IsShown() and mini.poster, "mini avis")
    mini:Click()
    eq(c.view, "posters")
    eq(c.posters.items[1].poster.ev.id, mini.poster.ev.id)
    assert(c.posters.items[1].focus[1]:IsShown() and not c.posters.items[2].focus[1]:IsShown(), "avis encadre")
    -- registry: every enemy, or the rival guild only
    c:SetView("registry")
    assert(c.rivalFilter:IsShown(), "filtre visible dans le registre")
    local all = #c.registry.items
    c.rivalFilter:Click()
    local only = c.registry.items
    assert(#only > 0 and #only < all, "filtre guilde rivale")
    for _, e in ipairs(only) do assert(e.rival, e.key) end
    c.rivalFilter:Click()
    eq(#c.registry.items, all)
    -- the box filters every view of the board, scores excepted
    c.rivalFilter:Click()
    c:SetView("home")
    assert(c.rivalFilter:IsShown() and c.rivalFilter:GetChecked(), "case sur la vue d'ensemble")
    for _, item in ipairs(c.home.news.list.items) do assert(item.e and item.e.rival, "nouvelles : guilde rivale seulement") end
    for _, e in ipairs(c.home.killers.list.items) do assert(e.rival, e.key) end
    assert(c.home.hordeScore.score:GetText():find("–"), "score contre la Horde garde")
    c:SetView("posters")
    for _, f in ipairs(c.posters.items) do
        if f.poster then assert(f.poster.enemy and f.poster.enemy.rival, "avis : guilde rivale seulement") end
    end
    c.rivalFilter:Click()
    c:SetView("home")
    assert(c.home.postersLink.label:GetText():find("Tout voir"), c.home.postersLink.label:GetText())
    c.home.postersLink:Click()
    eq(c.view, "posters")
    eq(c.posters.items[1].poster ~= nil, true)
    c.posters.items[1]:Click()
    assert(c.detailFrame:IsShown(), "fiche affichee")
    c.view = "registry"; c.detail = nil; c:Refresh()
    assert(c.registry:IsShown() and #c.registry.items == 5, "registre (Brisecorne, hors guilde rivale)")
end)

test("gazette : article et sources", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    ns.UI.Open("gazette")
    local c = RenatusMainFrame.containers.gazette
    assert(c.current, "article selectionne")
    c.paper.sources:Click()
    assert(c.showSources, "sources affichees")
end)

test("album : force et endurance des creatures, bonus des objets", function()
    local ns = boot({ specIndex = 1 })
    local A = ns.Album
    local byId = {}
    for _, c in ipairs(ns.Cards.LIST) do byId[c.id] = c end
    local fo, en, item = A.Stats(byId["AZ:donjons:ragnaros"])
    eq(fo, 11); eq(en, 10); eq(item, false)
    fo, en, item = A.Stats(byId["AZ:tresors:potion"])
    eq(fo, 0); eq(en, 2); eq(item, true, "objet")
    eq(A.Stats(byId["AZ:est:elwynn"]), nil, "un lieu n'a pas de stats")
    -- guild cards: the rule (budget by rarity, split by class), unless the set gives them
    fo, en = A.Stats({ series = "members", rarity = "epic", class = "MAGE" })
    eq(fo, 8); eq(en, 5)
    eq(A.Stats({ series = "faits", rarity = "rare" }), nil, "un fait divers n'a pas de stats")
    local ev = { t = 1, p = { set = "x" } }
    local c = A.FromPayload({ id = "M:G:rare", n = "Dakey", r = "rare", s = "members", fo = 7, en = 2 }, ev)
    fo, en = A.Stats(c)
    eq(fo, 7); eq(en, 2)
    c = A.FromPayload({ id = "M:G:rare", n = "Dakey", r = "rare", s = "members", fo = 40, en = 2 }, ev)
    eq(c.fo, nil, "hors bornes : ignore")
end)

test("album : ouvrir un booster en demo", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    ns.UI.Open("album")
    local ds = ns.Store.Dataset()
    local before = ds.boosters
    RenatusMainFrame.containers.album.booster:Click()
    eq(ds.boosters, before - 1)
end)

local function chat(S, event, msg, ...)
    local out = { msg, ... }
    for _, fn in ipairs(S.chatFilters[event] or {}) do
        local res = { fn(nil, event, unpack(out)) }
        if res[1] then return nil end
        if #res > 1 then out = { select(2, unpack(res)) } end
    end
    return unpack(out)
end

local function textShown(S, prefix)
    for _, w in ipairs(S.frames) do
        if w.kind == "FontString" and type(w.text) == "string" and w.text:sub(1, #prefix) == prefix then return true end
    end
    return false
end

test("cartes partagees : texte envoye, lien colore a l'arrivee, carte ouverte au clic", function()
    local ns, S = boot({ specIndex = 1 })
    local L = ns.CardLink
    local elwynn = ns.Album.Find(ns.Store.Dataset(), "AZ:est:elwynn")
    eq(elwynn.name, "Forêt d'Elwynn")
    local text = L.Text(elwynn)
    eq(text, "[Renatus: Forêt d'Elwynn #AZ:est:elwynn]")
    eq(L.Text({ id = "X:avec espace", name = "x" }), nil, "id non transportable")
    eq(L.Text({ id = "M:G:rare", name = "Da]key|r" }), "[Renatus: Dakeyr #M:G:rare]", "nom nettoye")
    -- on arrival: a link coloured by rarity, the other arguments passed through
    local msg, author, lang = chat(S, "CHAT_MSG_GUILD", "regarde " .. text .. " !", "Dakey", "Commun")
    eq(msg, "regarde |cffd1d1d1|Hgarrmission:renatus:AZ:est:elwynn|h[Forêt d'Elwynn]|h|r !")
    eq(author, "Dakey"); eq(lang, "Commun")
    eq(chat(S, "CHAT_MSG_WHISPER", "rien a voir"), "rien a voir", "message ordinaire intact")
    local secret = { secret = true }
    eq(chat(S, "CHAT_MSG_SAY", secret), secret, "valeur secrete : pas touchee")
    -- unknown card here (another guild): neutral colour, a line in the chat on click
    msg = chat(S, "CHAT_MSG_WHISPER", "[Renatus: Inconnu #M:Player-9-XYZ:epic]")
    eq(msg, "|cffd4a017|Hgarrmission:renatus:M:Player-9-XYZ:epic|h[Inconnu]|h|r")
    SetItemRef("garrmission:renatus:M:Player-9-XYZ:epic", "[Inconnu]", "LeftButton")
    assert(S.printed[#S.printed]:find("pas dans ton catalogue"), "explique")
    assert(not RenatusMainFrame or not RenatusMainFrame:IsShown(), "rien d'ouvert")
    -- known card: the window opens on it, large
    SetItemRef("garrmission:renatus:AZ:est:elwynn", "[Forêt d'Elwynn]", "LeftButton")
    assert(RenatusMainFrame:IsShown(), "fenetre ouverte")
    assert(textShown(S, "Tu ne l'as pas encore"), "zoom avec sa ligne")
    -- other links: ignored
    local before = #S.printed
    SetItemRef("item:1234", "[Epee]", "LeftButton")
    eq(#S.printed, before)
    -- shift-click on the link: passed on in the chat box
    S.shift, S.chatBox = true, "vise "
    SetItemRef("garrmission:renatus:AZ:est:elwynn", "[Forêt d'Elwynn]", "LeftButton")
    eq(S.chatBox, "vise " .. text)
    for _, line in ipairs(S.printed) do assert(not line:find("erreur") and not line:find("lien de carte"), line) end
end)

test("cartes partagees : maj-clic sur une carte de l'album", function()
    local ns, S = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    ns.Store.Dataset().collection["AZ:est:elwynn"] = 2
    ns.UI.Open("album")
    local c = RenatusMainFrame.containers.album
    c.series = "est"
    c:Refresh()
    local f
    for _, card in ipairs(c.cards) do if card.card and card.card.id == "AZ:est:elwynn" then f = card end end
    assert(f and f.owned, "carte possedee affichee")
    -- chat box open: the text goes in it, no zoom
    S.shift, S.chatBox = true, ""
    f:Click()
    eq(S.chatBox, "[Renatus: Forêt d'Elwynn #AZ:est:elwynn]")
    assert(not textShown(S, "Clique pour refermer"), "pas de zoom")
    -- no chat box: one opens with it
    S.chatBox = nil
    f:Click()
    eq(S.chatBox, "[Renatus: Forêt d'Elwynn #AZ:est:elwynn]")
    -- plain click: the zoom
    S.shift = false
    f:Click()
    assert(textShown(S, "Clique pour refermer. Maj-clic"), "zoom")
end)

test("voix : la case des Options active le module", function()
    local ns, S = boot({ specIndex = 1, settingsApi = true })
    S.settings.byVar.Renatus_voice:SetValue(true)
    eq(ns.char.voice.enabled, true)
    S.settings.byVar.Renatus_voiceProbability:SetValue(0.8)
    eq(ns.char.voice.probability, 0.8)
    S.settings.byVar.Renatus_voiceFamily_death:SetValue(false)
    eq(ns.char.voice.families.death, false)
end)

test("formulaires : anecdote manuelle marquee 'declare'", function()
    local ns = boot({ specIndex = 1 })
    ns.UI.Open("journal")
    for _, open in pairs(ns.UI.Dialogs) do if open ~= ns.UI.Dialogs.Open then open() end end
    local ev = ns.Store.AddManual("ANECDOTE", { title = "Test" })
    eq(ev.prov, "MAN")
    eq(ev.src, "M")
    eq(ns.db.events[ev.id], ev)
end)

test("formulaire en demo : rien n'est sauvegarde", function()
    local ns = boot({ specIndex = 1 })
    ns.char.ui.demo = true
    ns.Store.AddManual("ANECDOTE", { title = "Test" })
    eq(ns.Store.Count(), 0)
end)


print("Voix : specialisations (Retail / Forever)")

test("spe reconnue par identifiant : guerrier Protection (73) = tank corps a corps", function()
    local ns = boot({ class = "WARRIOR", specIndex = 3, specID = 73, specRole = "TANK" })
    eq(table.concat(ns.Voice:GetCombatFamilies(), ","), "fightGeneric,fightTank,fightMelee")
end)

test("chasseur : Precision (254) distance, Survie (255) corps a corps", function()
    eq(boot({ class = "HUNTER", specIndex = 2, specID = 254 }).Voice.characterType, "ranged")
    eq(boot({ class = "HUNTER", specIndex = 3, specID = 255 }).Voice.characterType, "melee")
end)

test("spe inconnue (Forever) : role de la spe garde, type par la classe ou rien", function()
    local ns = boot({ class = "DRUID", specIndex = 2, specID = 9999, specRole = "HEALER" })
    eq(ns.Voice.role, "HEALER")
    eq(ns.Voice.characterType, nil, "druide : pas de devinette")
    eq(table.concat(ns.Voice:GetCombatFamilies(), ","), "fightGeneric,fightHealer")
end)

test("reglage manuel du role et du style", function()
    local ns = boot({ class = "SHAMAN", specIndex = nil })
    ns.char.voice.roleOverride = "HEALER"
    ns.char.voice.typeOverride = "caster"
    ns.Voice:RebuildPools()
    eq(table.concat(ns.Voice:GetCombatFamilies(), ","), "fightGeneric,fightHealer,fightCaster")
    eq(ns.Voice.roleSource, "manuel")
end)

print("Synchronisation")

local ALICE = { guid = "Player-1-AAA", name = "Alice" }
local BOB = { guid = "Player-1-BBB", name = "Bob" }
local CAROL = { guid = "Player-1-CCC", name = "Carol" }

-- Complete messages (chunks reassembled) sent by the current client.
local function decodeSent(ns, sent)
    local out, acc = {}, nil
    for _, m in ipairs(sent) do
        local tag, body = m.msg:sub(1, 1), m.msg:sub(2)
        if tag == "S" then table.insert(out, ns.Serialize.Decode(body))
        elseif tag == "F" then acc = { body }
        elseif tag == "M" then table.insert(acc, body)
        elseif tag == "L" then table.insert(acc, body); table.insert(out, ns.Serialize.Decode(table.concat(acc))); acc = nil end
    end
    return out
end

local function ops(ns, sent, op)
    local out = {}
    for _, m in ipairs(decodeSent(ns, sent)) do if m.o == op then table.insert(out, m) end end
    return out
end

test("serialisation : aller-retour, caracteres speciaux, entree invalide", function()
    local ns = boot({ specIndex = 1 })
    local v = { a = "x;y~z\n|é", n = -3.25, big = 1795000000, t = true, f = false, list = { 1, "deux", { 3 } } }
    local text = ns.Serialize.Encode(v)
    assert(not text:find("\n"), "pas de saut de ligne brut")
    local back = ns.Serialize.Decode(text)
    eq(back.a, v.a); eq(back.n, -3.25); eq(back.big, 1795000000); eq(back.t, true); eq(back.f, false)
    eq(back.list[2], "deux"); eq(back.list[3][1], 3)
    eq(ns.Serialize.Encode(v), text, "deterministe")
    eq(ns.Serialize.Decode("{s1;"), nil)
    eq(ns.Serialize.Decode("zzz"), nil)
    eq(ns.Serialize.Decode(text .. "x"), nil)
end)

test("serialisation : entiers au-dela de 2^31 avec le %d 32 bits de WoW (version du catalogue)", function()
    local ns = boot({ specIndex = 1 })
    -- WoW's Lua: %d refuses integers beyond 32 bits ("integer overflow attempting to store")
    local realFormat = string.format
    string.format = function(fmt, ...)
        local args = { ... }
        local i = 0
        for spec in fmt:gmatch("%%[%-%d%.]*(%a)") do
            i = i + 1
            local v = args[i]
            if spec == "d" and type(v) == "number" and (v >= 2 ^ 31 or v < -2 ^ 31) then
                error("integer overflow attempting to store " .. realFormat("%.0f", v))
            end
        end
        return realFormat(fmt, ...)
    end
    local ok, text = pcall(ns.Serialize.Encode, { cv = 2547948506, neg = -3000000000, t = 1795300000, n = 5, x = 1.5 })
    string.format = realFormat
    assert(ok and text, "encodage refuse : " .. tostring(text))
    local back = ns.Serialize.Decode(text)
    eq(back.cv, 2547948506); eq(back.neg, -3000000000); eq(back.t, 1795300000); eq(back.n, 5); eq(back.x, 1.5)
end)

test("evenement public diffuse, evenement prive jamais", function()
    local ns, S = boot({ specIndex = 1, me = ALICE })
    ns.char.privacy.combat = "G"
    ns.char.privacy.progression = "P"
    Stub.fire("PLAYER_DEAD")
    Stub.fire("PLAYER_LEVEL_UP", 21)       -- progression: private
    Stub.advance(2)
    local es = ops(ns, S.sent, "E")
    eq(#es, 1)
    eq(es[1].e.k, "DEATH")
    eq(es[1].e.vis, "G")
    for _, m in ipairs(S.sent) do
        eq(m.channel, "GUILD"); eq(m.prefix, "Renatus")
        assert(not m.msg:find("LEVEL_UP"), "evenement prive envoye !")
    end
end)

test("reception : evenement insere, verifie (recu de l'auteur), visible dans Guilde", function()
    local nsA, SA = boot({ specIndex = 1, me = ALICE })
    nsA.char.privacy.combat = "G"
    Stub.fire("PLAYER_DEAD")
    Stub.advance(2)
    local sent = SA.sent
    local ns = boot({ specIndex = 1, me = BOB })
    Stub.deliver(sent, "Alice-Forever")
    local ev = ns.db.events["Player-1-AAA:1"]
    assert(ev, "evenement recu")
    eq(ev.n, "Alice")
    eq(ev.rx.direct, true)
    local ds = ns.Store.Dataset()
    eq(#ns.Views.Filter(ds.events, { guild = ds.guildKey }), 1)
end)

test("reception : nom complet de Forever (Alice Liddell) = recu directement de l'auteur", function()
    local nsA, SA = boot({ specIndex = 1, me = ALICE })
    nsA.char.privacy.combat = "G"
    Stub.fire("PLAYER_DEAD")
    Stub.advance(2)
    local ns = boot({ specIndex = 1, me = BOB })
    Stub.deliver(SA.sent, "Alice Liddell-Forever")
    local ev = ns.db.events["Player-1-AAA:1"]
    eq(ev.rx.by, "Alice Liddell"); eq(ev.rx.direct, true)
    eq(ns.db.monitor.sync.received, 1)
end)

test("message long (article) : decoupe en morceaux <= 255 octets et reassemble", function()
    local ns, S = boot({ specIndex = 1, me = ALICE })
    local body = string.rep("La rédaction s'étonne ; ~ encore. ", 60)
    local ev = ns.Store.Add("ARTICLE", { title = "Long", body = body }, { vis = "G", prov = "GEN", noExp = true })
    Stub.advance(20)
    assert(#S.sent > 5, "plusieurs morceaux")
    local nsB = boot({ specIndex = 1, me = BOB })
    Stub.deliver(S.sent, "Alice-Forever")
    eq(nsB.db.events[ev.id].p.body, body)
end)

test("evenement trop gros (mort dans un raid sur Orgrimmar) : part allege, le trou se ferme", function()
    local ns, S = boot({ specIndex = 1, me = ALICE })
    ns.char.privacy.combat = "G"
    local pt, enemies = {}, {}
    for i = 1, 40 do pt[i] = { g = ("Player-1-%08X"):format(i), n = ("Raideur%02d Longnomdefamille"):format(i) } end
    for i = 1, 200 do enemies[i] = ("Hordeux%03d Longnomdefamille"):format(i) end
    local big = ns.Store.Add("DEATH", { lvl = 60, enemies = enemies }, { pt = pt, ded = { "enemies" } })
    local odd = ns.Store.Add("DEATH", { lvl = 0 / 0 }, {})   -- cannot be encoded at all
    assert(#ns.Serialize.Encode({ o = "E", e = big }) > ns.Sync.MAX_EVENT_BYTES, "assez gros pour le test")
    Stub.advance(60)
    local sentIds = {}
    for _, m in ipairs(ops(ns, S.sent, "E")) do sentIds[m.e.id] = true end
    assert(sentIds[big.id] and sentIds[odd.id], "les deux sont parties")
    eq(#big.p.enemies, 200, "la copie de l'auteur reste entiere"); eq(#big.pt, 40)
    local nsB = boot({ specIndex = 1, me = BOB })
    Stub.deliver(S.sent, "Alice-Forever")
    local got = nsB.db.events[big.id]
    assert(got, "recu")
    eq(got.pt, nil, "sans participants")
    assert(#got.p.enemies >= 50 and #got.p.enemies < 200, #got.p.enemies)
    eq(got.p.enemies[1], enemies[1])
    eq(nsB.db.events[odd.id].del, true, "coquille vide")
    eq(nsB.Sync.Vector()[ALICE.guid].max, ns.Sync.Vector()[ALICE.guid].max, "plus de trou")
end)

test("trou dans la sequence : demande ciblee, l'auteur repond", function()
    local nsA, SA = boot({ specIndex = 1, me = ALICE })
    nsA.char.privacy.combat = "G"
    die(2)
    Stub.advance(5)
    local savedA, savedAC = RenatusDB, RenatusCharDB
    -- regroup the chunks of each message, keep those of event #2
    local onlySecond, current = {}, {}
    for _, m in ipairs(SA.sent) do
        table.insert(current, m)
        local tag = m.msg:sub(1, 1)
        if tag == "S" or tag == "L" then
            local d = decodeSent(nsA, current)[1]
            if d and d.o == "E" and d.e.s == 2 then for _, x in ipairs(current) do table.insert(onlySecond, x) end end
            current = {}
        end
    end
    assert(#onlySecond >= 1)
    -- Bob only receives #2: he requests #1
    local nsB, SB = boot({ specIndex = 1, me = BOB })
    Stub.deliver(onlySecond, "Alice-Forever")
    Stub.advance(2)
    local rs = ops(nsB, SB.sent, "R")
    eq(#rs, 1); eq(rs[1].a, ALICE.guid); eq(rs[1].f, 1); eq(rs[1].t, 1)
    local savedB, savedBC, requestMsgs = RenatusDB, RenatusCharDB, SB.sent
    -- Alice receives the request and resends #1
    local nsA2, SA2 = boot({ specIndex = 1, me = ALICE, savedAccount = savedA, savedChar = savedAC })
    Stub.deliver(requestMsgs, "Bob-Forever")
    Stub.advance(3)
    local es = ops(nsA2, SA2.sent, "E")
    eq(#es, 1); eq(es[1].e.s, 1)
    local answer = SA2.sent
    local nsB2 = boot({ specIndex = 1, me = BOB, savedAccount = savedB, savedChar = savedBC })
    Stub.deliver(answer, "Alice-Forever")
    eq(nsB2.Sync.Vector()[ALICE.guid].max, 2)
end)

test("plusieurs trous : chacun est redemande, pas seulement le premier", function()
    local nsA, SA = boot({ specIndex = 1, me = ALICE })
    nsA.char.privacy.combat = "G"
    die(6)
    Stub.advance(10)
    -- Bob only gets #1, #3 and #6: gaps 2 and 4-5
    local keep, current = {}, {}
    for _, m in ipairs(SA.sent) do
        table.insert(current, m)
        local tag = m.msg:sub(1, 1)
        if tag == "S" or tag == "L" then
            local d = decodeSent(nsA, current)[1]
            if d and d.o == "E" and (d.e.s == 1 or d.e.s == 3 or d.e.s == 6) then
                for _, x in ipairs(current) do table.insert(keep, x) end
            end
            current = {}
        end
    end
    local nsB, SB = boot({ specIndex = 1, me = BOB })
    Stub.deliver(keep, "Alice-Forever")
    Stub.advance(2)
    local asked = {}
    for _, r in ipairs(ops(nsB, SB.sent, "R")) do asked[r.f .. "-" .. r.t] = true end
    assert(asked["2-2"], "trou 2")
    assert(asked["4-5"], "trou 4-5")
end)

test("vecteurs : un nouveau venu rattrape l'historique via un relais", function()
    -- Bob holds 2 of Alice's events; Carol has nothing.
    local nsA, SA = boot({ specIndex = 1, me = ALICE })
    nsA.char.privacy.combat = "G"
    die(2)
    Stub.advance(5)
    local fromAlice = SA.sent
    local nsB = boot({ specIndex = 1, me = BOB })
    Stub.deliver(fromAlice, "Alice-Forever")
    local savedB, savedBC = RenatusDB, RenatusCharDB
    -- Carol logs in and announces her (empty) vector
    local nsC, SC = boot({ specIndex = 1, me = CAROL })
    Stub.advance(31)
    eq(#ops(nsC, SC.sent, "V"), 1)
    local savedC, savedCC, carolV = RenatusDB, RenatusCharDB, SC.sent
    -- Bob sees Carol is behind: he announces his own
    local nsB2, SB2 = boot({ specIndex = 1, me = BOB, savedAccount = savedB, savedChar = savedBC })
    Stub.deliver(carolV, "Carol-Forever")
    Stub.advance(10)
    local vs = ops(nsB2, SB2.sent, "V")
    assert(#vs >= 1, "Bob annonce son vecteur")
    eq(vs[1].v[ALICE.guid], 2)
    local bobV = SB2.sent
    -- Carol requests, Bob (relay) answers
    local nsC2, SC2 = boot({ specIndex = 1, me = CAROL, savedAccount = savedC, savedChar = savedCC })
    Stub.deliver(bobV, "Bob-Forever")
    Stub.advance(2)
    local rs = ops(nsC2, SC2.sent, "R")
    eq(#rs, 1); eq(rs[1].f, 1); eq(rs[1].t, 2)
    local carolR, savedC2, savedCC2 = SC2.sent, RenatusDB, RenatusCharDB
    local nsB3, SB3 = boot({ specIndex = 1, me = BOB, savedAccount = savedB, savedChar = savedBC })
    Stub.deliver(carolR, "Carol-Forever")
    Stub.advance(10)
    eq(#ops(nsB3, SB3.sent, "E"), 2)
    local relayed = SB3.sent
    local nsC3 = boot({ specIndex = 1, me = CAROL, savedAccount = savedC2, savedChar = savedCC2 })
    Stub.deliver(relayed, "Bob-Forever")
    local ev = nsC3.db.events["Player-1-AAA:2"]
    assert(ev, "recu par relais")
    eq(ev.rx.direct, nil); eq(ev.rx.by, "Bob")
end)

test("rejets : autre guilde, prive, identifiant falsifie", function()
    local ns = boot({ specIndex = 1, me = BOB })
    local function deliverEvent(e)
        local text = ns.Serialize.Encode({ o = "E", g = "Les Testeurs-Forever", e = e })
        Stub.deliver({ { prefix = "Renatus", channel = "GUILD", msg = "S" .. text } }, "Mallory-Forever")
    end
    local base = { v = 1, id = "Player-1-AAA:1", a = "Player-1-AAA", n = "Alice", s = 1, t = 1, k = "DEATH",
        g = "Les Testeurs-Forever", vis = "G", p = {}, prov = "OBS" }
    local function copy(over) local t = {} for k, v in pairs(base) do t[k] = v end for k, v in pairs(over) do t[k] = v end return t end
    deliverEvent(copy({ g = "Autre-Forever" }))
    deliverEvent(copy({ vis = "P" }))
    deliverEvent(copy({ id = "Player-1-AAA:7" }))
    deliverEvent(copy({ prov = "VRAI" }))
    eq(ns.Store.Count(), 0)
    eq(ns.Sync.Status().rejected, 4)
    deliverEvent(copy({ secret = "x" }))
    eq(ns.Store.Count(), 1)
    eq(ns.db.events["Player-1-AAA:1"].secret, nil, "champ hors schema retire")
    eq(ns.db.events["Player-1-AAA:1"].rx.direct, nil, "envoye par un autre que l'auteur : relaye")
end)

test("trace de synchro : desactivee par defaut, puis demandes, reponses et messages illisibles gardes", function()
    local nsA, SA = boot({ specIndex = 1, me = ALICE })
    nsA.char.privacy.combat = "G"
    die(3)
    Stub.advance(5)
    local savedA, savedAC = RenatusDB, RenatusCharDB
    -- keep only the chunks of event #3 for Bob
    local onlyThird, current = {}, {}
    for _, m in ipairs(SA.sent) do
        table.insert(current, m)
        local tag = m.msg:sub(1, 1)
        if tag == "S" or tag == "L" then
            local d = decodeSent(nsA, current)[1]
            if d and d.o == "E" and d.e.s == 3 then for _, x in ipairs(current) do table.insert(onlyThird, x) end end
            current = {}
        end
    end
    local nsB, SB = boot({ specIndex = 1, me = BOB })
    eq(nsB.db.monitor.trace.on, false, "trace coupee par defaut")
    Stub.deliver(onlyThird, "Alice-Forever")
    eq(#nsB.db.monitor.trace.entries, 0, "rien garde sans trace")
    SlashCmdList.RENATUS("sync trace on")
    eq(nsB.db.monitor.trace.on, true)
    -- /renatus sync now asks again for the gap right away
    SlashCmdList.RENATUS("sync now")
    Stub.advance(2)
    local rs = ops(nsB, SB.sent, "R")
    eq(rs[#rs].f, 1); eq(rs[#rs].t, 2)
    -- an unreadable message, a lost last chunk, an orphan chunk
    Stub.deliver({ { prefix = "Renatus", channel = "GUILD", msg = "S{s1;" } }, "Alice-Forever")
    Stub.deliver({ { prefix = "Renatus", channel = "GUILD", msg = "Fdebut" },
        { prefix = "Renatus", channel = "GUILD", msg = "Fautre" } }, "Alice-Forever")
    Stub.deliver({ { prefix = "Renatus", channel = "GUILD", msg = "Lfin" } }, "Dave-Forever")
    local savedB, savedBC, bobR = RenatusDB, RenatusCharDB, SB.sent
    -- Alice answers (her own trace is on too)
    local nsA2, SA2 = boot({ specIndex = 1, me = ALICE, savedAccount = savedA, savedChar = savedAC })
    nsA2.db.monitor.trace.on = true
    Stub.deliver(bobR, "Bob-Forever")
    Stub.advance(3)
    local seen = {}
    for _, e in ipairs(nsA2.db.monitor.trace.entries) do seen[e.w] = (seen[e.w] or 0) + 1 end
    assert(seen.gotR, "demande recue tracee"); eq(seen.sendE, 2, "deux reponses tracees")
    local answer = SA2.sent
    local nsB2 = boot({ specIndex = 1, me = BOB, savedAccount = savedB, savedChar = savedBC })
    Stub.deliver(answer, "Alice-Forever")
    eq(nsB2.Sync.Vector()[ALICE.guid].max, 3)
    local byKind = {}
    for _, e in ipairs(nsB2.db.monitor.trace.entries) do byKind[e.w] = byKind[e.w] or e end
    assert(byKind.sendR and byKind.sendR.f == 1 and byKind.sendR.t == 2, "demande envoyee tracee")
    eq(byKind.undecodable.raw, "{s1;")
    eq(byKind.lostEnd.raw, "debut")
    eq(byKind.orphan.tag, "L")
    eq(byKind.gotE.result, "insere")
end)

test("echo de nos propres messages sous notre nom complet (Forever) : ignore", function()
    local ns, S = boot({ specIndex = 1, me = ALICE })
    ns.db.monitor.peers["Alice Liddell"] = { first = 1, seen = 1 }   -- left by an older version
    ns.char.privacy.combat = "G"
    Stub.fire("PLAYER_DEAD")
    Stub.advance(2)
    assert(#S.sent >= 1)
    local before = ns.Sync.Status().received
    Stub.deliver(S.sent, "Alice Liddell-Forever")
    eq(ns.db.monitor.peers["Alice Liddell"], nil, "pas un pair")
    -- someone else with the same first name, sending something we did not send, still counts
    local text = ns.Serialize.Encode({ o = "V", g = ns.Context.GuildKey(), pr = 1, v = {} })
    Stub.deliver({ { prefix = "Renatus", channel = "GUILD", msg = "S" .. text } }, "Alice Autre-Forever")
    assert(ns.db.monitor.peers["Alice Autre"], "homonyme garde")
    eq(ns.Sync.Status().received, before)
end)

test("meme personnage sur un autre ordinateur : jamais un numero deja pris (boosters infinis)", function()
    local ns = boot({ specIndex = 1, me = ALICE })
    local me = ALICE.guid
    -- this computer's counter is behind: the other one numbered up to 40 (41..44 not here yet)
    ns.db.seq[me] = { public = 3, private = 0 }
    for s = 4, 40 do
        if s < 20 or s > 30 then
            ns.db.events[me .. ":" .. s] = { v = 1, id = me .. ":" .. s, a = me, n = "Alice", s = s, t = 1795000000,
                k = "QUEST_DONE", g = ns.Context.GuildKey(), vis = "G", p = {}, rx = { by = "x" } }
        end
    end
    ns.Store.Forget()
    local before = ns.Store.Dataset().boostersOpened
    local ev = ns.Store.Add("BOOSTER_OPEN", { n = 1, cards = {} }, { keep = true, noExp = true, loc = {} })
    assert(ev, "ouverture refusee comme doublon")
    eq(ev.s, 41, "au-dessus du plus haut numero tenu, trou compris")
    eq(ns.Store.Dataset().boostersOpened, before + 1, "le booster est consomme")
    -- an own event received from the other computer pushes the counter
    local far = { v = 1, id = me .. ":60", a = me, n = "Alice", s = 60, t = 1795000000, k = "QUEST_DONE",
        g = ns.Context.GuildKey(), vis = "G", p = {}, rx = { by = "x" } }
    assert(ns.Store.Insert(far))
    eq(ns.Store.Add("QUEST_DONE", {}, { vis = "G" }).s, 61)
    -- so does what another member holds of mine
    local text = ns.Serialize.Encode({ o = "V", g = ns.Context.GuildKey(), pr = 1, v = { [me] = 90 } })
    Stub.deliver({ { prefix = "Renatus", channel = "GUILD", msg = "S" .. text } }, "Bob-Forever")
    eq(ns.Store.Add("QUEST_DONE", {}, { vis = "G" }).s, 91)
end)

-- Pending events (Store.Confirm): a character alone on a computer, then a member online.
local function ownOf(ns, guid, kind)
    local out = {}
    for _, ev in pairs(ns.db.events) do
        if ev.a == guid and (not kind or ev.k == kind) and not ev.del then out[#out + 1] = ev end
    end
    table.sort(out, function(a, b) return ns.Store.Rank(a) < ns.Store.Rank(b) end)
    return out
end

local function openBooster(ns, card)
    return ns.Store.Add("BOOSTER_OPEN", { n = 0, cards = { card } }, { keep = true, noExp = true, loc = {} })
end

-- A vector as another member sends it.
local function vectorMsg(ns, v, extra)
    local msg = { o = "V", g = ns.Context.GuildKey(), pr = 1, v = v }
    for k, x in pairs(extra or {}) do msg[k] = x end
    return { { prefix = "Renatus", channel = "GUILD", msg = "S" .. ns.Serialize.Encode(msg) } }
end

test("seul sur un ordinateur : partages en attente, comptes ici, jamais envoyes, gardes d'une session a l'autre", function()
    local ns, S = boot({ specIndex = 1, me = ALICE, alone = true })
    eq(ns.Store.Confirmed(), false)
    local ev = openBooster(ns, "c1")
    eq(ev.id, ALICE.guid .. ":q1"); eq(ev.s, nil); eq(ev.pend, true); eq(ev.vis, "G")
    local ds = ns.Store.Dataset()
    eq(ds.boostersOpened, 1, "le booster est consomme tout de suite")
    eq(ds.collection.c1, 1, "la carte est dans l'album")
    Stub.advance(60)
    eq(#ops(ns, S.sent, "E"), 0, "rien n'est envoye")
    local vs = ops(ns, S.sent, "V")
    assert(#vs >= 1, "vecteur annonce")
    eq(vs[#vs].h, 1, "le vecteur demande une reponse")
    eq(#ns.Compact.Run(), 0, "pas de bilan sans numeros surs")
    local ns2 = boot({ specIndex = 1, me = ALICE, alone = true, savedAccount = RenatusDB, savedChar = RenatusCharDB })
    assert(ns2.db.events[ALICE.guid .. ":q1"], "toujours la a la session suivante")
    local again = openBooster(ns2, "c2")
    assert(again.pend and again.id:match(":q%d+$") and again.id ~= ev.id, again.id)
    eq(ns2.Store.Dataset().boostersOpened, 2)
end)

test("deux ordinateurs, seul sur le second : tout se rejoint des qu'un membre se connecte", function()
    -- computer A, Bob online: two boosters, shared at once
    local nsA, SA = boot({ specIndex = 1, me = ALICE })
    openBooster(nsA, "a1"); openBooster(nsA, "a2")
    Stub.advance(5)
    local fromA = SA.sent
    local nsBob = boot({ specIndex = 1, me = BOB })
    Stub.deliver(fromA, "Alice-Forever")
    eq(#ownOf(nsBob, ALICE.guid, "BOOSTER_OPEN"), 2)
    local held = nsBob.Sync.Vector()[ALICE.guid].max
    local bobDB, bobChar = RenatusDB, RenatusCharDB
    -- computer B, nobody online: three boosters, pending
    local nsB = boot({ specIndex = 1, me = ALICE, alone = true })
    openBooster(nsB, "b1"); openBooster(nsB, "b2"); openBooster(nsB, "b3")
    local pcB, pcBChar = RenatusDB, RenatusCharDB
    -- Bob logs in: his vector reaches computer B
    local nsBob2, SBob = boot({ specIndex = 1, me = BOB, savedAccount = bobDB, savedChar = bobChar })
    nsBob2.Sync.SendVector(true)
    Stub.advance(1)
    local nsB2, SB = boot({ specIndex = 1, me = ALICE, alone = true, savedAccount = pcB, savedChar = pcBChar })
    Stub.deliver(SBob.sent, "Bob-Forever")
    eq(nsB2.Store.Confirmed(), false, "quelques secondes pour les autres reponses")
    Stub.advance(nsB2.Sync.CONFIRM_WAIT + 1)
    eq(nsB2.Store.Confirmed(), true)
    local nums = {}
    for _, ev in ipairs(ownOf(nsB2, ALICE.guid, "BOOSTER_OPEN")) do
        eq(ev.pend, nil); nums[#nums + 1] = ev.s
    end
    eq(table.concat(nums, ","), ("%d,%d,%d"):format(held + 1, held + 2, held + 3), "apres ceux de l'ordinateur A")
    Stub.advance(10)
    local sentB = SB.sent
    local pcB2, pcB2Char = RenatusDB, RenatusCharDB
    -- Bob gets computer B's boosters: both sides, five boosters, five cards
    local nsBob3, SBob3 = boot({ specIndex = 1, me = BOB, savedAccount = bobDB, savedChar = bobChar })
    Stub.deliver(sentB, "Alice-Forever")
    eq(#ownOf(nsBob3, ALICE.guid, "BOOSTER_OPEN"), 5, "les deux ordinateurs chez Bob")
    local coll = nsBob3.Trade.CollectionOf(nsBob3.Store.Dataset(), ALICE.guid)
    for _, c in ipairs({ "a1", "a2", "b1", "b2", "b3" }) do eq(coll[c], 1, c) end
    -- computer B asked for computer A's boosters (gap): Bob answers
    Stub.advance(10)
    local answer = SBob3.sent
    local nsB3 = boot({ specIndex = 1, me = ALICE, savedAccount = pcB2, savedChar = pcB2Char })
    Stub.deliver(answer, "Bob-Forever")
    eq(#ownOf(nsB3, ALICE.guid, "BOOSTER_OPEN"), 5, "les deux ordinateurs sur le second")
    eq(nsB3.Store.Dataset().boostersOpened, 5)
    for _, c in ipairs({ "a1", "a2", "b1", "b2", "b3" }) do eq(nsB3.Store.Dataset().collection[c], 1, c) end
end)

test("en attente : seul un membre qui tient de nos numeros les confirme ; trous annonces evites", function()
    local ns = boot({ specIndex = 1, me = ALICE, alone = true })
    -- Alice numbered 1..4 before (another session)
    for s = 1, 4 do
        ns.db.events[ALICE.guid .. ":" .. s] = { v = 1, id = ALICE.guid .. ":" .. s, a = ALICE.guid, n = "Alice", s = s,
            t = 1795000000, k = "QUEST_DONE", g = ns.Context.GuildKey(), vis = "G", p = {} }
    end
    ns.Store.Forget()
    local ev = openBooster(ns, "x")
    -- a newcomer holds nothing of hers: says nothing about her numbers
    Stub.deliver(vectorMsg(ns, {}), "Carol-Forever")
    Stub.advance(ns.Sync.CONFIRM_WAIT + 1)
    eq(ns.Store.Confirmed(), false, "un nouveau venu ne confirme pas")
    -- Bob holds 1..6 and knows 9 exists (gap): the next ones come after 9
    Stub.deliver(vectorMsg(ns, { [ALICE.guid] = 6 }, { tp = { [ALICE.guid] = 9 } }), "Bob-Forever")
    Stub.advance(ns.Sync.CONFIRM_WAIT + 1)
    eq(ns.Store.Confirmed(), true)
    eq(ns.db.events[ALICE.guid .. ":10"], ev, "apres le plus haut numero connu")
    eq(#ns.Store.Pending(), 0, "plus rien en attente")
    local next = ns.Store.Add("QUEST_DONE", {}, { vis = "G" })
    assert(next.s and next.s > 10 and not next.pend, "puis numerote directement")
    -- a character who never numbered anything: anyone's answer will do
    local ns2 = boot({ specIndex = 1, me = CAROL, alone = true })
    openBooster(ns2, "y")
    Stub.deliver(vectorMsg(ns2, {}), "Dave-Forever")
    Stub.advance(ns2.Sync.CONFIRM_WAIT + 1)
    eq(ns2.Store.Confirmed(), true)
    eq(ownOf(ns2, CAROL.guid, "BOOSTER_OPEN")[1].s, 1)
end)

test("en attente : un membre repond a la demande, un seul", function()
    local ns, S = boot({ specIndex = 1, me = BOB })
    Stub.deliver(vectorMsg(ns, {}, { h = 1 }), "Carol-Forever")
    Stub.advance(6)
    eq(#ops(ns, S.sent, "V"), 1, "reponse")
    -- someone else answered first: silent
    local ns2, S2 = boot({ specIndex = 1, me = BOB })
    Stub.deliver(vectorMsg(ns2, {}, { h = 1 }), "Carol-Forever")
    Stub.advance(0.5)
    Stub.deliver(vectorMsg(ns2, {}), "Dave-Forever")
    Stub.advance(6)
    eq(#ops(ns2, S2.sent, "V"), 0, "deja repondu par un autre")
end)

test("en attente : supprimer, rendre prive, partager, references, autre guilde, consentement", function()
    local ns, S = boot({ specIndex = 1, me = ALICE, alone = true })
    local note = ns.Store.AddManual("ANECDOTE", { title = "Seul au monde" })
    eq(note.pend, true)
    assert(ns.Store.Delete(note.id), "supprimee")
    eq(ns.db.events[note.id], nil)
    eq(#ownOf(ns, ALICE.guid, "TOMBSTONE"), 0, "personne a prevenir")
    local other = ns.Store.AddManual("ANECDOTE", { title = "Secret" })
    local priv = ns.Store.MakePrivate(other.id)
    eq(priv.vis, "P"); eq(ns.db.events[other.id], nil)
    eq(#ownOf(ns, ALICE.guid, "TOMBSTONE"), 0, "rendue privee sans pierre tombale")
    local shared = ns.Store.Share(priv.id)
    eq(shared.pend, true, "partagee : en attente aussi")
    local a = ns.Store.Add("QUEST_DONE", {}, { vis = "G" })
    local b = ns.Store.Add("QUEST_DONE", {}, { vis = "G", refs = { a.id } })
    local gone = ns.Store.Add("QUEST_DONE", {}, { vis = "G" })
    gone.g = "Ancienne guilde"
    -- consent: the pending choice is the latest
    ns.db.events[ALICE.guid .. ":p99"] = nil
    ns.db.events["old-consent"] = { v = 1, id = "old-consent", a = ALICE.guid, n = "Alice", s = 50, t = 1, k = "AI_CONSENT",
        g = ns.Context.GuildKey(), vis = "G", p = { ok = true } }
    local no = ns.Store.Add("AI_CONSENT", { ok = false }, { vis = "G", prov = "MAN" })
    eq(ns.Consent.LastConsent(), no, "le choix en attente est le dernier")
    ns.db.events["old-consent"] = nil
    ns.Sync.Confirm()
    eq(a.pend, nil); eq(b.refs[1], a.id, "la reference suit le nouveau numero")
    eq(ns.db.events[a.id], a)
    eq(shared.s ~= nil, true)
    eq(gone.pend, true, "autre guilde : reste en attente")
    assert(shared.s < a.s and a.s < b.s and b.s < no.s, "dans l'ordre ou ils ont ete faits")
    Stub.advance(5)
    local sent = {}
    for _, m in ipairs(ops(ns, S.sent, "E")) do sent[m.e.id] = true end
    assert(sent[a.id] and sent[b.id] and sent[shared.id] and sent[no.id], "envoyes")
    assert(not sent[gone.id], "pas celui de l'autre guilde")
end)

test("album seul : ouverture en attente, mention dans l'album ; deux ordinateurs ne tirent pas les memes cartes", function()
    local ns = boot({ specIndex = 1, me = ALICE, alone = true })
    ns.UI.Open("album")
    local c = RenatusMainFrame.containers.album
    assert(c.progress:GetText():find("en attente de la guilde"), c.progress:GetText())
    c.booster:Click()
    local first = eventsOf(ns, "BOOSTER_OPEN")[1]
    eq(first.pend, true)
    eq(ns.Store.Dataset().boosters, 0, "consomme")
    -- the same first booster, opened later on another computer
    local ns2 = boot({ specIndex = 1, me = ALICE, alone = true })
    Stub.advance(100)
    ns2.UI.Open("album")
    RenatusMainFrame.containers.album.booster:Click()
    local second = eventsOf(ns2, "BOOSTER_OPEN")[1]
    eq(second.p.n, first.p.n, "meme rang")
    assert(table.concat(second.p.cards, ",") ~= table.concat(first.p.cards, ","), "cartes differentes")
    ns2.Sync.Confirm()
    ns2.UI.Refresh()
    assert(not RenatusMainFrame.containers.album.progress:GetText():find("en attente"), "plus de mention")
end)

test("trace de synchro : bornee en nombre d'entrees", function()
    local ns = boot({ specIndex = 1, me = BOB })
    ns.db.monitor.trace.on = true
    for i = 1, ns.Transport.TRACE_MAX + 50 do ns.Transport.Trace("x", { i = i }) end
    eq(#ns.db.monitor.trace.entries, ns.Transport.TRACE_MAX)
    eq(ns.db.monitor.trace.entries[1].i, 51)
end)

test("suivi : pair persiste avec sa version, compteurs de synchro et rejets gardes", function()
    local _, SC = boot({ specIndex = 1, me = CAROL })
    Stub.advance(31)
    local carolV = SC.sent
    local ns = boot({ specIndex = 1, me = BOB })
    Stub.deliver(carolV, "Carol-Forever")
    local p = ns.db.monitor.peers.Carol
    assert(p, "pair persiste")
    eq(p.ver, ns.version); eq(p.proto, ns.Sync.PROTO)
    assert(p.first and p.seen >= p.first)
    local text = ns.Serialize.Encode({ o = "E", g = "Les Testeurs-Forever", e = { a = "Player-1-AAA", s = 1 } })
    Stub.deliver({ { prefix = "Renatus", channel = "GUILD", msg = "S" .. text } }, "Mallory-Forever")
    eq(ns.db.monitor.sync.rejected, 1)
    assert(ns.db.monitor.sync.lastReject:find("Mallory"), "motif et expediteur")
    -- persisted across a reload
    local saved, savedC = RenatusDB, RenatusCharDB
    local ns2 = boot({ specIndex = 1, me = BOB, savedAccount = saved, savedChar = savedC })
    eq(ns2.db.monitor.sync.rejected, 1)
    eq(ns2.db.monitor.peers.Carol.ver, ns.version)
end)

test("suivi : instantane du roster de guilde, au plus toutes les 10 min", function()
    local ns, S = boot({ specIndex = 1, me = BOB, roster = {
        { name = "Bob", rank = 1, level = 30, class = "MAGE", guid = BOB.guid },
        { name = "Dave", rank = 3, level = 12, class = "ROGUE" },
    } })
    ns.Store.Roster()
    local r = ns.db.monitor.roster
    assert(r, "instantane")
    eq(#r.members, 2); eq(r.members[2].name, "Dave"); eq(r.members[2].class, "ROGUE")
    table.insert(S.roster, { name = "Eve" })
    ns.Store.Roster()
    eq(#ns.db.monitor.roster.members, 2, "pas avant 10 min")
end)

test("pas d'envoi en instance ni en combat ; reprise a la sortie", function()
    local ns, S = boot({ specIndex = 1, me = ALICE, instance = { type = "party", name = "Mortemines", iid = 36 } })
    ns.char.privacy.combat = "G"
    Stub.fire("PLAYER_DEAD")
    Stub.advance(5)
    eq(#S.sent, 0, "rien en instance")
    S.instance = nil
    S.inCombat = true
    Stub.advance(5)
    eq(#S.sent, 0, "rien en combat")
    S.inCombat = false
    Stub.advance(2)
    eq(#ops(ns, S.sent, "E"), 1)
end)

test("debit limite : rafale de 4 puis 1 message par 1,2 s", function()
    local ns, S = boot({ specIndex = 1, me = ALICE })
    for i = 1, 10 do ns.Transport.Send("x" .. i) end
    Stub.advance(0.1)
    eq(#S.sent, 4)
    Stub.advance(12)
    eq(#S.sent, 10)
end)

test("file d'envoi : priorite puis ordre d'arrivee, le message entame reste en tete", function()
    local ns, S = boot({ specIndex = 1, me = ALICE })
    local P = ns.Transport.PRIORITY
    ns.Transport.Send(("L"):rep(600), P.HISTORY)   -- 3 chunks
    Stub.advance(0.1)                               -- burst: 3 chunks + nothing else queued
    eq(#S.sent, 3)
    ns.Transport.Send(("H"):rep(600), P.HISTORY)
    Stub.advance(0.1)                               -- 4th token: first chunk of H
    for _, p in ipairs({ "RECENT", "LIVE", "CONTROL", "LIVE", "HISTORY" }) do
        ns.Transport.Send(p, P[p])
    end
    Stub.advance(30)
    local order = {}
    for i = 5, 11 do order[#order + 1] = S.sent[i].msg:sub(2, 8) end
    eq(table.concat(order, ","), "HHHHHHH,HHHHHHH,CONTROL,LIVE,LIVE,RECENT,HISTORY")
end)

test("file d'envoi : des milliers de messages en file restent bon marche", function()
    local ns = boot({ specIndex = 1, me = ALICE })
    local P = ns.Transport.PRIORITY
    local start = os.clock()
    for i = 1, 20000 do ns.Transport.Send("x", (i % 2 == 0) and P.RECENT or P.HISTORY) end
    eq(ns.Transport.QueueLength(), 20000)
    eq(os.clock() - start < 1, true, "insertion trop lente : " .. (os.clock() - start) .. " s")
end)

print("Synchro : priorites et rattrapage")

local GUILD = "Les Testeurs-Forever"
local DAY = 86400

-- Addon messages as the channel carries them (chunks of at most 250 bytes).
local function wire(ns, msg)
    msg.g = msg.g or GUILD
    local text = ns.Serialize.Encode(msg)
    local out, size = {}, 249
    if #text <= size then return { { prefix = "Renatus", channel = "GUILD", msg = "S" .. text } } end
    for i = 1, #text, size do
        local tag = (i == 1) and "F" or ((i + size > #text) and "L" or "M")
        out[#out + 1] = { prefix = "Renatus", channel = "GUILD", msg = tag .. text:sub(i, i + size - 1) }
    end
    return out
end

-- A shared event of someone else, already held by this client.
local function held(ns, who, s, kind, ageDays, p)
    local ev = { v = 1, id = who.guid .. ":" .. s, a = who.guid, n = who.name, s = s, k = kind,
        t = 1795000000 + math.floor(Stub.state.now) - ageDays * DAY, g = GUILD, vis = "G", prov = "OBS", p = p or {}, loc = {},
        rx = { by = who.name, direct = true, at = Stub.state.now } }
    ns.Store.Insert(ev)
    return ev
end

local function wireCopy(ev)
    local e = {}
    for k, v in pairs(ev) do if k ~= "rx" and k ~= "g" then e[k] = v end end
    return e
end

test("priorites : un evenement en direct passe devant le rattrapage d'un nouveau venu", function()
    local ns, S = boot({ specIndex = 1, me = BOB })
    ns.char.privacy.combat = "G"
    for s = 1, 25 do held(ns, ALICE, s, "QUEST_DONE", 30, { title = "Quete " .. s }) end
    Stub.deliver(wire(ns, { o = "R", a = ALICE.guid, f = 1, t = 25 }), "Carol-Forever")
    Stub.advance(9)
    Stub.fire("PLAYER_DEAD")
    Stub.advance(120)
    local order, death = {}, nil
    for _, m in ipairs(ops(ns, S.sent, "E")) do
        if m.e.a == ALICE.guid or m.e.k == "DEATH" then order[#order + 1] = m.e end
        if m.e.a == BOB.guid and m.e.k == "DEATH" then death = #order end
    end
    eq(#order, 26)
    assert(death and death <= 6, "la mort part tout de suite (rang " .. tostring(death) .. ")")
end)

test("doublons : une reponse en attente n'est pas renvoyee si quelqu'un l'a diffusee entre-temps", function()
    local ns, S = boot({ specIndex = 1, me = BOB, instance = { type = "party", name = "Mortemines", iid = 36 } })
    local evs = {}
    for s = 1, 3 do evs[s] = held(ns, ALICE, s, "QUEST_DONE", 30) end
    Stub.deliver(wire(ns, { o = "R", a = ALICE.guid, f = 1, t = 3 }), "Carol-Forever")
    Stub.advance(80) -- in an instance: the replies wait in the queue
    Stub.deliver(wire(ns, { o = "E", e = wireCopy(evs[1]) }), "Dave-Forever")
    S.instance = nil
    Stub.advance(10)
    local sent = {}
    for _, m in ipairs(ops(ns, S.sent, "E")) do if m.e.a == ALICE.guid then sent[m.e.s] = true end end
    assert(not sent[1], "deja diffuse par Dave")
    assert(sent[2] and sent[3], "les autres partent")
end)

-- Events of Alice sent by the current client (its own login events left out).
local function aliceEs(ns, sent)
    local out = {}
    for _, m in ipairs(ops(ns, sent, "E")) do if m.e.a == ALICE.guid then out[#out + 1] = m end end
    return out
end

test("rattrapage : un membre envoie une page de la classe demandee, la plus recente d'abord", function()
    local ns, S = boot({ specIndex = 1, me = BOB })
    ns.Sync.PAGE = 2
    for s = 1, 5 do held(ns, ALICE, s, "QUEST_DONE", 30) end
    held(ns, ALICE, 6, "ARTICLE", 20, { title = "Vieux" })
    held(ns, ALICE, 7, "ARTICLE", 10, { title = "Moyen" })
    held(ns, ALICE, 8, "DEATH", 9, { enemies = { "Ladou" } })   -- the rival guild: with the gazette
    held(ns, ALICE, 9, "ARTICLE", 1, { title = "Recent" })
    Stub.deliver(wire(ns, { o = "Q", to = "Bob", c = "gazette", v = {} }), "Carol-Forever")
    Stub.advance(30)
    local as = ops(ns, S.sent, "A")
    eq(#as, 1); eq(as[1].to, "Carol"); eq(as[1].c, "gazette"); eq(as[1].n, 2)
    eq(as[1].cur.id, ALICE.guid .. ":8")
    local es = aliceEs(ns, S.sent)
    eq(#es, 2); eq(es[1].e.s, 9); eq(es[2].e.s, 8)
    -- next page from the cursor; what the asker already holds (v) is left out
    S.sent = {}
    Stub.deliver(wire(ns, { o = "Q", to = "Bob Leponge", c = "gazette", v = { [ALICE.guid] = 6 }, cur = as[1].cur }), "Carol-Forever")
    Stub.advance(30)
    as = ops(ns, S.sent, "A")
    eq(as[1].n, 1); eq(as[1].cur, nil)
    es = aliceEs(ns, S.sent)
    eq(#es, 1); eq(es[1].e.s, 7)
    -- a question for someone else: silence
    S.sent = {}
    Stub.deliver(wire(ns, { o = "Q", to = "Dave", c = "gazette", v = {} }), "Carol-Forever")
    Stub.advance(30)
    eq(#S.sent, 0)
end)

test("rattrapage : un nouveau venu demande les classes dans l'ordre, puis l'historique", function()
    local ns, S = boot({ specIndex = 1, me = CAROL })
    Stub.deliver(wire(ns, { o = "V", pr = 1, v = { [ALICE.guid] = 154 } }), "Bob-Forever")
    Stub.advance(1) -- no gap request (R) ahead of it, nor during the catch-up
    local qs = ops(ns, S.sent, "Q")
    eq(#ops(ns, S.sent, "R"), 0)
    eq(#qs, 1); eq(qs[1].to, "Bob"); eq(qs[1].c, "essential")
    eq(ns.Sync.Catchup().class, "essential")
    -- Bob: one event in this class
    local cfg = { v = 1, id = ALICE.guid .. ":152", a = ALICE.guid, n = "Alice", s = 152, k = "GUILD_CONFIG",
        t = Stub.state.now - 5 * DAY, vis = "G", prov = "MAN", p = { rival = "Les Rivaux" } }
    Stub.deliver(wire(ns, { o = "A", to = "Carol", c = "essential", n = 1 }), "Bob-Forever")
    Stub.deliver(wire(ns, { o = "E", e = cfg }), "Bob-Forever")
    Stub.advance(1)
    qs = ops(ns, S.sent, "Q")
    eq(#qs, 2); eq(qs[2].c, "gazette")
    for i, c in ipairs({ "gazette", "ledger", "recent" }) do
        Stub.deliver(wire(ns, { o = "A", to = "Carol", c = c, n = 0 }), "Bob-Forever")
        Stub.advance(1)
        qs = ops(ns, S.sent, "Q")
        if i < 3 then eq(qs[#qs].c, ({ "ledger", "recent" })[i]) end
    end
    eq(ns.Sync.Catchup(), nil, "fini")
    eq(#ops(ns, S.sent, "Q"), 4)
end)

test("rattrapage : sans reponse, un autre membre est sollicite", function()
    local ns, S = boot({ specIndex = 1, me = CAROL })
    Stub.deliver(wire(ns, { o = "V", pr = 1, v = { [ALICE.guid] = 3 } }), "Dave-Forever")
    Stub.deliver(wire(ns, { o = "V", pr = 1, v = { [ALICE.guid] = 300 } }), "Bob-Forever")
    Stub.advance(15)
    local qs = ops(ns, S.sent, "Q")
    eq(#qs, 1); eq(qs[1].to, "Dave"); eq(qs[1].c, "essential")
    Stub.advance(40)
    qs = ops(ns, S.sent, "Q")
    eq(#qs, 2); eq(qs[2].to, "Bob")
    -- Bob's vector showed we are far behind: the catch-up goes on past the essentials
    Stub.deliver(wire(ns, { o = "A", to = "Carol", c = "essential", n = 0 }), "Bob-Forever")
    Stub.advance(2)
    qs = ops(ns, S.sent, "Q")
    eq(#qs, 3); eq(qs[3].c, "gazette"); eq(qs[3].to, "Bob")
end)

test("rattrapage : la question en file (instance) n'expire pas ; sans reponse, trous demandes un a un", function()
    local ns, S = boot({ specIndex = 1, me = CAROL, instance = { type = "party", name = "Mortemines", iid = 36 } })
    Stub.deliver(wire(ns, { o = "V", pr = 1, v = { [ALICE.guid] = 300 } }), "Bob-Forever")
    Stub.advance(120)
    assert(ns.Sync.Catchup(), "toujours en attente")
    S.instance = nil
    Stub.advance(5)
    eq(#ops(ns, S.sent, "Q"), 1); eq(#ops(ns, S.sent, "R"), 0)
    Stub.advance(60)   -- Bob does not answer, nobody else
    eq(ns.Sync.Catchup(), nil)
    eq(#ops(ns, S.sent, "R"), 4, "100 numeros, par 25")
end)

test("trous : un numero demande ne l'est pas a nouveau a chaque evenement recu", function()
    local ns, S = boot({ specIndex = 1, me = BOB })
    Stub.deliver(wire(ns, { o = "V", pr = 1, v = { [ALICE.guid] = 40 } }), "Alice-Forever")
    Stub.advance(10)
    eq(#ops(ns, S.sent, "R"), 2)
    for s = 1, 39 do
        if s % 2 == 0 then
            Stub.deliver(wire(ns, { o = "E", e = { v = 1, id = ALICE.guid .. ":" .. s, a = ALICE.guid, n = "Alice", s = s,
                k = "QUEST_DONE", t = Stub.state.now - DAY, vis = "G", prov = "OBS", p = {} } }), "Alice-Forever")
        end
    end
    Stub.advance(60)
    eq(#ops(ns, S.sent, "R"), 2, "rien de nouveau a demander")
    Stub.advance(ns.Sync.RETRY)
    Stub.deliver(wire(ns, { o = "V", pr = 1, v = { [ALICE.guid] = 40 } }), "Alice-Forever")
    Stub.advance(30)
    assert(#ops(ns, S.sent, "R") > 2, "redemandes plus tard")
end)

test("rattrapage : un membre a jour ne verifie l'essentiel qu'une fois par session", function()
    local ns, S = boot({ specIndex = 1, me = CAROL })
    Stub.deliver(wire(ns, { o = "V", pr = 1, v = {} }), "Bob-Forever")
    Stub.advance(1)
    Stub.deliver(wire(ns, { o = "A", to = "Carol", c = "essential", n = 0 }), "Bob-Forever")
    Stub.advance(1)
    eq(ns.Sync.Catchup(), nil)
    Stub.deliver(wire(ns, { o = "V", pr = 1, v = {} }), "Dave-Forever")
    Stub.advance(1)
    eq(#ops(ns, S.sent, "Q"), 1)
end)

test("rattrapage : la page ne renvoie pas ce que le demandeur tient deja au-dessus d'un trou", function()
    local ns, S = boot({ specIndex = 1, me = BOB })
    for s = 1, 10 do held(ns, ALICE, s, "QUEST_DONE", 1) end
    -- Carol holds 1-3, 5, 8-9: missing 4, 6-7 and 10 (above what she knows)
    Stub.deliver(wire(ns, { o = "Q", to = "Bob", c = "recent", v = { [ALICE.guid] = 3 },
        h = { [ALICE.guid] = { 9, 4, 4, 6, 7 } } }), "Carol-Forever")
    Stub.advance(60)
    local got = {}
    for _, m in ipairs(aliceEs(ns, S.sent)) do got[#got + 1] = m.e.s end
    table.sort(got)
    eq(table.concat(got, ","), "4,6,7,10")
    eq(ops(ns, S.sent, "A")[1].n, 4)
    -- an older client (no h): everything above the contiguous number, as before
    S.sent = {}
    Stub.deliver(wire(ns, { o = "Q", to = "Bob", c = "recent", v = { [ALICE.guid] = 8 } }), "Carol-Forever")
    Stub.advance(60)
    eq(#aliceEs(ns, S.sent), 2)
end)

test("rattrapage : la demande dit ce qu'on tient au-dessus des trous", function()
    local ns, S = boot({ specIndex = 1, me = CAROL })
    for _, s in ipairs({ 1, 2, 3, 5, 8, 9 }) do held(ns, ALICE, s, "QUEST_DONE", 1) end
    Stub.deliver(wire(ns, { o = "V", pr = 1, v = { [ALICE.guid] = 300 } }), "Bob-Forever")
    Stub.advance(15)
    local q = ops(ns, S.sent, "Q")[1]
    eq(q.v[ALICE.guid], 3)
    eq(table.concat(q.h[ALICE.guid], ","), "9,4,4,6,7")
end)

test("rattrapage : des trous isoles ne declenchent pas le rattrapage complet", function()
    local ns, S = boot({ specIndex = 1, me = CAROL })
    -- 200 events held, 3 missing near the start: the member is not 100 behind
    for s = 1, 203 do if s < 5 or s > 7 then held(ns, ALICE, s, "QUEST_DONE", 1) end end
    Stub.deliver(wire(ns, { o = "V", pr = 1, v = { [ALICE.guid] = 203 } }), "Bob-Forever")
    Stub.advance(5)
    Stub.deliver(wire(ns, { o = "A", to = "Carol", c = "essential", n = 0 }), "Bob-Forever")
    Stub.advance(5)
    eq(ns.Sync.Catchup(), nil, "essentiel seulement")
    eq(#ops(ns, S.sent, "Q"), 1)
    -- only the real gap is asked for (again once the essentials are checked)
    for _, r in ipairs(ops(ns, S.sent, "R")) do eq(r.f .. "-" .. r.t, "5-7") end
end)

print("Expeditions")

local ROSTER = { { name = "Bob" }, { name = "Testeur" } }

test("donjon : debut a l'entree, boss rattache, fin 10 min apres la sortie", function()
    local ns, S = boot({ specIndex = 1, roster = ROSTER, group = { { guid = BOB.guid, name = "Bob", leader = true }, { guid = "Player-9-X", name = "Inconnu" } } })
    S.instance = { type = "party", name = "Mortemines", iid = 36 }
    Stub.fire("PLAYER_ENTERING_WORLD")
    local st = ns.Expedition:Current()
    eq(st.kind, "DUNGEON")
    eq(st.leader, BOB.guid)
    Stub.advance(400)
    Stub.fire("ENCOUNTER_END", 1, "VanCleef", 1, 5, 1)
    local boss = eventsOf(ns, "BOSS_KILL")[1]
    eq(boss.x, st.key)
    S.instance = nil
    Stub.fire("ZONE_CHANGED_NEW_AREA")
    Stub.advance(300)
    eq(#eventsOf(ns, "EXPEDITION"), 0, "tolerance de sortie")
    Stub.advance(330)
    local exp = eventsOf(ns, "EXPEDITION")[1]
    assert(exp, "expedition cloturee")
    eq(exp.p.type, "DUNGEON"); eq(exp.p.inst, "Mortemines"); eq(exp.p.bosses, 1)
    eq(exp.p.bossNames[1], "VanCleef")
    eq(exp.p.others, 1, "joueur hors guilde compte, pas nomme")
    eq(#exp.pt, 1); eq(exp.pt[1].n, "Bob")
    eq(exp.x, nil)
    eq(ns.Expedition:Current(), nil)
    assert(ns.Types.Describe(exp, true):find("Mortemines"), "texte")
end)

test("donjon : ressortir et revenir (reparation) = meme expedition", function()
    local ns, S = boot({ specIndex = 1 })
    S.instance = { type = "party", name = "Mortemines", iid = 36 }
    Stub.fire("PLAYER_ENTERING_WORLD")
    local key = ns.Expedition:CurrentKey()
    S.instance = nil; Stub.fire("ZONE_CHANGED_NEW_AREA"); Stub.advance(200)
    S.instance = { type = "party", name = "Mortemines", iid = 36 }; Stub.fire("PLAYER_ENTERING_WORLD")
    Stub.advance(700)
    eq(ns.Expedition:CurrentKey(), key)
end)

test("passage eclair sans rien de notable : oublie", function()
    local ns, S = boot({ specIndex = 1 })
    S.instance = { type = "party", name = "Mortemines", iid = 36 }
    Stub.fire("PLAYER_ENTERING_WORLD")
    Stub.advance(30)
    S.instance = nil; Stub.fire("ZONE_CHANGED_NEW_AREA")
    Stub.advance(700)
    eq(#eventsOf(ns, "EXPEDITION"), 0)
end)

test("groupe avec un membre de la guilde : expedition QUESTING, fin a la dissolution", function()
    local ns, S = boot({ specIndex = 1, roster = ROSTER })
    S.group = { { guid = BOB.guid, name = "Bob-Forever" } }
    Stub.fire("GROUP_ROSTER_UPDATE")
    eq(ns.Expedition:Current().kind, "QUESTING")
    Stub.advance(200)
    Stub.fire("QUEST_TURNED_IN", 42)
    Stub.advance(200)
    S.group = {}
    Stub.fire("GROUP_ROSTER_UPDATE")
    local exp = eventsOf(ns, "EXPEDITION")[1]
    eq(exp.p.type, "QUESTING"); eq(exp.p.quests, 1); eq(exp.pt[1].n, "Bob")
end)

test("groupe sans membre de la guilde : pas d'expedition", function()
    local ns, S = boot({ specIndex = 1, roster = ROSTER })
    S.group = { { guid = "Player-9-X", name = "Inconnu" } }
    Stub.fire("GROUP_ROSTER_UPDATE")
    eq(ns.Expedition:Current(), nil)
end)

test("deconnexion pendant une expedition : fin estimee a la connexion suivante", function()
    local ns, S = boot({ specIndex = 1 })
    S.instance = { type = "raid", name = "Molten Core", iid = 409 }
    Stub.fire("PLAYER_ENTERING_WORLD")
    Stub.advance(1000)
    Stub.fire("PLAYER_DEAD")
    Stub.fire("PLAYER_LOGOUT")
    local savedA, savedC = RenatusDB, RenatusCharDB
    local ns2, S2 = boot({ specIndex = 1, savedAccount = savedA, savedChar = savedC })
    -- reconnect "later", outside instances: the stub restarts at t=0, simulate the gap
    S2.now = 5000
    ns2.Expedition:OnLogin()
    local exp = eventsOf(ns2, "EXPEDITION")[1]
    assert(exp, "cloturee")
    eq(exp.ded[1], "finish"); eq(exp.p.type, "RAID"); eq(exp.p.deaths, 1)
end)

print("Tableau de chasse automatique")

local GORBASH = { name = "Gorbash", realm = "Forever", guild = "Les Crocs de Sang", level = 25, race = "Orc", class = "WARRIOR", pvp = true }

test("sans guilde rivale configuree : rien n'est enregistre", function()
    local ns = boot({ specIndex = 1, units = { target = GORBASH } })
    Stub.fire("PLAYER_TARGET_CHANGED")
    eq(#eventsOf(ns, "ENEMY_SEEN"), 0)
end)

test("rival cible : fiche creee, une observation par 10 min", function()
    local ns, S = boot({ specIndex = 1, units = { target = GORBASH, mouseover = GORBASH } })
    ns.char.rivalGuild = "les crocs de sang "
    Stub.fire("PLAYER_TARGET_CHANGED")
    Stub.fire("UPDATE_MOUSEOVER_UNIT")
    eq(#eventsOf(ns, "ENEMY_SEEN"), 1)
    local ev = eventsOf(ns, "ENEMY_SEEN")[1]
    eq(ev.p.name, "Gorbash"); eq(ev.p.level, 25); eq(ev.p.class, "WARRIOR"); eq(ev.p.race, "Orc")
    Stub.advance(601)
    Stub.fire("UPDATE_MOUSEOVER_UNIT")
    eq(#eventsOf(ns, "ENEMY_SEEN"), 2)
    local enemies = ns.Views.Enemies(ns.Store.Dataset())
    eq(#enemies, 1); eq(enemies[1].level, 25)
end)

test("autre guilde, PNJ ou nom secret : ignores", function()
    local secret = { name = { secret = true }, guild = "Les Crocs de Sang" }
    local ns = boot({ specIndex = 1, units = {
        target = { name = "Passant", guild = "Les Gentils" },
        mouseover = { name = "Garde", guild = "Les Crocs de Sang", player = false },
        nameplate1 = secret } })
    ns.char.rivalGuild = "Les Crocs de Sang"
    Stub.fire("PLAYER_TARGET_CHANGED"); Stub.fire("UPDATE_MOUSEOVER_UNIT"); Stub.fire("NAME_PLATE_UNIT_ADDED", "nameplate1")
    eq(#eventsOf(ns, "ENEMY_SEEN"), 0)
end)

print("Alarme guilde rivale")

-- Plays the sounds into S.alarmSounds (the stub has no PlaySound).
local function withAlarmSound(S)
    S.alarmSounds = {}
    function PlaySound(id, channel) table.insert(S.alarmSounds, { id = id, channel = channel }) end
end

test("alarme : rival en vue, bandeau et son, une fois par 5 min", function()
    local ns, S = boot({ specIndex = 1, units = { target = GORBASH, nameplate1 = GORBASH } })
    withAlarmSound(S)
    ns.char.rivalGuild = "Les Crocs de Sang"
    Stub.fire("PLAYER_TARGET_CHANGED")
    local banner = ns.Alarm.frame
    assert(banner and banner:IsShown(), "bandeau affiche")
    eq(ns.Alarm.lastTitle, "Rival en vue")
    assert(ns.Alarm.lastText:find("Gorbash"), ns.Alarm.lastText)
    assert(ns.Alarm.lastText:find("25"), "niveau")
    eq(#S.alarmSounds, 1); eq(S.alarmSounds[1].channel, "Master")
    Stub.fire("NAME_PLATE_UNIT_ADDED", "nameplate1")
    eq(#S.alarmSounds, 1, "meme ennemi : pas de nouvelle alarme")
    Stub.advance(ns.Alarm.SHOW_TIME + 0.5)
    eq(banner:IsShown(), false, "le bandeau s'efface")
    Stub.advance(ns.Alarm.COOLDOWN)
    Stub.fire("NAME_PLATE_UNIT_ADDED", "nameplate1")
    eq(#S.alarmSounds, 2, "5 minutes plus tard : nouvelle alarme")
    PlaySound = nil
end)

test("alarme : plusieurs rivaux regroupes, un seul son", function()
    local function rival(name) return { name = name, guild = "Les Crocs de Sang", level = 30, class = "MAGE" } end
    local ns, S = boot({ specIndex = 1, units = { nameplate1 = rival("Aa"), nameplate2 = rival("Bb"),
        nameplate3 = rival("Cc"), nameplate4 = rival("Dd") } })
    withAlarmSound(S)
    ns.char.rivalGuild = "Les Crocs de Sang"
    for i = 1, 4 do Stub.fire("NAME_PLATE_UNIT_ADDED", "nameplate" .. i) end
    eq(ns.Alarm.lastTitle, "4 rivaux en vue")
    assert(ns.Alarm.lastText:find("et 1 autre"), ns.Alarm.lastText)
    eq(#S.alarmSounds, 1)
    PlaySound = nil
end)

test("alarme : desactivee, sans son, autre guilde, champ de bataille", function()
    local ns, S = boot({ specIndex = 1, units = { target = GORBASH, mouseover = { name = "Passant", guild = "Les Gentils" } } })
    withAlarmSound(S)
    ns.char.rivalGuild = "Les Crocs de Sang"
    Stub.fire("UPDATE_MOUSEOVER_UNIT")
    eq(ns.Alarm.frame, nil, "autre guilde : rien")
    ns.char.alarm.enabled = false
    Stub.fire("PLAYER_TARGET_CHANGED")
    eq(ns.Alarm.frame, nil, "desactivee : rien")
    eq(#eventsOf(ns, "ENEMY_SEEN"), 1, "le tableau de chasse continue")
    ns.char.alarm.enabled, ns.char.alarm.sound = true, false
    S.instance = { type = "pvp", name = "Goulet des Chanteguerres", iid = 489 }
    Stub.fire("PLAYER_TARGET_CHANGED")
    eq(ns.Alarm.frame, nil, "champ de bataille : rien")
    S.instance = nil
    Stub.fire("PLAYER_TARGET_CHANGED")
    assert(ns.Alarm.frame:IsShown(), "bandeau")
    eq(#S.alarmSounds, 0, "sans son")
    PlaySound = nil
end)

test("alarme : test toujours possible, mode essai sur tout joueur ennemi", function()
    local horde = { name = "Grunt", guild = "La Horde Unie", level = 40, class = "ROGUE" }
    local ns, S = boot({ specIndex = 1, units = { target = horde } })
    withAlarmSound(S)
    function UnitIsEnemy(_, unit) return unit ~= "player" end
    ns.char.alarm.enabled, ns.char.alarm.sound = false, false
    SlashCmdList.RENATUS("alarme test")
    assert(ns.Alarm.frame:IsShown(), "le test s'affiche meme desactivee")
    eq(#S.alarmSounds, 1, "et se fait entendre")
    ns.Alarm.frame:Hide()
    ns.char.alarm.enabled = true
    Stub.fire("PLAYER_TARGET_CHANGED")
    eq(ns.Alarm.frame:IsShown(), false, "pas rival, pas d'essai : rien")
    SlashCmdList.RENATUS("alarme essai")
    eq(ns.Alarm.trial, true)
    Stub.fire("PLAYER_TARGET_CHANGED")
    assert(ns.Alarm.frame:IsShown(), "essai : tout ennemi")
    eq(ns.Alarm.lastTitle, "Ennemi en vue (essai)")
    assert(ns.Alarm.lastText:find("<La Horde Unie>"), ns.Alarm.lastText)
    SlashCmdList.RENATUS("alarme off")
    eq(ns.char.alarm.enabled, false)
    UnitIsEnemy, PlaySound = nil, nil
end)

print("Tableau de chasse automatique (suite)")

test("mort juste apres avoir vu un rival : present (suppose), pas tueur", function()
    local ns = boot({ specIndex = 1, units = { nameplate3 = GORBASH } })
    ns.char.rivalGuild = "Les Crocs de Sang"
    Stub.fire("NAME_PLATE_UNIT_ADDED", "nameplate3")
    Stub.advance(10)
    Stub.fire("PLAYER_DEAD")
    local death = eventsOf(ns, "DEATH")[1]
    eq(death.p.enemies[1], "Gorbash"); eq(death.ded[1], "enemies"); eq(death.prov, "OBS")
    local enemies = ns.Views.Enemies(ns.Store.Dataset())
    eq(enemies[1].presentAtDeaths, 1)
    eq(ns.Views.Total(enemies[1].losses), 0, "aucune defaite inventee")
    Stub.advance(60)
    Stub.fire("PLAYER_DEAD")
    local withEnemies = 0
    for _, d in ipairs(eventsOf(ns, "DEATH")) do if d.p.enemies then withEnemies = withEnemies + 1 end end
    eq(withEnemies, 1, "fenetre de 30 s")
end)

local HONOR_FR = "%s meurt (victoire honorable : %s). Vous gagnez %d points d'honneur."

local function withPvpApi(kills)
    COMBATLOG_HONORGAIN = HONOR_FR
    local state = { kills = kills or 0 }
    function GetPVPSessionStats() return state.kills, 0 end
    function UnitIsEnemy(_, unit) return unit ~= "player" end
    return state
end

local function withoutPvpApi()
    COMBATLOG_HONORGAIN, GetPVPSessionStats, UnitIsEnemy = nil, nil, nil
end

test("victoire honorable : modele du message, toutes langues", function()
    local ns = boot({ specIndex = 1 })
    local p = ns.EnemyWatch.HonorPattern(HONOR_FR)
    eq(("Gorbash meurt (victoire honorable : Soldat). Vous gagnez 12 points d'honneur."):match(p), "Gorbash")
    local en = ns.EnemyWatch.HonorPattern("%s dies, honorable kill Rank: %s (Estimated Honor Points: %d)")
    eq(("Thrall dies, honorable kill Rank: Grunt (Estimated Honor Points: 5)"):match(en), "Thrall")
    eq(ns.EnemyWatch.HonorPattern("%s"), nil)
    eq(ns.EnemyWatch.HonorPattern(nil), nil)
end)

test("noms complets (WoW Forever) : repere et victoire honorable gardent le nom de famille", function()
    withPvpApi()
    local gorbash = { name = "Gorbash", guid = "Player-9-GORB", guild = "Les Crocs de Sang", level = 25, race = "Orc", class = "WARRIOR" }
    local ns = boot({ specIndex = 1, units = { target = gorbash },
        players = { ["Player-9-GORB"] = { name = "Gorbash Pipø", cl = "Guerrier", c = "WARRIOR", ra = "Orc" } } })
    ns.char.rivalGuild = "Les Crocs de Sang"
    ns.char.privacy.pvp = "G"
    Stub.fire("PLAYER_TARGET_CHANGED")
    eq(eventsOf(ns, "ENEMY_SEEN")[1].p.name, "Gorbash Pipø")
    Stub.fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Gorbash meurt (victoire honorable : Soldat). Vous gagnez 12 points d'honneur.")
    eq(eventsOf(ns, "PVP_KILL")[1].p.name, "Gorbash Pipø")
    eq(ns.EnemyWatch.Known("Gorbash Pipø").guild, "Les Crocs de Sang", "le tueur au nom complet retrouve")
    local enemies = ns.Views.Enemies(ns.Store.Dataset())
    eq(#enemies, 1); eq(enemies[1].display, "Gorbash Pipø")
    withoutPvpApi()
end)

test("victoire honorable sur un rival : nomme, compte dans sa fiche", function()
    withPvpApi()
    local ns = boot({ specIndex = 1, units = { target = GORBASH } })
    ns.char.rivalGuild = "Les Crocs de Sang"
    ns.char.privacy.pvp = "G"
    Stub.fire("PLAYER_TARGET_CHANGED")
    Stub.fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Gorbash meurt (victoire honorable : Soldat). Vous gagnez 12 points d'honneur.")
    Stub.fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Gorbash meurt (victoire honorable : Soldat). Vous gagnez 12 points d'honneur.")
    local kills = eventsOf(ns, "PVP_KILL")
    eq(#kills, 1, "annonce une seule fois")
    eq(kills[1].p.name, "Gorbash"); eq(kills[1].p.guild, "Les Crocs de Sang"); eq(kills[1].p.level, 25)
    eq(kills[1].vis, "G"); eq(kills[1].prov, "OBS")
    local enemies = ns.Views.Enemies(ns.Store.Dataset())
    eq(ns.Views.Total(enemies[1].wins), 1)
    assert(ns.Types.Raw(kills[1]):find("victoire honorable sur Gorbash"), ns.Types.Raw(kills[1]))
    withoutPvpApi()
end)

test("victoire honorable hors guilde rivale : nommee, guilde, race, niveau ; victoire dans sa fiche", function()
    withPvpApi()
    local passant = { name = "Passant", guild = "Les Gentils", level = 22, race = "Tauren", class = "Druide" }
    local ns = boot({ specIndex = 1, units = { mouseover = passant } })
    ns.char.rivalGuild = "Les Crocs de Sang"
    Stub.fire("UPDATE_MOUSEOVER_UNIT")
    Stub.fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Passant meurt (victoire honorable : Soldat). Vous gagnez 9 points d'honneur.")
    local k = eventsOf(ns, "PVP_KILL")[1]
    assert(k, "victoire enregistree")
    eq(k.p.name, "Passant"); eq(k.p.guild, "Les Gentils"); eq(k.p.race, "Tauren"); eq(k.p.level, 22); eq(k.prov, "OBS")
    eq(#eventsOf(ns, "ENEMY_SEEN"), 0, "les simples rencontres restent limitees a la guilde rivale")
    local _, byKey = ns.Views.Enemies(ns.Store.Dataset())
    eq(ns.Views.Total(byKey["passant"].wins), 1, "victoire dans la fiche")
    assert(ns.Types.Raw(k):find("victoire honorable sur Passant <Les Gentils>"), ns.Types.Raw(k))
    withoutPvpApi()
end)

test("victoire honorable : message sans rang, format inconnu, messages non reconnus gardes", function()
    withPvpApi()
    COMBATLOG_HONORGAIN_NO_RANK = "%s meurt, victoire honorable (%d points d'honneur estimés)"
    local grom = { name = "Grom", guild = "Horde", level = 30, race = "Orc", class = "WARRIOR" }
    local ns = boot({ specIndex = 1, units = { mouseover = grom } })
    ns.char.rivalGuild = "Les Crocs de Sang"
    Stub.fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Zug meurt, victoire honorable (12 points d'honneur estimés)")
    eq(newestOf(ns, "PVP_KILL")[1].p.name, "Zug", "format sans rang")
    -- unknown wording: an enemy seen just before whose name starts the message
    Stub.fire("UPDATE_MOUSEOVER_UNIT")
    Stub.fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Grom est vaincu ! Honneur +8")
    eq(newestOf(ns, "PVP_KILL")[1].p.name, "Grom", "nom d'un ennemi vu")
    eq(newestOf(ns, "PVP_KILL")[1].p.level, 30)
    -- not a name: kept to fix the formats
    Stub.fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Vous avez gagné 5 points d'honneur.")
    eq(#newestOf(ns, "PVP_KILL"), 2)
    eq(ns.char.honorMisses[1].msg, "Vous avez gagné 5 points d'honneur.")
    COMBATLOG_HONORGAIN_NO_RANK = nil
    withoutPvpApi()
end)

test("victoire honorable sans message : la victime est l'ennemi vu mort (cible, barres de nom)", function()
    local api = withPvpApi(2)
    local mort = { name = "Krosh", guild = "Les Crocs de Sang", level = 35, race = "Troll", class = "MAGE", dead = true }
    local vivant = { name = "Vivace", level = 35, race = "Orc", class = "ROGUE" }
    local ns, S = boot({ specIndex = 1, units = { nameplate3 = vivant } })
    ns.char.rivalGuild = "Les Crocs de Sang"
    -- the enemy dies on screen, then the counter goes up without a message
    S.units.target = mort
    Stub.fire("UNIT_HEALTH", "target")
    S.units.target = nil
    api.kills = 3
    Stub.fire("PLAYER_PVP_KILLS_CHANGED")
    Stub.advance(3)
    local k = newestOf(ns, "PVP_KILL")
    eq(#k, 1)
    eq(k[1].p.name, "Krosh"); eq(k[1].p.guild, "Les Crocs de Sang"); eq(k[1].prov, "DED", "victime deduite")
    local _, byKey = ns.Views.Enemies(ns.Store.Dataset())
    eq(ns.Views.Total(byKey["krosh"].wins), 1, "compte dans sa fiche")
    -- two kills at once, nobody seen dead: unnamed
    api.kills = 5
    Stub.fire("PLAYER_PVP_KILLS_CHANGED")
    Stub.advance(3)
    k = newestOf(ns, "PVP_KILL")
    eq(#k, 3); eq(k[1].p.name, nil); eq(k[1].prov, "DED")
    withoutPvpApi()
end)

test("victoire honorable : compteur inconnu a la connexion, la premiere victoire compte", function()
    local api = withPvpApi()
    api.kills = nil
    local ns = boot({ specIndex = 1 })
    api.kills = 1
    Stub.fire("PLAYER_PVP_KILLS_CHANGED")
    Stub.advance(3)
    eq(#eventsOf(ns, "PVP_KILL"), 1)
    withoutPvpApi()
end)

test("victoire honorable : comptee sur la bataille en champ de bataille ; compteur sans message = deduite", function()
    local api = withPvpApi(3)
    local ns, S = boot({ specIndex = 1, instance = { type = "pvp", name = "Goulet", iid = 489 } })
    Stub.fire("PLAYER_ENTERING_WORLD")
    Stub.fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Gorbash meurt (victoire honorable : Soldat). Vous gagnez 12 points d'honneur.")
    eq(#eventsOf(ns, "PVP_KILL"), 0, "champ de bataille")
    local st = ns.char.expedition
    assert(st and st.kind == "PVP", "bataille en cours")
    eq(st.counts.hk, 1, "comptee sur la bataille")
    Stub.advance(10)
    S.instance = nil
    ns.Expedition:Evaluate()
    Stub.advance(ns.Expedition.REENTRY)
    ns.Expedition:Evaluate()
    local exp = eventsOf(ns, "EXPEDITION")
    eq(#exp, 1); eq(exp[1].p.hk, 1, "victoires honorables de la bataille")
    api.kills = 4
    Stub.fire("PLAYER_PVP_KILLS_CHANGED")
    Stub.advance(3)
    local k = eventsOf(ns, "PVP_KILL")
    eq(#k, 1); eq(k[1].prov, "DED")
    -- with the message, the counter does not add a second one
    api.kills = 5
    Stub.fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Grom meurt (victoire honorable : Soldat). Vous gagnez 12 points d'honneur.")
    Stub.fire("PLAYER_PVP_KILLS_CHANGED")
    Stub.advance(3)
    eq(#eventsOf(ns, "PVP_KILL"), 2)
    withoutPvpApi()
end)

test("bilan : toute la Horde et la guilde rivale a part", function()
    local ds = { events = {
        { k = "PVP_KILL", p = { race = "Tauren" }, prov = "OBS" },
        { k = "PVP_KILL", p = {}, prov = "DED" },
        { k = "PVP_KILL", p = { name = "Gorbash", guild = "Les Crocs" }, prov = "OBS" },
        { k = "PVP_CLASH", p = { name = "Gorbash", result = "loss" }, prov = "MAN" },
        { k = "PVP_CLASH", p = { name = "Passant", result = "win" }, prov = "MAN" },
        { k = "DEATH", p = { killer = { n = "Passant", pl = true } }, prov = "LOG" },
    } }
    local ns = boot({ specIndex = 1 })
    local enemies = ns.Views.Enemies({ events = ds.events, rival = "Les Crocs" })
    local horde, rival = ns.Views.PvpScore(ds, enemies)
    eq(horde.w, 4); eq(horde.l, 2)
    eq(rival.w, 1); eq(rival.l, 1)
end)

print("Reglages de guilde (officiers)")

local OFFICERS = { { name = "Testeur", rank = 1 }, { name = "Bob", rank = 1 }, { name = "Carol", rank = 4 } }

-- A GUILD_CONFIG event as received from another member.
local function receivedConfig(ns, who, s, t, rival)
    local ev = { v = 1, id = who.guid .. ":" .. s, a = who.guid, n = who.name, s = s, t = t, k = "GUILD_CONFIG",
        g = ns.Context.GuildKey(), vis = "G", prov = "MAN", p = { rival = rival } }
    assert(ns.Store.Insert(ev))
    return ev
end

test("officier : guilde rivale diffusee depuis Renatus_Admin, appliquee au tableau de chasse", function()
    local ns, A, S = bootAdmin({ specIndex = 1, rank = 1, roster = OFFICERS, units = { target = GORBASH } })
    eq(ns.GuildConfig.Rival(), nil)
    SlashCmdList.RENATUSADMIN("")
    local panel = A.window.pages.rival
    A.window.tabs.rival:Click()
    eq(panel:IsShown(), true)
    eq(panel.publish.gcDisabled, false, "officier : bouton actif")
    panel.rival:SetText("  Les Crocs de Sang ")
    panel.publish:Click()
    local cfg = eventsOf(ns, "GUILD_CONFIG")[1]
    eq(cfg.vis, "G"); eq(cfg.p.rival, "Les Crocs de Sang")
    eq(ns.GuildConfig.Rival(), "Les Crocs de Sang")
    assert(panel.info:GetText():find("Testeur"), "auteur affiche")
    eq(#ns.Views.Filter(ns.Store.Dataset().events, {}), 0, "masque de la chronologie")
    Stub.fire("PLAYER_TARGET_CHANGED")
    eq(#eventsOf(ns, "ENEMY_SEEN"), 1, "rival observe")
    -- other settings kept when only the rival changes; empty = no rival
    ns.GuildConfig.Publish({ rival = "" })
    eq(ns.GuildConfig.Rival(), nil)
end)

test("tableau de chasse : les champs de bataille et les arenes ne comptent pas", function()
    local ns = boot()
    local bg, arena, world = { it = "pvp", z = "Goulet des Chanteguerres" }, { it = "arena" }, { z = "Les Paluns" }
    local ds = { rival = "Les Crocs", events = {
        { k = "DEATH", t = 400, p = { killer = { n = "Brute", pl = true, gd = "Les Crocs" } }, prov = "OBS", loc = bg },
        { k = "DEATH", t = 390, p = { killer = { n = "Duelliste", pl = true } }, prov = "OBS", loc = arena },
        { k = "ENEMY_SEEN", t = 380, p = { name = "Guetteur", guild = "Les Crocs" }, prov = "OBS", loc = bg },
        { k = "DEATH", t = 300, p = { killer = { n = "Embusque", pl = true, gd = "Les Crocs" } }, prov = "OBS", loc = world },
        { k = "PVP_KILL", t = 200, p = {}, prov = "DED", loc = world },
    } }
    local enemies, byKey = ns.Views.Enemies(ds)
    local horde, rival = ns.Views.PvpScore(ds, enemies)
    eq(horde.w, 1); eq(horde.l, 1, "seule la mort en monde ouvert compte")
    eq(rival.l, 1)
    eq(byKey["brute"], nil, "tueur de champ de bataille ignore")
    eq(byKey["duelliste"], nil, "tueur d'arene ignore")
    eq(byKey["guetteur"], nil, "rival vu en champ de bataille ignore")
    eq(#byKey["embusque"].encounters, 1)
end)

test("tableau de chasse : un prenom partage ne fait pas d'un autre un rival (El Pipo / El Wrdox)", function()
    local ns = boot()
    local ds = { rival = "Cest Dieu qui pilote",
        rivalRoster = { guild = "Cest Dieu qui pilote", at = 50, members = { { n = "El Pipø", lvl = 9, cl = "PRIEST" } } },
        events = {
            { k = "PVP_KILL", t = 300, p = { name = "El Wrdox", guild = "Team H", class = "MAGE", level = 50 }, prov = "OBS" },
            { k = "DEATH", t = 250, p = { killer = { n = "El Guzmán", pl = true, gd = "F a t b o i" } }, prov = "OBS", n = "Pokaï" },
            { k = "ENEMY_SEEN", t = 200, p = { name = "El", guild = "Team H" }, prov = "OBS" },
            { k = "ENEMY_SEEN", t = 100, p = { name = "Ladou", guild = "Cest Dieu qui pilote" }, prov = "OBS" },
        } }
    local enemies, byKey, keyOf = ns.Views.Enemies(ds)
    local _, rival = ns.Views.PvpScore(ds, enemies)
    eq(rival.w, 0, "la victoire sur El Wrdox (Team H) ne compte pas contre la rivale")
    eq(rival.l, 0, "la defaite contre El Guzman non plus")
    eq(byKey["el wrdox"].rival, nil); eq(byKey["el wrdox"].guild, "Team H")
    eq(byKey["el pipø"].rival, true, "le rival de l'armurerie a sa propre fiche")
    eq(#byKey["el pipø"].encounters, 0)
    eq(byKey["el"].rival, nil, "un El vu sans nom complet reste a part")
    eq(keyOf("El"), "el", "prenom ambigu")
    eq(keyOf("Ladou"), "ladou", "prenom seul sans nom complet connu")
    eq(ns.Views.SameName("Ladou", "Ladou Pipø"), true)
    eq(ns.Views.SameName("El Wrdox", "El Pipø"), false)
    -- a first name alone still joins the only full name it starts
    table.insert(ds.events, { k = "ENEMY_SEEN", t = 50, p = { name = "Ladou Pipø", guild = "Cest Dieu qui pilote" }, prov = "OBS" })
    enemies, byKey, keyOf = ns.Views.Enemies(ds)
    eq(keyOf("ladou"), "ladou pipø"); eq(#byKey["ladou pipø"].encounters, 2)
end)

test("tableau de chasse : repartir de 0-0 a une date, sans rien effacer, pour toute la guilde", function()
    local ns, A = bootAdmin({ specIndex = 1, rank = 1, roster = OFFICERS })
    local ds = { rival = "Les Crocs", events = {
        { k = "PVP_KILL", t = 300, p = { name = "Apres", guild = "Autre" }, prov = "OBS" },
        { k = "ENEMY_NOTE", t = 150, p = { name = "Gorbash", nickname = "Le Broyeur", sworn = true }, prov = "MAN", a = "A" },
        { k = "PVP_KILL", t = 100, p = {}, prov = "DED" },
        { k = "PVP_CLASH", t = 100, p = { name = "Gorbash", result = "loss" }, prov = "MAN" },
        { k = "DEATH", t = 100, p = { killer = { n = "Avant", pl = true } }, prov = "OBS" },
    } }
    local enemies, byKey = ns.Views.Enemies(ds)
    local horde = ns.Views.PvpScore(ds, enemies)
    eq(horde.w, 2); eq(horde.l, 2)
    ds.huntSince = 200
    enemies, byKey = ns.Views.Enemies(ds)
    horde = ns.Views.PvpScore(ds, enemies)
    eq(horde.w, 1, "seule la victoire d'apres compte"); eq(horde.l, 0)
    eq(byKey["avant"], nil, "tueur d'avant oublie")
    eq(byKey["gorbash"].nicknames[1].text, "Le Broyeur", "surnom garde")
    eq(next(byKey["gorbash"].swornVotes), nil, "vote d'avant oublie")
    -- officer: Renatus_Admin, Remise a zero page
    SlashCmdList.RENATUSADMIN("")
    A.window.tabs.reset:Click()
    local page = A.window.pages.reset
    eq(page.huntUndo.gcDisabled, true, "rien a annuler")
    page.huntReset:Click()
    eq(ns.GuildConfig.HuntSince(), nil, "confirmation demandee")
    page.huntReset:Click()
    local since = ns.GuildConfig.HuntSince()
    assert(since, "date diffusee")
    eq(ns.Store.Dataset().huntSince, since)
    assert(page.huntInfo:GetText():find("Compté depuis le"), page.huntInfo:GetText())
    -- the rival guild is kept; undo goes back to the beginning
    ns.GuildConfig.Publish({ rival = "Les Crocs" })
    eq(ns.GuildConfig.HuntSince(), since, "date gardee quand la guilde rivale change")
    page.huntUndo:Click()
    eq(ns.GuildConfig.HuntSince(), nil)
    eq(ns.GuildConfig.Rival(), "Les Crocs")
end)

test("simple membre : ne peut pas diffuser, mais applique le reglage d'un officier", function()
    local ns, A = bootAdmin({ specIndex = 1, rank = 3, roster = { { name = "Testeur", rank = 3 }, { name = "Bob", rank = 1 } } })
    local ev, why = ns.GuildConfig.Publish({ rival = "X" })
    eq(ev, nil); eq(why, "rang")
    A.Open("rival")
    eq(A.window.pages.rival.publish.gcDisabled, true, "bouton inactif")
    assert(A.window.status:GetText():find("Consultation"), A.window.status:GetText())
    receivedConfig(ns, BOB, 1, 1000, "Les Crocs de Sang")
    eq(ns.GuildConfig.Rival(), "Les Crocs de Sang")
end)

test("liste de guilde demandee au jeu : le reglage d'un officier s'applique sans ouvrir la fenetre de guilde", function()
    local ns, A, S = bootAdmin({ specIndex = 1, rank = 1, roster = OFFICERS, rosterPending = true })
    assert(S.rosterRequests >= 1, "liste demandee a la connexion")
    Stub.advance(1)
    receivedConfig(ns, BOB, 1, 1000, "Les Crocs de Sang")
    eq(ns.GuildConfig.Rival(), "Les Crocs de Sang")
    A.Open("diag")
    local diag = A.window.pages.diag.guildInfo:GetText()
    assert(diag:find("Liste de guilde : 3 membre") and diag:find("valable") and diag:find("dans la liste : 1"), diag)
end)

test("WoW Forever : prenom + nom dans la liste de guilde, prenom seul ailleurs", function()
    -- by first name (no GUID from the client)
    local ns, A = bootAdmin({ specIndex = 1, rank = 1, roster = { { name = "Testeur", full = "Testeur Dupont", rank = 1 } } })
    ns.GuildConfig.Publish({ rival = "Les Crocs" })
    eq(ns.GuildConfig.Rival(), "Les Crocs")
    A.Open("diag")
    local diag = A.window.pages.diag.guildInfo:GetText()
    assert(diag:find("valable") and diag:find("Testeur Dupont"), diag)
    -- by GUID, even if the first name differs
    local ns2 = bootAdmin({ specIndex = 1, rank = 1, roster = { { name = "x", full = "Autre Nom", rank = 1, guid = "Player-1-ABC" } } })
    ns2.GuildConfig.Publish({ rival = "Les Crocs" })
    eq(ns2.GuildConfig.Rival(), "Les Crocs")
    -- a rank-4 member with the same first name as an officer does not count as officer
    eq(ns.Store.FindInRoster({ { name = "Bob Un", first = "Bob", rank = 4 } }, "G2", "Bob").rank, 4)
    eq(ns.Store.FindInRoster({ { name = "Bob Un", first = "Bob", rank = 1, guid = "G1" } }, "G2", "Bob"), nil,
        "GUID connus : un homonyme ne compte pas")
    -- a first name a main and an alt share names no one
    local twins = { { name = "Renaa Fitzherak", first = "Renaa", class = "DRUID" }, { name = "Renaa Gold", first = "Renaa", class = "ROGUE" } }
    eq(ns.Store.FindInRoster(twins, nil, "Renaa"), nil, "prenom partage : personne")
    eq(ns.Store.FindInRoster(twins, nil, "Renaa Gold").class, "ROGUE", "nom complet")
    eq(ns.Store.FindInRoster({ twins[1] }, nil, "Renaa").class, "DRUID", "prenom unique")
end)

test("WoW Forever : onglet Membres, prenom + nom, sans doublon", function()
    local ns = boot({ specIndex = 1, roster = { { name = "Testeur", full = "Testeur Dupont", rank = 1 }, { name = "Bob", full = "Bob Martin" } } })
    ns.char.privacy.progression = "G"
    Stub.fire("PLAYER_LEVEL_UP", 21)
    local list = ns.Views.Members(ns.Store.Dataset())
    eq(#list, 2, "pas de Testeur + Testeur Dupont")
    eq(list[1].display, "Testeur Dupont"); eq(list[1].hasAddon, true); eq(list[1].name, "Testeur")
    eq(list[2].display, "Bob Martin")
    local ev = eventsOf(ns, "LEVEL_UP")[1]
    assert(ns.Types.Describe(ev, true):find("^Testeur Dupont "), ns.Types.Describe(ev, true))
    ns.UI.Open("members")
    eq(RenatusMainFrame.containers.members.list.items[1].display, "Testeur Dupont")
end)

test("reglage d'un non-officier ignore ; le plus recent gagne ; officier retrogade ignore", function()
    local S = Stub.reset({ specIndex = 1, roster = OFFICERS })
    local ns = Stub.loadAddon(ROOT, NAME)
    ns.char.rivalGuild = "Ancienne"
    eq(ns.GuildConfig.Rival(), "Ancienne", "repli : reglage local d'avant")
    receivedConfig(ns, CAROL, 1, 3000, "Usurpateurs")
    eq(ns.GuildConfig.Rival(), "Ancienne", "rang 4 : ignore")
    receivedConfig(ns, BOB, 1, 1000, "Premiere")
    receivedConfig(ns, BOB, 2, 2000, "Seconde")
    eq(ns.GuildConfig.Rival(), "Seconde", "le plus recent")
    S.roster[2].rank = 5
    Stub.fire("GUILD_ROSTER_UPDATE")
    eq(ns.GuildConfig.Rival(), "Ancienne", "Bob retrogade : ses reglages ne comptent plus")
end)

test("element GUILD_CONFIG du compagnon : publie depuis la Redaction", function()
    local ns, A = bootAdmin({ specIndex = 1, rank = 0, roster = { { name = "Testeur", rank = 0 } } })
    RenatusPress = { version = 1, items = { { id = "cfg1", kind = "GUILD_CONFIG", p = { rival = "Cest Dieu qui pilote" } } } }
    local item = A.Press.Pending()[1]
    eq(A.Press.Label(item), "Guilde rivale : Cest Dieu qui pilote")
    assert(A.Press.Publish(item))
    eq(ns.GuildConfig.Rival(), "Cest Dieu qui pilote")
    eq(#A.Press.Pending(), 0)
    RenatusPress = nil
end)

test("armurerie : effectif publie (EXT) et affiche sur la fiche de l'ennemi", function()
    local LADOU = { name = "Ladou", realm = "Forever", guild = "Cest Dieu qui pilote", level = 24, race = "Tauren", class = "WARRIOR", pvp = true }
    local ns, A = bootAdmin({ specIndex = 1, rank = 1, roster = OFFICERS, units = { target = LADOU } })
    RenatusPress = { version = 1, items = {
        { id = "cfg:1", kind = "GUILD_CONFIG", t = 10, p = { rival = "Cest Dieu qui pilote" } },
        { id = "roster:x:1", kind = "RIVAL_ROSTER", t = 11, p = { guild = "Cest Dieu qui pilote", count = 10, at = 100,
            members = { { n = "Ladou Pipø", lvl = 25, rk = 2, cl = "WARRIOR", ra = "Tauren", gs = 159, ll = 50 },
                        { n = "Inoups Acrilège", lvl = 21, rk = 0 } } } },
    } }
    local items = A.Press.Pending()
    eq(A.Press.Label(items[2]), "Effectif de Cest Dieu qui pilote : 10 membre(s)")
    assert(A.Press.Publish(items[1])); assert(A.Press.Publish(items[2]))
    local ev = eventsOf(ns, "RIVAL_ROSTER")[1]
    eq(ev.prov, "EXT"); eq(ev.vis, "G")
    eq(ns.Sync.Validate(ev, ns.Context.GuildKey()) ~= nil, true, "provenance EXT acceptee par la synchro")
    eq(ns.GuildConfig.Roster(), ev)
    local m = ns.GuildConfig.ArmoryInfo("ladou")
    eq(m.gs, 159)
    eq(ns.GuildConfig.ArmoryInfo("Lad"), nil)
    Stub.fire("PLAYER_TARGET_CHANGED")
    ns.UI.Open("wanted")
    local c = RenatusMainFrame.containers.wanted
    assert(c.rival:GetText():find("10 membre"), c.rival:GetText())
    c:ShowDetail(ns.Views.Enemies(ns.Store.Dataset())[1])
    local left = c.detailFrame.left.fontString:GetText()
    assert(left:find("Armurerie") and left:find("score d'équipement 159") and left:find("rang 2"), left)
    -- the whole rival guild is in the registry, met or not
    local list = ns.Views.Enemies(ns.Store.Dataset())
    eq(#list, 2, "Ladou (croise) + Inoups (armurerie seulement), pas de doublon Ladou / Ladou Pipø")
    eq(list[1].name, "Ladou"); eq(list[1].rival, true)
    eq(list[2].name, "Inoups"); eq(list[2].rival, true); eq(list[2].lastSeen, nil); eq(list[2].level, 21)
    eq(list[1].display, "Ladou Pipø", "nom complet affiche")
    -- a wanted poster typed with the full name lands on the same enemy
    ns.Store.AddManual("WANTED", { name = "ladou pipø", reason = "Camping" })
    local posters, enemies = ns.Views.Wanted(ns.Store.Dataset())
    eq(#enemies, 2, "pas de doublon pour le nom complet")
    eq(posters[1].enemy, enemies[1])
    local _, _, keyOf = ns.Views.Enemies(ns.Store.Dataset())
    eq(keyOf("Ladou Pipø"), keyOf("ladou"))
    c:Refresh()
    c.detail = nil; c.view = "registry"; c:Refresh()
    assert(c.registry.rows[1].name:GetText():find("Ladou Pipø"), "registre : nom complet")
    local row2 = c.registry.rows[2]
    assert(row2.name:GetText():find("GUILDE RIVALE"), row2.name:GetText())
    assert(row2.sub:GetText():find("jamais croisé") and row2.sub:GetText():find("chef de guilde"), row2.sub:GetText())
    RenatusPress = nil
end)

test("armurerie : l'effectif le plus recent est publie tout seul a la connexion d'un officier", function()
    local ns, A, S = bootAdmin({ specIndex = 1, rank = 1, roster = OFFICERS })
    local function roster(id, at, n)
        return { id = id, kind = "RIVAL_ROSTER", t = at, p = { guild = "Les Crocs", count = n, at = at,
            members = { { n = "Ladou Pipø", lvl = 25 } } } }
    end
    RenatusPress = { version = 1, items = {
        { id = "cfg:1", kind = "GUILD_CONFIG", t = 10, p = { rival = "Les Crocs" } },
        roster("roster:crocs:1", 100, 1), roster("roster:crocs:2", 200, 2),
        roster("roster:autre", 300, 3),
    } }
    RenatusPress.items[4].p.guild = "Autre guilde"
    eq(A.Press.AutoRoster(), nil, "pas de guilde rivale en vigueur : rien")
    assert(A.Press.Publish(A.Press.Pending()[1]))
    local ev = A.Press.AutoRoster()
    eq(ev.k, "RIVAL_ROSTER"); eq(ev.p.at, 200, "le plus recent")
    eq(ns.db.pressDone["roster:crocs:1"], "ignored")
    eq(ns.db.pressDone["roster:autre"], nil, "autre guilde : attend un clic")
    eq(ns.GuildConfig.Roster(), ev)
    eq(A.Press.AutoRoster(), nil, "rien de neuf")
    -- turned off
    ns.db.adminAutoRoster = false
    table.insert(RenatusPress.items, roster("roster:crocs:3", 400, 4))
    eq(A.Press.AutoRoster(), nil)
    ns.db.adminAutoRoster = nil
    -- once per session, on the guild roster update
    Stub.fire("GUILD_ROSTER_UPDATE")
    eq(ns.GuildConfig.Roster().p.at, 400)
    RenatusPress = nil
end)

test("armurerie : pas de publication automatique pour un non-officier", function()
    local ns, A = bootAdmin({ specIndex = 1, rank = 5, roster = { { name = "Testeur", rank = 5 } } })
    RenatusPress = { version = 1, items = { { id = "r", kind = "RIVAL_ROSTER", t = 1,
        p = { guild = "X", at = 1, members = {} } } } }
    ns.char.rivalGuild = "X"
    eq(A.Press.AutoRoster(), nil)
    eq(ns.db.pressDone["r"], nil)
    RenatusPress = nil
end)

test("sans Renatus_Admin : ni fenetre, ni icone d'administration", function()
    RenatusAdminFrame, RenatusAdminMinimapButton, SlashCmdList.RENATUSADMIN = nil, nil, nil   -- left by earlier tests
    local ns = boot({ specIndex = 1 })
    RenatusPress = { version = 1, items = {} }
    eq(Renatus.admin, nil)
    eq(RenatusAdminFrame, nil)
    eq(RenatusAdminMinimapButton, nil)
    eq(SlashCmdList.RENATUSADMIN, nil)
    RenatusPress = nil
end)

-- Every button of the members' window, by label (to compare with and without Renatus_Admin).
local function memberButtons()
    local labels = {}
    for _, f in ipairs(Stub.state.frames) do
        if f.label and f.label.GetText and f:IsShown() then
            local anc, inMain = f.parent, false
            while anc do if anc == RenatusMainFrame then inMain = true end; anc = anc.parent end
            if inMain then table.insert(labels, tostring(f.label:GetText())) end
        end
    end
    table.sort(labels)
    return table.concat(labels, "|")
end

test("fenetre des membres identique avec ou sans Renatus_Admin", function()
    local ns = boot({ specIndex = 1 })
    ns.UI.Open("gazette")
    local without = memberButtons()
    RenatusMainFrame = nil
    local nsA = bootAdmin({ specIndex = 1, rank = 0, roster = { { name = "Testeur", rank = 0 } } })
    RenatusPress = { version = 1, items = { { id = "a1", kind = "ARTICLE", p = { title = "T", body = "B" } } } }
    nsA.UI.Open("gazette")
    eq(memberButtons(), without)
    RenatusPress = nil
end)

test("fenetre d'administration : icone cle, /radmin, diagnostic, mode demo", function()
    local ns, A, S = bootAdmin({ specIndex = 1, settingsApi = true })
    eq(#S.settings.categories, 1, "plus de page Renatus Admin dans les Options du jeu")
    local icon = RenatusAdminMinimapButton
    assert(icon, "icone d'administration sur la minimap")
    assert(icon ~= ns.UI.Minimap.button, "distincte de celle des membres")
    icon.scripts.OnClick(icon, "LeftButton")
    eq(A.window:IsShown(), true)
    A.window.tabs.diag:Click()
    local diag = A.window.pages.diag
    assert(diag.syncInfo:GetText():find("Membres"), "etat de synchro")
    assert(diag.dataInfo:GetText():find("Schéma"), "donnees")
    diag.syncNow:Click()
    diag.demo:Click()
    eq(ns.char.ui.demo, true)
    SlashCmdList.RENATUSADMIN("")
    eq(A.window:IsShown(), false, "/radmin referme")
end)

print("Presse (compagnon)")

local function withPress(items)
    RenatusPress = { version = 1, items = items }
end

local OFFICER = { specIndex = 1, rank = 0, roster = { { name = "Testeur", rank = 0 } } }

test("elements du compagnon : en attente, publies signes LOG / GEN, jamais automatiques", function()
    local ns, A = bootAdmin(OFFICER)
    local Press = A.Press
    ns.char.privacy.combat = "G"
    Stub.fire("PLAYER_DEAD")
    local death = eventsOf(ns, "DEATH")[1]
    withPress({
        { id = "c1", kind = "DEATH_CAUSE", t = death.t, refs = { death.id },
          p = { victim = "Testeur", cause = "Hogger (Coup de massue)", killer = "Hogger" } },
        { id = "a1", kind = "ARTICLE", refs = { death.id },
          p = { title = "Drame à Elwynn", body = "Selon nos sources...", style = "sarcastique", format = "Brève" } },
        { id = "bad", kind = "INCONNU", p = {} },
    })
    eq(#Press.Pending(), 2)
    eq(#eventsOf(ns, "DEATH_CAUSE"), 0, "rien de publie tout seul")
    local cause = Press.Publish(Press.Pending()[1])
    eq(cause.prov, "LOG"); eq(cause.vis, "G"); eq(cause.refs[1], death.id); eq(cause.t, death.t)
    local ds = ns.Store.Dataset()
    eq(ds.causes[death.id], cause)
    eq(#ns.Views.Filter(ds.events, {}), 1, "DEATH_CAUSE masque de la chronologie (affiche sur la mort)")
    ns.UI.Open("journal")
    local row = RenatusMainFrame.containers.journal.list.rows[1]
    assert(row.line2:GetText():find("Hogger"), "cause affichee sur la ligne de la mort")
    Press.Ignore(Press.Pending()[1])
    eq(#Press.Pending(), 0)
    local clash = ns.Store.Add("PVP_CLASH", { name = "Gorbash", result = "loss", member = "Bob" }, { prov = "LOG", vis = "G" })
    eq(ns.Types.Describe(clash, true), "Testeur rapporte : Bob tombe face à Gorbash")
    local e = ns.Views.Enemies(ns.Store.Dataset())[1]
    eq(e.losses.LOG, 1); eq(e.memberList[1], "Bob")
    local savedA, savedC = RenatusDB, RenatusCharDB
    local _, A2 = bootAdmin({ specIndex = 1, rank = 0, roster = OFFICER.roster, savedAccount = savedA, savedChar = savedC })
    withPress({ { id = "c1", kind = "DEATH_CAUSE", p = { victim = "x", cause = "y" } } })
    eq(#A2.Press.Pending(), 0, "decisions memorisees")
    RenatusPress = nil
end)

test("gazette reelle : relue et publiee dans la fenetre d'administration, plus de vote pour la une", function()
    local ns, A = bootAdmin(OFFICER)
    local Press = A.Press
    withPress({ { id = "a1", kind = "ARTICLE", p = { title = "Une", body = "Texte", style = "épique", format = "Hebdomadaire" } },
                { id = "cfg", kind = "GUILD_CONFIG", p = { rival = "X" } } })
    local w = A.Open()
    eq(w.tabs.press.label:GetText(), "Rédaction (1)")
    eq(w.tabs.rival.label:GetText(), "Guilde rivale (1)")
    local row = w.pages.press.list.rows[1]
    eq(row.item.id, "a1", "reglage de guilde range dans l'onglet Guilde rivale")
    row.scripts.OnClick(row)
    assert(w.pages.press.preview.fontString:GetText():find("Texte"), "apercu de l'article")
    row.pub:Click()
    local art = eventsOf(ns, "ARTICLE")[1]
    eq(art.prov, "GEN")
    ns.UI.Open("gazette")
    local c = RenatusMainFrame.containers.gazette
    eq(c.current.id, art.id)
    eq(c.current.author, "Testeur")
    eq(c.paper.vote, nil, "plus de bouton de vote")
    eq(w.tabs.press.label:GetText(), "Rédaction")
    RenatusPress = nil
end)

test("non-officier : peut consulter la redaction, pas publier", function()
    local ns, A = bootAdmin({ specIndex = 1, rank = 3, roster = { { name = "Testeur", rank = 3 } } })
    withPress({ { id = "a1", kind = "ARTICLE", p = { title = "Une", body = "Texte" } } })
    local item = A.Press.Pending()[1]
    local ev, why = A.Press.Publish(item)
    eq(ev, nil); eq(why, "rang")
    local w = A.Open("press")
    eq(w.pages.press.list.rows[1].pub.gcDisabled, true, "bouton Publier inactif")
    eq(#eventsOf(ns, "ARTICLE"), 0)
    eq(#A.Press.Pending(), 1, "toujours en attente")
    RenatusPress = nil
end)

test("consentement gazette IA : publie et partage, le dernier choix compte", function()
    local ns = boot({ specIndex = 1, consent = "default" })
    local ev = eventsOf(ns, "AI_CONSENT")[1]
    eq(ev.p.ok, true, "coche par defaut, annonce a la connexion")
    eq(ev.vis, "G", "partage meme si la categorie est privee")
    eq(ns.char.exportConsent, true)
    local c = ns.UI.Options.fallbackPanel   -- no Settings API in this test: the single canvas page
    c.export:SetChecked(true)
    c.export:Click()
    eq(ns.Consent.LastConsent().p.ok, false, "decoche")
    c.export:Click()
    eq(#eventsOf(ns, "AI_CONSENT"), 3)
    eq(#ns.Views.Filter(ns.Store.Dataset().events, {}), 0, "masque de la chronologie")
    ns.Consent.SetConsent(true)
    eq(#eventsOf(ns, "AI_CONSENT"), 3, "pas de doublon")
    ns.Consent.SetConsent(false)
    eq(ns.Consent.LastConsent().p.ok, false, "retrait du consentement")
    eq(ns.char.exportConsent, false)
    -- the explicit "no" survives a new login
    local savedA, savedC = RenatusDB, RenatusCharDB
    local ns2 = boot({ specIndex = 1, savedAccount = savedA, savedChar = savedC })
    eq(ns2.char.exportConsent, false, "non conserve")
    eq(ns2.Consent.LastConsent().p.ok, false)
end)

test("consentement IA : guilde inconnue a la connexion -> annonce quand elle arrive", function()
    -- At PLAYER_LOGIN GetGuildInfo often answers nil although the player is in a guild.
    local ns2 = boot({ specIndex = 1, consent = "default", guild = false })
    eq(#eventsOf(ns2, "AI_CONSENT"), 0, "hors guilde : rien")
    local S = Stub.reset(withConsent({ specIndex = 1, consent = "default" }))
    S.guild = nil   -- IsInGuild() true, GetGuildInfo nil
    local ns = Stub.loadAddon(ROOT, NAME)
    eq(#eventsOf(ns, "AI_CONSENT"), 0, "guilde pas encore connue")
    S.guild = "Les Testeurs"
    Stub.fire("GUILD_ROSTER_UPDATE")
    eq(#eventsOf(ns, "AI_CONSENT"), 1, "annonce a l'arrivee de la guilde")
    eq(eventsOf(ns, "AI_CONSENT")[1].p.ok, true)
    Stub.fire("GUILD_ROSTER_UPDATE")
    eq(#eventsOf(ns, "AI_CONSENT"), 1, "une seule fois")
end)

test("consentement IA : ancien personnage jamais decide -> oui par defaut", function()
    local ns = boot({ specIndex = 1, savedChar = { schema = 1, exportConsent = false } })
    eq(ns.char.exportConsent, true)
    eq(ns.Consent.LastConsent().p.ok, true)
end)

print("Interface (v0.3)")

test("options (page de repli) : reglages du membre seulement", function()
    local ns = boot({ specIndex = 1 })
    local c = ns.UI.Options.fallbackPanel
    c.scripts.OnShow(c)
    eq(c.privacy.combat ~= nil, true, "confidentialite")
    eq(c.rival, nil, "pas de guilde rivale")
    eq(c.syncInfo, nil, "pas de diagnostic de synchro")
    eq(c.demo, nil, "pas de mode demo")
end)

print("Acces a l'addon (v0.4.2)")

test("bouton de minicarte : sur le bord, quelle que soit la taille de la minicarte", function()
    Stub.reset({ specIndex = 1 })
    local mapWidth = 198 -- Retail-based clients (Forever)
    Minimap.width = mapWidth
    local ns = Stub.loadAddon(ROOT, NAME)
    local b = ns.UI.Minimap.button
    assert(b and b:IsShown(), "bouton affiche")
    local x, y
    b.SetPoint = function(_, _, _, _, px, py) x, y = px, py end
    ns.char.ui.minimapAngle = 0
    ns.UI.Minimap:Update()
    assert(x > mapWidth / 2 and x < mapWidth / 2 + 16 and math.abs(y) < 1e-6, "sur le bord : x=" .. tostring(x))
    eq(ns.UI.Minimap.compartment, nil, "pas de menu des addons sur ce client")
    b.scripts.OnClick(b, "LeftButton")
    assert(RenatusMainFrame:IsShown(), "clic gauche : ouvre")
    b.scripts.OnClick(b, "LeftButton")
    eq(RenatusMainFrame:IsShown(), false, "clic gauche : ferme")
    ns.char.ui.showMinimap = false
    ns.UI.Minimap:Update()
    eq(b:IsShown(), false, "masquable")
end)

test("menu des addons de la minicarte (Retail) : ouvre la fenetre ou les parametres", function()
    local ns, S = boot({ specIndex = 1, compartment = true })
    eq(#S.compartment, 1)
    local entry = S.compartment[1]
    eq(entry.text, "Renatus")
    entry.func(nil, { buttonName = "LeftButton" })          -- 11.0+ menus
    assert(RenatusMainFrame:IsShown(), "ouvre")
    entry.func(nil, nil, nil, nil, "LeftButton")             -- 10.x menus
    eq(RenatusMainFrame:IsShown(), false, "ferme")
    entry.func(nil, { buttonName = "RightButton" })
    eq(ns.UI.current, "gazette", "clic droit : options du jeu, pas la fenetre")
end)

test("menu Options du jeu : page principale et sous-page Voix", function()
    local ns, S = boot({ specIndex = 1, settingsApi = true })
    local reg = S.settings
    eq(ns.UI.Options.native, true, ns.UI.Options.error)
    eq(#reg.categories, 1); eq(reg.categories[1].name, "Renatus")
    eq(#reg.subcategories, 1); eq(reg.subcategories[1].name, "Voix")
    local main, voice = 0, 0
    for _, c in ipairs(reg.controls) do
        if c.category == reg.categories[1] then main = main + 1 else voice = voice + 1 end
    end
    eq(main, 6 + #ns.Types.CATEGORIES, "minicarte, icone gazette, alarme et son, consentement, album + confidentialite")
    eq(voice, 8 + 10, "voix : 8 reglages + 10 familles")
    -- privacy: same table as everywhere
    reg.byVar.Renatus_privacy_combat:SetValue("G")
    eq(ns.char.privacy.combat, "G")
    ns.char.privacy.pvp = "OFF"
    eq(reg.byVar.Renatus_privacy_pvp:GetValue(), "OFF", "lit la valeur courante")
    reg.byVar.Renatus_showMinimap:SetValue(false)
    eq(ns.UI.Minimap.button:IsShown(), false)
    reg.byVar.Renatus_exportConsent:SetValue(true)
    eq(ns.Consent.LastConsent().p.ok, true)
    -- the "Open" button opens the window and closes the options panel
    SettingsPanel:Show()
    reg.buttons[1].onClick()
    eq(SettingsPanel:IsShown(), false, "panneau Options ferme")
    assert(RenatusMainFrame:IsShown())
    eq(ns.UI.current, "gazette")
    -- opening pages
    SlashCmdList.RENATUS("options")
    eq(reg.opened, reg.categories[1]:GetID())
    ns.UI.Open("voice")
    eq(reg.opened, reg.subcategories[1]:GetID(), "/renatus voice -> sous-page Voix")
    ns.UI.Open("settings")
    eq(reg.opened, reg.categories[1]:GetID())
end)

test("menu Options du jeu : API differente, repli sur un panneau avec un bouton", function()
    local S = Stub.reset({ specIndex = 1, settingsApi = true })
    Settings.RegisterAddOnSetting = function() error("old signature") end
    local ns = Stub.loadAddon(ROOT, NAME)
    eq(ns.UI.Options.native, nil)
    assert(ns.UI.Options.fallbackPanel, "panneau de repli")
    eq(#S.settings.categories, 1, "une seule entree, malgre l'echec du panneau natif")
    eq(S.settings.categories[1].frame, ns.UI.Options.fallbackPanel)
end)

test("menu Options du jeu : client sans aucune API d'options, un message", function()
    local ns, S = boot({ specIndex = 1 })
    eq(ns.UI.Options.Open(), false)
    local found
    for _, line in ipairs(S.printed) do if line:find("options indisponibles") then found = true end end
    assert(found, "message")
end)

print("Habillage et gazette (v0.5.0)")

test("habillage : textures de l'addon sur la fenetre, les panneaux et la gazette", function()
    local ns = boot({ specIndex = 1 })
    for _, tab in ipairs(ns.UI.tabs) do ns.UI.Open(tab.key) end
    eq(RenatusMainFrame.gcSkin, "window")
    eq(RenatusMainFrame.containers.gazette.paper.gcSkin, "parchment")
    eq(ns.UI.WIDTH, 948); eq(ns.UI.HEIGHT, 630)
    assert(RenatusMainFrame.close, "bouton de fermeture")
    ns.UI.Open("gazette")
    eq(RenatusMainFrame.navButtons.gazette.sel:IsShown(), true)
    eq(RenatusMainFrame.navButtons.journal.sel:IsShown(), false)
end)

test("gazette : un numero par parution, date de parution, la une suit l'ordre editorial", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    ns.UI.Open("gazette")
    local c = RenatusMainFrame.containers.gazette
    eq(#c.editions, 2, "deux numeros dans la demo")
    eq(c.editions[1].number, #c.editions, "le plus recent porte le plus grand numero")
    local first = c.editions[1]
    for i = 2, #first.articles do assert(first.articles[i - 1].order < first.articles[i].order, "ordre editorial") end
    eq(first.articles[1].title, "Tobias, onze fois regretté")
    eq(c.current, first.articles[1])
    assert(c.front:IsShown() and not c.reader:IsShown(), "premiere page")
    assert(c.front.info:GetText():find("Paru le"), "date de parution")
    -- archives: every issue with its date, most recent first; pick the older one
    c.archives:Click()
    assert(c.archive:IsShown() and not c.front:IsShown() and c.back:IsShown(), "archives")
    eq(c.archives:IsShown(), false)
    local rows = c.archive.list.rows
    eq(rows[1].number:GetText(), "N° 2"); eq(rows[2].number:GetText(), "N° 1")
    assert(rows[2].date:GetText():find("Paru le"), "date de parution")
    eq(rows[3]:IsShown(), false)
    rows[2]:Click()
    eq(c.edition, 2)
    assert(c.front:IsShown() and not c.archive:IsShown(), "retour a la une du numero choisi")
    eq(c.current, c.editions[2].articles[1])
    c.archives:Click()
    c.back:Click()
    assert(c.front:IsShown() and c.edition == 2, "retour sans changer de numero")
    c:OpenEdition(1)
    eq(c.edition, 1)
    -- read the front-page story, then its sources, then back
    c.front.storyHit:Click()
    assert(c.reader:IsShown() and c.back:IsShown(), "lecture")
    eq(c.reader.title:GetText(), first.articles[1].title)
    c.paper.sources:Click()
    assert(c.showSources and c.reader.body.fontString:GetText():find("Faits ayant servi"), "sources")
    c.back:Click()
    assert(c.front:IsShown() and not c.showSources, "retour a la une")
end)

test("gazette vide : numero zero", function()
    local ns = boot({ specIndex = 1 })
    ns.UI.Open("gazette")
    local c = RenatusMainFrame.containers.gazette
    eq(c.current, nil)
    eq(c.front.headline:GetText(), "Les rotatives sont à l'arrêt")
    c.paper.sources:Click()
    assert(c.front:IsShown(), "pas de lecture sans article")
end)

print("Tueur (v0.6.1)")

local PALA = "Player-1-PALA"
local PLAYERS = { [PALA] = { cl = "Paladin", c = "PALADIN", ra = "Elfe de sang", raEn = "BloodElf", name = "Lumineux", realm = "Forever" } }

test("mort : le journal de combat donne le tueur (joueur), il entre au tableau de chasse", function()
    local ns, S = boot({ specIndex = 1, players = PLAYERS, classicLog = true })
    local me = S.me.guid
    -- unrelated event, then hits on the player; the fatal one has overkill
    Stub.combatLog(1, "SPELL_DAMAGE", false, PALA, "Lumineux", 0, 0, "Creature-0-1", "Loup", 0, 0, 20271, "Jugement", 2, 300, -1)
    Stub.combatLog(1, "SWING_DAMAGE", false, PALA, "Lumineux", 0, 0, me, "Testeur", 0, 0, 120, -1, 1)
    Stub.advance(1)
    Stub.combatLog(2, "SPELL_DAMAGE", false, PALA, "Lumineux", 0, 0, me, "Testeur", 0, 0, 20271, "Jugement", 2, 450, 37)
    Stub.fire("PLAYER_DEAD")
    local ev = eventsOf(ns, "DEATH")[1]
    local k = ev.p.killer
    eq(k.n, "Lumineux"); eq(k.pl, true); eq(k.c, "PALADIN"); eq(k.sp, "Jugement"); eq(k.src, "log"); eq(k.ok, 37)
    eq(ev.miss, nil, "tueur connu")
    local text = ns.Types.Describe(ev, true)
    assert(text:find("tué par Lumineux %(paladin elfe de sang%) — Jugement"), text)
    local _, byKey = ns.Views.Enemies(ns.Store.Dataset())
    local e = byKey["lumineux"]
    assert(e, "fiche ennemie")
    eq(e.losses.OBS, 1); eq(e.class, "PALADIN")
end)

test("mort : coups trop anciens ignores, chute reconnue", function()
    local ns, S = boot({ specIndex = 1, players = PLAYERS, classicLog = true })
    Stub.combatLog(1, "SWING_DAMAGE", false, PALA, "Lumineux", 0, 0, S.me.guid, "Testeur", 0, 0, 120, -1, 1)
    Stub.advance(15)
    Stub.combatLog(2, "ENVIRONMENTAL_DAMAGE", false, nil, nil, 0, 0, S.me.guid, "Testeur", 0, 0, "Falling", 900, 12)
    Stub.fire("PLAYER_DEAD")
    local ev = eventsOf(ns, "DEATH")[1]
    eq(ev.p.killer.env, "Falling")
    assert(ns.Types.Describe(ev, true):find("victime de une chute") or ns.Types.Describe(ev, true):find("chute"))
    local _, byKey = ns.Views.Enemies(ns.Store.Dataset())
    eq(byKey["lumineux"], nil, "pas de fiche pour un coup ancien")
end)

test("mort : journal de combat ferme, le recapitulatif de mort prend le relais", function()
    local ns, S = boot({ specIndex = 1, players = PLAYERS, recap = true,
        unknownEvents = { COMBAT_LOG_EVENT_UNFILTERED = true } })
    assert(ns.unsupportedEvents.COMBAT_LOG_EVENT_UNFILTERED, "signale comme indisponible")
    S.recap = {
        { timestamp = 100, event = "SWING_DAMAGE", sourceGUID = PALA, sourceName = "Lumineux", amount = 80 },
        { timestamp = 103, event = "SPELL_DAMAGE", sourceGUID = PALA, sourceName = "Lumineux", spellName = "Marteau de la justice", amount = 500, overkill = 20 },
    }
    Stub.fire("PLAYER_DEAD")
    eq(#eventsOf(ns, "DEATH"), 1, "enregistree immediatement")
    local k = eventsOf(ns, "DEATH")[1].p.killer
    eq(k.sp, "Marteau de la justice"); eq(k.src, "recap")
end)

test("mort : le tueur vu juste avant donne sa guilde, il compte pour la guilde rivale", function()
    withPvpApi()
    local lumineux = { name = "Lumineux", guild = "Les Crocs de Sang", level = 31, race = "Elfe de sang", class = "PALADIN" }
    local ns, S = boot({ specIndex = 1, players = PLAYERS, recap = true, units = { mouseover = lumineux },
        unknownEvents = { COMBAT_LOG_EVENT_UNFILTERED = true } })
    ns.char.rivalGuild = "Les Crocs de Sang"
    Stub.fire("UPDATE_MOUSEOVER_UNIT")
    S.recap = { { timestamp = 103, event = "SPELL_DAMAGE", sourceGUID = PALA, sourceName = "Lumineux",
        spellName = "Marteau de la justice", amount = 500, overkill = 20 } }
    Stub.fire("PLAYER_DEAD")
    local k = eventsOf(ns, "DEATH")[1].p.killer
    eq(k.gd, "Les Crocs de Sang"); eq(k.lv, 31)
    local _, byKey = ns.Views.Enemies({ events = ns.Store.Dataset().events, rival = "Les Crocs de Sang" })
    assert(byKey["lumineux"].rival, "membre de la guilde rivale")
    eq(byKey["lumineux"].level, 31)
    withoutPvpApi()
end)

test("mort : ses propres degats (sacoche de potions) ne font pas de soi un tueur PvP", function()
    local ns, S = boot({ specIndex = 1, players = PLAYERS, recap = true, roster = { { name = "Testeur", rank = 1 } } })
    S.recap = { { timestamp = 103, event = "SPELL_DAMAGE", sourceGUID = S.me.guid, sourceName = "Testeur Linfame",
        spellName = "Sacoche de potions", amount = 248, overkill = 159 } }
    Stub.fire("PLAYER_DEAD")
    local ev = eventsOf(ns, "DEATH")[1]
    eq(ev.p.killer.env, "SELF"); eq(ev.p.killer.pl, nil); eq(ev.p.killer.sp, "Sacoche de potions")
    eq(ns.Views.DeathKind(ev), "DEATH")
    assert(ns.Types.Describe(ev, false):find("victime de sa propre main"), ns.Types.Describe(ev, false))
    -- an older record (killer = oneself as a player), or a guild member: never on the register
    ns.Store.Insert({ v = 1, id = "Player-1-GLU:1", a = "Player-1-GLU", n = "Glubablok", s = 1, k = "DEATH", t = 1000, prov = "OBS",
        vis = "G", g = ns.Context.GuildKey(), p = { lvl = 36, killer = { n = "Glubablok Linfame", pl = true, src = "recap" } } })
    ns.Store.Insert({ v = 1, id = "Player-1-BOB:1", a = "Player-1-BOB", n = "Bob", s = 1, k = "DEATH", t = 1001, prov = "OBS",
        vis = "G", g = ns.Context.GuildKey(), p = { lvl = 30, killer = { n = "Testeur Linfame", pl = true, src = "recap" } } })
    local ds = ns.Store.Dataset()
    local _, byKey = ns.Views.Enemies(ds)
    eq(byKey["glubablok"], nil, "tue par soi-meme"); eq(byKey["testeur"], nil, "membre de la guilde")
    for _, m in ipairs(ns.Views.Members(ds)) do
        if m.name == "Glubablok" then eq(m.stats.deathsPvp, 0); eq(m.stats.deaths, 1) end
    end
end)

test("mort : recapitulatif vide au moment de la mort, relu une seconde apres", function()
    local ns, S = boot({ specIndex = 1, players = PLAYERS, recap = true })
    S.recap = {}
    Stub.fire("PLAYER_DEAD")
    eq(#eventsOf(ns, "DEATH"), 0, "en attente du recapitulatif")
    S.recap = { { timestamp = 5, sourceGUID = "Creature-0-99", sourceName = "Loup affamé", spellName = "Morsure", amount = 40 } }
    Stub.advance(1.1)
    local ev = eventsOf(ns, "DEATH")[1]
    eq(ev.p.killer.n, "Loup affamé"); eq(ev.p.killer.pl, nil)
end)

test("mort : client Midnight (Forever), le journal de combat n'est jamais demande", function()
    local ns, S = boot({ specIndex = 1, players = PLAYERS })
    for _, f in ipairs(S.frames) do
        assert(not f.events.COMBAT_LOG_EVENT_UNFILTERED, "inscription interdite : action bloquee par le jeu")
    end
    eq(ns.unsupportedEvents.COMBAT_LOG_EVENT_UNFILTERED, true, "signale dans les parametres")
    Stub.combatLog(1, "SWING_DAMAGE", false, PALA, "Lumineux", 0, 0, S.me.guid, "Testeur", 0, 0, 120, 30, 1)
    Stub.fire("PLAYER_DEAD")
    local ev = eventsOf(ns, "DEATH")[1]
    eq(ev.p.killer, nil); eq(ev.miss[1], "killer")
end)

test("mort : recapitulatif avec valeurs secretes, aucun tueur invente", function()
    local ns, S = boot({ specIndex = 1, players = PLAYERS, recap = true })
    S.recap = { { timestamp = 5, sourceGUID = { secret = true }, sourceName = { secret = true }, amount = 40 } }
    Stub.fire("PLAYER_DEAD")
    Stub.advance(1.1)
    local ev = eventsOf(ns, "DEATH")[1]
    eq(ev.p.killer, nil); eq(ev.miss[1], "killer")
end)

print("Modeles et icones des cartes (creatures, butin)")

test("creatures : numero du tueur et du boss releve en jeu (modele 3D de la carte)", function()
    local hogger = { name = "Hogger", guid = "Creature-0-1-2-3-448-000AB", player = false }
    local ns, S = boot({ specIndex = 1, classicLog = true, units = { target = hogger } })
    eq(ns.NpcId("Creature-0-1-2-3-448-000AB"), 448)
    eq(ns.NpcId("Player-1-ABC"), nil); eq(ns.NpcId(nil), nil)
    Stub.fire("PLAYER_TARGET_CHANGED")
    eq(ns.Creatures.Lookup("Hogger"), 448, "cible retenue")
    -- killed by Hogger: the npc id comes from the hit itself
    Stub.combatLog(1, "SWING_DAMAGE", false, "Creature-0-1-2-3-448-000AB", "Hogger", 0, 0, S.me.guid, "Testeur", 0, 0, 900, 12, 1)
    Stub.fire("PLAYER_DEAD")
    eq(eventsOf(ns, "DEATH")[1].p.killer.npc, 448)
    -- boss of an encounter: the boss unit
    S.units.boss1 = { name = "Edwin VanCleef", guid = "Creature-0-1-2-3-639-00001", player = false }
    Stub.fire("ENCOUNTER_START", 1094, "Edwin VanCleef", 1, 5)
    S.units.boss1 = nil
    Stub.fire("ENCOUNTER_END", 1094, "Edwin VanCleef", 1, 5, 1)
    eq(eventsOf(ns, "BOSS_KILL")[1].p.npc, 639)
    -- next encounter, no boss unit: a creature of that name seen around, else nothing
    Stub.fire("ENCOUNTER_START", 1, "Hogger", 1, 5)
    Stub.fire("ENCOUNTER_END", 1, "Hogger", 1, 5, 1)
    Stub.fire("ENCOUNTER_START", 2, "Inconnu", 1, 5)
    Stub.fire("ENCOUNTER_END", 2, "Inconnu", 1, 5, 1)
    local kills = eventsOf(ns, "BOSS_KILL")
    table.sort(kills, function(a, b) return a.p.enc < b.p.enc end)
    eq(kills[1].p.npc, 448); eq(kills[2].p.npc, nil)
end)

test("bestiaire : premier mob de chaque espece tue (experience ou corps fouille), avec son numero et son type", function()
    COMBATLOG_XPGAIN_FIRSTPERSON = "%s meurt, vous gagnez %d points d'expérience."
    local ns, S = boot({ specIndex = 1, classicLog = true, units = {
        target = { name = "Traqueuse Ronce-sauvage", guid = "Creature-0-1-2-3-3819-0001", player = false, level = 22 },
        mouseover = { name = "Ours gris", guid = "Creature-0-1-2-3-1186-0002", player = false } } })
    eq(ns.Kills.Pattern(COMBATLOG_XPGAIN_FIRSTPERSON), "^(.+) meurt, vous gagnez ")
    UnitClassification = function(unit) return unit == "target" and "elite" or "normal" end
    Stub.fire("PLAYER_TARGET_CHANGED"); Stub.fire("UPDATE_MOUSEOVER_UNIT")
    Stub.fire("CHAT_MSG_COMBAT_XP_GAIN", "Traqueuse Ronce-sauvage meurt, vous gagnez 184 points d'expérience. (+92 exp Reposé)")
    Stub.fire("CHAT_MSG_COMBAT_XP_GAIN", "Traqueuse Ronce-sauvage meurt, vous gagnez 184 points d'expérience.")
    Stub.fire("CHAT_MSG_COMBAT_XP_GAIN", "Inconnu meurt, vous gagnez 10 points d'expérience.")
    -- a corpse looted (highest level: no experience)
    GetNumLootItems = function() return 1 end
    GetLootSourceInfo = function() return "Creature-0-1-2-3-1186-0002", 1 end
    Stub.fire("LOOT_OPENED")
    local kills = eventsOf(ns, "MOB_KILL")
    table.sort(kills, function(a, b) return a.p.npc < b.p.npc end)
    eq(#kills, 2, "une fois par espece ; un mob jamais vu ignore")
    eq(kills[1].p.npc, 1186); eq(kills[1].p.name, "Ours gris")
    eq(kills[2].p.npc, 3819); eq(kills[2].p.cls, "elite"); eq(kills[2].p.lvl, 22)
    eq(ns.Types.Get("MOB_KILL").hidden, true, "jamais affiche dans le journal")
    -- killed by a creature seen around: its kind goes with the killer
    Stub.combatLog(1, "SWING_DAMAGE", false, "Creature-0-1-2-3-3819-0001", "Traqueuse Ronce-sauvage", 0, 0, S.me.guid, "Testeur", 0, 0, 900, 12, 1)
    Stub.fire("PLAYER_DEAD")
    local k = eventsOf(ns, "DEATH")[1].p.killer
    eq(k.npc, 3819); eq(k.cls, "elite")
    COMBATLOG_XPGAIN_FIRSTPERSON, UnitClassification, GetNumLootItems, GetLootSourceInfo = nil, nil, nil, nil
end)

test("butin : premier objet bleu ou mieux de ce personnage, avec son numero ; icone de l'objet sur la carte", function()
    LOOT_ITEM_SELF = "Vous recevez le butin : %s."
    LOOT_ITEM_SELF_MULTIPLE = "Vous recevez le butin : %sx%d."
    local ns = boot({ specIndex = 1 })
    ns.Loot.patterns = nil
    eq(ns.Loot.Pattern("Vous recevez le butin : %sx%d."), "^Vous recevez le butin : (.+)x%d+%.$")
    local epic = "|cffa335ee|Hitem:5191::::::::60:::::|h[Lame de Cruel]|h|r"
    Stub.fire("CHAT_MSG_LOOT", "Vous recevez le butin : " .. epic .. ".")
    Stub.fire("CHAT_MSG_LOOT", "Vous recevez le butin : " .. epic .. ".")
    Stub.fire("CHAT_MSG_LOOT", "Vous recevez le butin : |cff1eff00|Hitem:2000::::|h[Bottes vertes]|h|r.")
    Stub.fire("CHAT_MSG_LOOT", "Bob reçoit le butin : |cffa335ee|Hitem:6000::::|h[Pas a moi]|h|r.")
    Stub.fire("CHAT_MSG_LOOT", "Vous recevez le butin : |cnIQ3:|Hitem:7000::::|h[Anneau bleu]|h|rx2.")
    -- WoW Forever: plain text, the item found by its name (item data, else the bags)
    C_Item = { GetItemInfo = function(name)
        if name == "Bouclier bleu" then return name, "|cnIQ3:|Hitem:8000::::|h[Bouclier bleu]|h|r", 3 end
    end }
    C_Container = { GetContainerNumSlots = function(bag) return bag == 0 and 2 or 0 end,
        GetContainerItemInfo = function(_, slot)
            if slot == 2 then return { itemID = 9000, quality = 4, itemName = "Cape violette" } end
        end }
    Stub.fire("CHAT_MSG_LOOT", "Vous recevez le butin : [Bouclier bleu].")
    Stub.fire("CHAT_MSG_LOOT", "Vous recevez le butin : [Cape violette].")
    Stub.fire("CHAT_MSG_LOOT", "Vous recevez le butin : [Inconnu].")
    -- not in the bags yet when the message comes: found a moment later
    local late = false
    local getInfo = C_Container.GetContainerItemInfo
    C_Container.GetContainerItemInfo = function(bag, slot)
        if late and slot == 1 then return { itemID = 9500, quality = 3, itemName = "Bottes tardives" } end
        return getInfo(bag, slot)
    end
    Stub.fire("CHAT_MSG_LOOT", "Vous recevez le butin : [Bottes tardives].")
    late = true
    Stub.advance(2)
    C_Item, C_Container = nil, nil
    local items = eventsOf(ns, "RARE_ITEM")
    table.sort(items, function(a, b) return a.p.id < b.p.id end)
    eq(#items, 5, "une fois par objet ; ni vert, ni butin des autres ; objet introuvable ignore")
    eq(items[3].p.id, 8000); eq(items[3].p.q, 3); eq(items[3].p.item, "Bouclier bleu")
    eq(items[4].p.id, 9000); eq(items[4].p.q, 4)
    eq(items[5].p.id, 9500, "retrouve une seconde plus tard")
    eq(items[1].p.id, 5191); eq(items[1].p.item, "Lame de Cruel"); eq(items[1].p.q, 4)
    eq(items[2].p.id, 7000); eq(items[2].p.q, 3)
    -- the card shows the item's icon
    GetItemIcon = function(id) return id == 5191 and 135274 or nil end
    local card = ns.Album.FromPayload({ id = "I:5191", s = "butin", r = "epic", n = "Lame de Cruel", ic = "INV_Misc_Bag_10", itm = 5191 },
        { t = 1, p = {} })
    eq(card.series, "butin"); eq(card.itemId, 5191)
    eq(ns.UI.CardArt(card), 135274)
    GetItemIcon, LOOT_ITEM_SELF, LOOT_ITEM_SELF_MULTIPLE = nil, nil, nil
    ns.Loot.patterns = nil
end)

print("Faits divers (gazette)")

test("motifs des messages du client : arguments dans l'ordre, positionnels compris", function()
    local ns = boot({ specIndex = 1 })
    local a = ns.Feats.Match("%2$s s'est enfui devant %1$s lors d'un duel.", "Bob s'est enfui devant Testeur lors d'un duel.")
    eq(a[1], "Testeur"); eq(a[2], "Bob")
    a = ns.Feats.Match("Jet de Besoin : %d pour %s par %s", "Jet de Besoin : 100 pour [Epee (bleue)] par Testeur")
    eq(a[1], "100"); eq(a[2], "[Epee (bleue)]"); eq(a[3], "Testeur")
    eq(ns.Feats.Match("%s obtient un %d (%d-%d).", "autre chose"), nil)
end)

test("duels, des extremes, reputation, pierre de foyer : messages systeme hors instance", function()
    DUEL_WINNER_KNOCKOUT = "%1$s a vaincu %2$s en duel."
    DUEL_WINNER_RETREAT = "%2$s s'est enfui devant %1$s lors d'un duel."
    RANDOM_ROLL_RESULT = "%s obtient un %d (%d-%d)."
    LOOT_ROLL_ROLLED_NEED = "Jet de Besoin : %d pour %s par %s"
    FACTION_STANDING_CHANGED = "Vous êtes maintenant %s auprès de %s."
    FACTION_STANDING_LABEL4, FACTION_STANDING_LABEL6, FACTION_STANDING_LABEL8 = "Neutre", "Honoré", "Exalté"
    local bind = "Comté-de-l'Or"
    GetBindLocation = function() return bind end
    local ns = boot({ specIndex = 1 })
    Stub.fire("CHAT_MSG_SYSTEM", "Testeur a vaincu Bob en duel.")
    Stub.fire("CHAT_MSG_SYSTEM", "Alice a vaincu Bob en duel.") -- not about me
    Stub.fire("CHAT_MSG_SYSTEM", "Testeur s'est enfui devant Alice lors d'un duel.")
    local duels = eventsOf(ns, "DUEL")
    table.sort(duels, function(x, y) return tostring(x.p.fled) < tostring(y.p.fled) end)
    eq(#duels, 2)
    eq(duels[1].p.winner, "Testeur"); eq(duels[1].p.loser, "Bob"); eq(duels[1].p.fled, nil)
    assert(duels[1].occ:find("^DUEL:Testeur:Bob:"), "meme occurrence chez les deux duellistes")
    eq(duels[2].p.winner, "Alice"); eq(duels[2].p.loser, "Testeur"); eq(duels[2].p.fled, true)
    Stub.fire("CHAT_MSG_SYSTEM", "Testeur obtient un 1 (1-100).")
    Stub.fire("CHAT_MSG_SYSTEM", "Testeur obtient un 57 (1-100).")
    Stub.fire("CHAT_MSG_SYSTEM", "Testeur obtient un 1 (1-6).")
    Stub.fire("CHAT_MSG_SYSTEM", "Bob obtient un 100 (1-100).")
    Stub.fire("CHAT_MSG_LOOT", "Jet de Besoin : 100 pour [Lame bleue] par Testeur")
    local rolls = eventsOf(ns, "ROLL_EXTREME")
    table.sort(rolls, function(x, y) return x.p.roll < y.p.roll end)
    eq(#rolls, 2, "1 ou 100 sur 1-100, les miens seulement")
    eq(rolls[1].p.kind, "roll"); eq(rolls[2].p.kind, "need"); eq(rolls[2].p.item, "Lame bleue")
    Stub.fire("CHAT_MSG_SYSTEM", "Vous êtes maintenant Neutre auprès de Hurlevent.")
    Stub.fire("CHAT_MSG_SYSTEM", "Vous êtes maintenant Exalté auprès de Forgefer.")
    local rep = eventsOf(ns, "REPUTATION")
    eq(#rep, 1); eq(rep[1].p.faction, "Forgefer"); eq(rep[1].p.standing, "Exalté")
    eq(#eventsOf(ns, "HEARTH_BIND"), 0, "premier lieu connu : rien a raconter")
    bind = "Hurlevent"
    Stub.fire("CHAT_MSG_SYSTEM", "Hurlevent est maintenant votre foyer.")
    local b = eventsOf(ns, "HEARTH_BIND")
    eq(#b, 1); eq(b[1].p.place, "Hurlevent"); eq(b[1].p.from, "Comté-de-l'Or")
    DUEL_WINNER_KNOCKOUT, DUEL_WINNER_RETREAT, RANDOM_ROLL_RESULT, LOOT_ROLL_ROLLED_NEED = nil, nil, nil, nil
    FACTION_STANDING_CHANGED, FACTION_STANDING_LABEL4, FACTION_STANDING_LABEL6, FACTION_STANDING_LABEL8 = nil, nil, nil, nil
    GetBindLocation = nil
end)

test("miracule, sauveteur, paliers d'or", function()
    local hp, copper = 1000, 50 * 10000
    UnitHealth = function() return hp end
    UnitHealthMax = function() return 1000 end
    GetMoney = function() return copper end
    local ns, S = boot({ specIndex = 1 })
    eq(#eventsOf(ns, "MONEY"), 0, "l'or deja possede n'est pas une nouvelle")
    copper = 150 * 10000
    Stub.fire("PLAYER_MONEY")
    local money = eventsOf(ns, "MONEY")
    eq(#money, 1); eq(money[1].p.gold, 100)
    -- a fight down to 3 % of health, survived
    Stub.fire("PLAYER_REGEN_DISABLED")
    hp = 30; Stub.fire("UNIT_HEALTH", "player")
    hp = 600; Stub.fire("UNIT_HEALTH", "player")
    Stub.fire("PLAYER_REGEN_ENABLED")
    local near = eventsOf(ns, "NEAR_DEATH")
    eq(#near, 1); eq(near[1].p.pct, 3)
    -- a fight down to 20 %: nothing; a fight lost: nothing
    Stub.fire("PLAYER_REGEN_DISABLED"); hp = 200; Stub.fire("UNIT_HEALTH", "player"); Stub.fire("PLAYER_REGEN_ENABLED")
    Stub.fire("PLAYER_REGEN_DISABLED"); hp = 10; Stub.fire("UNIT_HEALTH", "player")
    S.dead = true; Stub.fire("PLAYER_DEAD"); Stub.fire("PLAYER_REGEN_ENABLED")
    eq(#eventsOf(ns, "NEAR_DEATH"), 1)
    -- dead, a priest offers a resurrection, accepted
    Stub.fire("RESURRECT_REQUEST", "Alice")
    S.dead = false; Stub.fire("PLAYER_ALIVE")
    Stub.advance(2)
    local r = eventsOf(ns, "RESCUED")
    eq(#r, 1); eq(r[1].p.by, "Alice")
    UnitHealth, UnitHealthMax, GetMoney = nil, nil, nil
end)

test("compteurs du jour : un seul evenement au changement de jour, emotes visant la guilde", function()
    JumpOrAscendStart = function() end
    DoEmote = function() end
    DRUNK_MESSAGE_SELF1, DRUNK_MESSAGE_SELF3 = "Vous vous sentez dégrisé.", "Vous vous sentez ivre."
    local copper = 1000
    GetMoney = function() return copper end
    local ns, S = boot({ specIndex = 1, roster = { { name = "Alice", guid = "Player-1-ALI" } },
        units = { target = { name = "Alice", guid = "Player-1-ALI" } } })
    for _ = 1, 3 do JumpOrAscendStart() end
    Stub.fire("CHAT_MSG_SYSTEM", "Vous vous sentez ivre.")
    Stub.fire("CHAT_MSG_SYSTEM", "Vous vous sentez ivre.")
    Stub.fire("CHAT_MSG_SYSTEM", "Vous vous sentez dégrisé.")
    Stub.fire("CHAT_MSG_SYSTEM", "Vous vous sentez ivre.")
    DoEmote("SLAP"); DoEmote("slap"); DoEmote("SLAP", "Inconnu"); DoEmote("WAVE")
    copper = 5000; Stub.fire("PLAYER_MONEY")
    copper = 2000; Stub.fire("PLAYER_MONEY")
    eq(#eventsOf(ns, "COUNTERS"), 0, "rien avant la fin du jour")
    Stub.advance(86400)
    JumpOrAscendStart()
    local c = eventsOf(ns, "COUNTERS")
    eq(#c, 1)
    local p = c[1].p
    eq(p.jumps, 3); eq(p.drunk, 2, "une cuite par retour a la sobriete")
    eq(p.earned, 4000); eq(p.spent, 3000)
    eq(#p.emotes, 1); eq(p.emotes[1].e, "SLAP"); eq(p.emotes[1].to, "Alice"); eq(p.emotes[1].n, 2)
    eq(ns.Types.Get("COUNTERS").hidden, true)
    JumpOrAscendStart, DoEmote, DRUNK_MESSAGE_SELF1, DRUNK_MESSAGE_SELF3, GetMoney = nil, nil, nil, nil, nil
end)

print("Métiers")

test("compteurs de metier : cueillette, minage, depecage, bandages (par numero ou par nom de sort)", function()
    local names = { [2366] = "Cueillette", [2575] = "Minage", [8613] = "Dépeçage", [746] = "Premiers soins",
        [99001] = "Cueillette", [99002] = "Premiers soins", [99003] = "Boule de feu" }
    C_Spell = { GetSpellName = function(id) return names[id] end }
    local ns = boot({ specIndex = 1 })
    local function cast(id) Stub.fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", id) end
    cast(2366); cast(99001)          -- a rank or client with another spell id, same name
    cast(2575); cast(2575); cast(8613)
    cast(99002); cast(99003); cast(8690)
    Stub.fire("UNIT_SPELLCAST_SUCCEEDED", "party1", "cast", 2366)
    local n = ns.char.counters.n
    eq(n.herbs, 2); eq(n.ore, 2); eq(n.skins, 1); eq(n.bandages, 1); eq(n.hearth, 1)
    C_Spell = nil
end)

test("paliers de metier : tous les 75 points, metiers seulement, une fois chacun", function()
    SKILL_RANK_UP = "Votre compétence en %s passe à %d."
    local ns = boot({ specIndex = 1 })
    Stub.fire("CHAT_MSG_SKILL", "Votre compétence en Pêche passe à 74.")
    Stub.fire("CHAT_MSG_SKILL", "Votre compétence en Pêche passe à 75.")
    Stub.fire("CHAT_MSG_SKILL", "Votre compétence en Pêche passe à 75.")
    Stub.fire("CHAT_MSG_SKILL", "Votre compétence en Épées passe à 150.")
    Stub.fire("CHAT_MSG_SKILL", "Votre compétence en Défense passe à 300.")
    Stub.fire("CHAT_MSG_SKILL", "Votre compétence en Travail du cuir passe à 300.")
    -- a profession only the client knows (its own profession API)
    GetProfessions = function() return 1, nil, 3 end
    GetProfessionInfo = function(i) return i == 3 and "Tannerie" or "Autre" end
    Stub.fire("CHAT_MSG_SKILL", "Votre compétence en Tannerie passe à 225.")
    local marks = eventsOf(ns, "PROFESSION")
    table.sort(marks, function(a, b) return a.p.rank < b.p.rank end)
    eq(#marks, 3, "ni arme, ni defense, ni doublon, ni rang intermediaire")
    eq(marks[1].p.skill, "Pêche"); eq(marks[1].p.rank, 75)
    eq(marks[2].p.skill, "Tannerie"); eq(marks[2].p.rank, 225)
    eq(marks[3].p.skill, "Travail du cuir"); eq(marks[3].p.rank, 300)
    eq(ns.Types.Describe(marks[1], false), "Atteint 75 en Pêche")
    SKILL_RANK_UP, GetProfessions, GetProfessionInfo = nil, nil, nil
end)

test("peche : prises insolites (botte, coffre) une fois chacune, poissons echappes et ferrages dans le vide", function()
    ERR_FISH_ESCAPED, ERR_FISH_NOT_HOOKED = "Votre poisson s'est échappé !", "Aucun poisson n'a mordu."
    local fishing, slots = true, {}
    IsFishingLoot = function() return fishing end
    GetNumLootItems = function() return #slots end
    GetLootSlotInfo = function(i) local s = slots[i]; return "icon", s.name, 1, nil, s.q end
    GetLootSlotLink = function(i) return slots[i].link end
    local ns = boot({ specIndex = 1 })
    slots = { { name = "Vieille botte", q = 0, link = "|cff9d9d9d|Hitem:6145::::|h[Vieille botte]|h|r" } }
    Stub.fire("LOOT_OPENED")
    slots = { { name = "Perche", q = 1, link = "|cffffffff|Hitem:6291::::|h[Perche]|h|r" },
        { name = "Coffre de pêcheur", q = 2 } } -- plain name on WoW Forever: no link
    Stub.fire("LOOT_OPENED")
    slots = { { name = "Vieille botte", q = 0, link = "|cff9d9d9d|Hitem:6145::::|h[Vieille botte]|h|r" } }
    Stub.fire("LOOT_OPENED")
    fishing = false
    slots = { { name = "Dague grise", q = 0, link = "|cff9d9d9d|Hitem:7000::::|h[Dague grise]|h|r" } }
    Stub.fire("LOOT_OPENED")
    local c = eventsOf(ns, "FISH_CATCH")
    table.sort(c, function(a, b) return a.p.q < b.p.q end)
    eq(#c, 2, "ni poisson ordinaire, ni doublon, ni butin hors peche")
    eq(c[1].p.item, "Vieille botte"); eq(c[1].p.id, 6145); eq(c[1].p.q, 0)
    eq(c[2].p.item, "Coffre de pêcheur"); eq(c[2].p.id, nil); eq(c[2].p.q, 2)
    eq(ns.Types.Describe(c[1], false), "Repêche Vieille botte")
    -- mishaps, counted in the day's counters
    Stub.fire("UI_ERROR_MESSAGE", 1, "Votre poisson s'est échappé !")
    Stub.fire("UI_ERROR_MESSAGE", 1, "Votre poisson s'est échappé !")
    Stub.fire("UI_ERROR_MESSAGE", 1, "Aucun poisson n'a mordu.")
    Stub.advance(86400)
    ns.Counters.Bag()
    local p = eventsOf(ns, "COUNTERS")[1].p
    eq(p.fishLost, 2); eq(p.fishEarly, 1)
    ERR_FISH_ESCAPED, ERR_FISH_NOT_HOOKED, IsFishingLoot, GetNumLootItems = nil, nil, nil, nil
    GetLootSlotInfo, GetLootSlotLink = nil, nil
end)

test("chef-d'oeuvre : premier objet bleu ou mieux fabrique par ce personnage, jamais compte comme butin", function()
    LOOT_ITEM_SELF = "Vous recevez le butin : %s."
    LOOT_ITEM_CREATED_SELF = "Vous créez : %s."
    local ns = boot({ specIndex = 1 })
    ns.Loot.patterns = nil
    local blue = "|cff0070dd|Hitem:12345::::|h[Faucheuse d'arcanite]|h|r"
    Stub.fire("CHAT_MSG_LOOT", "Vous créez : " .. blue .. ".")
    Stub.fire("CHAT_MSG_LOOT", "Vous créez : " .. blue .. ".")
    Stub.fire("CHAT_MSG_LOOT", "Vous créez : |cffffffff|Hitem:1251::::|h[Bandage en lin]|h|r.")
    -- WoW Forever: plain text, the item found in the bags a moment later
    C_Container = { GetContainerNumSlots = function(bag) return bag == 0 and 1 or 0 end,
        GetContainerItemInfo = function() return { itemID = 777, quality = 4, itemName = "Cape tissée" } end }
    Stub.fire("CHAT_MSG_LOOT", "Vous créez : [Cape tissée].")
    Stub.advance(2)
    C_Container = nil
    local crafts = eventsOf(ns, "CRAFT")
    table.sort(crafts, function(a, b) return a.p.id < b.p.id end)
    eq(#crafts, 2, "une fois par objet, ni objet blanc")
    eq(crafts[1].p.item, "Cape tissée"); eq(crafts[1].p.q, 4)
    eq(crafts[2].p.id, 12345); eq(crafts[2].p.item, "Faucheuse d'arcanite"); eq(crafts[2].p.q, 3)
    eq(#eventsOf(ns, "RARE_ITEM"), 0, "un objet fabrique n'est pas un butin")
    eq(ns.Types.Describe(crafts[2], true), "Testeur fabrique de ses mains Faucheuse d'arcanite")
    LOOT_ITEM_SELF, LOOT_ITEM_CREATED_SELF = nil, nil
    ns.Loot.patterns = nil
end)

test("commandes : ce que j'ai fabrique, remis a un membre par echange ; enchantement de son objet", function()
    LOOT_ITEM_CREATED_SELF = "Vous créez : %s."
    ERR_TRADE_COMPLETE, ERR_TRADE_CANCELLED = "Échange terminé.", "Échange annulé."
    local mine, theirs, money = {}, {}, 0
    GetTradePlayerItemInfo = function(i) local it = mine[i]; if it then return it.name, "icon", it.n end end
    GetTradePlayerItemLink = function(i) local it = mine[i]; return it and it.link end
    GetTradeTargetItemInfo = function(i) local it = theirs[i]; if it then return it.name, "icon", 1, 2, true, it.enchant end end
    GetTargetTradeMoney = function() return money end
    local ns, S = boot({ specIndex = 1, roster = { { name = "Alice", guid = "Player-1-ALI" } },
        units = { NPC = { name = "Alice", guid = "Player-1-ALI" } } })
    ns.Loot.patterns = nil
    local cape = "|cff1eff00|Hitem:4321::::|h[Cape verte]|h|r"
    Stub.fire("CHAT_MSG_LOOT", "Vous créez : " .. cape .. ".")
    Stub.fire("CHAT_MSG_LOOT", "Vous créez : [Bandage en lin].") -- plain text: known by its name
    Stub.advance(2)
    -- a trade: my cape, a bandage and a bought sword; she pays 1 po 50 pa
    Stub.fire("TRADE_SHOW")
    mine = { { name = "Cape verte", n = 1, link = cape }, { name = "Bandage en lin", n = 5 },
        { name = "Épée achetée", n = 1, link = "|cffffffff|Hitem:25::::|h[Épée achetée]|h|r" } }
    money = 15000
    Stub.fire("TRADE_PLAYER_ITEM_CHANGED", 1)
    Stub.fire("TRADE_ACCEPT_UPDATE", 0, 1)
    Stub.fire("TRADE_ACCEPT_UPDATE", 1, 1)
    mine = {} -- the window empties its slots before the end
    Stub.fire("TRADE_PLAYER_ITEM_CHANGED", 1)
    Stub.fire("TRADE_CLOSED")
    Stub.fire("UI_INFO_MESSAGE", 0, "Échange terminé.")
    local orders = eventsOf(ns, "CRAFT_ORDER")
    eq(#orders, 1)
    local p = orders[1].p
    eq(p.to, "Alice"); eq(#p.items, 2, "l'epee achetee n'est pas une commande")
    eq(p.items[1].id, 4321); eq(p.items[2].item, "Bandage en lin"); eq(p.items[2].n, 5)
    eq(p.money, 15000)
    eq(ns.Types.Describe(orders[1], true),
        "Testeur remet à Alice, fait de ses mains : Cape verte, Bandage en lin x5 (payé 1 po 50 pa)")
    -- a cancelled trade, then an enchantment of her bracers, free
    Stub.fire("TRADE_SHOW")
    mine, money = { { name = "Cape verte", n = 1, link = cape } }, 0
    Stub.fire("TRADE_ACCEPT_UPDATE", 1, 0)
    Stub.fire("TRADE_CLOSED")
    Stub.fire("UI_ERROR_MESSAGE", 0, "Échange annulé.")
    Stub.fire("UI_INFO_MESSAGE", 0, "Échange terminé.")
    Stub.fire("TRADE_SHOW")
    mine, theirs = {}, { [7] = { name = "Brassards de cuir", enchant = "Endurance +3" } }
    Stub.fire("TRADE_TARGET_ITEM_CHANGED", 7)
    Stub.fire("TRADE_ACCEPT_UPDATE", 1, 1)
    Stub.fire("UI_INFO_MESSAGE", 0, "Échange terminé.")
    orders = eventsOf(ns, "CRAFT_ORDER")
    eq(#orders, 2, "un echange annule ne compte pas")
    local e = orders[1].p.enchant and orders[1] or orders[2]
    eq(e.p.on, "Brassards de cuir"); eq(e.p.items, nil)
    eq(ns.Types.Describe(e, false), "Enchante Brassards de cuir pour Alice (Endurance +3)")
    eq(ns.char.counters.n.crafts, 2, "objets fabriques comptes dans les compteurs du jour")
    -- a trade with someone outside the guild: nothing
    S.units.NPC = { name = "Inconnu", guid = "Player-1-INC" }
    Stub.fire("TRADE_SHOW")
    mine, theirs = { { name = "Cape verte", n = 1, link = cape } }, {}
    Stub.fire("TRADE_ACCEPT_UPDATE", 1, 1)
    Stub.fire("UI_INFO_MESSAGE", 0, "Échange terminé.")
    eq(#eventsOf(ns, "CRAFT_ORDER"), 2, "hors guilde : rien")
    LOOT_ITEM_CREATED_SELF, ERR_TRADE_COMPLETE, ERR_TRADE_CANCELLED = nil, nil, nil
    GetTradePlayerItemInfo, GetTradePlayerItemLink, GetTradeTargetItemInfo, GetTargetTradeMoney = nil, nil, nil, nil
    ns.Loot.patterns = nil
end)

print("Suppression (tombstones)")

local function inDataset(ns, id)
    for _, ev in ipairs(ns.Store.Dataset().events) do if ev.id == id then return true end end
    return false
end

test("supprimer une anecdote privee : clic droit dans le journal, confirmation", function()
    local ns = boot({ specIndex = 1 })
    ns.char.privacy.anecdote = "P"
    local ev = ns.Store.AddManual("ANECDOTE", { title = "Le saut raté", desc = "La falaise a gagné." })
    ns.UI.Open("journal")
    local c = RenatusMainFrame.containers.journal
    local row
    for _, r in ipairs(c.list.rows) do if r.item and r.item.ev.id == ev.id then row = r end end
    assert(row, "ligne de l'anecdote")
    local dialog = ns.UI.Dialogs.Delete(ev)
    assert(dialog and dialog.text:GetText():find("Le saut raté"), "confirmation")
    dialog.no:Click()
    assert(ns.db.events[ev.id], "annuler ne supprime rien")
    row.scripts.OnClick(row, "RightButton")
    dialog = ns.UI.Dialogs.Delete(ev)
    dialog.yes:Click()
    eq(ns.db.events[ev.id], nil, "effacee")
    eq(#eventsOf(ns, "TOMBSTONE"), 0, "privee : rien a annoncer")
    eq(inDataset(ns, ev.id), false)
end)

test("supprimer une anecdote partagee : tombstone envoye, copie videe", function()
    local ns = boot({ specIndex = 1 })
    ns.char.privacy.anecdote = "G"
    local ev = ns.Store.AddManual("ANECDOTE", { title = "Secret", desc = "Rien" })
    eq(ev.vis, "G")
    assert(ns.Store.Delete(ev.id))
    local stored = ns.db.events[ev.id]
    assert(stored and stored.del, "gardee vide pour la synchro")
    eq(stored.p.title, nil); eq(stored.loc, nil)
    local tomb = eventsOf(ns, "TOMBSTONE")[1]
    eq(tomb.refs[1], ev.id); eq(tomb.vis, "G")
    eq(inDataset(ns, ev.id), false); eq(inDataset(ns, tomb.id), true)
    eq(#ns.Views.Filter(ns.Store.Dataset().events, {}), 0, "rien d'affiche")
    -- the emptied copy is still valid on the wire
    local copy = {}
    for k, v in pairs(stored) do copy[k] = v end
    assert(ns.Sync.Validate(copy, ns.Context.GuildKey()), "copie videe acceptee")
end)

test("tombstones recus : avant ou apres l'evenement, seulement de l'auteur", function()
    local ns = boot({ specIndex = 1 })
    local g = ns.Context.GuildKey()
    local function ev(author, s, k, p, refs)
        return { v = 1, id = author .. ":" .. s, a = author, n = "Bob", s = s, t = 1795000000 + s, k = k, g = g,
            vis = "G", prov = "MAN", p = p or {}, refs = refs }
    end
    local bob, eve = "Player-1-BOB", "Player-1-EVE"
    ns.Store.Insert(ev(bob, 1, "ANECDOTE", { title = "A" }))
    ns.Store.Insert(ev(bob, 2, "TOMBSTONE", {}, { bob .. ":1" }))
    eq(ns.db.events[bob .. ":1"].del, true, "apres")
    ns.Store.Insert(ev(bob, 4, "TOMBSTONE", {}, { bob .. ":3" }))
    ns.Store.Insert(ev(bob, 3, "ANECDOTE", { title = "B" }))
    eq(ns.db.events[bob .. ":3"].del, true, "avant")
    ns.Store.Insert(ev(bob, 5, "ANECDOTE", { title = "C" }))
    ns.Store.Insert(ev(eve, 1, "TOMBSTONE", {}, { bob .. ":5" }))
    eq(ns.db.events[bob .. ":5"].del, nil, "un autre auteur ne peut pas supprimer")
    eq(ns.Store.CanDelete(ns.db.events[bob .. ":5"]), false, "pas mon anecdote")
end)

test("suppression : seulement mes saisies manuelles ; en demo aussi", function()
    local ns, S = boot({ specIndex = 1 })
    Stub.fire("PLAYER_DEAD")
    local death = eventsOf(ns, "DEATH")[1]
    eq(ns.Store.CanDelete(death), false, "evenement observe")
    eq(ns.Store.Delete(death.id), false)
    SlashCmdList.RENATUS("demo")
    local ev = ns.Store.AddManual("ANECDOTE", { title = "Démo" })
    assert(inDataset(ns, ev.id))
    assert(ns.Store.Delete(ev.id))
    eq(inDataset(ns, ev.id), false)
end)

test("visibilite : partager un evenement prive, puis le rendre prive (synchro, tombstone)", function()
    local ns, S = boot({ specIndex = 1, me = ALICE })
    ns.char.privacy.combat = "P"
    Stub.fire("PLAYER_DEAD")
    local death = eventsOf(ns, "DEATH")[1]
    eq(death.vis, "P")
    local note = ns.Store.Add("DEATH_CAUSE", { victim = death.id, cause = "x" }, { refs = { death.id } })
    eq(ns.Store.CanMakePrivate(death), false); eq(ns.Store.CanShare(death), true)
    -- right click in the journal: dialog, share
    ns.UI.Open("journal")
    local c = RenatusMainFrame.containers.journal
    local row
    for _, r in ipairs(c.list.rows) do if r.item and r.item.ev.id == death.id then row = r end end
    assert(row, "ligne de la mort")
    row.scripts.OnClick(row, "RightButton")
    local d = ns.UI.Dialogs.EventActions(death)
    eq(d.delete, nil, "evenement observe : pas de suppression")
    eq(d.visibility.label:GetText(), "Partager avec la guilde")
    d.visibility:Click()
    eq(ns.db.events[death.id], nil, "copie privee retiree")
    local shared = eventsOf(ns, "DEATH")[1]
    eq(shared.vis, "G"); eq(shared.id, ALICE.guid .. ":" .. shared.s); eq(shared.t, death.t, "date conservee")
    eq(shared.loc.z, death.loc.z)
    if note then eq(ns.db.events[note.id].refs[1], shared.id, "references suivies") end
    Stub.advance(5)
    local sent = S.sent
    local aliceDB, aliceChar = RenatusDB, RenatusCharDB
    -- Bob receives it
    local nsB = boot({ specIndex = 1, me = BOB })
    Stub.deliver(sent, "Alice-Forever")
    assert(nsB.db.events[shared.id] and not nsB.db.events[shared.id].del, "recu par Bob")
    local bobDB, bobChar = RenatusDB, RenatusCharDB
    -- Alice makes it private again
    local ns2, S2 = boot({ specIndex = 1, me = ALICE, savedAccount = aliceDB, savedChar = aliceChar })
    local ev = ns2.db.events[shared.id]
    local d2 = ns2.UI.Dialogs.EventActions(ev)
    eq(d2.visibility.label:GetText(), "Rendre privé")
    d2.visibility:Click()
    eq(ns2.db.events[shared.id].del, true, "copie partagee videe")
    local priv = {}
    for _, e in ipairs(eventsOf(ns2, "DEATH")) do if not e.del then priv[#priv + 1] = e end end
    eq(#priv, 1); eq(priv[1].vis, "P"); eq(priv[1].t, death.t)
    Stub.advance(5)
    boot({ specIndex = 1, me = BOB, savedAccount = bobDB, savedChar = bobChar })
    Stub.deliver(S2.sent, "Alice-Forever")
    eq(RenatusDB.events[shared.id].del, true, "videe chez Bob")
end)

test("mort : PLAYER_DEAD en double (familier) = une mort, une replique", function()
    local ns = boot({ specIndex = 1 })
    ns.char.privacy.combat = "G"
    ns.Voice:SetEnabled(true)
    local played = #Stub.state.played
    Stub.fire("PLAYER_DEAD"); Stub.advance(1); Stub.fire("PLAYER_DEAD")
    eq(#eventsOf(ns, "DEATH"), 1)
    eq(#Stub.state.played - played, 1, "une seule replique")
    Stub.advance(6); Stub.fire("PLAYER_DEAD")
    eq(#eventsOf(ns, "DEATH"), 2, "mort suivante comptee")
end)

test("mort : doublons d'anciennes versions retires par leur auteur au login, chez tous", function()
    local ns, S = boot({ specIndex = 1, me = ALICE })
    ns.char.privacy.combat = "G"
    die(3)
    local d = eventsOf(ns, "DEATH")
    table.sort(d, function(a, b) return a.s < b.s end)
    d[1].t, d[2].t, d[3].t = 1795001000, 1795001001, 1795001100   -- 1 and 2 are twins
    -- a member's twins are only theirs to retract
    for i, t in ipairs({ 1795001000, 1795001001 }) do
        local id = BOB.guid .. ":" .. i
        ns.db.events[id] = { v = 1, id = id, a = BOB.guid, n = "Bob", s = i, t = t, k = "DEATH", vis = "G", p = {} }
    end
    Stub.advance(5)
    local sent, aliceDB, aliceChar = S.sent, RenatusDB, RenatusCharDB
    -- Bob already holds the twins
    boot({ specIndex = 1, me = BOB })
    Stub.deliver(sent, "Alice-Forever")
    assert(RenatusDB.events[d[2].id] and not RenatusDB.events[d[2].id].del, "doublon recu par Bob")
    local bobDB, bobChar = RenatusDB, RenatusCharDB
    -- Alice logs in with the fixed version
    local ns2, S2 = boot({ specIndex = 1, me = ALICE, savedAccount = aliceDB, savedChar = aliceChar })
    eq(ns2.db.events[d[1].id].del, nil, "premiere mort gardee")
    eq(ns2.db.events[d[2].id].del, true, "doublon retire")
    eq(ns2.db.events[d[3].id].del, nil, "mort distincte gardee")
    eq(ns2.db.events[BOB.guid .. ":2"].del, nil, "doublon d'un autre : pas touche")
    eq(ns2.Store.RetractTwinDeaths(), 0, "rien de plus ensuite")
    Stub.advance(5)
    boot({ specIndex = 1, me = BOB, savedAccount = bobDB, savedChar = bobChar })
    Stub.deliver(S2.sent, "Alice-Forever")
    eq(RenatusDB.events[d[2].id].del, true, "retire chez Bob aussi")
    eq(RenatusDB.events[d[1].id].del, nil)
end)

test("visibilite : bouton « partager mes evenements passes », categories Guilde seulement", function()
    local ns = boot({ specIndex = 1 })
    ns.char.privacy.combat = "P"; ns.char.privacy.progression = "P"
    die(2)
    Stub.fire("PLAYER_LEVEL_UP", 21)
    ns.char.privacy.combat = "G"                 -- progression stays private
    local c = ns.UI.Options.fallbackPanel
    c.sharePast:Click()
    local deaths = eventsOf(ns, "DEATH")
    eq(#deaths, 2); eq(deaths[1].vis, "G"); eq(deaths[2].vis, "G")
    assert(deaths[1].s ~= deaths[2].s)
    eq(eventsOf(ns, "LEVEL_UP")[1].vis, "P", "categorie restee privee")
    eq(ns.Store.SharePast(), 0, "rien de plus")
    -- nothing that belongs to the newsroom or to someone else
    local art = ns.Store.Add("ARTICLE", { title = "T", body = "B" }, { vis = "G", prov = "GEN", noExp = true })
    eq(ns.Store.CanMakePrivate(art), false)
    eq(ns.UI.Dialogs.EventActions(art), nil)
end)

test("mode demo : une saisie partagee ne consomme pas la vraie sequence", function()
    local ns = boot({ specIndex = 1 })
    eq(ns.char.privacy.anecdote, "G")
    SlashCmdList.RENATUS("demo")
    local ev = ns.Store.AddManual("ANECDOTE", { title = "Démo" })
    assert(ev.id:find(":demo"), ev.id)
    eq(ns.db.events[ev.id], nil, "jamais sauvegardee")
    SlashCmdList.RENATUS("demo")
    local real = ns.Store.AddManual("ANECDOTE", { title = "Vraie" })
    eq(real.s, (ns.db.seq[real.a].public), "sequence publique sans trou")
    eq(ns.Sync.Vector()[real.a].max, real.s)
end)

print("Fenetre : contenu seulement")

test("fenetre : gazette par defaut, gazette et album en tete, puis les journaux", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("")
    local f = RenatusMainFrame
    eq(ns.UI.current, "gazette")
    eq(f.navButtons.gazette.height, 52); eq(f.navButtons.album.height, 52)
    eq(f.navButtons.journal.height, 32)
    eq(f.navButtons.settings, nil); eq(f.navButtons.voice, nil)
    assert(f.options, "bouton Options")
end)

print("Album : boosters reels")

test("album : boosters gagnes (jour joue, niveau), ouverture enregistree, serie Azeroth", function()
    local ns = boot({ specIndex = 1 })
    Stub.fire("PLAYER_LEVEL_UP", 21)
    local ds = ns.Store.Dataset()
    eq(ds.boosters, 2, "1 jour joue + 1 niveau")
    local cards = ns.Album.Catalogue(ds)
    assert(#cards > 100, "serie Azeroth presente")
    ns.UI.Open("album")
    RenatusMainFrame.containers.album.booster:Click()
    local open = eventsOf(ns, "BOOSTER_OPEN")[1]
    eq(#open.p.cards, 10)
    ds = ns.Store.Dataset()
    eq(ds.boosters, 1); eq(ds.boostersOpened, 1)
    local total = 0
    for _, n in pairs(ds.collection) do total = total + n end
    eq(total, 10)
end)

test("album : tout ouvrir enregistre tous les boosters, montres l'un apres l'autre", function()
    local ns = boot({ specIndex = 1 })
    Stub.fire("PLAYER_LEVEL_UP", 21)
    ns.UI.Open("album")
    local c = RenatusMainFrame.containers.album
    assert(c.openAll:IsShown(), "visible avec 2 boosters")
    c.openAll:Click()
    local opens = eventsOf(ns, "BOOSTER_OPEN")
    eq(#opens, 2)
    local seen = {}
    for _, ev in ipairs(opens) do seen[ev.p.n] = true end
    assert(seen[1] and seen[2], "numeros 1 et 2")
    local ds = ns.Store.Dataset()
    eq(ds.boosters, 0); eq(ds.boostersOpened, 2)
    assert(not c.openAll:IsShown(), "cache sans booster")
    local r = c.reveal
    eq(r.title:GetText(), "Booster 1 / 2")
    assert(r.more:IsShown(), "booster suivant")
    r.more:Click()
    eq(r.title:GetText(), "Booster 2 / 2")
    assert(not r.more:IsShown(), "dernier booster")
end)

test("album : regle des boosters par jour, une nouvelle regle ne reprend rien", function()
    local ns = boot({ specIndex = 1 })
    local A = ns.Album
    local D = 86400
    local t0 = 1800000000
    local me = "Player-1-ME"
    local function lvl(t) return { a = me, k = "LEVEL_UP", t = t } end
    -- day 1: played + 2 levels; day 2: played + 6 levels; day 3: played only
    local events = { lvl(t0), lvl(t0 + 60), lvl(t0 + D), lvl(t0 + D), lvl(t0 + D), lvl(t0 + D), lvl(t0 + D), lvl(t0 + D) }
    local played = { [A.DayKey(t0 + 2 * D)] = true }
    eq(A.Earned(events, me, played), 3 + 5 + 1, "regle par defaut, plafond 5")
    -- stingier rule from day 2: day 1 keeps the old one
    local rules = { { from = A.DayKey(t0 + D), rule = A.Rule({ day = 0, bonus = 1, cap = 2 }) } }
    eq(A.Earned(events, me, played, rules), 3 + 2 + 0)
    -- no debt: boosters opened under a former rule (changed during the day, or received
    -- late) stay earned; a day never gives fewer than were opened that day
    local function open(t) return { a = me, k = "BOOSTER_OPEN", t = t, p = { cards = {} } } end
    local opened = { lvl(t0 + D), open(t0 + D), open(t0 + D), open(t0 + D), open(t0 + D) }
    eq(A.Earned(opened, me, {}, rules), 4, "4 ouverts le jour 2, la regle n'en donne que 1")
    opened[#opened + 1] = { a = "Player-2-OTHER", k = "BOOSTER_OPEN", t = t0 + D, p = {} }
    opened[#opened + 1] = { a = me, k = "BOOSTER_OPEN", t = t0 + D, del = true, p = {} }
    eq(A.Earned(opened, me, {}, rules), 4, "ni ceux d'un autre ni ceux supprimes")
    eq(A.Earned({ open(t0 + D), lvl(t0 + D), lvl(t0 + D) }, me, {}, rules), 2, "la regle donne plus : la regle")
    -- boosters kept from earlier days and opened later are used up, never earned again
    local stocked = {}
    for i = 1, 6 do stocked[i] = lvl(t0 + i) end                       -- day 1: 1 + 6 levels, cap 5
    for i = 1, 5 do stocked[#stocked + 1] = open(t0 + D + i) end       -- day 2: 1 for the day, 5 opened
    eq(A.Earned(stocked, me, {}) - 5, 1, "5 + 1 gagnes, 5 ouverts : il en reste 1")
    stocked[#stocked + 1] = open(t0 + D + 9)
    eq(A.Earned(stocked, me, {}) - 6, 0, "le dernier ouvert, plus rien")
    stocked[#stocked + 1] = open(t0 + D + 10)
    eq(A.Earned(stocked, me, {}) - 7, 0, "ouvert en trop (regle recue en retard) : cadeau, pas de dette")
    -- out of range / missing values
    local r = A.Rule({ day = -3, bonus = "x", cap = 99 })
    eq(r.day, 0); eq(r.bonus, 1); eq(r.cap, 20)
end)

test("album : regle des boosters par source (tous les N, plafond par source, 0 = 0)", function()
    local ns = boot({ specIndex = 1 })
    local A = ns.Album
    local D = 86400
    local t0 = 1800000000
    local me = "Player-1-ME"
    local function ev(k, t, extra)
        local e = { a = me, n = "Moi", k = k, t = t, p = {} }
        for key, v in pairs(extra or {}) do e[key] = v end
        return e
    end
    local events = {}
    for i = 1, 60 do events[#events + 1] = ev("PVP_KILL", t0 + i) end              -- Alterac evening
    events[#events + 1] = ev("BOSS_KILL", t0, { p = { enc = 2747 } })             -- VanCleef
    events[#events + 1] = ev("BOSS_KILL", t0, { p = { enc = 2741 } })             -- Rhahk'Zor
    events[#events + 1] = ev("BOSS_KILL", t0, { p = { enc = 672 }, loc = { it = "raid" } }) -- Ragnaros
    events[#events + 1] = ev("DUEL", t0, { p = { winner = "Moi", loser = "Toto" } })
    events[#events + 1] = ev("DUEL", t0, { p = { winner = "Toto", loser = "Moi" } })
    local rule = A.Rule({ day = 1, cap = 99999, src = {
        honor = { n = 25, cap = 2 }, dungeonEnd = { n = 1, cap = 5 }, dungeonBoss = { n = 2, cap = 9 },
        raidBoss = { n = 1, cap = 0 }, duel = { n = 1, cap = 3 }, level = { n = 0, cap = 9 } } })
    eq(rule.cap, 99999, "pas de limite haute"); eq(rule.src.quest.n, 0, "source absente = 0")
    local rules = { { from = A.DayKey(t0), rule = rule } }
    -- 1 day + 2 (60 HK / 25) + 1 final boss + 1 (2 dungeon bosses / 2) + 0 raid (cap 0) + 1 duel won
    eq(A.Earned(events, me, {}, rules), 1 + 2 + 1 + 1 + 0 + 1)
    eq(rule.src.honor.qty, 1, "regle d'avant la quantite : 1 booster")
    -- N boosters every X occurrences, still within the source maximum
    local many = A.Rule({ day = 0, cap = 99999, src = { honor = { qty = 5, n = 25, cap = 99 }, duel = { qty = 4, n = 1, cap = 3 },
        dungeonEnd = { qty = 0, n = 1, cap = 9 } } })
    eq(A.Earned(events, me, {}, { { from = A.DayKey(t0), rule = many } }), 5 * 2 + 3 + 0, "5 par 25 HK, duel plafonne, qty 0 = 0")
    assert(A.DescribeRule(many):find("5 toutes les 25 victoires honorables"), A.DescribeRule(many))
    assert(not A.DescribeRule(many):find("boss de fin"), "quantite 0 non decrite")
    -- overall daily maximum, 0 included
    rules[1].rule = A.Rule({ day = 1, cap = 3, src = rule.src })
    eq(A.Earned(events, me, {}, rules), 3)
    rules[1].rule = A.Rule({ day = 5, cap = 0, src = {} })
    eq(A.Earned(events, me, {}, rules), 0, "0 = 0")
    -- the legacy rule still counts the days it was in force
    eq(A.Earned({ ev("LEVEL_UP", t0) }, me, {}, { { from = A.DayKey(t0), rule = A.Rule({ day = 1, bonus = 2, cap = 9 }) } }), 3)
    -- per-source rules are stable (Publish normalises them again) and describe themselves
    local again = A.Rule(rule)
    eq(again.src.honor.n, 25); eq(again.cap, 99999)
    assert(A.DescribeRule(rule):find("1 toutes les 25 victoires honorables %(2 par jour au plus%)"), A.DescribeRule(rule))
    assert(not A.DescribeRule(rule):find("raid"), "source a plafond 0 non decrite")
    -- the default (legacy) rule expands to the per-source form for the admin form
    local full = A.Expand(A.DEFAULT_RULE)
    eq(full.src.level.n, 1); eq(full.src.raidBoss.cap, 5); eq(full.src.honor.n, 0); eq(full.day, 1)
    eq(full.src.level.qty, 1); eq(A.Expand({ day = 1, bonus = 5, cap = 9 }).src.level.qty, 5, "ancien bonus par niveau garde")
end)

test("album : regle des boosters diffusee par un officier depuis Renatus_Admin", function()
    local ns, Adm = bootAdmin({ specIndex = 1, rank = 1, roster = OFFICERS })
    Stub.fire("PLAYER_LEVEL_UP", 21)
    eq(ns.Store.Dataset().boosters, 2, "regle par defaut")
    ns.GuildConfig.Publish({ rival = "Les Crocs" })
    Adm.Open("boosters")
    local page = Adm.window.pages.boosters
    eq(page.fields.cap:GetText(), "5")
    assert(page.info:GetText():find("par défaut"), page.info:GetText())
    eq(page.src.level.n:GetText(), "1", "regle par defaut montree par source")
    eq(page.src.honor.n:GetText(), "0")
    eq(page.fields.shiny:GetText(), "20", "brillantes : 1 sur 20 par defaut")
    page.fields.shiny:SetText("0")
    page.fields.day:SetText("2"); page.fields.cap:SetText("4")
    eq(page.src.level.qty:GetText(), "1")
    page.src.level.qty:SetText("5"); page.src.level.n:SetText("1"); page.src.level.cap:SetText("3")
    -- the window refreshes by itself while the officer types: what was typed stays
    Stub.fire("GUILD_ROSTER_UPDATE")
    Adm.window:Refresh()
    eq(page.fields.day:GetText(), "2", "saisie gardee malgre le rafraichissement")
    eq(page.src.level.qty:GetText(), "5", "saisie gardee malgre le rafraichissement")
    page.publish:Click()
    eq(ns.Store.Dataset().boosters, 4, "2 + 3 (5 par niveau, plafond 3 de la source), plafond 4 en tout")
    eq(ns.GuildConfig.Boosters().src.level.qty, 5)
    eq(ns.GuildConfig.Boosters().src.honor.n, 0, "case laissee a 0")
    eq(ns.GuildConfig.Boosters().shiny, 0, "brillantes coupees")
    eq(ns.GuildConfig.Rival(), "Les Crocs", "guilde rivale gardee")
    assert(page.info:GetText():find("Testeur"), page.info:GetText())
    -- changing the rival keeps the booster rule
    ns.GuildConfig.Publish({ rival = "Autres" })
    eq(ns.GuildConfig.Boosters().cap, 4)
    -- a member's own config does not count
    local ns2 = bootAdmin({ specIndex = 1, rank = 3, roster = { { name = "Testeur", rank = 3 }, { name = "Carol", rank = 4 } } })
    local ev = { v = 1, id = "Player-1-CCC:1", a = "Player-1-CCC", n = "Carol", s = 1, t = 1000, k = "GUILD_CONFIG",
        g = ns2.Context.GuildKey(), vis = "G", prov = "MAN", p = { boosters = { day = 9, bonus = 9, cap = 20 } } }
    assert(ns2.Store.Insert(ev))
    eq(ns2.GuildConfig.Boosters().cap, 5)
end)

test("album : /radmin brillantes, copies de test locales", function()
    local ns = bootAdmin({ specIndex = 1, rank = 1, roster = OFFICERS })
    local ds = ns.Store.Dataset()
    local common
    for _, card in ipairs(ns.Album.Catalogue(ds)) do if card.rarity == "common" and not common then common = card end end
    ns.Store.Add("BOOSTER_OPEN", { n = 1, cards = { common.id }, cv = 1 }, { keep = true, noExp = true, loc = {} })
    SlashCmdList.RENATUSADMIN("brillantes")
    local shinyId = ns.Album.ShinyId(common.id)
    eq(ns.Store.Dataset().collection[shinyId], 1, "brillante de test")
    eq(ns.Trade.Tradable(ns.Store.Dataset())[shinyId], nil, "jamais echangeable")
    SlashCmdList.RENATUSADMIN("brillantes off")
    eq(ns.Store.Dataset().collection[shinyId], nil, "retiree")
end)

test("album : icone de carte = premiere presente sur le client, sinon la generique", function()
    local ns = boot({ specIndex = 1 })
    local present = { ["Interface\\Icons\\Achievement_Zone_Westfall_01"] = true }
    function GetFileIDFromPath(path) return present[path] and 1 or nil end
    local card = { id = "t1", icons = { "Achievement_Zone_Westfall", "Achievement_Zone_Westfall_01", "INV_Misc_Map_01" } }
    eq(ns.UI.CardArt(card), "Interface\\Icons\\Achievement_Zone_Westfall_01")
    local none = { id = "t2", icons = { "Nope", "INV_Misc_Map_01" } }
    eq(ns.UI.CardArt(none), "Interface\\Icons\\INV_Misc_Map_01", "repli sur la derniere")
    GetFileIDFromPath = nil
end)

test("album : booster distribue face cachee, cartes retournees une a une ; filtre Azeroth", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    ns.UI.Open("album")
    local c = RenatusMainFrame.containers.album
    c.booster:Click()
    local shown = 0
    for _, f in ipairs(c.cards) do if f:IsShown() then shown = shown + 1 end end
    assert(shown > 0)
    c.series = "family:azeroth"; c:Refresh()
    for _, f in ipairs(c.cards) do
        if f:IsShown() then assert(f.card.azeroth, "seulement Azeroth") end
    end
    assert(c.progress:GetText():find("/ 123 cartes"), c.progress:GetText())
    Stub.advance(2)
end)

test("album : filtres rarete / possession / recherche, tri, defilement par rangee", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    ns.UI.Open("album")
    local c = RenatusMainFrame.containers.album
    local col = ns.Store.Dataset().collection
    -- a card's copies: normal and shiny together (one slot per card)
    local function total(card) local n, sh = ns.Album.Copies(col, card.id); return n + sh end
    -- the whole catalogue in a 2-row grid: one frame set, scrolled a row at a time
    eq(#c.cards, 10, "cadres recycles")
    assert(#c.visible > 10, "plus d'une rangee a defiler")
    c:GetScript("OnMouseWheel")(c, -1)
    eq(c.offset, 1)
    eq(c.cards[1].card, c.visible[6], "premiere carte de la 2e rangee")
    c:GetScript("OnMouseWheel")(c, 1)
    eq(c.offset, 0)
    c:ScrollTo(10000)
    eq(c.offset, math.ceil(#c.visible / 5) - 2, "bute en bas")
    -- rarity filter
    c.rarity = "epic"; c:Apply()
    assert(#c.visible > 0, "la demo a des epiques")
    for _, card in ipairs(c.visible) do eq(card.rarity, "epic") end
    -- possession
    c.rarity = "all"; c.owned = "missing"; c:Apply()
    for _, card in ipairs(c.visible) do eq(total(card), 0) end
    c.owned = "doubles"; c:Apply()
    assert(#c.visible > 0, "la demo a des doublons")
    for _, card in ipairs(c.visible) do assert(total(card) > 1) end
    -- shiny: owned in shiny, or not
    c.owned = "shiny"; c:Apply()
    assert(#c.visible > 0, "la demo a des brillantes")
    for _, card in ipairs(c.visible) do assert((col[ns.Album.ShinyId(card.id)] or 0) > 0) end
    assert(c.progress:GetText():find("brillante"), c.progress:GetText())
    c.owned = "noshiny"; c:Apply()
    for _, card in ipairs(c.visible) do eq(col[ns.Album.ShinyId(card.id)] or 0, 0) end
    -- search: accents folded, owned cards only (an unknown card keeps its name secret)
    c.owned = "all"
    local ownedCard, missingCard
    for _, card in ipairs(c.all) do
        if total(card) > 0 and not ownedCard then ownedCard = card end
        if total(card) == 0 and not missingCard then missingCard = card end
    end
    c.searchBox:SetText(ownedCard.name:upper())
    local found = false
    for _, card in ipairs(c.visible) do if card.id == ownedCard.id then found = true end end
    assert(found, "trouvee par son nom : " .. ownedCard.name)
    c.searchBox:SetText(missingCard.name)
    for _, card in ipairs(c.visible) do assert(card.id ~= missingCard.id, "carte non possedee jamais trouvee") end
    c.searchBox:SetText("")
    -- name sort: owned cards first, alphabetical
    c.sort = "name"; c:Apply()
    local seenMissing = false
    for _, card in ipairs(c.visible) do
        if total(card) == 0 then seenMissing = true else assert(not seenMissing, "possedees d'abord") end
    end
    c.sort = "copies"; c:Apply()
    assert(total(c.visible[1]) >= total(c.visible[#c.visible]))
end)

test("album : une carte brillante brille (grille, apercu de booster, echange)", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    ns.UI.Open("album")
    local c = RenatusMainFrame.containers.album
    c.owned = "shiny"; c:Apply()
    local f = c.cards[1]
    assert(f:IsShown() and f.shinyCopies > 0)
    assert(f.holo and f.holo:IsShown(), "effet brillant")
    assert(f.star:IsShown(), "etoile")
    Stub.advance(4)   -- the animation runs (sweep, glints, frame colours) without error
    c.owned = "noshiny"; c:Apply()
    local g = c.cards[1]
    assert(not (g.holo and g.holo:IsShown()), "carte normale : pas d'effet")
    assert(not g.star:IsShown())
    -- a shiny card turned in a booster
    local card = ns.Album.Shiny(ns.Album.Catalogue(ns.Store.Dataset())[1])
    local r = ns.UI.ShowBoosterReveal({ card }, {}, { preview = true })
    eq(r.cards[1].new:GetText(), "BRILLANTE !")
    assert(r.cards[1].holo:IsShown())
    Stub.advance(2)
    r:Hide()
    -- shared in the chat: its id travels with the "+", its name says it
    assert(ns.CardLink.Text(card):find("%(brillante%) #.-%+%]"), ns.CardLink.Text(card))
end)

local function foreign(ns, author, name, s, kind, p, t)
    local ev = { v = 1, id = author .. ":" .. s, a = author, n = name, s = s, k = kind, t = t or 1000, vis = "G",
        g = ns.Context.GuildKey(), p = p }
    assert(ns.Store.Insert(ev))
    return ev
end

local function cardSet(set, first)
    return { set = set, cards = {
        { id = "M:Player-1-ABC:rare", no = first, s = "members", r = "rare", n = "Testeur l'Intrépide",
            f = "Il tient la porte. Personne ne sait pourquoi.", cl = "WARRIOR", g = "Player-1-ABC" },
        { id = "M:Player-1-BOB:common", no = first + 1, s = "members", r = "common", n = "Bob", g = "Player-1-BOB" },
        { id = "X:boss1", no = first + 2, s = "expeditions", r = "epic", n = "Hogger tombe", ic = "INV_Misc_Head_Gnoll_01",
            npc = 448 },
        { id = "bad", r = "nope", n = "Rarete inconnue" },
    } }
end

test("catalogue publie : cartes d'un officier numerotees et datees, celles d'un non-officier ignorees", function()
    local roster = { { name = "Testeur", rank = 3 }, { name = "Off", rank = 1 }, { name = "Bob", rank = 5 } }
    local ns = boot({ specIndex = 1, roster = roster })
    local ds = ns.Store.Dataset()
    local before = ns.Album.Catalogue(ds)
    eq(before.published, false, "avant le premier set : calcul local")
    foreign(ns, "Player-1-BOB", "Bob", 1, "CARD_SET", { set = "x", cards = { { id = "Z:1", no = 1, s = "faits", r = "legendary", n = "Triche" } } })
    foreign(ns, "Player-1-OFF", "Off", 1, "CARD_SET", cardSet("E1", 1), 2000)
    ds = ns.Store.Dataset()
    local cards = ns.Album.Catalogue(ds)
    eq(cards.published, true)
    local byId = {}
    for _, c in ipairs(cards) do byId[c.id] = c end
    eq(byId["Z:1"], nil, "set d'un non-officier ignore")
    eq(byId["bad"], nil, "carte invalide ignoree")
    local mine = byId["M:Player-1-ABC:rare"]
    eq(mine.no, 1); eq(mine.t, 2000); eq(mine.guid, "Player-1-ABC")
    eq(byId["X:boss1"].npc, 448)
    eq(byId["X:boss1"].icon, "Interface\\Icons\\INV_Misc_Head_Gnoll_01")
    eq(byId["AZ:est:elwynn"].no, "B-001", "set de base numerote")
    eq(ns.UI.CardNumber(mine), "N° 001")
    eq(ns.UI.CardNumber(byId["AZ:est:elwynn"]), "N° B-001")
    -- republished later: the first number stays
    foreign(ns, "Player-1-OFF", "Off", 2, "CARD_SET", cardSet("E2", 50), 3000)
    byId = {}
    for _, c in ipairs(ns.Album.Catalogue(ns.Store.Dataset())) do byId[c.id] = c end
    eq(byId["M:Player-1-ABC:rare"].no, 1, "numero stable")
end)

test("catalogue publie : cartes possedees hors catalogue gardees, opt-out d'un membre respecte", function()
    local roster = { { name = "Testeur", rank = 3 }, { name = "Off", rank = 1 }, { name = "Bob", rank = 5 } }
    local ns = boot({ specIndex = 1, roster = roster })
    ns.Store.Add("BOOSTER_OPEN", { n = 1, cards = { "A:ancienne", "M:Player-1-BOB:common" } }, { keep = true, noExp = true, loc = {} })
    foreign(ns, "Player-1-OFF", "Off", 1, "CARD_SET", cardSet("E1", 1), 2000)
    foreign(ns, "Player-1-BOB", "Bob", 1, "CARD_PROFILE", { optOut = true, race = 1, sex = 2 }, 2100)
    local ds = ns.Store.Dataset()
    eq(ds.optOut["Player-1-BOB"], true)
    local cards = ns.Album.Catalogue(ds)
    for _, c in ipairs(cards) do assert(c.guid ~= "Player-1-BOB", "membre qui refuse l'album : pas tire") end
    local orphans = ns.Album.Orphans(ds, cards, ds.collection)
    eq(#orphans, 2, "carte ancienne + carte du membre retire, toujours dans la collection")
    for _, c in ipairs(orphans) do eq(c.orphan, true) end
    ns.UI.Open("album")
    local c = RenatusMainFrame.containers.album
    c.owned = "owned"; c:Refresh()
    local shown = 0
    for _, f in ipairs(c.cards) do if f:IsShown() then shown = shown + 1 end end
    eq(shown, 2, "les deux cartes possedees restent visibles")
end)

test("catalogue publie : carte corrigee (contenu neuf, numero garde), carte retiree gardee par son proprietaire", function()
    local roster = { { name = "Testeur", rank = 3 }, { name = "Off", rank = 1 }, { name = "Bob", rank = 5 } }
    local ns = boot({ specIndex = 1, roster = roster })
    ns.Store.Add("BOOSTER_OPEN", { n = 1, cards = { "X:boss1" } }, { keep = true, noExp = true, loc = {} })
    foreign(ns, "Player-1-OFF", "Off", 1, "CARD_SET", cardSet("E1", 1), 2000)
    local function byId()
        local out = {}
        for _, c in ipairs(ns.Album.Catalogue(ns.Store.Dataset())) do out[c.id] = c end
        return out
    end
    local version = ns.Album.Catalogue(ns.Store.Dataset()).version
    -- correction by an officer: new name and rarity, same number, date and slot
    foreign(ns, "Player-1-OFF", "Off", 2, "CARD_SET", { set = "fix", cards = {
        { id = "X:boss1", no = 99, s = "expeditions", r = "legendary", n = "Hogger, enfin" } } }, 3000)
    -- a non-officer's correction is ignored
    foreign(ns, "Player-1-BOB", "Bob", 1, "CARD_SET", { set = "x", cards = {
        { id = "X:boss1", s = "expeditions", r = "common", n = "Triche" } } }, 4000)
    local cards = byId()
    eq(cards["X:boss1"].name, "Hogger, enfin"); eq(cards["X:boss1"].rarity, "legendary")
    eq(cards["X:boss1"].no, 3, "numero de la premiere parution")
    eq(cards["X:boss1"].t, 2000); eq(cards["X:boss1"].revised, 3000)
    eq(ns.Album.Catalogue(ns.Store.Dataset()).version, version, "memes ids : meme version de catalogue")
    -- withdrawal: out of the catalogue, still in its owner's album with its last content
    foreign(ns, "Player-1-OFF", "Off", 3, "CARD_SET", { set = "del", cards = { { id = "X:boss1", del = true } } }, 5000)
    eq(byId()["X:boss1"], nil, "retiree du catalogue")
    local ds = ns.Store.Dataset()
    local orphans = ns.Album.Orphans(ds, ns.Album.Catalogue(ds), ds.collection)
    eq(#orphans, 1); eq(orphans[1].name, "Hogger, enfin"); eq(orphans[1].orphan, true)
    -- published again: back in the catalogue
    foreign(ns, "Player-1-OFF", "Off", 4, "CARD_SET", { set = "back", cards = {
        { id = "X:boss1", s = "expeditions", r = "epic", n = "Hogger revient" } } }, 6000)
    eq(byId()["X:boss1"].name, "Hogger revient"); eq(byId()["X:boss1"].no, 3)
end)

test("set de base : corrige ou retire par un officier (numero, serie et modele gardes)", function()
    local roster = { { name = "Testeur", rank = 3 }, { name = "Off", rank = 1 }, { name = "Bob", rank = 5 } }
    local ns = boot({ specIndex = 1, roster = roster })
    ns.Store.Add("BOOSTER_OPEN", { n = 1, cards = { "AZ:est:elwynn" } }, { keep = true, noExp = true, loc = {} })
    local function byId()
        local out = {}
        for _, c in ipairs(ns.Album.Catalogue(ns.Store.Dataset())) do out[c.id] = c end
        return out
    end
    local before = byId()["AZ:bestiaire:murloc"]
    foreign(ns, "Player-1-OFF", "Off", 1, "CARD_SET", { set = "fix:1", cards = {
        { id = "AZ:bestiaire:murloc", no = 999, s = "faits", r = "epic", n = "Murloc royal", f = "Mrglglgl !",
            ic = "INV_Misc_Fish_01", fo = 5, en = 6 } } }, 2000)
    foreign(ns, "Player-1-BOB", "Bob", 1, "CARD_SET", { set = "x", cards = {
        { id = "AZ:est:elwynn", s = "est", r = "legendary", n = "Triche" } } }, 2100)
    local cards = ns.Album.Catalogue(ns.Store.Dataset())
    eq(cards.published, false, "corriger le set de base ne remplace pas le calcul local des cartes de guilde")
    local m = byId()["AZ:bestiaire:murloc"]
    eq(m.name, "Murloc royal"); eq(m.rarity, "epic"); eq(m.flavor, "Mrglglgl !")
    eq(m.fo, 5); eq(m.en, 6); eq(m.revised, 2000)
    eq(m.no, before.no, "numero B-xxx garde"); eq(m.series, "bestiaire"); eq(m.npc, before.npc)
    eq(m.icons[1], "INV_Misc_Fish_01"); eq(m.icons[2], before.icons[1])
    eq(ns.UI.CardArt(m), "Interface\\Icons\\INV_Misc_Fish_01")
    eq(byId()["AZ:est:elwynn"].name, before and "Forêt d'Elwynn", "non-officier ignore")
    -- withdrawn: out of the catalogue, still owned with its content
    foreign(ns, "Player-1-OFF", "Off", 2, "CARD_SET", { set = "fix:2", cards = { { id = "AZ:est:elwynn", del = true } } }, 3000)
    eq(byId()["AZ:est:elwynn"], nil)
    local ds = ns.Store.Dataset()
    local orphans = ns.Album.Orphans(ds, ns.Album.Catalogue(ds), ds.collection)
    eq(#orphans, 1); eq(orphans[1].name, "Forêt d'Elwynn"); eq(orphans[1].no, "B-001")
end)

test("set de base : admin/core/src/base_cards.json a jour (lua tools/export_base_cards.lua)", function()
    local Export = dofile("tools/export_base_cards.lua")
    local f = assert(io.open(Export.OUT, "r"))
    local current = f:read("*a")
    f:close()
    assert(current == Export.Json(), "base_cards.json perime : lancer lua tools/export_base_cards.lua")
end)

test("catalogue publie : toutes les cartes retirees, pas de retour au calcul local", function()
    local roster = { { name = "Testeur", rank = 3 }, { name = "Off", rank = 1 } }
    local ns = boot({ specIndex = 1, roster = roster })
    foreign(ns, "Player-1-OFF", "Off", 1, "CARD_SET", { set = "a", cards = {
        { id = "Z:1", s = "faits", r = "rare", n = "Seule" } } }, 2000)
    foreign(ns, "Player-1-OFF", "Off", 2, "CARD_SET", { set = "b", cards = { { id = "Z:1", del = true } } }, 3000)
    local cards = ns.Album.Catalogue(ns.Store.Dataset())
    eq(cards.published, true)
    for _, c in ipairs(cards) do assert(c.id:sub(1, 3) == "AZ:", "seulement le set de base : " .. c.id) end
end)

test("gazette : article corrige ou retire par son auteur ou un officier, pas par un autre", function()
    local roster = { { name = "Testeur", rank = 3 }, { name = "Off", rank = 1 }, { name = "Bob", rank = 5 } }
    local ns = boot({ specIndex = 1, roster = roster })
    local a1 = foreign(ns, "Player-1-OFF", "Off", 1, "ARTICLE",
        { title = "Hogger tombe", body = "v1", edition = "E1", key = "k1", order = 1 }, 2000)
    foreign(ns, "Player-1-OFF", "Off", 2, "ARTICLE",
        { title = "Second", body = "x", edition = "E1", key = "k2", order = 2 }, 2000)
    -- a correction arriving with no original yet is not shown on its own
    foreign(ns, "Player-1-OFF", "Off", 9, "ARTICLE", { replaces = "Player-1-OFF:404", title = "Fantome", body = "?" }, 2500)
    local function issue()
        local list = ns.Views.Editions(ns.Store.Dataset())
        eq(#list, 1)
        return list[1]
    end
    eq(#issue().articles, 2)
    -- the author corrects: same id, date, slot; new text
    local fix = foreign(ns, "Player-1-OFF", "Off", 3, "ARTICLE", { replaces = a1.id, title = "Hogger tombe (rectificatif)", body = "v2" }, 3000)
    -- a member who is neither the author nor an officer cannot
    foreign(ns, "Player-1-BOB", "Bob", 1, "ARTICLE", { replaces = a1.id, title = "Triche", body = "!" }, 4000)
    local e = issue()
    eq(#e.articles, 2)
    local first = e.articles[1]
    eq(first.id, a1.id); eq(first.title, "Hogger tombe (rectificatif)"); eq(first.body, "v2")
    eq(first.t, 2000); eq(first.revised, 3000); eq(first.key, "k1"); eq(first.order, 1); eq(first.edition, "E1")
    -- a correction of the correction still targets the original
    foreign(ns, "Player-1-OFF", "Off", 4, "ARTICLE", { replaces = fix.id, title = "v3", body = "v3" }, 5000)
    eq(issue().articles[1].title, "v3")
    -- withdrawal
    foreign(ns, "Player-1-OFF", "Off", 5, "ARTICLE", { replaces = a1.id, retract = true }, 6000)
    e = issue()
    eq(#e.articles, 1); eq(e.articles[1].title, "Second")
end)

test("profil de carte : race, sexe, objets ; envoye seulement s'il change ; opt-out", function()
    local ns = boot({ specIndex = 1 })
    function UnitSex() return 3 end
    function GetInventoryItemID(_, slot) if slot == 5 then return 12345 end end
    local ev = ns.Profile.Publish()
    eq(ev.k, "CARD_PROFILE"); eq(ev.p.sex, 3); eq(ev.p.items, "5:12345"); eq(ev.p.optOut, nil)
    eq(ns.Profile.Publish(), nil, "rien n'a change")
    ns.char.albumOptOut = true
    local ev2 = ns.Profile.Publish()
    eq(ev2.p.optOut, true)
    eq(ns.Store.Dataset().optOut[ns.Context.Me()], nil, "son propre album n'est pas concerne")
    UnitSex, GetInventoryItemID = nil, nil
end)

test("booster : le paquet s'ouvre, cartes face cachee, une retournee au clic, puis toutes", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    ns.UI.Open("album")
    local c = RenatusMainFrame.containers.album
    c.booster:Click()
    local r = c.reveal
    eq(r.stage, "pack")
    assert(r.pack:IsShown(), "paquet")
    r.cards[1]:Click()
    eq(r.cards[1].turned, false, "pas avant l'ouverture")
    Stub.advance(5)
    eq(r.stage, "pack", "le paquet attend qu'on clique dessus")
    r.pack:Click()
    Stub.advance(2)
    eq(r.stage, "deal")
    eq(r.cards[1].owned, false, "face cachee")
    r.cards[1]:Click()
    Stub.advance(0.5)
    eq(r.cards[1].owned, true, "retournee")
    eq(r.revealed, 1)
    assert(not r.ok:IsShown(), "pas encore fini")
    r.all:Click()
    Stub.advance(2)
    eq(r.revealed, 10); eq(r.stage, "done")
    assert(r.ok:IsShown() and not r.all:IsShown())
    -- zoom on an owned card of the grid
    c.owned = "owned"; c:Refresh()
    c.cards[1]:Click()
    assert(c.zoom and c.zoom:IsShown(), "carte agrandie")
    local z = ns.UI.ShowCardZoom(ns.Cards.LIST[1], 1)
    eq(z.card.no:GetText(), "N° B-001")
    eq(z.card.date:GetText(), "19/11/2026")
end)

test("catalogue publie : un CARD_SET au plus gros passe la synchro (taille)", function()
    local ns = boot({ specIndex = 1, roster = OFFICER.roster, rank = 0 })
    local cards = {}
    for i = 1, 11 do   -- more than the app packs under 4000 bytes, with long accented texts
        cards[i] = { id = "M:Player-1-ABCDEFGH:legendary" .. i, no = 100 + i, s = "members", r = "legendary",
            n = ("é"):rep(20), f = ("à"):rep(140), cl = "WARRIOR", g = "Player-1-ABCDEFGH" }
    end
    local ev = ns.Store.Add("CARD_SET", { set = "2026-11-21-0120", cards = cards }, { vis = "G", prov = "GEN", noExp = true, loc = {} })
    local text = ns.Serialize.Encode({ o = "E", e = ev, g = ns.Context.GuildKey() })
    assert(#text <= ns.Sync.MAX_EVENT_BYTES, "trop gros pour la synchro : " .. #text)
end)

test("renatus_admin : publier le numero publie ses cartes ; apercu des cartes", function()
    local ns, A = bootAdmin(OFFICER)
    withPress({
        { id = "ia:E1:a", kind = "ARTICLE", refs = {}, p = { title = "Une", body = "Un", edition = "E1", order = 1, key = "a" } },
        { id = "ia:E1:maquette", kind = "EDITION", p = { edition = "E1", cells = { { pg = 1, r = 1, w = 12, b = { { t = "story", a = "@1" } } } } } },
        { id = "cards:E1:1", kind = "CARD_SET", p = cardSet("E1", 1) },
    })
    local Press = A.Press
    local cs = Press.Pending(function(i) return i.kind == "CARD_SET" end)[1]
    assert(Press.Label(cs):find("4 carte%(s%), n° 1 à 3"), Press.Label(cs))
    local r = Press.Preview(cs)
    eq(r.stage, "done", "apercu : face visible")
    eq(r.cards[1].owned, true)
    eq(#eventsOf(ns, "CARD_SET"), 0, "apercu : rien de publie")
    local ed = Press.Pending(function(i) return i.kind == "EDITION" end)[1]
    assert(Press.Publish(ed))
    local ev = eventsOf(ns, "CARD_SET")[1]
    eq(ev.prov, "GEN"); eq(ev.vis, "G"); eq(ev.p.set, "E1")
    eq(ns.Album.Catalogue(ns.Store.Dataset()).published, true)
    RenatusPress = nil
end)

test("renatus_admin : corrections de l'app (carte, article) publiees en jeu, vues par la guilde", function()
    local ns, A = bootAdmin(OFFICER)
    ns.Store.Add("BOOSTER_OPEN", { n = 1, cards = { "X:boss1" } }, { keep = true, noExp = true, loc = {} })
    withPress({
        { id = "ia:E1:a", kind = "ARTICLE", refs = {}, p = { title = "Une", body = "Un", edition = "E1", order = 1, key = "a" } },
        { id = "ia:E1:maquette", kind = "EDITION", p = { edition = "E1", cells = { { pg = 1, r = 1, w = 12, b = { { t = "story", a = "@1" } } } } } },
        { id = "cards:E1:1", kind = "CARD_SET", p = cardSet("E1", 1) },
    })
    assert(A.Press.Publish(A.Press.Pending(function(i) return i.kind == "EDITION" end)[1]))
    local original = eventsOf(ns, "ARTICLE")[1]
    -- what the admin app writes (admin/core/src/revise.rs)
    withPress({
        { id = "fix:card:X:boss1:50", kind = "CARD_SET", p = { set = "fix:50", cards = {
            { id = "X:boss1", no = 3, s = "expeditions", r = "legendary", n = "Hogger, enfin", f = "Corrige." } } } },
        { id = "fix:card:M:Player-1-BOB:common:51", kind = "CARD_SET", p = { set = "fix:51", cards = {
            { id = "M:Player-1-BOB:common", del = true } } } },
        { id = "fix:article:" .. original.id .. ":52", kind = "ARTICLE", p = { replaces = original.id, title = "Une (rectifiee)",
            body = "Deux", quote = "", format = "Breve", style = "" } },
    })
    local Press = A.Press
    local labels = {}
    for _, item in ipairs(Press.Pending()) do labels[#labels + 1] = Press.Label(item) end
    table.sort(labels)
    eq(labels[1], "Correction d'article : Une (rectifiee)")
    eq(labels[2], "Correction de la carte : Hogger, enfin")
    eq(labels[3], "Retrait de la carte M:Player-1-BOB:common")
    for _, item in ipairs(Press.Pending()) do assert(Press.Publish(item)) end
    local ds = ns.Store.Dataset()
    local byId = {}
    for _, c in ipairs(ns.Album.Catalogue(ds)) do byId[c.id] = c end
    eq(byId["X:boss1"].name, "Hogger, enfin"); eq(byId["X:boss1"].no, 3)
    eq(byId["M:Player-1-BOB:common"], nil, "retiree")
    local list = ns.Views.Editions(ds)
    eq(#list, 1, "la correction n'est pas un numero")
    eq(#list[1].articles, 1)
    local a = list[1].articles[1]
    eq(a.id, original.id); eq(a.title, "Une (rectifiee)"); eq(a.body, "Deux"); eq(a.kind, "Breve"); eq(a.key, "a")
    eq(a.style, nil, "champ vide : efface")
    RenatusPress = nil
end)

test("renatus_admin : apercu de plus de dix cartes, dix par dix (cartes suivantes)", function()
    local ns, A = bootAdmin(OFFICER)
    local cards = {}
    for i = 1, 12 do cards[i] = { id = "Z:" .. i, no = i, s = "faits", r = "common", n = "Carte " .. i } end
    withPress({ { id = "cards:E9:1", kind = "CARD_SET", p = { set = "E9", cards = cards } } })
    local item = A.Press.Pending(function(i) return i.kind == "CARD_SET" end)[1]
    local r = A.Press.Preview(item)
    eq(#r.got, 10); eq(r.got[1].name, "Carte 1")
    eq(r.more:IsShown(), true, "bouton cartes suivantes")
    eq(r.ok.label:GetText(), "Fermer")
    r.more:GetScript("OnClick")(r.more)
    eq(#r.got, 2, "les deux dernieres"); eq(r.got[1].name, "Carte 11")
    eq(r.more:IsShown(), true, "puis retour aux premieres")
    r.more:GetScript("OnClick")(r.more)
    eq(r.got[1].name, "Carte 1")
    -- five cards or less: no button
    withPress({ { id = "cards:E9:2", kind = "CARD_SET", p = { set = "E9", cards = { cards[1] } } } })
    r = A.Press.Preview(A.Press.Pending(function(i) return i.id == "cards:E9:2" end)[1])
    eq(r.more:IsShown(), false)
    RenatusPress = nil
end)

test("remise a zero : seulement ce qui est coche, pour toute la guilde ; reglages gardes", function()
    local ns, A = bootAdmin(OFFICER)
    withPress({
        { id = "ia:E1:a", kind = "ARTICLE", refs = {}, p = { title = "Une", body = "Un", edition = "E1", order = 1, key = "a" } },
        { id = "ia:E1:maquette", kind = "EDITION", p = { edition = "E1", cells = { { pg = 1, r = 1, w = 12, b = { { t = "story", a = "@1" } } } } } },
        { id = "cards:E1:1", kind = "CARD_SET", p = cardSet("E1", 1) },
    })
    assert(A.Press.Publish(A.Press.Pending(function(i) return i.kind == "EDITION" end)[1]))
    ns.UI.Open("album")
    RenatusMainFrame.containers.album.booster:Click()
    local anecdote = ns.Store.AddManual("ANECDOTE", { title = "Reste" })
    local consent = ns.Consent and ns.Consent.SetConsent and ns.Consent.SetConsent(true)
    -- the tab: gazette, cards and boosters ticked by default, journal not
    A.Open("reset")
    local page = RenatusAdminFrame.pages.reset
    eq(page.checks.gazette:GetChecked(), true); eq(page.checks.journal:GetChecked(), false)
    page.go:Click()
    eq(page.go.label:GetText(), "Confirmer ?", "deux clics")
    eq(ns.Store.Dataset().boostersOpened, 1, "rien avant confirmation")
    page.go:Click()
    local ds = ns.Store.Dataset()
    eq(#ds.articles, 0, "plus de gazette")
    eq(ns.Album.Catalogue(ds).published, false, "plus de cartes publiees")
    eq(ds.boostersOpened, 0); eq(next(ds.collection), nil, "collection videe")
    eq(ds.boosters, 1, "le booster du jour revient")
    eq(#eventsOf(ns, "TOMBSTONE"), 4, "une pierre tombale par evenement partage (ouverture comprise)")
    assert(not ns.db.events[anecdote.id].del, "journal non coche : garde")
    assert(page.info:GetText():find("4 événement"), page.info:GetText())
    -- then the journal alone: settings stay
    eq(A.Reset({ journal = true }) >= 1, true)
    assert(ns.db.events[anecdote.id].del, "journal retire")
    for _, ev in ipairs(eventsOf(ns, "AI_CONSENT")) do assert(not ev.del, "consentement garde") end
    for _, ev in ipairs(eventsOf(ns, "TOMBSTONE")) do assert(not ev.del, "pierres tombales jamais retirees") end
    RenatusPress = nil
end)

print("Mise en page de la gazette (Newsprint)")

-- Texts currently drawn on the gazette canvas.
local function canvasText(c)
    local cv, out = c.front.canvas, {}
    for i = 1, cv.nfs do table.insert(out, tostring(cv.fs[i]:GetText())) end
    return table.concat(out, "\n")
end

test("mise en page : donnees du reseau bornees, blocs inconnus ignores", function()
    local ns = boot({ specIndex = 1 })
    local NP = ns.UI.Newsprint
    eq(NP.Sanitize(nil), nil); eq(NP.Sanitize({ cells = "x" }), nil); eq(NP.Sanitize({ cells = { { pg = 0, r = 1 } } }), nil)
    local cells = {}
    for pg = 9, 1, -1 do
        for r = 1, 6 do
            for _ = 1, 6 do
                table.insert(cells, { pg = pg, r = r, w = 40, h = 5, b = {
                    { t = "story", a = "@1", cols = "2", evil = function() end }, { t = 42 }, { t = "hologramme", text = string.rep("x", 5000) } } })
            end
        end
    end
    local l = NP.Sanitize({ titles = { string.rep("t", 200) }, cells = cells })
    eq(#l.pages, NP.LIMITS.pages)
    local pg = l.pages[1]
    eq(#pg.rows, NP.LIMITS.rows); eq(#pg.rows[1].cells, NP.LIMITS.cells)
    eq(pg.title, nil, "pages lues dans l'ordre des cases (ici 9, 8...), puis triees")
    eq(pg.rows[1].h, 1); eq(pg.rows[1].cells[1].w, 12)
    local blocks = pg.rows[1].cells[1].blocks
    eq(#blocks, 2, "bloc sans type ecarte"); eq(blocks[1].cols, 2); eq(blocks[1].evil, nil)
    eq(#blocks[2].text, NP.LIMITS.text, "type inconnu garde mais jamais dessine")
    eq(NP.BLOCKS[blocks[2].t], nil)
    -- titles, row order and heights
    local l2 = NP.Sanitize({ titles = { "", "Deux" }, cells = { { pg = 2, r = 2, w = 6, b = {} }, { pg = 2, r = 1, w = 6, h = 0.3, b = {} },
        { pg = 1, r = 1, w = 12, b = {} } } })
    eq(#l2.pages, 2); eq(l2.pages[1].title, nil); eq(l2.pages[2].title, "Deux"); eq(l2.pages[2].rows[1].h, 0.3)
    -- markup: subheadings coloured word by word, accents in capitals
    local m = NP.Markup("Intro\n## Le verdict été\nFin")
    assert(m:find("|c%x+LE|r |c%x+VERDICT|r |c%x+ÉTÉ|r"), m)
end)

test("mise en page : une EDITION passe par la synchro (profondeur, taille)", function()
    local ns = boot({ specIndex = 1 })
    local cells = {}
    for r = 1, 4 do for c = 1, 3 do
        table.insert(cells, { pg = 1, r = r, w = 4, h = 0.25, b = { { t = "story", a = "@1", cols = 2, head = "xl", drop = true },
            { t = "quote", a = "0123456789" }, { t = "portrait", a = "0123456789" } } })
    end end
    local ev = ns.Store.Add("EDITION", { edition = "2026-S47", template = "grande_une", titles = { "", "Suite" }, cells = cells },
        { vis = "G", prov = "GEN", noExp = true })
    local text = ns.Serialize.Encode({ o = "E", g = "x", e = ev })
    assert(text, "encodable")
    assert(#text < ns.Sync.MAX_EVENT_BYTES, #text)
    local back = ns.Serialize.Decode(text)
    eq(back.e.p.cells[12].b[3].t, "portrait")
    assert(ns.UI.Newsprint.Sanitize(back.e.p), "relu par les autres membres")
end)

test("mise en page de demo : pages, portrait, citation, avis, sommaire", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    ns.UI.Open("gazette")
    local c = RenatusMainFrame.containers.gazette
    local e = c.editions[1]
    assert(e.layout and e.layout.template == "grande_une", "mise en page de la semaine")
    eq(e.articles[1].key, "demo-tobias", "@1 = la plus votee")
    eq(#c.pages, 2)
    eq(c.pageNext:IsShown(), true); eq(c.pagePrev.gcDisabled, true)
    local p1 = canvasText(c)
    assert(p1:find("Tobias, onze fois regretté"), "une")
    assert(p1:find("LE PORTRAIT") and p1:find("Voleur"), "portrait : classe tiree du journal")
    assert(p1:find("Il avait l'air si vulnérable"), "citation de @3")
    eq(c.front.mast:IsShown(), true)
    c.front.storyHit:Click()
    eq(c.reader.title:GetText(), "Tobias, onze fois regretté")
    c.back:Click()
    c.pageNext:Click()
    eq(c.page, 2)
    eq(c.front.running:IsShown(), true); eq(c.front.mast:IsShown(), false)
    eq(c.front.runTitle:GetText(), "DIPLOMATIE ET FAITS DIVERS")
    local p2 = canvasText(c)
    assert(p2:find("RECHERCHÉ") and p2:find("Mortefeuille"), "avis de recherche")
    assert(p2:find("DANS CETTE ÉDITION") and p2:find("Le mouton de la discorde"), "sommaire : article non place")
    assert(c.front.footRight:GetText():find("Page 2 sur 2"))
    c:OpenEdition(2)
    eq(c.page, 1, "autre edition : retour en page 1")
    eq(c.editions[2].layout, nil, "edition sans mise en page : la une classique")
    eq(#c.pages, 1)
end)

test("mise en page : un article qu'aucun bloc ne montre part sur une page de suite", function()
    local ns = boot({ specIndex = 1 })
    local NP = ns.UI.Newsprint
    local e = { articles = { { title = "A" }, { title = "B" }, { title = "C" } },
        layout = NP.Sanitize({ cells = { { pg = 1, r = 1, w = 12, b = { { t = "story", a = "@2" } } } } }) }
    local pages, placed = NP.Pages(e)
    eq(#pages, 2); eq(pages[2].title, "Suite de l'édition")
    eq(placed[e.articles[2]], true)
    eq(pages[2].rows[1].cells[1].blocks[1].a, "@1"); eq(pages[2].rows[1].cells[2].blocks[1].a, "@3")
    eq(NP.Resolve(e, "@9"), nil)
end)

local function editionItems()
    return {
        { id = "ia:E1:a", kind = "ARTICLE", refs = {}, p = { title = "Seconde", body = "Deux", edition = "E1", order = 2, key = "a" } },
        { id = "ia:E1:b", kind = "ARTICLE", refs = {}, p = { title = "Premiere", body = "Un", edition = "E1", order = 1, key = "b",
            quote = "Un", portrait = "Testeur" } },
        { id = "ia:E1:maquette", kind = "EDITION", p = { edition = "E1", template = "test", cells = {
            { pg = 1, r = 1, w = 8, b = { { t = "story", a = "@1" } } },
            { pg = 1, r = 1, w = 4, b = { { t = "portrait", a = "@1" }, { t = "quote", a = "b" }, { t = "teaser", a = "a" } } } } } },
    }
end

test("edition : le portrait d'un prenom que deux membres partagent ne montre aucun des deux", function()
    local ns, A = bootAdmin({ specIndex = 1, rank = 0, roster = { { name = "Testeur", rank = 0 },
        { name = "Renaa", full = "Renaa Fitzherak", class = "DRUID", level = 60, guid = "Player-1-MAIN" },
        { name = "Renaa", full = "Renaa Gold", class = "ROGUE", level = 6, guid = "Player-1-ALT" } } })
    ns.Store.Roster()
    for _, case in ipairs({ { "Renaa", nil }, { "Renaa Fitzherak", "Druide" } }) do
        local items = editionItems()
        items[2].p.portrait = case[1]
        withPress(items)
        A.Press.Preview(A.Press.Pending(function(i) return i.kind == "EDITION" end)[1])
        local c = RenatusMainFrame.containers.gazette
        local text = canvasText(c)
        assert(not text:find("Voleur"), case[1] .. " : jamais le voleur de niveau 6")
        if case[2] then
            assert(text:find("Renaa Fitzherak") and text:find("Druide de niveau 60"), text)
        else
            assert(not text:find("Druide") and not text:find("Renaa Gold"), text)
        end
        c.endPreview:Click()
    end
end)

test("edition : publier la mise en page publie ses articles ; ordre editorial ; apercu", function()
    local ns, A = bootAdmin(OFFICER)
    withPress(editionItems())
    local Press = A.Press
    local ed = Press.Pending(function(i) return i.kind == "EDITION" end)[1]
    assert(Press.Label(ed):find("2 article"), Press.Label(ed))
    -- preview: nothing published
    Press.Preview(ed)
    local c = RenatusMainFrame.containers.gazette
    eq(#eventsOf(ns, "ARTICLE"), 0)
    eq(c.front.topRight:GetText(), "APERÇU, NON PUBLIÉ")
    eq(c.current.title, "Premiere", "@1 = premier dans l'ordre editorial")
    eq(c.endPreview:IsShown(), true); eq(c.archives:IsShown(), false)
    assert(canvasText(c):find("LE PORTRAIT"), "portrait dans l'apercu")
    c.endPreview:Click()
    eq(c.preview, nil)
    -- publication
    local ev = Press.Publish(ed)
    eq(ev.k, "EDITION"); eq(ev.prov, "GEN")
    eq(#eventsOf(ns, "ARTICLE"), 2, "articles publies avec la mise en page")
    eq(#Press.Pending(), 0)
    c:Refresh()
    local e = c.editions[1]
    eq(e.layout.template, "test")
    eq(e.articles[1].title, "Premiere")
    local text = canvasText(c)
    assert(text:find("Seconde") and text:find("« Un »"), "teaser et citation")
    RenatusPress = nil
end)

test("courrier des lecteurs : bouton mis en avant tant qu'une lettre d'un autre n'est pas lue", function()
    local ns = boot({ specIndex = 1, rank = 0, roster = { { name = "Testeur", rank = 0 }, { name = "Bob", rank = 4 } } })
    ns.Store.Add("ARTICLE", { title = "Une", body = "x", edition = "E1", order = 1 }, { vis = "G", prov = "GEN", noExp = true })
    -- my own letter is never "new"
    ns.Store.Add("LETTER", { title = "De moi", desc = "x", edition = "E1" }, { vis = "G", prov = "MAN" })
    ns.UI.Open("gazette")
    local c = RenatusMainFrame.containers.gazette
    local btn = c.paper.letter
    eq(btn.halo:IsShown(), false); eq(btn.unread:IsShown(), false)
    local function bobLetter(i)
        ns.Store.Insert({ v = 1, id = "Player-1-BOB:" .. i, a = "Player-1-BOB", n = "Bob", s = i, t = time(), k = "LETTER",
            g = ns.Context.GuildKey(), vis = "G", prov = "MAN", p = { title = "Bob " .. i, desc = "y", edition = "E1" } })
        c:Refresh()
    end
    bobLetter(1)
    eq(btn.halo:IsShown(), true); eq(btn.unread.label:GetText(), "1")
    btn:Click() -- the mail page: read
    eq(c.mail, true); eq(btn.halo:IsShown(), false)
    c.back:Click()
    eq(btn.halo:IsShown(), false); eq(btn.unread:IsShown(), false)
    -- a letter arriving later by sync, even dated earlier, is new again
    bobLetter(2)
    eq(btn.unread.label:GetText(), "1")
end)

test("edition : la mise en page d'un non-officier est ignoree", function()
    local ns = boot({ specIndex = 1, rank = 0, roster = { { name = "Testeur", rank = 0 }, { name = "Bob", rank = 4 } } })
    ns.Store.Add("ARTICLE", { title = "Vraie une", body = "x", edition = "E9" }, { vis = "G", prov = "GEN", noExp = true })
    local t = GetServerTime and GetServerTime() or time()
    ns.Store.Insert({ v = 1, id = "Player-1-BOB:1", a = "Player-1-BOB", n = "Bob", s = 1, t = t, k = "EDITION",
        g = ns.Context.GuildKey(), vis = "G", prov = "GEN", p = { edition = "E9", cells = { { pg = 1, r = 1, w = 12, b = {
            { t = "notice", title = "Pirate" } } } } } })
    ns.UI.Open("gazette")
    local c = RenatusMainFrame.containers.gazette
    eq(#ns.Store.Dataset().layouts, 1)
    eq(c.editions[1].layout, nil)
    assert(not canvasText(c):find("Pirate"))
end)

test("numeros : deux parutions la meme semaine = deux numeros ; evenements cites marques dans le journal", function()
    local ns = boot({ specIndex = 1, rank = 0, roster = { { name = "Testeur", rank = 0 } } })
    local opts = { vis = "G", prov = "MAN" }
    local old = ns.Store.Add("ANECDOTE", { title = "Bob tombe dans le lac" }, opts)
    local fresh = ns.Store.Add("ANECDOTE", { title = "Bob ressort du lac" }, opts)
    local pub = { vis = "G", prov = "GEN", noExp = true }
    -- an article from before issues: grouped by week
    ns.Store.Add("ARTICLE", { title = "Ancien", body = "x" }, pub)
    ns.Store.Add("ARTICLE", { title = "Lac 1", body = "x", edition = "E1", order = 1 }, { vis = "G", prov = "GEN", noExp = true, refs = { old.id } })
    ns.Store.Add("EDITION", { edition = "E1", till = old.t + 1, cells = { { pg = 1, r = 1, w = 12, b = { { t = "story", a = "@1" } } } } }, pub)
    ns.Store.Add("ARTICLE", { title = "Lac 2", body = "y", edition = "E2", order = 1 }, { vis = "G", prov = "GEN", noExp = true, refs = { fresh.id } })
    ns.Store.Add("ARTICLE", { title = "Lac 2 bis", body = "z", edition = "E2", order = 2 }, pub)
    local list, cited = ns.Views.Editions(ns.Store.Dataset())
    eq(#list, 3, "E1, E2 et l'ancien article")
    local byKey = {}
    for _, e in ipairs(list) do byKey[e.key] = e end
    eq(#byKey.E2.articles, 2); eq(byKey.E2.articles[1].title, "Lac 2")
    eq(byKey.E1.layout ~= nil, true, "mise en page rattachee a son numero")
    eq(byKey.E2.layout, nil)
    eq(cited[old.id], byKey.E1); eq(cited[fresh.id], byKey.E2)
    assert(byKey.E1.label:find("^Paru le "), byKey.E1.label)
    assert(byKey.E1.period:find("^Faits du "), byKey.E1.period)
    local night = time({ year = 2026, month = 12, day = 5, hour = 2, min = 50 })
    eq(ns.Views.PeriodLabel(night, time({ year = 2026, month = 12, day = 13, hour = 0, min = 0 })),
        "Faits du 5 au 12 décembre", "ecrit apres minuit : jusqu'a la veille")
    eq(ns.Views.PeriodLabel(time({ year = 2026, month = 11, day = 28, hour = 21 }), time({ year = 2026, month = 12, day = 3, hour = 22 })),
        "Faits du 28 novembre au 3 décembre")
    eq(ns.Views.PeriodLabel(time({ year = 2026, month = 12, day = 3, hour = 1 }), time({ year = 2026, month = 12, day = 3, hour = 4 })),
        "Faits du 3 décembre", "jamais avant le debut")
    ns.UI.Open("journal")
    local marked = 0
    for _, row in ipairs(RenatusMainFrame.containers.journal.list.rows) do
        if row:IsShown() and row.item and (row.line2:GetText() or ""):find("Paru dans le n° " .. byKey.E1.number) then marked = marked + 1 end
    end
    eq(marked, 1, "l'evenement cite porte la mention")
end)

test("hors-serie qui compte comme paru : le numero regulier suivant repart de lui", function()
    local now = time()
    for _, told in ipairs({ true, false }) do
        local ns = boot({ specIndex = 1, rank = 3, roster = { { name = "Testeur", rank = 3 }, { name = "Bob", rank = 1 } } })
        local cells = { { pg = 1, r = 1, w = 12, b = { { t = "story", a = "@1" } } } }
        local seq = 0
        local function issue(key, t, extra)
            local p = { edition = key, till = t, cells = cells }
            for k, v in pairs(extra or {}) do p[k] = v end
            foreign(ns, "Player-1-BOB", "Bob", seq + 1, "ARTICLE", { title = key, body = "x", edition = key, order = 1 }, t)
            foreign(ns, "Player-1-BOB", "Bob", seq + 2, "EDITION", p, t)
            seq = seq + 2
        end
        issue("E1", now - 900)
        issue("hs:noel", now - 500, { special = "Spécial Noël", since = now - 900, told = told or nil })
        issue("E2", now - 100)
        local list = ns.Views.Editions(ns.Store.Dataset())
        eq(list[1].key, "E2"); eq(list[1].number, 2)
        eq(list[1].since, told and now - 500 or now - 900)
        eq(list[2].since, now - 900)
    end
end)

test("hors-serie : numerote a part, la gazette s'ouvre sur le dernier paru, bouton et notification jusqu'a lecture", function()
    local ns = boot({ specIndex = 1, rank = 3, roster = { { name = "Testeur", rank = 3 }, { name = "Bob", rank = 1 } } })
    local now = time()
    local cells = { { pg = 1, r = 1, w = 12, b = { { t = "story", a = "@1" } } } }
    foreign(ns, "Player-1-BOB", "Bob", 1, "ARTICLE", { title = "Quotidienne", body = "x", edition = "E1", order = 1 }, now - 200)
    foreign(ns, "Player-1-BOB", "Bob", 2, "EDITION", { edition = "E1", till = now - 200, cells = cells }, now - 200)
    foreign(ns, "Player-1-BOB", "Bob", 3, "ARTICLE", { title = "Le Voile d'hiver", body = "y", edition = "hs:noel", order = 1 }, now - 50)
    foreign(ns, "Player-1-BOB", "Bob", 4, "EDITION", { edition = "hs:noel", till = now - 50, since = now - 1000,
        special = "Spécial Noël", cells = cells }, now - 50)
    local list = ns.Views.Editions(ns.Store.Dataset())
    eq(#list, 2)
    eq(list[1].special, "Spécial Noël"); eq(list[1].number, 1); eq(list[1].since, now - 1000)
    eq(list[2].special, nil); eq(list[2].number, 1, "numerotation a part")
    eq(ns.Views.EditionName(list[1]), "hors-série n° 1 « Spécial Noël »")
    local N = ns.UI.Notifier
    eq(#N.Notices().specials, 1)
    ns.UI.Open("gazette")
    local c = RenatusMainFrame.containers.gazette
    eq(c.front.topRight:GetText(), "HORS-SÉRIE N° 1", "le plus recent, hors-serie compris")
    local btn = c.paper.special
    eq(btn:IsShown(), false, "deja a l'ecran")
    -- a newer regular issue comes first; the unread special issue keeps its glowing shortcut
    ns.char.ui.specialsRead = nil
    foreign(ns, "Player-1-BOB", "Bob", 5, "ARTICLE", { title = "Lendemain", body = "z", edition = "E2", order = 1 }, now - 10)
    foreign(ns, "Player-1-BOB", "Bob", 6, "EDITION", { edition = "E2", till = now - 10, cells = cells }, now - 10)
    c:Refresh()
    eq(c.front.topRight:GetText(), "ÉDITION N° 2")
    -- the whole bar fits: left group, gaps and right group
    assert(c.archives:GetWidth() + 12 + c.pagePrev:GetWidth() + 4 + c.pageNext:GetWidth() + 6 + btn:GetWidth()
        + 6 + c.paper.sources:GetWidth() + 6 + c.paper.letter:GetWidth() <= ns.UI.CONTENT_W, "la barre deborde")
    eq(btn:IsShown(), true); eq(btn.halo:IsShown(), true); eq(btn.unread.label:GetText(), "!")
    btn:Click()
    eq(c.front.topRight:GetText(), "HORS-SÉRIE N° 1")
    assert(c.front.info:GetText():find("« Spécial Noël »"), c.front.info:GetText())
    eq(#N.Notices().specials, 0, "lu")
    eq(btn:IsShown(), false, "pas de raccourci vers le numero affiche")
    -- back on the regular issue: the shortcut stays (out this week), without glowing
    c:OpenEdition(1)
    eq(btn:IsShown(), true); eq(btn.halo:IsShown(), false)
    -- archives: special issues first
    c:OpenArchive()
    eq(c.archive.list.rows[1].number:GetText(), "HS n° 1")
    eq(c.archive.list.rows[2].number:GetText(), "N° 2")
end)

print("Notifications (icone de la gazette)")

test("icone de la gazette : nouvel article, boosters, pastilles du menu", function()
    local ns = boot({ specIndex = 1 })
    local w = RenatusGazetteWidget
    assert(w and w:IsShown(), "icone affichee")
    eq(w.gazette:IsShown(), false, "rien de neuf dans la gazette")
    eq(w.boosters.label:GetText(), "1", "booster du jour joue")
    -- An article published by someone else arrives (sync).
    local t = GetServerTime()
    ns.Store.Insert({ v = 1, id = "Player-1-BOB:1", a = "Player-1-BOB", n = "Bob", s = 1, t = t, k = "ARTICLE",
        g = ns.Context.GuildKey(), vis = "G", prov = "GEN", p = { title = "Scoop", body = "x" } })
    Stub.advance(3)
    eq(w.gazette:IsShown(), true, "pastille gazette")
    eq(w.gazette.label:GetText(), "!")
    eq(ns.UI.Notifier.Notices().gazette, 1)
    -- Right click: album; its menu entry shows the boosters, the gazette's the news.
    w.scripts.OnClick(w, "RightButton")
    eq(ns.UI.current, "album")
    local nav = RenatusMainFrame.navButtons
    eq(nav.album.badge.label:GetText(), "1")
    eq(nav.gazette.badge:IsShown(), true, "gazette signalee dans le menu")
    -- Left click: gazette, read.
    w.scripts.OnClick(w, "LeftButton")
    eq(ns.UI.current, "gazette")
    eq(ns.UI.Notifier.Notices().gazette, 0, "lu")
    eq(w.gazette:IsShown(), false)
    eq(nav.gazette.badge:IsShown(), false)
    w.scripts.OnClick(w, "LeftButton")
    eq(RenatusMainFrame:IsShown(), false, "second clic : ferme")
    -- Opening the booster clears the album pip.
    ns.UI.Open("album")
    RenatusMainFrame.containers.album.booster.scripts.OnClick(RenatusMainFrame.containers.album.booster, "LeftButton")
    eq(nav.album.badge:IsShown(), false, "plus de booster")
    eq(w.boosters:IsShown(), false)
    -- Option
    ns.char.ui.showWidget = false
    ns.UI.Notifier:Update()
    eq(w:IsShown(), false, "masquable")
end)

-- Counts the dataset rebuilds (the cost behind the freezes of 21/12/2026).
local function countBuilds(ns)
    local n, real = { 0 }, ns.Store.Dataset
    ns.Store.Dataset = function(...) n[1] = n[1] + 1; return real(...) end
    return n
end

local function fromBob(ns, s, kind, p)
    local ev = { v = 1, id = "Player-1-BOB:" .. s, a = "Player-1-BOB", n = "Bob", s = s, t = GetServerTime(), k = kind,
        g = ns.Context.GuildKey(), vis = "G", prov = "OBS", p = p or {} }
    ns.Store.Insert(ev)
    return ev
end

test("pastilles : l'evenement d'un autre membre ne recalcule que s'il change une pastille", function()
    local ns = boot({ specIndex = 1 })
    Stub.advance(5)
    local builds = countBuilds(ns)
    -- a sync: deaths and quests of another member, one every 2 s
    for s = 1, 10 do fromBob(ns, s, s % 2 == 0 and "DEATH" or "QUEST_DONE", { zone = "x" }); Stub.advance(2) end
    Stub.advance(10)
    eq(builds[1], 0, "aucun recalcul pour les faits des autres")
    -- an article: the gazette pip, quickly
    fromBob(ns, 11, "ARTICLE", { title = "Scoop", body = "x" })
    Stub.advance(3)
    eq(RenatusGazetteWidget.gazette:IsShown(), true, "pastille gazette")
    eq(builds[1], 1, "un seul recalcul")
end)

test("pastilles : ses propres evenements attendent 30 s et la fin du combat", function()
    local ns, S = boot({ specIndex = 1 })
    Stub.advance(5)
    local builds = countBuilds(ns)
    ns.Store.Add("ANECDOTE", { title = "x" }, { vis = "G", prov = "MAN" })
    Stub.advance(10)
    ns.Store.Add("ANECDOTE", { title = "y" }, { vis = "G", prov = "MAN" })
    Stub.advance(10)
    eq(builds[1], 0, "pas avant 30 s")
    S.inCombat = true
    Stub.advance(15)
    eq(builds[1], 0, "pas en combat")
    S.inCombat = false
    Stub.advance(6)
    eq(builds[1], 1, "apres le combat, une fois")
    Stub.advance(60)
    eq(builds[1], 1, "rien de plus")
end)

test("pastilles : un fait sans effet sur elles les recalcule au plus tard 5 min apres", function()
    local ns = boot({ specIndex = 1 })
    local builds = countBuilds(ns)
    fromBob(ns, 1, "DEATH", { zone = "x" })
    Stub.advance(ns.UI.Notifier.FALLBACK + 1)
    eq(builds[1], 1, "rattrapage")
    Stub.advance(ns.UI.Notifier.FALLBACK + 1)
    eq(builds[1], 1, "rien de nouveau : rien")
end)

test("fenetre ouverte : rafraichie au plus toutes les 5 s pendant une synchro", function()
    local ns = boot({ specIndex = 1 })
    ns.UI.Open("journal")
    local builds = countBuilds(ns)
    fromBob(ns, 1, "DEATH", { zone = "x" })
    Stub.advance(2)
    fromBob(ns, 2, "DEATH", { zone = "x" })
    Stub.advance(2)
    eq(builds[1], 0, "pas encore")
    Stub.advance(2)
    assert(builds[1] >= 1, "rafraichie")
end)

test("fenetre ouverte : pas de rafraichissement en combat, rattrape a la fin", function()
    local ns, S = boot({ specIndex = 1 })
    ns.UI.Open("journal")
    local builds = countBuilds(ns)
    S.inCombat = true
    fromBob(ns, 1, "DEATH", { zone = "x" })
    Stub.advance(20)
    eq(builds[1], 0, "en combat")
    S.inCombat = false
    Stub.advance(6)
    assert(builds[1] >= 1, "apres le combat")
end)

test("journal trie et vecteur tenus a jour : identiques a un recalcul complet", function()
    local ns = boot({ specIndex = 1 })
    local function lists()
        local l = ns.Store.Ordered()
        local function ids(list)
            local out = {}
            for i, ev in ipairs(list) do out[i] = ev.id end
            return out
        end
        local shells = ids(l.shells)
        table.sort(shells)
        return table.concat({ table.concat(ids(l.events), " "), table.concat(ids(l.picked), " "),
            table.concat(ids(l.mine), " "), table.concat(ids(l.hunt), " "), table.concat(shells, " ") }, "|")
    end
    local function vector()
        local out = {}
        for a, i in pairs(ns.Sync.Vector()) do out[#out + 1] = a .. ":" .. i.max .. "/" .. i.top end
        table.sort(out)
        return table.concat(out, " ")
    end
    local function check(what)
        local l, v = lists(), vector()
        ns.Store.Forget(); ns.Sync.Invalidate()
        eq(l, lists(), "listes : " .. what)
        eq(v, vector(), "vecteur : " .. what)
    end
    check("depart")
    local t, kinds = GetServerTime(), { "DEATH", "ARTICLE", "BOOSTER_OPEN", "QUEST_DONE" }
    -- out of order, with gaps, some at the same second
    for i, s in ipairs({ 3, 1, 9, 2, 7, 4, 12, 5, 6, 10 }) do
        for _, a in ipairs({ "Player-1-BOB", "Player-1-EVE" }) do
            ns.Store.Insert({ v = 1, id = a .. ":" .. s, a = a, n = "Bob", s = s, t = t - (s * 7) % 5 * 60, k = kinds[i % 4 + 1],
                g = ns.Context.GuildKey(), vis = "G", prov = "OBS", p = { cards = {} } })
            vector(); lists()
        end
    end
    eq(ns.Sync.Vector()["Player-1-BOB"].max, 7)
    eq(ns.Sync.Vector()["Player-1-BOB"].top, 12)
    check("evenements recus en desordre")
    ns.Store.Insert({ v = 1, id = "Player-1-BOB:8", a = "Player-1-BOB", n = "Bob", s = 8, t = t, k = "TOMBSTONE",
        g = ns.Context.GuildKey(), vis = "G", refs = { "Player-1-BOB:9" }, p = {} })
    eq(#ns.Store.Ordered().shells, 1)
    eq(ns.Sync.Vector()["Player-1-BOB"].max, 10, "le trou comble, la suite compte")
    check("suppression")
    local own = ns.Store.Add("ANECDOTE", { title = "x" }, { vis = "G", prov = "MAN" })
    vector(); lists()
    check("evenement a soi")
    local private = ns.Store.MakePrivate(own.id)
    check("rendu prive")
    ns.Store.Share(private.id)
    check("partage")
end)

test("un evenement recu ne fait pas reparcourir le journal", function()
    local ns = boot({ specIndex = 1 })
    ns.Sync.Vector(); ns.Store.Dataset()
    ns.Perf.Reset()
    local clockMs = 0
    debugprofilestop = function() clockMs = clockMs + 1; return clockMs end
    for s = 1, 5 do fromBob(ns, s, "DEATH", { zone = "x" }) end
    ns.Sync.Vector()
    debugprofilestop = nil
    for _, s in ipairs(ns.Perf.Top()) do assert(s.name ~= "vecteur", "vecteur recompte") end
end)

test("/renatus perf : les traitements les plus longs, puis remise a zero", function()
    local ns, S = boot({ specIndex = 1 })
    local ms = 0
    debugprofilestop = function() return ms end
    eq(select("#", ns.Perf.Run("essai", function(a) ms = ms + 25; return a, nil end, 1)), 2, "valeurs rendues")
    C_AddOnProfiler = { IsEnabled = function() return true end, GetAddOnMetric = function(_, m) return m end }
    Enum = { AddOnProfilerMetric = { PeakTime = 340, CountTimeOver50Ms = 254 } }
    SlashCmdList.RENATUS("perf")
    C_AddOnProfiler, Enum = nil, nil
    local text = table.concat(S.printed, "\n")
    assert(text:find("essai : max 25.0 ms", 1, true), text)
    assert(text:find("pic 340 ms", 1, true) and text:find("50 ms : 254", 1, true), text)
    SlashCmdList.RENATUS("perf zero")
    eq(#ns.Perf.Top(), 0)
    SlashCmdList.RENATUS("perf")
    debugprofilestop = nil
end)

test("donnees : un seul calcul par image, refait des qu'un evenement change", function()
    local ns = boot({ specIndex = 1 })
    local a = ns.Store.Dataset()
    local held = #a.events   -- the list itself is kept and completed in place
    eq(ns.Store.Dataset(), a, "meme image : reutilisees")
    ns.Store.Add("ANECDOTE", { title = "x" }, { vis = "G", prov = "MAN" })
    local b = ns.Store.Dataset()
    assert(b ~= a, "nouvel evenement : recalculees")
    eq(#b.events, held + 1)
    Stub.advance(0.1)
    assert(ns.Store.Dataset() ~= b, "image suivante : recalculees")
    local c = ns.Store.Dataset()
    ns.Store.InvalidateDataset()
    assert(ns.Store.Dataset() ~= c, "invalidation explicite")
    -- opening a tab: the header, the tab and the pips share one real build
    local real, revise = 0, ns.Views.Revise   -- called once per build
    ns.Views.Revise = function(...) real = real + 1; return revise(...) end
    Stub.advance(0.1)
    ns.UI.Open("album")
    eq(real, 1, "un seul calcul a l'ouverture")
end)

test("royaume vide renvoye par le jeu : cle de guilde inchangee, anciennes cles sans royaume acceptees", function()
    local ns, S = boot(OFFICER)
    eq(ns.Context.GuildKey(), "Les Testeurs-Forever")
    S.realm = ""
    eq(ns.Context.GuildKey(), "Les Testeurs-Forever", "dernier royaume connu")
    local C = ns.Context
    eq(C.SameGuild("Les Testeurs-", "Les Testeurs-Forever"), true)
    eq(C.SameGuild("Les Testeurs-Forever", "Les Testeurs-Autre"), false)
    eq(C.SameGuild("Autres-Forever", "Les Testeurs-"), false)
    -- an event written with the empty realm is still from this guild
    local t = GetServerTime()
    local ev = { v = 1, id = "Player-1-BOB:1", a = "Player-1-BOB", n = "Bob", s = 1, t = t, k = "ANECDOTE",
        g = "Les Testeurs-", vis = "G", prov = "MAN", p = { title = "x" } }
    assert(ns.Sync.Validate(ev, ns.Context.GuildKey()), "synchro : meme guilde")
    ns.Store.Insert(ev)
    eq(#ns.Views.Filter(ns.Store.Dataset().events, { guild = ns.Context.GuildKey(), kind = "ANECDOTE" }), 1, "onglet Guilde")
    -- guild settings published under the key without realm still apply
    ns.Store.Insert({ v = 1, id = "Player-1-ABC:99", a = "Player-1-ABC", n = "Testeur", s = 99, t = t, k = "GUILD_CONFIG",
        g = "Les Testeurs-", vis = "G", prov = "MAN", p = { rival = "Les Crocs" } })
    ns.GuildConfig.Invalidate()
    eq(ns.GuildConfig.Rival(), "Les Crocs")
    -- a fresh install whose game answers "" from the start: no realm to fall back on
    local ns2 = boot({ realm = "" })
    eq(ns2.Context.GuildKey(), "Les Testeurs-")
end)

test("courrier des lecteurs : la lettre parait dans le numero lu, page de courrier, encadre", function()
    local ns = boot({ specIndex = 1, rank = 0, roster = { { name = "Testeur", rank = 0 } } })
    local pub = { vis = "G", prov = "GEN", noExp = true }
    ns.Store.Add("ARTICLE", { title = "Premier", body = "x", edition = "E1", order = 1 }, pub)
    ns.Store.Add("EDITION", { edition = "E1", cells = { { pg = 1, r = 1, w = 8, b = { { t = "story", a = "@1" } } },
        { pg = 1, r = 1, w = 4, b = { { t = "letters" } } } } }, pub)
    -- an old letter without issue goes with the issue published before it
    ns.Store.Add("LETTER", { title = "Ancienne", desc = "sans numero" }, { vis = "G", prov = "MAN" })
    ns.UI.Open("gazette")
    local c = RenatusMainFrame.containers.gazette
    eq(#c.editions[1].letters, 1)
    eq(c.paper.letter.label:GetText(), "Courrier des lecteurs (1)")
    assert(canvasText(c):find("1 lettre%. La dernière, de Testeur"), "encadre : nombre et extrait")
    -- the mail page, then writing from it
    c.paper.letter:Click()
    eq(c.mail, true)
    assert(c.reader:IsShown() and c.reader.kind:GetText() == "COURRIER DES LECTEURS")
    assert(c.reader.body.fontString:GetText():find("sans numero"), "lettre affichee")
    assert(c.reader.body.fontString:GetText():find("— Testeur, le "), "signee et datee")
    eq(c.paper.letter.label:GetText(), "Écrire à la rédaction")
    c.paper.letter:Click() -- opens the letter dialog
    local dialog = ns.UI.Dialogs.Letter(c.editions[1].key)
    dialog.inputs.title.input:SetText("Démenti")
    dialog.inputs.desc.input:SetText("Je n'étais pas au lac.")
    dialog.save:Click()
    local ev
    for _, e in ipairs(eventsOf(ns, "LETTER")) do if e.p.title == "Démenti" then ev = e end end
    eq(ev.vis, "G", "toujours partagee"); eq(ev.p.edition, "E1")
    eq(#c.editions[1].letters, 2)
    assert(c.reader.body.fontString:GetText():find("pas au lac"), "nouvelle lettre dans le meme numero")
    c.back:Click()
    eq(c.mail, false); eq(c.front:IsShown(), true)
end)

print("Album : echanges de cartes")

local BOB, CAROL = "Player-1-BOB", "Player-1-CAROL"

-- An event of another member, at `dt` seconds from now (server time), with refs.
local function other(ns, author, name, s, kind, p, dt, refs, rx)
    local ev = { v = 1, id = author .. ":" .. s, a = author, n = name, s = s, k = kind, vis = "G", prov = "OBS",
        t = GetServerTime() + (dt or 0), g = ns.Context.GuildKey(), p = p, refs = refs, rx = rx }
    assert(ns.Store.Insert(ev))
    return ev
end

-- Two base set cards, and the player and Bob owning one each.
local function tradeSetup()
    local ns, S = boot({ specIndex = 1 })
    local mine, his = ns.Cards.LIST[1].id, ns.Cards.LIST[2].id
    ns.Store.Add("BOOSTER_OPEN", { n = 1, cards = { mine } }, { keep = true, noExp = true, loc = {} })
    other(ns, BOB, "Bob", 1, "BOOSTER_OPEN", { n = 1, cards = { his } }, -100)
    Stub.advance(10)
    return ns, S, mine, his
end

test("echanges : offre acceptee, les cartes changent de main chez tout le monde", function()
    local ns, S, mine, his = tradeSetup()
    local ds = ns.Store.Dataset()
    eq(ns.Trade.CollectionOf(ds, BOB)[his], 1, "collection de Bob visible")
    local offer = assert(ns.Trade.Offer(ds, BOB, "Bob", { mine }, { his }))
    eq(offer.vis, "G", "offre partagee")
    eq(offer.p.to, BOB)
    ds = ns.Store.Dataset()
    eq(#ns.Trade.Outgoing(ds), 1)
    eq(ds.collection[mine], 1, "la carte reste a moi tant que rien n'est accepte")
    eq(ns.Trade.Tradable(ds)[mine], nil, "mais elle est reservee")
    local again, why = ns.Trade.Offer(ds, BOB, "Bob", { mine }, {})
    eq(again, nil); assert(why:find("déjà proposées"), why)
    -- Bob accepts
    Stub.advance(10)
    other(ns, BOB, "Bob", 2, "TRADE_REPLY", { ok = true }, 0, { offer.id }, { by = "Bob" })
    ds = ns.Store.Dataset()
    eq(ds.trades.offers[offer.id].status, "accepted")
    eq(ds.collection[mine], nil); eq(ds.collection[his], 1)
    eq(ns.Trade.CollectionOf(ds, BOB)[mine], 1); eq(ns.Trade.CollectionOf(ds, BOB)[his], nil)
    eq(ds.trades.received[ds.me][his].from, BOB, "provenance gardee")
    assert(table.concat(S.printed, "\n"):find("Bob a accepté ton offre"), "annonce dans le chat")
    eq(#ns.Trade.History(ds), 1)
end)

test("echanges : la meme carte promise a deux membres, seule la premiere acceptation passe", function()
    local ns, S, mine, his = tradeSetup()
    local o1 = other(ns, BOB, "Bob", 2, "TRADE_OFFER", { to = ns.Store.Dataset().me, toName = "Testeur", give = { his }, want = {} }, 0,
        nil, { by = "Bob" })
    assert(table.concat(S.printed, "\n"):find("Bob t'offre des cartes"), "annonce du cadeau")
    local o2 = other(ns, BOB, "Bob", 3, "TRADE_OFFER", { to = CAROL, toName = "Carol", give = { his }, want = {} }, 1)
    local ds = ns.Store.Dataset()
    eq(#ns.Trade.Incoming(ds), 1)
    eq(ns.UI.Notifier.Notices(ds).trades, 1, "offre a repondre")
    -- Carol accepts first
    other(ns, CAROL, "Carol", 1, "TRADE_REPLY", { ok = true }, 5, { o2.id })
    ds = ns.Store.Dataset()
    eq(ds.trades.offers[o2.id].status, "accepted")
    local ok, why = ns.Trade.CanAccept(ds, ds.trades.offers[o1.id])
    eq(ok, false); assert(why:find("plus toutes les cartes"), why)
    eq(ns.Trade.Reply(ds, o1.id, true), nil, "refuse avant meme d'envoyer")
    -- a client that accepted anyway (late sync): the trade fails the same way everywhere
    Stub.advance(10)
    ns.Store.Add("TRADE_REPLY", { ok = true }, { vis = "G", keep = true, noExp = true, loc = {}, refs = { o1.id } })
    ds = ns.Store.Dataset()
    eq(ds.trades.offers[o1.id].status, "failed")
    eq(ds.collection[his], nil)
    eq(ns.Trade.CollectionOf(ds, CAROL)[his], 1)
end)

test("echanges : refus, retrait, expiration, cartes d'un booster prive", function()
    local ns, S, mine, his = tradeSetup()
    local ds = ns.Store.Dataset()
    -- declined
    local a = assert(ns.Trade.Offer(ds, BOB, "Bob", { mine }, { his }))
    other(ns, BOB, "Bob", 2, "TRADE_REPLY", { ok = false }, 5, { a.id })
    ds = ns.Store.Dataset()
    eq(ds.trades.offers[a.id].status, "declined")
    eq(ns.Trade.Tradable(ds)[mine], 1, "la carte est a nouveau libre")
    -- withdrawn: a late acceptance changes nothing
    Stub.advance(10)
    local b = assert(ns.Trade.Offer(ds, BOB, "Bob", { mine }, {}))
    Stub.advance(10)
    assert(ns.Trade.Cancel(ns.Store.Dataset(), b.id))
    other(ns, BOB, "Bob", 3, "TRADE_REPLY", { ok = true }, 5, { b.id })
    ds = ns.Store.Dataset()
    eq(ds.trades.offers[b.id].status, "cancelled")
    eq(ds.collection[mine], 1)
    -- expired: after a week without answer
    Stub.advance(10)
    local c = assert(ns.Trade.Offer(ds, BOB, "Bob", { mine }, {}))
    Stub.advance(ns.Trade.TTL + 10)
    other(ns, BOB, "Bob", 4, "TRADE_REPLY", { ok = true }, 0, { c.id })
    ds = ns.Store.Dataset()
    eq(ds.trades.offers[c.id].status, "expired")
    eq(ds.collection[mine], 1)
    -- a booster opened while the album was private: in my album, not tradable
    ns.char.privacy.album = "P"
    local private = ns.Cards.LIST[3].id
    ns.Store.Add("BOOSTER_OPEN", { n = 2, cards = { private } }, { keep = true, noExp = true, loc = {} })
    ds = ns.Store.Dataset()
    assert(ns.Trade.Unavailable(ds):find("partage ton album"), "echanges fermes avec un album prive")
    ns.char.privacy.album = "G"
    ds = ns.Store.Dataset()
    eq(ds.collection[private], 1)
    eq(ns.Trade.Tradable(ds)[private], nil)
    eq(ns.Trade.Unavailable(ds), nil)
end)

test("echanges : interface, de la collection de Bob a l'offre, puis reponse a une offre recue", function()
    local ns, S, mine, his = tradeSetup()
    -- the Members tab leads to Bob's collection
    ns.UI.Open("members")
    local members = RenatusMainFrame.containers.members
    members.selected = "Bob"; members:Refresh()
    eq(members.profile.collection:IsShown(), true)
    members.profile.collection:Click()
    local c = RenatusMainFrame.containers.album
    eq(c.viewing, BOB)
    eq(c.booster.gcDisabled, true, "pas de booster dans la collection d'un autre")
    assert(c.progress:GetText():find("^1 /"), c.progress:GetText())
    -- click his card, then the large card: the offer opens with it asked
    local frame
    for _, f in ipairs(c.cards) do if f:IsShown() and f.owned then frame = f end end
    eq(frame.card.id, his)
    frame:Click()
    c.zoom.card:Click()
    local w = ns.UI.ShowTradeComposer()
    eq(w.to, BOB); eq(w.want[his], true)
    eq(w.send.gcDisabled, true, "rien a donner encore")
    eq(w.giveList.rows[1].item.id, mine)
    eq(w.giveList.rows[1].tag:GetText(), "il ne l'a pas")
    w.giveList.rows[1]:Click()
    eq(w.send.label:GetText(), "Proposer l'échange")
    w.send:Click()
    local offer = eventsOf(ns, "TRADE_OFFER")[1]
    assert(offer, "offre envoyee")
    eq(offer.p.give[1], mine); eq(offer.p.want[1], his)
    local t = ns.UI.ShowTrades()
    eq(t.list.rows[1].item.id, offer.id)
    eq(t.list.rows[1].b.label:GetText(), "Retirer")
    eq(t.list.rows[1].a:IsShown(), false)
    -- Bob sends a gift in return: the album pip, then accept it
    Stub.advance(10)
    local other1 = ns.Cards.LIST[4].id
    other(ns, BOB, "Bob", 2, "BOOSTER_OPEN", { n = 2, cards = { other1 } }, 0)
    local gift = other(ns, BOB, "Bob", 3, "TRADE_OFFER", { to = ns.Store.Dataset().me, toName = "Testeur", give = { other1 } }, 1)
    Stub.advance(10)
    ns.UI.Open("album")
    eq(c.trades.badge.label:GetText(), "1")
    t = ns.UI.ShowTrades()
    local row
    for _, r in ipairs(t.list.rows) do if r.item and r.item.id == gift.id then row = r end end
    assert(row.title:GetText():find("Bob t'offre des cartes"), row.title:GetText())
    row.a:Click()
    local ds = ns.Store.Dataset()
    eq(ds.trades.offers[gift.id].status, "accepted")
    eq(ds.collection[other1], 1)
    ns.UI.ShowCollection(nil)
    eq(c.viewing, nil)
    assert(c:Provenance(other1):find("^Reçue de Bob le "), c:Provenance(other1))
end)

test("echanges : recherche et filtres de la nouvelle offre, cartes choisies toujours en tete", function()
    local ns, S, mine, his = tradeSetup()
    local L = ns.Cards.LIST
    -- Bob also has two copies of another card, of another rarity than `his`
    local double
    for i = 3, #L do if L[i].rarity ~= L[2].rarity then double = L[i] break end end
    other(ns, BOB, "Bob", 2, "BOOSTER_OPEN", { n = 2, cards = { double.id, double.id } }, 0)
    Stub.advance(10)
    local w = ns.UI.ShowTradeComposer(BOB, his)
    local function shown(list)
        local out = {}
        for _, r in ipairs(list.rows) do if r.item then out[#out + 1] = r.item.id end end
        return out
    end
    eq(#shown(w.wantList), 2)
    -- name search, accents and case folded: the picked card stays, first
    w.wantSearch:SetText(ns.UI.Fold(double.name):upper())
    local ids = shown(w.wantList)
    eq(#ids, 2); eq(ids[1], his, "choisie, toujours en tete"); eq(ids[2], double.id)
    w.wantSearch:SetText("zzz introuvable")
    ids = shown(w.wantList)
    eq(#ids, 1); eq(ids[1], his)
    w.wantSearch:SetText("")
    -- unpick, then rarity and doubles filters
    w.wantList.rows[1]:Click()
    eq(w.want[his], nil)
    w.filters.want.rarity = double.rarity; w:Update()
    ids = shown(w.wantList)
    eq(#ids, 1); eq(ids[1], double.id)
    w.filters.want.rarity = "all"; w.filters.want.show = "doubles"; w:Update()
    ids = shown(w.wantList)
    eq(#ids, 1); eq(ids[1], double.id, "ses doublons")
    w.filters.want.show = "all"; w.filters.want.search = "zzz"; w:Update()
    eq(w.wantList.empty:GetText(), "Aucune carte ne correspond à ces filtres.")
end)

test("echanges : pas en mode demo", function()
    local ns = boot({ specIndex = 1 })
    SlashCmdList.RENATUS("demo")
    local t = ns.UI.ShowTrades()
    eq(t.new.gcDisabled, true)
    assert(t.info:GetText():find("mode démo"))
end)

print("Bilans : faits anciens resumes")

-- (BOB and CAROL are GUID strings in the trade tests above)
local BOB = { guid = "Player-1-BBB", name = "Bob" }
local CAROL = { guid = "Player-1-CCC", name = "Carol" }

-- Own shared facts, `ageDays` old (Store.Add with a date in the past).
local function ownFacts(ns, kind, count, ageDays, p)
    local out = {}
    for i = 1, count do
        out[i] = ns.Store.Add(kind, p and p(i) or {}, { vis = "G", t = Stub.state.now + 1795000000 - ageDays * DAY + i })
    end
    return out
end

-- A BILAN of `who` covering 1..upto, every number but those in `keep` gone.
local function bilanOf(ns, who, upto, keep, extra)
    local set = {}
    for s = 1, upto do if not (keep and keep[s]) then set[s - 1] = true end end
    local p = { from = 1, upto = upto, drop = ns.Compact.Bits.Encode(set, upto), n = { QUEST_DONE = upto }, lvl = 30 }
    for k, v in pairs(extra or {}) do p[k] = v end
    return p
end

test("bilan : les faits anciens d'un membre resumes, compteurs, titres et boosters gardes", function()
    local ns = boot({ specIndex = 1, me = ALICE })
    for _, cat in ipairs({ "combat", "progression", "exploration", "pvp", "anecdote" }) do ns.char.privacy[cat] = "G" end
    ownFacts(ns, "QUEST_DONE", 230, 120, function(i) return { title = "Quete " .. i } end)
    ownFacts(ns, "DEATH", 12, 110, function() return { lvl = 20 } end)
    for _, ev in ipairs(ownFacts(ns, "DEATH", 2, 110, function() return { lvl = 20 } end)) do ev.loc = { z = "Goulet", it = "pvp" } end
    ownFacts(ns, "EXPEDITION", 1, 110, function() return { type = "PVP", hk = 4 } end)
    local hunt = ownFacts(ns, "DEATH", 1, 110, function() return { lvl = 20, enemies = { "Ladou" } } end)[1]
    local story = ns.Store.Add("ANECDOTE", { title = "Le jour ou" }, { vis = "G", prov = "MAN", t = 1795000000 - 105 * DAY })
    local booster = ns.Store.Add("BOOSTER_OPEN", { n = 1, cards = { "B:1" } }, { vis = "G", t = 1795000000 - 104 * DAY })
    ownFacts(ns, "QUEST_DONE", 5, 1)  -- recent: stays
    local before = ns.Store.Dataset()
    local m0 = ns.Views.Members(before)[1]
    eq(m0.stats.quests, 235); eq(m0.stats.deaths, 12); eq(m0.stats.deathsPvp, 1); eq(m0.stats.deathsBg, 2); eq(m0.stats.pvpBg, 4)
    local boosters0, opened0 = before.boosters, before.boostersOpened
    local count0 = ns.Store.Count()
    local out = ns.Compact.Run()
    eq(#out, 1, "un bilan")
    local b = out[1]
    eq(b.k, "BILAN"); eq(b.vis, "G"); eq(b.p.from, 1); eq(b.p.n.QUEST_DONE, 230); eq(b.p.n.DEATH, 12); eq(b.p.n.DEATH_BG, 2); eq(b.p.n.HK_BG, 4); eq(b.p.n.EXPEDITION, 1)
    assert(b.p.boost and b.p.boost.d, "instantane des boosters")
    eq(ns.Store.Count(), count0 - 245 + 1, "faits resumes retires")
    assert(ns.db.events[hunt.id], "mort face a un ennemi gardee (tableau de chasse)")
    assert(ns.db.events[story.id], "ecrit a la main : garde")
    assert(ns.db.events[booster.id], "booster garde (collection)")
    local after = ns.Store.Dataset()
    local m1 = ns.Views.Members(after)[1]
    eq(m1.stats.quests, 235); eq(m1.stats.deaths, 12); eq(m1.stats.deathsPvp, 1); eq(m1.stats.deathsBg, 2); eq(m1.stats.pvpBg, 4)
    eq(after.boosters, boosters0, "boosters disponibles inchanges")
    eq(after.boostersOpened, opened0)
    local vec = ns.Sync.Vector()[ALICE.guid]
    eq(vec.max, vec.top, "la synchro voit le journal complet")
    -- nothing more to sum up: no second BILAN
    eq(#ns.Compact.Run(), 0)
end)

test("bilan : pas pour une poignee de faits, ni avant le delai de la guilde", function()
    local ns = boot({ specIndex = 1, me = ALICE })
    ns.char.privacy.progression = "G"
    ownFacts(ns, "QUEST_DONE", 150, 120)
    eq(#ns.Compact.Run(), 0, "moins de 200")
    ownFacts(ns, "QUEST_DONE", 100, 60)   -- younger than 90 days
    eq(#ns.Compact.Run(), 0)
end)

test("bilan recu : faits retires, le reste garde, plus jamais redemandes ni reinseres", function()
    local ns, S = boot({ specIndex = 1, me = BOB })
    for s = 1, 240 do held(ns, ALICE, s, "QUEST_DONE", 120, { title = "Q" .. s }) end
    local art = held(ns, ALICE, 241, "ARTICLE", 120, { title = "Gardé" })
    held(ns, ALICE, 242, "ANECDOTE", 120, { title = "Retirée par Alice" })
    local keep = { [241] = true }
    local p = bilanOf(ns, ALICE, 242, keep, { n = { QUEST_DONE = 241 }, name = "Alice" })
    local bilan = { v = 1, id = ALICE.guid .. ":243", a = ALICE.guid, n = "Alice", s = 243, k = "BILAN",
        t = Stub.state.now + 1795000000, vis = "G", prov = "DED", p = p }
    Stub.deliver(wire(ns, { o = "E", e = bilan }), "Alice-Forever")
    assert(ns.db.events[bilan.id], "bilan recu")
    eq(ns.db.events[ALICE.guid .. ":5"], nil, "fait resume retire")
    assert(ns.db.events[art.id], "article garde")
    eq(ns.Sync.Vector()[ALICE.guid].max, 243)
    local m = ns.Views.Members(ns.Store.Dataset())
    local alice
    for _, x in ipairs(m) do if x.guid == ALICE.guid then alice = x end end
    eq(alice.stats.quests, 241); eq(alice.level, 30)
    -- an anecdote Alice deleted (her TOMBSTONE never reached Bob, summed up since): gone
    eq(ns.db.events[ALICE.guid .. ":242"], nil)
    -- an older client sends a summed up fact again: not taken back
    local old = { v = 1, id = ALICE.guid .. ":7", a = ALICE.guid, n = "Alice", s = 7, k = "QUEST_DONE",
        t = 1795000000 - 120 * DAY, vis = "G", prov = "OBS", p = {} }
    Stub.deliver(wire(ns, { o = "E", e = old }), "Dave-Forever")
    eq(ns.db.events[old.id], nil)
    -- a newer member asks: nothing to request below the bilan
    S.sent = {}
    Stub.deliver(wire(ns, { o = "V", pr = 1, v = { [ALICE.guid] = 250 } }), "Dave-Forever")
    Stub.advance(15)
    for _, r in ipairs(ops(ns, S.sent, "R")) do
        if r.a == ALICE.guid then assert(r.f >= 244, "demande " .. r.f .. "-" .. r.t) end
    end
end)

test("bilan : jamais ses propres faits sur la parole d'un autre ; seul un officier resume pour autrui", function()
    local ns = boot({ specIndex = 1, me = ALICE, roster = { { name = "Alice", rank = 3 }, { name = "Bob", rank = 1 }, { name = "Carol", rank = 4 } } })
    ns.char.privacy.progression = "G"
    local mine = ownFacts(ns, "QUEST_DONE", 210, 200)
    for s = 1, 210 do held(ns, CAROL, s, "QUEST_DONE", 200) end
    -- Bob (officer) sums up Alice's facts: Alice keeps hers
    local p = bilanOf(ns, ALICE, 210, nil, { of = ALICE.guid })
    Stub.deliver(wire(ns, { o = "E", e = { v = 1, id = BOB.guid .. ":1", a = BOB.guid, n = "Bob", s = 1, k = "BILAN",
        t = 1795000000, vis = "G", prov = "DED", p = p } }), "Bob-Forever")
    assert(ns.db.events[mine[1].id], "ses propres faits restent")
    local me
    for _, x in ipairs(ns.Views.Members(ns.Store.Dataset())) do if x.guid == ALICE.guid then me = x end end
    eq(me.stats.quests, 210, "comptes une seule fois")
    -- Carol (not an officer) cannot sum up for someone else
    local q = bilanOf(ns, CAROL, 210, nil, { of = ALICE.guid })
    Stub.deliver(wire(ns, { o = "E", e = { v = 1, id = CAROL.guid .. ":211", a = CAROL.guid, n = "Carol", s = 211, k = "BILAN",
        t = 1795000000, vis = "G", prov = "DED", p = q } }), "Carol-Forever")
    eq(ns.Compact.InChain(CAROL.guid .. ":211"), false)
    assert(ns.db.events[CAROL.guid .. ":5"], "rien retire")
end)

test("bilan : un officier resume un membre qui ne joue plus", function()
    local ns = boot({ specIndex = 1, rank = 0, roster = { { name = "Testeur", rank = 0 }, { name = "Carol", rank = 4 } } })
    for s = 1, 220 do held(ns, CAROL, s, "QUEST_DONE", 200) end
    held(ns, CAROL, 221, "BOOSTER_OPEN", 199, { n = 1, cards = { "B:1" } })
    for s = 1, 220 do held(ns, BOB, s, "QUEST_DONE", 100) end -- idle for 100 days only: not yet
    local out = ns.Compact.Run()
    eq(#out, 1)
    eq(out[1].p.of, CAROL.guid); eq(out[1].p.name, "Carol"); eq(out[1].p.upto, 221)
    eq(ns.db.events[CAROL.guid .. ":3"], nil)
    assert(ns.db.events[CAROL.guid .. ":221"], "booster garde")
    assert(ns.db.events[BOB.guid .. ":3"], "Bob pas encore")
    local carol
    for _, x in ipairs(ns.Views.Members(ns.Store.Dataset())) do if x.guid == CAROL.guid then carol = x end end
    eq(carol.stats.quests, 220)
end)

test("bilan : boosters, le stock de l'instantane remplace les jours resumes", function()
    local ns = boot({ specIndex = 1 })
    local A = ns.Album
    local me = ns.Context.Me()
    local function open(day) return { a = me, k = "BOOSTER_OPEN", t = 1795000000 + day * DAY, p = {} } end
    local played = { [A.DayKey(1795000000)] = true, [A.DayKey(1795000000 + 5 * DAY)] = true }
    local events = { open(0), open(5) }
    local o, s = A.Replay(events, me, played, {}, nil)
    -- with a snapshot of 3 boosters left after day 2: day 0 is not replayed
    local o2, s2 = A.Replay(events, me, played, {}, { d = A.DayKey(1795000000 + 2 * DAY), s = 3 })
    eq(o2, 2, "les ouvertures comptent toujours")
    eq(s2, 3 + (s - 0), "stock de l'instantane, puis les jours suivants")
    eq(o, 2)
end)

test("renatus_admin : historique garde en jeu, regle diffusee par un officier", function()
    local ns, Adm = bootAdmin({ specIndex = 1, rank = 1, roster = OFFICERS })
    eq(ns.GuildConfig.KeepDays(), 90, "par defaut")
    Adm.Open("history")
    local page = Adm.window.pages.history
    eq(page.days:GetText(), "90")
    assert(page.info:GetText():find("par défaut"), page.info:GetText())
    page.days:SetText("abc")
    page.publish:Click()
    eq(ns.GuildConfig.KeepDays(), 90, "saisie invalide refusee")
    page.days:SetText("0")
    page.publish:Click()
    eq(ns.GuildConfig.KeepDays(), 0, "0 veut dire 0")
    page.days:SetText("365")
    page.publish:Click()
    eq(ns.GuildConfig.KeepDays(), 365)
    eq(ns.GuildConfig.Current().p.keepDays, 365)
    assert(page.info:GetText():find("Testeur"), page.info:GetText())
    page.run:Click()
    assert(page.resultText:GetText():find("Rien"), page.resultText:GetText())
end)

print(string.format("\n%d ok, %d echec(s)", passed, failed))
os.exit(failed == 0 and 0 or 1)
