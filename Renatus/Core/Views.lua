-- Core/Views.lua: views computed from events (nothing is stored here).
local _, ns = ...

local Views = {}
ns.Views = Views

local DAY = 86400
local AGGREGATE_WINDOW = 15 * 60

local function lower(s) return s and string.lower(s) or "" end
-- Author display name (full roster name on WoW Forever).
local function who(ev) return ns.Types.Who(ev) end

function Views.Now() return (GetServerTime and GetServerTime()) or time() end

------------------------------------------------------------------------
-- Filters: { author, category, kind, since, search, guild }
------------------------------------------------------------------------
function Views.Filter(events, f)
    f = f or {}
    local out = {}
    local search = f.search and f.search ~= "" and lower(f.search) or nil
    for _, ev in ipairs(events) do
        local keep = true
        if f.author and ev.a ~= f.author then keep = false end
        if keep and f.authorName and ev.n ~= f.authorName then keep = false end
        if keep and f.guild and not ns.Context.SameGuild(ev.g, f.guild) then keep = false end
        if keep and f.kind and ev.k ~= f.kind then keep = false end
        if keep and not f.kind and ns.Types.Get(ev.k).hidden then keep = false end
        if keep and f.category and ns.Types.Get(ev.k).cat ~= f.category then keep = false end
        if keep and f.since and ev.t < f.since then keep = false end
        if keep and f.minImportance and ns.Types.Get(ev.k).importance < f.minImportance then keep = false end
        if keep and search then
            local hay = lower(ns.Types.Describe(ev, true)) .. " " .. lower(ns.Types.Zone(ev))
                .. " " .. lower(ev.loc and ev.loc.sz) .. " " .. lower(ev.p and ev.p.desc)
            keep = string.find(hay, search, 1, true) ~= nil
        end
        if keep then table.insert(out, ev) end
    end
    return out
end

function Views.PeriodStart(key)
    local now = Views.Now()
    if key == "today" then
        local d = date("*t", now)
        return now - (d.hour * 3600 + d.min * 60 + d.sec)
    elseif key == "week" then return now - 7 * DAY
    elseif key == "month" then return now - 30 * DAY
    end
    return nil
end

------------------------------------------------------------------------
-- Display aggregation: same occurrence key within 15 min = a single row.
-- Displayed participants are those who actually emitted the event.
------------------------------------------------------------------------
function Views.Aggregate(events)
    local items, byOcc = {}, {}
    for _, ev in ipairs(events) do
        local group = ev.occ and byOcc[ev.occ]
        if group and math.abs(group.ev.t - ev.t) <= AGGREGATE_WINDOW then
            table.insert(group.events, ev)
            if not group.seen[ev.a] then
                group.seen[ev.a] = true
                table.insert(group.authors, who(ev))
            end
        else
            local item = { ev = ev, events = { ev }, authors = { who(ev) }, seen = { [ev.a] = true } }
            if ev.occ then byOcc[ev.occ] = item end
            table.insert(items, item)
        end
    end
    return items
end

------------------------------------------------------------------------
-- Members and statistics
------------------------------------------------------------------------
local STAT_OF = {
    DEATH = "deaths", DEATH_PVP = "deathsPvp", DEATH_BG = "deathsBg", BOSS_KILL = "bosses", EXPEDITION = "expeditions", ZONE_FIRST_VISIT = "zones",
    QUEST_DONE = "quests", ANECDOTE = "anecdotes", LEVEL_UP = "levels", PVP_CLASH = "pvp", PVP_KILL = "pvp", HK_BG = "pvpBg",
}

local function inPvpInstance(ev) return type(ev.loc) == "table" and (ev.loc.it == "pvp" or ev.loc.it == "arena") end

-- Statistic key of an event: deaths by kind, PvP victories only (honorable kills, clashes
-- won; a lost clash is a PvP death already, or not a fact about the member).
local function statKey(ev)
    if ev.k == "DEATH" then return Views.DeathKind(ev) end
    if ev.k == "PVP_KILL" and inPvpInstance(ev) then return "HK_BG" end
    if ev.k == "PVP_CLASH" and not (type(ev.p) == "table" and ev.p.result == "win") then return nil end
    return ev.k
end

-- What an event adds to its author's statistics: { [key] = n } (keys of STAT_OF). Battleground
-- honorable kills come as a number on the battle's EXPEDITION. Also what a BILAN sums up.
function Views.StatCounts(ev)
    local out = {}
    local key = statKey(ev)
    if key then out[key] = 1 end
    if ev.k == "EXPEDITION" and type(ev.p) == "table" and type(ev.p.hk) == "number" and ev.p.hk > 0 then
        out.HK_BG = ev.p.hk
    end
    return out
end

-- The player who killed the author of a DEATH, or nil: a creature, the environment, or the
-- author themself (older records: the death recap names one's own potion bag as a player).
function Views.EnemyKiller(ev)
    local k = type(ev.p) == "table" and ev.p.killer
    if type(k) ~= "table" or not k.pl or k.env or type(k.n) ~= "string" then return nil end
    if ev.n and Views.SameName(k.n, ev.n) then return nil end
    return k
end

-- Kind of a death, for the member's statistics: "DEATH_BG" in a battleground or arena,
-- "DEATH_PVP" killed by a player (or enemy players around, as on the Wanted Board),
-- "DEATH" otherwise (creatures, falls, the unknown). Also the key a BILAN counts it under.
function Views.DeathKind(ev)
    if inPvpInstance(ev) then return "DEATH_BG" end
    local p = type(ev.p) == "table" and ev.p or {}
    if Views.EnemyKiller(ev) then return "DEATH_PVP" end
    if type(p.enemies) == "table" and #p.enemies > 0 and type(p.killer) ~= "table" then return "DEATH_PVP" end
    return "DEATH"
end

-- A member's open-world PvP, newest first: deaths at a player's hands (or enemy players
-- around: Views.DeathKind), honorable kills, clashes. Battlegrounds and arenas left out.
-- For every member (the Wanted Board shows these fights to all already).
function Views.PvpHistory(ds, guid)
    local out = {}
    if not guid then return out end
    for _, ev in ipairs(ds.events) do
        if ev.a == guid and not inPvpInstance(ev) and type(ev.p) == "table"
            and (ev.k == "PVP_KILL" or ev.k == "PVP_CLASH" or (ev.k == "DEATH" and Views.DeathKind(ev) == "DEATH_PVP")) then
            out[#out + 1] = ev
        end
    end
    table.sort(out, function(a, b) return (a.t or 0) > (b.t or 0) end)
    return out
end

-- Deaths that count for titles: outside battlegrounds (dying there is the game).
local function worldDeaths(s) return s.deaths + s.deathsPvp end

-- Unofficial titles: explicit and reproducible conditions.
Views.TITLES = {
    { title = "Habitué du cimetière", rule = "10 morts ou plus (hors champs de bataille)", test = function(s) return worldDeaths(s) >= 10 end },
    { title = "Explorateur infatigable", rule = "15 zones découvertes ou plus", test = function(s) return s.zones >= 15 end },
    { title = "Fléau des boss", rule = "10 boss vaincus ou plus", test = function(s) return s.bosses >= 10 end },
    { title = "Pilier d'expédition", rule = "10 expéditions ou plus", test = function(s) return s.expeditions >= 10 end },
    { title = "Conteur de la guilde", rule = "5 anecdotes ou plus", test = function(s) return s.anecdotes >= 5 end },
    { title = "Bagarreur", rule = "5 affrontements PvP ou plus (victoires et morts, hors champs de bataille)",
        test = function(s) return s.pvp + s.deathsPvp >= 5 end },
    { title = "Survivant improbable", rule = "niveau 20+ avec au plus 1 mort (hors champs de bataille)",
        test = function(s, m) return (m.level or 0) >= 20 and worldDeaths(s) <= 1 end },
}

function Views.TitlesOf(member)
    local out = {}
    for _, t in ipairs(Views.TITLES) do
        if t.test(member.stats, member) then table.insert(out, t) end
    end
    return out
end

local function newMember(guid, name, class)
    return {
        guid = guid, name = name, class = class, hasAddon = true, events = {},
        stats = { deaths = 0, deathsPvp = 0, deathsBg = 0, pvpBg = 0, bosses = 0, expeditions = 0, zones = 0, quests = 0, anecdotes = 0, levels = 0, pvp = 0 },
    }
end

function Views.Members(ds)
    local byGuid, byName, list = {}, {}, {}
    for _, ev in ipairs(ds.events) do
        local m = byGuid[ev.a]
        if not m then
            m = newMember(ev.a, ev.n, ev.c)
            byGuid[ev.a] = m
            byName[ev.n or ""] = m
            table.insert(list, m)
        end
        table.insert(m.events, ev) -- already sorted from most recent to oldest
        if STAT_OF[ev.k] then   -- the other kinds count for nothing
            for key, n in pairs(Views.StatCounts(ev)) do
                local stat = STAT_OF[key]
                if stat then m.stats[stat] = m.stats[stat] + n end
            end
        end
        -- Old facts summed up (Core/Compact.lua): their counts, for whoever they belong to.
        -- A member keeps their own facts on someone else's BILAN: counted once, from them.
        local target = ev.k == "BILAN" and type(ev.p) == "table" and (type(ev.p.of) == "string" and ev.p.of or ev.a)
        if target and not ds.isDemo and not (target == ds.me and ev.a ~= ds.me) and ns.Compact.InChain(ev.id) then
            local p = ev.p
            local tm = byGuid[target]
            if not tm then
                tm = newMember(target, type(p.name) == "string" and p.name or "?", p.cls)
                byGuid[target] = tm
                byName[tm.name] = byName[tm.name] or tm
                table.insert(list, tm)
            end
            for kind, n in pairs(type(p.n) == "table" and p.n or {}) do
                local st = STAT_OF[kind]
                if st and type(n) == "number" then tm.stats[st] = tm.stats[st] + n end
            end
            if type(p.lvl) == "number" and p.lvl > (tm.level or 0) then tm.level = p.lvl end
            if type(p.last) == "number" and (not tm.last or p.last > tm.last) then tm.last = p.last end
        end
        if ev.k == "LEVEL_UP" and (ev.p.lvl or 0) > (m.level or 0) then m.level = ev.p.lvl end
        if not m.last or ev.t > m.last then m.last = ev.t end
    end
    -- Roster: "Dakey Dak" on WoW Forever, "Dakey" in events. Matched by GUID, then
    -- name, then first name; the full roster name is kept for display (m.display).
    for _, r in ipairs(ds.roster or {}) do
        local m = (r.guid and byGuid[r.guid]) or byName[r.name] or (not r.guid and r.first and byName[r.first]) or nil
        if m then
            m.display = r.name
            m.level = r.level or m.level
            m.rank, m.online = r.rank, r.online
            m.class = m.class or r.class
        else
            m = newMember(nil, r.name, r.class)
            m.hasAddon = false
            m.level, m.rank, m.online = r.level, r.rank, r.online
            byName[r.name] = m
            table.insert(list, m)
        end
    end
    for _, m in ipairs(list) do
        m.display = m.display or m.name
        m.titles = Views.TitlesOf(m)
    end
    table.sort(list, function(a, b)
        if a.hasAddon ~= b.hasAddon then return a.hasAddon end
        return (a.display or "") < (b.display or "")
    end)
    return list, byGuid
end

-- Shared adventures: aggregated groups where both emitted the event,
-- plus events of one that list the other as an observed participant.
function Views.Shared(ds, guidA, guidB)
    if not guidA or not guidB or guidA == guidB then return nil end
    local shared = { expeditions = 0, bosses = 0 }
    local counted = {}
    local outings = {}
    for _, ev in ipairs(ds.events) do
        if ev.k == "EXPEDITION" or ev.k == "BOSS_KILL" then outings[#outings + 1] = ev end
    end
    for _, item in ipairs(Views.Aggregate(outings)) do
        local hasA, hasB = false, false
        for _, ev in ipairs(item.events) do
            if ev.a == guidA then hasA = true end
            if ev.a == guidB then hasB = true end
            for _, p in ipairs(ev.pt or {}) do
                if p.g == guidA then hasA = true end
                if p.g == guidB then hasB = true end
            end
        end
        if hasA and hasB and not counted[item] then
            counted[item] = true
            if item.ev.k == "EXPEDITION" then shared.expeditions = shared.expeditions + 1 end
            if item.ev.k == "BOSS_KILL" then shared.bosses = shared.bosses + 1 end
        end
    end
    return shared
end

------------------------------------------------------------------------
-- Wanted Board: computed enemy records
------------------------------------------------------------------------
-- WoW Forever: in game a character often shows its first name only ("Ladou"), the armory,
-- the combat log and the death recap its full name ("Ladou Pipø"). Many characters share a
-- first name ("El Pipø", "El Wrdox", "El Fetty"), so a full name is its own key; a first
-- name alone joins the one full name it starts, and stays apart when several share it.
local function normName(name)
    return lower(tostring(name or "?"):match("^%s*(.-)%s*$"):gsub("%s+", " "))
end
local function firstWord(name) return name:match("^(%S+)") or name end

-- Same character? Equal names, or a first name alone and a full name it starts.
function Views.SameName(a, b)
    if type(a) ~= "string" or type(b) ~= "string" then return false end
    a, b = normName(a), normName(b)
    if a == b then return true end
    local aFull, bFull = a:find(" ", 1, true), b:find(" ", 1, true)
    return (aFull and not bFull and firstWord(a) == b) or (bFull and not aFull and firstWord(b) == a) or false
end

-- Name -> record key, given every name known (full names group by their first word).
function Views.EnemyKeys(names)
    local fulls = {}
    for _, name in ipairs(names) do
        local n = normName(name)
        if n:find(" ", 1, true) then
            local first = firstWord(n)
            fulls[first] = fulls[first] or {}
            fulls[first][n] = true
        end
    end
    local function find(name)
        local n = normName(name)
        if n:find(" ", 1, true) or not fulls[n] then return n end
        local only
        for full in pairs(fulls[n]) do
            if only then return n end
            only = full
        end
        return only or n
    end
    local keys = {}   -- a few hundred names, asked for thousands of times
    return function(name)
        if name == nil then return find(name) end
        local key = keys[name]
        if not key then key = find(name); keys[name] = key end
        return key
    end
end

-- Every enemy name the dataset knows: what the record keys are computed from.
local function enemyNames(ds)
    local names, known = {}, {}
    local function add(n)
        if type(n) == "string" and n ~= "" and not known[n] then known[n] = true; names[#names + 1] = n end
    end
    for _, ev in ipairs(ds.hunt or ds.events) do
        local p = type(ev.p) == "table" and ev.p or {}
        if ev.k == "ENEMY_SEEN" or ev.k == "ENEMY_NOTE" or ev.k == "PVP_CLASH" or ev.k == "WANTED" or ev.k == "PVP_KILL" then
            add(p.name)
        elseif ev.k == "DEATH" then
            if type(p.killer) == "table" then add(p.killer.n) end
            for _, n in ipairs(type(p.enemies) == "table" and p.enemies or {}) do add(n) end
        end
    end
    local roster = ds.rival and ds.rivalRoster
    if roster and type(roster.members) == "table" then
        for _, m in ipairs(roster.members) do if type(m) == "table" then add(m.n) end end
    end
    return names
end

local function emptyRecord() return { OBS = 0, LOG = 0, MAN = 0, DED = 0 } end

-- Fights count on the Wanted Board only from its start date (guild setting huntSince),
-- and never in battlegrounds or arenas: opponents there are picked by the game, not met
-- on the front, and the expedition already sums those up (our kills there were never recorded,
-- so counting our deaths alone would tilt the score).
local HUNT_KINDS = { ENEMY_SEEN = true, PVP_CLASH = true, PVP_KILL = true, DEATH = true }
local PVP_INSTANCES = { pvp = true, arena = true }
function Views.InHunt(ds, ev)
    if not HUNT_KINDS[ev.k] then return true end
    if type(ev.loc) == "table" and PVP_INSTANCES[ev.loc.it] then return false end
    return not (ds.huntSince and (ev.t or 0) < ds.huntSince)
end

function Views.Enemies(ds)
    local byKey, list = {}, {}
    local enemyKey = Views.EnemyKeys(enemyNames(ds))
    local function get(name)
        local key = enemyKey(name)
        local e = byKey[key]
        if not e then
            e = { key = key, name = name, encounters = {}, notes = {}, nicknames = {}, members = {},
                wins = emptyRecord(), losses = emptyRecord(), presentAtDeaths = 0, swornVotes = {},
                killedMembers = {}, beatUs = {} }
            byKey[key] = e
            table.insert(list, e)
        end
        if not e.fullName and type(name) == "string" and name:find("%S%s+%S") then e.fullName = name end
        return e
    end
    local function see(e, field, value, t)
        if value ~= nil and (not e[field .. "At"] or t > e[field .. "At"]) then
            e[field], e[field .. "At"] = value, t
        end
    end
    -- Oldest to newest so that the latest observations win.
    local events = ds.hunt or ds.events
    for i = #events, 1, -1 do
        local ev = events[i]
        local p = ev.p or {}
        local inHunt = Views.InHunt(ds, ev)
        -- An honorable kill names its victim (older ones: only for the rival guild).
        local kill = ev.k == "PVP_KILL" and p.name ~= nil
        if not inHunt then
            -- before the Wanted Board's start date: ignored
        elseif ev.k == "ENEMY_SEEN" or ev.k == "ENEMY_NOTE" or ev.k == "PVP_CLASH" or ev.k == "WANTED" or kill then
            local e = get(p.name or "?")
            see(e, "guild", p.guild, ev.t)
            see(e, "class", p.class, ev.t)
            see(e, "race", p.race, ev.t)
            see(e, "realm", p.realm, ev.t)
            if p.level then see(e, "level", p.level, ev.t) end
            if ev.k == "ENEMY_SEEN" or ev.k == "PVP_CLASH" or kill then
                e.lastSeen, e.lastZone = ev.t, ns.Types.Zone(ev)
                e.members[p.member or who(ev)] = true
                table.insert(e.encounters, 1, ev)
            end
            if kill then e.wins[ev.prov] = (e.wins[ev.prov] or 0) + 1 end
            if ev.k == "PVP_CLASH" then
                if p.result == "win" then e.wins[ev.prov] = (e.wins[ev.prov] or 0) + 1
                elseif p.result == "loss" then
                    e.losses[ev.prov] = (e.losses[ev.prov] or 0) + 1
                    e.killedMembers[p.member or who(ev)] = true
                    e.beatUs[ev] = true
                end
            end
            if ev.k == "ENEMY_NOTE" then
                if p.nickname then table.insert(e.nicknames, 1, { text = p.nickname, by = who(ev), t = ev.t }) end
                if p.note then table.insert(e.notes, 1, { text = p.note, by = who(ev), t = ev.t, prov = ev.prov }) end
                -- a vote from before the start date does not survive it
                if p.sworn and not (ds.huntSince and (ev.t or 0) < ds.huntSince) then
                    e.swornVotes[ev.a or ev.n or "?"] = true
                end
            end
        elseif ev.k == "DEATH" then
            local k = Views.EnemyKiller(ev)
            local killerKey = k and enemyKey(k.n)
            if killerKey then
                -- Killed by a player: a verified defeat (combat log or death recap).
                local e = get(k.n)
                see(e, "guild", k.gd, ev.t)
                if k.lv then see(e, "level", k.lv, ev.t) end
                see(e, "class", k.c, ev.t)
                see(e, "race", k.ra, ev.t)
                see(e, "realm", k.r, ev.t)
                e.lastSeen, e.lastZone = ev.t, ns.Types.Zone(ev)
                e.members[who(ev)] = true
                e.losses[ev.prov] = (e.losses[ev.prov] or 0) + 1
                e.killedMembers[who(ev)] = true
                e.beatUs[ev] = true
                table.insert(e.encounters, 1, ev)
            end
            for _, name in ipairs(p.enemies or {}) do
                if enemyKey(name) ~= killerKey then
                    local e = get(name)
                    e.presentAtDeaths = e.presentAtDeaths + 1
                    table.insert(e.encounters, 1, ev)
                end
            end
        end
    end
    -- Our own members are never enemies (a name misread, a duel, an older record).
    local ours = {}
    for _, r in ipairs(ds.roster or {}) do if type(r.name) == "string" then ours[#ours + 1] = r.name end end
    local named = {}
    for _, ev in ipairs(ds.events) do
        local n = ev.n
        if type(n) == "string" and not named[n] then named[n] = true; ours[#ours + 1] = n end
    end
    local ourKeys = {}
    for _, n in ipairs(ours) do ourKeys[enemyKey(n)] = true end
    for i = #list, 1, -1 do
        if ourKeys[list[i].key] then byKey[list[i].key] = nil; table.remove(list, i) end
    end
    -- Rival guild: every member known from the armory is listed, met or not
    -- (in game "Ladou", on the armory "Ladou Pipø"); anyone seen in that guild is flagged.
    if ds.rival then
        local rival = lower(ds.rival)
        for _, e in ipairs(list) do
            if e.guild and lower(e.guild) == rival then e.rival = true end
        end
        local roster = ds.rivalRoster
        if roster and type(roster.members) == "table" then
            local at = roster.at or 0
            for _, m in ipairs(roster.members) do
                if type(m) == "table" and type(m.n) == "string" then
                    -- named by its first name, as in game, unless other characters share it
                    local first = m.n:match("^(%S+)") or m.n
                    local e = byKey[enemyKey(m.n)] or get(enemyKey(first) == enemyKey(m.n) and first or m.n)
                    e.rival, e.armory, e.fullName = true, m, m.n
                    e.guild = e.guild or roster.guild
                    e.class = e.class or m.cl
                    e.race = e.race or m.ra
                    if m.lvl and (not e.levelAt or at > e.levelAt) then
                        e.level, e.levelAt, e.levelSrc = m.lvl, at, "armory"
                    end
                end
            end
        end
    end
    for _, e in ipairs(list) do
        local votes, killed = 0, 0
        for _ in pairs(e.swornVotes) do votes = votes + 1 end
        for _ in pairs(e.killedMembers) do killed = killed + 1 end
        local verifiedLosses = e.losses.OBS + e.losses.LOG
        -- Explicit rule (docs/ARCHITECTURE.md §6.2)
        e.sworn = votes >= 2 or verifiedLosses >= 5 or killed >= 3
        e.swornReason = (votes >= 2 and (votes .. " membres l'ont désigné"))
            or (verifiedLosses >= 5 and (verifiedLosses .. " défaites vérifiées"))
            or (killed >= 3 and (killed .. " membres vaincus")) or nil
        e.nickname = e.nicknames[1] and e.nicknames[1].text or nil
        e.display = e.fullName or e.name
        local names = {}
        for n in pairs(e.members) do table.insert(names, n) end
        table.sort(names)
        e.memberList = names
    end
    -- Met most recently first; then never met (rival guild), highest level first.
    table.sort(list, function(a, b)
        if (a.lastSeen or 0) ~= (b.lastSeen or 0) then return (a.lastSeen or 0) > (b.lastSeen or 0) end
        if (a.level or 0) ~= (b.level or 0) then return (a.level or 0) > (b.level or 0) end
        return a.key < b.key
    end)
    return list, byKey, enemyKey
end

function Views.Total(record) return record.OBS + record.LOG + record.MAN + (record.DED or 0) end

-- Victories and defeats against the whole Horde and against the rival guild alone.
-- Honorable kills outside the rival guild carry no name, so they are only in ds.events.
function Views.PvpScore(ds, enemies)
    local horde, rival = { w = 0, l = 0 }, { w = 0, l = 0 }
    for _, e in ipairs(enemies) do
        local w, l = Views.Total(e.wins), Views.Total(e.losses)
        horde.l = horde.l + l
        if e.rival then rival.w, rival.l = rival.w + w, rival.l + l end
    end
    for _, ev in ipairs(ds.hunt or ds.events) do
        if (ev.k == "PVP_KILL" or (ev.k == "PVP_CLASH" and ev.p and ev.p.result == "win")) and Views.InHunt(ds, ev) then
            horde.w = horde.w + 1
        end
    end
    return horde, rival
end

function Views.Wanted(ds)
    local enemies, byKey, enemyKey = Views.Enemies(ds)
    local closed = {}
    for _, ev in ipairs(ds.hunt or ds.events) do
        if ev.k == "WANTED_CLOSE" and ev.refs then closed[ev.refs[1]] = ev end
    end
    local posters = {}
    for _, ev in ipairs(ds.hunt or ds.events) do
        if ev.k == "WANTED" and not closed[ev.id] then
            table.insert(posters, { ev = ev, enemy = byKey[enemyKey(ev.p.name)] })
        end
    end
    return posters, enemies, enemyKey
end

------------------------------------------------------------------------
-- Gazette: articles (ARTICLE events), page layouts (EDITION events) and issues
------------------------------------------------------------------------
local MONTHS = { "janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août",
    "septembre", "octobre", "novembre", "décembre" }

-- "20 novembre 2026"
function Views.DateLabel(t)
    local d = date("*t", t)
    return ("%d %s %d"):format(d.day, MONTHS[d.month], d.year)
end

-- Days of the facts an issue covers: "Faits du 5 au 12 décembre". Evenings run past
-- midnight: an issue written before 6 a.m. covers up to the day before.
function Views.PeriodLabel(since, till)
    local a, b = date("*t", since), date("*t", math.max(since, till - 6 * 3600))
    if a.year ~= b.year then
        return ("Faits du %s au %s"):format(Views.DateLabel(since), Views.DateLabel(math.max(since, till - 6 * 3600)))
    elseif a.month ~= b.month then
        return ("Faits du %d %s au %d %s"):format(a.day, MONTHS[a.month], b.day, MONTHS[b.month])
    elseif a.day ~= b.day then
        return ("Faits du %d au %d %s"):format(a.day, b.day, MONTHS[b.month])
    end
    return ("Faits du %d %s"):format(a.day, MONTHS[a.month])
end

-- Monday 00:00 of the week containing t.
local function weekStart(t)
    local d = date("*t", t)
    return t - ((d.wday + 5) % 7) * DAY - d.hour * 3600 - d.min * 60 - d.sec
end

function Views.Articles(events)
    local list = {}
    for _, ev in ipairs(events) do
        if ev.k == "ARTICLE" and not ev.del then
            local p = ev.p or {}
            table.insert(list, { id = ev.id, t = ev.t, kind = p.format, title = p.title, body = p.body, style = p.style,
                refs = ev.refs, author = who(ev), ia = (p.ia == true) or nil, ev = ev,
                -- issue it belongs to (absent on articles published before issues existed)
                edition = type(p.edition) == "string" and p.edition or nil,
                -- layout (UI/Newsprint.lua): key for EDITION blocks, editorial order, pull quote, portrait
                key = type(p.key) == "string" and p.key or nil, order = tonumber(p.order),
                quote = type(p.quote) == "string" and p.quote or nil,
                portrait = type(p.portrait) == "string" and p.portrait or nil,
                -- correction of an earlier article (Views.Revise)
                replaces = type(p.replaces) == "string" and p.replaces or nil,
                retract = (p.retract == true) or nil })
        end
    end
    return list
end

-- Fields a correction overrides when it carries them (an empty string clears one); the
-- others stay the original's.
local REVISED = { "kind", "title", "body", "style", "quote", "portrait", "edition", "key", "order", "refs" }

-- Corrections: an ARTICLE whose p.replaces names an earlier article (or one of its
-- corrections) takes its place: same id, date, byline and slot in its issue, so reading
-- marks and notices do not move. With p.retract it removes the article instead. A
-- correction counts if written by the original's author or by an officer; the latest one
-- wins. It never shows on its own, even while the original has not arrived yet.
function Views.Revise(ds, articles)
    local originals, fixes, fixById = {}, {}, {}
    for _, a in ipairs(articles) do
        if a.replaces then
            fixes[#fixes + 1] = a
            fixById[a.id] = a
        else
            originals[a.id] = a
        end
    end
    if #fixes == 0 then return articles end
    local function root(id)
        for _ = 1, 50 do
            if not fixById[id] then break end
            id = fixById[id].replaces
        end
        return id
    end
    table.sort(fixes, function(x, y)
        if (x.t or 0) ~= (y.t or 0) then return (x.t or 0) < (y.t or 0) end
        return tostring(x.id) < tostring(y.id)
    end)
    local latest = {}
    for _, f in ipairs(fixes) do
        local orig = originals[root(f.replaces)]
        if orig and f.ev and ((orig.ev and f.ev.a == orig.ev.a) or Views.TrustedOfficer(ds, f.ev)) then
            latest[orig.id] = f
        end
    end
    local out = {}
    for _, a in ipairs(articles) do
        local f = latest[a.id]
        if not a.replaces and not (f and f.retract) then
            if f then
                local r = {}
                for k, v in pairs(a) do r[k] = v end
                for _, k in ipairs(REVISED) do
                    if f[k] == "" then r[k] = nil elseif f[k] ~= nil then r[k] = f[k] end
                end
                r.ia, r.revised = f.ia, f.t
                a = r
            end
            out[#out + 1] = a
        end
    end
    return out
end

-- Page layouts of the gazette (EDITION events), most recent first.
function Views.Layouts(events)
    local out = {}
    for _, ev in ipairs(events) do
        if ev.k == "EDITION" and type(ev.p) == "table" then
            local layout = ns.UI and ns.UI.Newsprint and ns.UI.Newsprint.Sanitize(ev.p)
            if layout then
                layout.t, layout.n, layout.a, layout.id = ev.t, ev.n, ev.a, ev.id
                layout.edition = type(ev.p.edition) == "string" and ev.p.edition or nil
                -- end of the period the issue covers (when it was written)
                layout.till = tonumber(ev.p.till)
                -- special issue ("hors-série"): its title and the start of its period
                layout.special = type(ev.p.special) == "string" and ev.p.special ~= "" and ev.p.special:sub(1, 60) or nil
                layout.since = tonumber(ev.p.since)
                layout.told = ev.p.told == true or nil
                table.insert(out, layout)
            end
        end
    end
    return out
end

-- A layout counts if an officer published it (same rule as guild settings). Without a
-- roster (not loaded yet, or demo/preview data) it is accepted: it only arranges articles.
local function trustedLayout(ds, layout)
    if ds.isDemo or ds.preview or not layout.a then return true end
    local roster = ds.roster or {}
    if #roster == 0 then return true end
    return ns.GuildConfig.IsOfficerRank(ns.GuildConfig.RankOf(layout.n, layout.a))
end
Views.TrustedOfficer = trustedLayout

-- Latest card profile (CARD_PROFILE) of each author: [guid] = payload.
function Views.Profiles(events)
    local best = {}
    for _, ev in ipairs(events or {}) do
        if ev.k == "CARD_PROFILE" and ev.a and not ev.del and type(ev.p) == "table"
            and (not best[ev.a] or (ev.t or 0) > (best[ev.a].t or 0)) then
            best[ev.a] = ev
        end
    end
    local out = {}
    for guid, ev in pairs(best) do out[guid] = ev.p end
    return out
end

-- Issues of the gazette, most recent first, and [event id] = issue citing that event.
-- An issue is one publication: the articles sharing p.edition, laid out by the latest
-- trusted EDITION of the same key, dated by it (else by its latest article). Articles
-- published before issues existed are grouped by week. Inside an issue, articles follow
-- the editorial order ("@1" is the front page). Each issue covers the period since the
-- previous one (its "In brief", its figure). Readers' letters (LETTER events) go with the
-- issue that was being read when they were written (p.edition), else with the latest issue
-- published before them; each issue lists its letters oldest first (e.letters).
-- Special issues ("hors-série", key "hs:…", written by Renatus Admin) are numbered apart
-- (e.special = their title) and cover their own period: the regular issues ignore them,
-- unless published as told (layout.told): the next regular issue then starts after them.
Views.SPECIAL_PREFIX = "hs:"

function Views.IsSpecialKey(key)
    return type(key) == "string" and key:sub(1, #Views.SPECIAL_PREFIX) == Views.SPECIAL_PREFIX
end

-- "n° 12" or "hors-série n° 2 « Spécial Noël »".
function Views.EditionName(e)
    if e.special then return "hors-série n° " .. e.number .. " « " .. e.special .. " »" end
    return "n° " .. e.number
end

function Views.Editions(ds)
    local groups, list = {}, {}
    for _, a in ipairs(ds.articles or {}) do
        local key = a.edition or ("semaine:" .. weekStart(a.t or 0))
        local e = groups[key]
        if not e then
            e = { key = key, articles = {}, t = 0 }
            groups[key] = e
            table.insert(list, e)
        end
        table.insert(e.articles, a)
        if (a.t or 0) > e.t then e.t = a.t or 0 end
    end
    for _, layout in ipairs(ds.layouts or {}) do
        local e = layout.edition and groups[layout.edition]
        if e and (not e.layout or (layout.t or 0) > (e.layout.t or 0)) and trustedLayout(ds, layout) then
            e.layout = layout
        end
    end
    for _, e in ipairs(list) do
        if e.layout then e.t = e.layout.t or e.t end
        e.till = e.layout and e.layout.till or e.t
        table.sort(e.articles, function(x, y)
            if (x.order or 99) ~= (y.order or 99) then return (x.order or 99) < (y.order or 99) end
            if (x.t or 0) ~= (y.t or 0) then return (x.t or 0) > (y.t or 0) end
            return tostring(x.id) < tostring(y.id)
        end)
    end
    table.sort(list, function(x, y)
        if x.t ~= y.t then return x.t > y.t end
        return x.key > y.key
    end)
    -- Readers' letters
    for _, e in ipairs(list) do e.letters = {} end
    for _, ev in ipairs(ds.events or {}) do
        if ev.k == "LETTER" and not ev.del and type(ev.p) == "table" then
            local e = type(ev.p.edition) == "string" and groups[ev.p.edition] or nil
            if not e then
                for _, cand in ipairs(list) do
                    if cand.t <= (ev.t or 0) then e = cand break end
                end
            end
            if e then
                table.insert(e.letters, { id = ev.id, t = ev.t, author = who(ev), title = ev.p.title, body = ev.p.desc, ev = ev })
            end
        end
    end
    for _, e in ipairs(list) do
        table.sort(e.letters, function(x, y)
            if (x.t or 0) ~= (y.t or 0) then return (x.t or 0) < (y.t or 0) end
            return tostring(x.id) < tostring(y.id)
        end)
    end
    local cited = {}
    local count, lastTill = { regular = 0, special = 0 }, nil
    for i = #list, 1, -1 do
        local e = list[i]
        if Views.IsSpecialKey(e.key) then
            e.special = e.layout and e.layout.special or "Hors-série"
            count.special = count.special + 1
            e.number = count.special
            e.since = e.layout and e.layout.since or (e.till - 7 * DAY)
            if e.layout and e.layout.told then lastTill = math.max(lastTill or e.till, e.till) end
        else
            count.regular = count.regular + 1
            e.number = count.regular
            e.since = lastTill or (e.till - 7 * DAY)
            lastTill = math.max(lastTill or e.till, e.till)
        end
        e.label = "Paru le " .. Views.DateLabel(e.t)
        e.period = Views.PeriodLabel(e.since, e.till)
        for _, a in ipairs(e.articles) do
            for _, id in ipairs(a.refs or {}) do
                if cited[id] == nil then cited[id] = e end
            end
        end
    end
    return list, cited
end

-- Death causes from combat logs: [death id] = DEATH_CAUSE event.
function Views.DeathCauses(events)
    local causes = {}
    for _, ev in ipairs(events) do
        if ev.k == "DEATH_CAUSE" and ev.refs and ev.refs[1] and not causes[ev.refs[1]] then
            causes[ev.refs[1]] = ev
        end
    end
    return causes
end
