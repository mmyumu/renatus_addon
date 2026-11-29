-- Collectors/Crafts.lua: professions, primary and secondary (fishing, cooking, first aid).
--   PROFESSION    a profession reaching a mark (75, 150, 225, 300...): p.skill, p.rank
--   FISH_CATCH    first time this character fishes up an odd item: junk (grey, an old boot)
--                 or better than a plain fish (green and up): p.item, p.id, p.q
--   CRAFT         first time this character makes a rare item (blue or better), a
--                 masterpiece: p.item, p.id, p.q ("You create: %s.", from Collectors/Loot.lua)
--   CRAFT_ORDER   a trade with a guild member that hands over what this character made
--                 (in the last ORDER_DAYS days), or enchants their item: p.to, p.items =
--                 { { item, id, n }, ... }, p.enchant, p.on (their item), p.money (copper paid)
-- Source: the game's own messages about this character (CHAT_MSG_SKILL "Your skill in %s has
-- increased to %d."), matched with the client's strings (any language). Weapon skills and
-- defense use the same message: only professions count (names from the client's profession
-- API when it has one, else a list in French and English). Secret values are ignored.
local _, ns = ...

local Crafts = ns:RegisterModule("CollectorCrafts", {})
ns.Crafts = Crafts
local try = ns.Try

Crafts.MARK = 75   -- every 75 points: apprentice, journeyman, expert, artisan...

-- Profession names on clients without a profession API (lower case).
Crafts.NAMES = {}
for _, name in ipairs({
    "Alchimie", "Forge", "Enchantement", "Ingénierie", "Herboristerie", "Minage", "Dépeçage",
    "Couture", "Travail du cuir", "Joaillerie", "Calligraphie", "Cuisine", "Pêche", "Secourisme",
    "Premiers soins", "Archéologie", "Crochetage",
    "Alchemy", "Blacksmithing", "Enchanting", "Engineering", "Herbalism", "Mining", "Skinning",
    "Tailoring", "Leatherworking", "Jewelcrafting", "Inscription", "Cooking", "Fishing", "First Aid",
    "Archaeology", "Lockpicking",
}) do Crafts.NAMES[name:lower()] = true end

local function packed(...) return { n = select("#", ...), ... } end

-- Is this skill a profession? The built-in names, else the client's own list.
function Crafts.IsProfession(skill)
    if type(skill) ~= "string" or skill == "" then return false end
    if Crafts.NAMES[skill:lower()] then return true end
    if type(GetProfessions) == "function" and type(GetProfessionInfo) == "function" then
        -- prof1, prof2, archaeology, fishing, cooking (first aid): empty slots are nil
        local list = packed(try(GetProfessions))
        for i = 1, list.n do
            local index = list[i]
            if type(index) == "number" and ns.Safe(try(GetProfessionInfo, index)) == skill then return true end
        end
    end
    return false
end

function Crafts.OnSkill(_, msg)
    msg = ns.Safe(msg)
    local args = ns.Feats.Match(_G.SKILL_RANK_UP, msg)  -- "Your skill in %s has increased to %d."
    if not args then return nil end
    local skill, rank = args[1], tonumber(args[2])
    if not rank or rank <= 0 or rank % Crafts.MARK ~= 0 or not Crafts.IsProfession(skill) then return nil end
    local marks = ns.char.skillMarks
    if type(marks) ~= "table" then marks = {}; ns.char.skillMarks = marks end
    local key = skill .. "|" .. rank
    if marks[key] then return nil end
    marks[key] = true
    return ns.Store.Add("PROFESSION", { skill = skill, rank = rank })
end

------------------------------------------------------------------------
-- Fishing: the odd catches (fish escaped or struck too early: Collectors/Counters.lua)
------------------------------------------------------------------------
Crafts.FISH_JUNK = 0   -- grey: old boots, rusty cans...
Crafts.FISH_RARE = 2   -- green and better: chests, rare fish, trinkets

-- Item of a loot slot: id (nil if unknown), name, quality.
local function lootSlot(slot)
    local _, name, _, currency, quality = try(GetLootSlotInfo, slot)
    if currency or type(name) ~= "string" or name == "" then return nil end
    local link = try(GetLootSlotLink, slot)
    local id = type(link) == "string" and tonumber(link:match("|Hitem:(%d+)")) or nil
    if not id and ns.Loot then
        local q
        id, q = ns.Loot.ByName(name)
        quality = quality or q
    end
    if not quality and id and C_Item then quality = try(C_Item.GetItemQualityByID, id) end
    return id, name, tonumber(quality)
end

function Crafts.OnFishingLoot()
    if not try(IsFishingLoot) then return nil end
    local seen = ns.char.fishSeen
    if type(seen) ~= "table" then seen = {}; ns.char.fishSeen = seen end
    local last
    for slot = 1, try(GetNumLootItems) or 0 do
        local id, name, q = lootSlot(slot)
        local odd = q and (q <= Crafts.FISH_JUNK or q >= Crafts.FISH_RARE)
        local key = id or name
        if odd and key and not seen[key] then
            seen[key] = true
            last = ns.Store.Add("FISH_CATCH", { item = name, id = id, q = q }) or last
        end
    end
    return last
end

------------------------------------------------------------------------
-- Items this character makes (Collectors/Loot.lua): masterpieces
------------------------------------------------------------------------
Crafts.MASTERPIECE = 3   -- rare (blue) and better

Crafts.ORDER_DAYS = 7     -- an item made within these days and handed over is an order
Crafts.TRADE_SLOTS = 6    -- items traded; slot 7 is "will not be traded" (enchanting)
Crafts.COMPLETE_GAP = 5   -- seconds between the trade window closing and "Trade complete"

local function now() return (GetServerTime and GetServerTime()) or time() end

-- Items made lately: { [id or name] = time }, the old ones forgotten.
local function made()
    local list = ns.char.made
    if type(list) ~= "table" then list = {}; ns.char.made = list end
    return list
end

local function remember(key)
    local list, t = made(), now()
    for k, at in pairs(list) do
        if t - at > Crafts.ORDER_DAYS * 86400 then list[k] = nil end
    end
    list[key] = t
end

-- An item made by this character: id and quality may be unknown (nil).
function Crafts.OnCreated(id, name, quality)
    if type(name) ~= "string" then name = nil end
    local key = id or name
    ns.Counters.Bump("crafts")
    if id then remember(id) end
    if name then remember(name) end
    if not key or not quality or quality < Crafts.MASTERPIECE then return nil end
    local seen = ns.char.craftsSeen
    if type(seen) ~= "table" then seen = {}; ns.char.craftsSeen = seen end
    if seen[key] then return nil end
    seen[key] = true
    return ns.Store.Add("CRAFT", { item = name, id = id, q = quality })
end

------------------------------------------------------------------------
-- Orders: what this character made, handed over to a guild member in a trade
------------------------------------------------------------------------
-- While trading with a guild member: { to, live = state, final = state when someone
-- accepted, closed }. A change after an accept resets the accepts, and the window may
-- empty its slots before "Trade complete": the state at the last accept is the one handed over.
local trade

-- The trade partner, if a guild member: their name (without realm), else nil.
local function guildPartner()
    local name = ns.Safe(try(UnitName, "NPC"))
    if type(name) ~= "string" or name == "" then return nil end
    name = name:gsub("%-.*$", "")
    if try(UnitIsInMyGuild, "NPC") then return name end
    local m = ns.Store.FindInRoster(ns.Store.Roster(), ns.Safe(try(UnitGUID, "NPC")), name)
    return m and name or nil
end

function Crafts.OnTradeShow()
    local to = guildPartner()
    trade = to and { to = to } or nil
end

-- What the trade holds right now: { items, enchant, on, money }.
local function tradeState()
    local list, items = made(), {}
    for slot = 1, Crafts.TRADE_SLOTS do
        local name, _, n = try(GetTradePlayerItemInfo, slot)
        if type(name) == "string" and name ~= "" then
            local link = try(GetTradePlayerItemLink, slot)
            local id = type(link) == "string" and tonumber(link:match("|Hitem:(%d+)")) or nil
            if (id and list[id]) or list[name] then
                items[#items + 1] = { item = name, id = id, n = tonumber(n) or 1 }
            end
        end
    end
    local state = { items = items }
    -- their item in the "will not be traded" slot, with the enchantment this character casts
    local on, _, _, _, _, enchant = try(GetTradeTargetItemInfo, Crafts.TRADE_SLOTS + 1)
    if type(enchant) == "string" and enchant ~= "" then
        state.enchant, state.on = enchant, type(on) == "string" and on or nil
    end
    local money = tonumber(try(GetTargetTradeMoney))
    state.money = money and money > 0 and money or nil
    return state
end

function Crafts.OnTradeChanged()
    if trade and not trade.closed then trade.live = tradeState() end
end

function Crafts.OnTradeAccept(_, mine, theirs)
    if not trade or trade.closed then return end
    trade.live = tradeState()
    if mine == 1 or theirs == 1 then trade.final = trade.live else trade.final = nil end
end

function Crafts.OnTradeClosed()
    if trade then trade.closed = GetTime() end
end

-- "Trade complete": the order is delivered.
function Crafts.OnTradeDone()
    local t = trade
    trade = nil
    if not t or (t.closed and GetTime() - t.closed > Crafts.COMPLETE_GAP) then return nil end
    local s = t.final or t.live
    if not s or (#s.items == 0 and not s.enchant) then return nil end
    return ns.Store.Add("CRAFT_ORDER", { to = t.to, items = #s.items > 0 and s.items or nil,
        enchant = s.enchant, on = s.on, money = s.money })
end

function Crafts.OnInfo(_, _, msg)
    msg = ns.Safe(msg)
    if type(msg) ~= "string" then return end
    local isMsg = ns.Counters.IsMsg
    if isMsg(msg, "ERR_TRADE_COMPLETE") then Crafts.OnTradeDone()
    elseif isMsg(msg, "ERR_TRADE_CANCELLED") then trade = nil end
end

function Crafts:OnLogin()
    ns:RegisterGameEvent("CHAT_MSG_SKILL", Crafts.OnSkill)
    ns:RegisterGameEvent("LOOT_OPENED", Crafts.OnFishingLoot)
    ns:RegisterGameEvent("TRADE_SHOW", Crafts.OnTradeShow)
    for _, event in ipairs({ "TRADE_PLAYER_ITEM_CHANGED", "TRADE_TARGET_ITEM_CHANGED", "TRADE_MONEY_CHANGED" }) do
        ns:RegisterGameEvent(event, Crafts.OnTradeChanged)
    end
    ns:RegisterGameEvent("TRADE_ACCEPT_UPDATE", Crafts.OnTradeAccept)
    ns:RegisterGameEvent("TRADE_CLOSED", Crafts.OnTradeClosed)
    ns:RegisterGameEvent("UI_INFO_MESSAGE", Crafts.OnInfo)
    ns:RegisterGameEvent("UI_ERROR_MESSAGE", Crafts.OnInfo)
end
