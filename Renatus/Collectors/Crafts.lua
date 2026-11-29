-- Collectors/Crafts.lua: professions, primary and secondary (fishing, cooking, first aid).
--   PROFESSION    a profession reaching a mark (75, 150, 225, 300...): p.skill, p.rank
--   FISH_CATCH    first time this character fishes up an odd item: junk (grey, an old boot)
--                 or better than a plain fish (green and up): p.item, p.id, p.q
--   CRAFT         first time this character makes a rare item (blue or better), a
--                 masterpiece: p.item, p.id, p.q ("You create: %s.", from Collectors/Loot.lua)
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

-- An item made by this character: id and quality may be unknown (nil).
function Crafts.OnCreated(id, name, quality)
    if type(name) ~= "string" then name = nil end
    local key = id or name
    if not key or not quality or quality < Crafts.MASTERPIECE then return nil end
    local seen = ns.char.craftsSeen
    if type(seen) ~= "table" then seen = {}; ns.char.craftsSeen = seen end
    if seen[key] then return nil end
    seen[key] = true
    return ns.Store.Add("CRAFT", { item = name, id = id, q = quality })
end

function Crafts:OnLogin()
    ns:RegisterGameEvent("CHAT_MSG_SKILL", Crafts.OnSkill)
    ns:RegisterGameEvent("LOOT_OPENED", Crafts.OnFishingLoot)
end
