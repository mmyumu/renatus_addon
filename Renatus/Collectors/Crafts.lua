-- Collectors/Crafts.lua: professions, primary and secondary (fishing, cooking, first aid).
--   PROFESSION    a profession reaching a mark (75, 150, 225, 300...): p.skill, p.rank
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

function Crafts:OnLogin()
    ns:RegisterGameEvent("CHAT_MSG_SKILL", Crafts.OnSkill)
end
