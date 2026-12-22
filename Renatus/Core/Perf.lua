-- Core/Perf.lua: what Renatus costs, for a member who sees the game stutter
-- (/renatus perf, to be read out or screenshotted to an officer). Kept in memory only.
--   - our own stopwatch around what can be long: each game event, each sync message, the
--     rebuilt data, the window. A name can contain another (a message and the vector it
--     counts): the times do not add up;
--   - the game's own counter (C_AddOnProfiler), that also sees what we do not time.
local _, ns = ...

local Perf = {}
ns.Perf = Perf

Perf.SLOW = 10    -- ms: a noticeable share of a frame (16.7 ms at 60 fps)
Perf.LINES = 8

local stats = {}  -- [name] = { n = calls, slow = calls over SLOW, max = ms, at = date of max }

local function finish(name, started, ...)
    local ms = debugprofilestop() - started
    local s = stats[name]
    if not s then
        s = { n = 0, slow = 0, max = 0 }
        stats[name] = s
    end
    s.n = s.n + 1
    if ms >= Perf.SLOW then s.slow = s.slow + 1 end
    if ms > s.max then s.max, s.at = ms, (GetServerTime and GetServerTime()) or time() end
    return ...
end

-- Calls fn(...) under this name and returns what it returns.
function Perf.Run(name, fn, ...)
    if type(debugprofilestop) ~= "function" then return fn(...) end
    return finish(name, debugprofilestop(), fn(...))
end

function Perf.Reset() stats = {} end

-- The longest first: { { name, n, slow, max, at }, ... }
function Perf.Top()
    local list = {}
    for name, s in pairs(stats) do
        list[#list + 1] = { name = name, n = s.n, slow = s.slow, max = s.max, at = s.at }
    end
    table.sort(list, function(a, b)
        if a.max ~= b.max then return a.max > b.max end
        return a.name < b.name
    end)
    return list
end

-- The game's counter for this session: { peak, over10, over50, over100 }, or nil.
function Perf.Client()
    local api, metric = C_AddOnProfiler, Enum and Enum.AddOnProfilerMetric
    if not (api and api.GetAddOnMetric and metric) then return nil end
    if api.IsEnabled and not ns.Try(api.IsEnabled) then return nil end
    local function get(key) return metric[key] and tonumber(ns.Try(api.GetAddOnMetric, ns.name, metric[key])) end
    local peak = get("PeakTime")
    if not peak then return nil end
    return { peak = peak, over10 = get("CountTimeOver10Ms") or 0, over50 = get("CountTimeOver50Ms") or 0,
        over100 = get("CountTimeOver100Ms") or 0 }
end

function Perf.Print()
    ns.Print("v%s, %d événements | file d'envoi %d", ns.version, ns.Store.Count(), ns.Transport.QueueLength())
    local c = Perf.Client()
    if c then
        ns.Print("selon le jeu, depuis la connexion : pic %.0f ms | images à plus de 10 ms : %d, 50 ms : %d, 100 ms : %d",
            c.peak, c.over10, c.over50, c.over100)
    else
        ns.Print("compteur du jeu indisponible")
    end
    local top = Perf.Top()
    if #top == 0 then ns.Print("aucune mesure") end
    for i = 1, math.min(#top, Perf.LINES) do
        local s = top[i]
        ns.Print("%s : max %.1f ms à %s | %d fois, dont %d à plus de %d ms",
            s.name, s.max, s.at and date("%H:%M:%S", s.at) or "?", s.n, s.slow, Perf.SLOW)
    end
end
