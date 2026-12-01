local addonName, ns = ...

ns.Data = {}
_G.jewilUI_ProfessionLeveler = ns -- handy for /dump while developing

local DB_DEFAULTS = {
    -- items whose crafted output is valued at AH price (minus cut) instead of vendor price
    ahSell = {},
    ahSellSeeded = false,
    -- learned from trainer windows: trainer[prof][recipeKey] = { skill = n, cost = copper }
    trainer = {},
    -- learned from the profession window: yields[prof][recipeKey] = numMade
    yields = {},
    -- per-realm AH order-book depth: ahDepth[realm] = { updatedAt = ts, items = { [itemID] = { t = ts, tiers = { p1, q1, ... } } } }
    ahDepth = {},
    -- per-profession target skill (absent = 300)
    targets = {},
    -- monotonic revision counters for account-wide data (detects stale saved plans across reloads/alts)
    revs = {
        settings = 0,
        trainer = {},
    },
    opts = {
        useBags = true,      -- count reagents in bags/bank as free
        includeBooks = true, -- consider recipes you'd have to buy (priced from AH / vendor)
        includeRep = false,  -- consider recipes that need reputation
        avoidGreen = true,   -- don't plan green crafts unless nothing else covers a skill point
        maxAgeDays = 3,      -- ignore AH prices older than this many days
        thinRatio = 0.5,     -- flag a reagent when the plan needs more than this share of the listed supply
        unknownQtyCap = 1,   -- conservative AH supply cap when Auctionator has a price but no listed quantity
        ahCut = 0.05,
    },
}

local CHAR_DEFAULTS = {
    plans = {},   -- plans[prof] = the last plan built (kept until Re-plan)
    known = {},   -- known[prof][recipeKey] = true
    planned = {}, -- planned[prof][recipeKey] = true: recipes the player intends to obtain
}

local function applyDefaults(dst, src)
    for k, v in pairs(src) do
        if dst[k] == nil then
            dst[k] = type(v) == "table" and CopyTable(v) or v
        elseif type(v) == "table" and type(dst[k]) == "table" then
            applyDefaults(dst[k], v)
        end
    end
end

ns.PROFESSIONS = { "alchemy", "blacksmithing", "enchanting", "engineering", "leatherworking", "tailoring", "cooking" }
ns.PROF_NAMES = {
    alchemy = "Alchemy", blacksmithing = "Blacksmithing", enchanting = "Enchanting", engineering = "Engineering",
    leatherworking = "Leatherworking", tailoring = "Tailoring", cooking = "Cooking",
}
ns.MAX_SKILL = 300

function ns.Print(...)
    print("|cff66ccffProfession Leveler|r:", ...)
end

function ns.RealmKey()
    if Auctionator and Auctionator.Variables and Auctionator.Variables.GetConnectedRealmRoot then
        local ok, root = pcall(Auctionator.Variables.GetConnectedRealmRoot)
        if ok and type(root) == "string" and root ~= "" then return root end
    end
    if GetRealmName then
        local name = GetRealmName()
        if type(name) == "string" and name ~= "" then return name end
    end
    return "default"
end

function ns.RecipeKey(rec)
    return rec.sp and ("s:" .. rec.sp) or ("i:" .. rec.i)
end

-- Map legacy "i:<itemID>" recipe keys to their new "s:<spellID>" keys when unambiguous.
local function legacyItemKeyMap(prof)
    local counts, byItem = {}, {}
    for _, rec in ipairs(ns.Data.recipes[prof] or {}) do
        if rec.i then
            counts[rec.i] = (counts[rec.i] or 0) + 1
            byItem[rec.i] = rec
        end
    end
    local map, known = {}, {}
    for itemID, n in pairs(counts) do
        local oldKey = "i:" .. itemID
        known[oldKey] = true
        if n == 1 then
            local newKey = ns.RecipeKey(byItem[itemID])
            if newKey ~= oldKey then map[oldKey] = newKey end
        end
    end
    return map, known
end

local function migrateRecipeKeys(rootTbl)
    if type(rootTbl) ~= "table" then return end
    for prof, tbl in pairs(rootTbl) do
        if type(tbl) == "table" and ns.Data.recipes[prof] then
            local oldKeys
            for k in pairs(tbl) do
                if type(k) == "string" and k:sub(1, 2) == "i:" then
                    oldKeys = oldKeys or {}
                    oldKeys[#oldKeys + 1] = k
                end
            end
            if oldKeys then
                local map, known = legacyItemKeyMap(prof)
                for _, oldKey in ipairs(oldKeys) do
                    local newKey = map[oldKey]
                    if newKey then
                        if tbl[newKey] == nil then tbl[newKey] = tbl[oldKey] end
                        tbl[oldKey] = nil
                    elseif known[oldKey] then
                        -- Ambiguous legacy key (multiple recipes make this item): drop it.
                        tbl[oldKey] = nil
                    end
                end
            end
        end
    end
end

local function nameMatches(a, b)
    return type(a) == "string" and a ~= "" and (a == b or a:lower() == b:lower())
end

-- Profession key from a skill line id or an English/localized profession name.
function ns.ProfKey(lineOrName)
    if type(lineOrName) == "number" then
        for key, line in pairs(ns.Data.skillLines) do
            if line == lineOrName then return key end
        end
    elseif type(lineOrName) == "string" and lineOrName ~= "" then
        local lower = lineOrName:lower()
        local n = lower:gsub("[%s%-]", "")
        if ns.Data.recipes[n] then return n end
        for key, name in pairs(ns.PROF_NAMES) do
            if name:lower() == lower then return key end
        end
        local getDisplay = C_TradeSkillUI and C_TradeSkillUI.GetTradeSkillDisplayName
        if getDisplay then
            for key, line in pairs(ns.Data.skillLines) do
                local ok, display = pcall(getDisplay, line)
                if ok and nameMatches(display, lineOrName) then return key end
            end
        end
        if GetProfessions and GetProfessionInfo then
            for _, idx in pairs({ GetProfessions() }) do
                if idx then
                    local name, _, _, _, _, _, line = GetProfessionInfo(idx)
                    if line and nameMatches(name, lineOrName) then
                        local key = ns.ProfKey(line)
                        if key then return key end
                    end
                end
            end
        end
    end
end

-- Current skill and max skill for a profession on this character (nil if not learned).
function ns.CharSkill(prof)
    if GetProfessions and GetProfessionInfo then
        for _, idx in pairs({ GetProfessions() }) do
            if idx then
                local name, _, rank, maxRank, _, _, line = GetProfessionInfo(idx)
                if ns.ProfKey(line) == prof or ns.ProfKey(name) == prof then
                    return rank, maxRank
                end
            end
        end
    end
    if GetNumSkillLines and GetSkillLineInfo then
        for i = 1, GetNumSkillLines() do
            local name, isHeader, _, rank, _, _, maxRank = GetSkillLineInfo(i)
            if not isHeader and ns.ProfKey(name) == prof then return rank, maxRank end
        end
    end
end

local frame = CreateFrame("Frame")
ns.EventFrame = frame
local handlers = {}
function ns.On(event, fn)
    handlers[event] = handlers[event] or {}
    table.insert(handlers[event], fn)
    frame:RegisterEvent(event)
end
frame:SetScript("OnEvent", function(_, event, ...)
    for _, fn in ipairs(handlers[event] or {}) do
        local ok, err = pcall(fn, ...)
        if not ok then geterrorhandler()(err) end
    end
end)

ns.On("ADDON_LOADED", function(name)
    if name ~= addonName then return end
    jewilUI_ProfessionLevelerDB = jewilUI_ProfessionLevelerDB or {}
    jewilUI_ProfessionLevelerCharDB = jewilUI_ProfessionLevelerCharDB or {}
    applyDefaults(jewilUI_ProfessionLevelerDB, DB_DEFAULTS)
    applyDefaults(jewilUI_ProfessionLevelerCharDB, CHAR_DEFAULTS)
    ns.db, ns.cdb = jewilUI_ProfessionLevelerDB, jewilUI_ProfessionLevelerCharDB

    migrateRecipeKeys(ns.db.trainer)
    migrateRecipeKeys(ns.db.yields)
    migrateRecipeKeys(ns.cdb.known)
    migrateRecipeKeys(ns.cdb.planned)
    for prof, known in pairs(ns.cdb.known) do
        local planned = ns.cdb.planned[prof]
        if type(known) == "table" and type(planned) == "table" then
            for key in pairs(known) do planned[key] = nil end
        end
    end

    if not ns.db.ahSellSeeded then
        -- Items known to sell on the AH during levelling. Add more with /cp ahsell add <item>.
        local seed = { ["Hillman's Cloak"] = true }
        for _, list in pairs(ns.Data.recipes) do
            for _, rec in ipairs(list) do
                if rec.i and seed[rec.n] then ns.db.ahSell[rec.i] = true end
            end
        end
        ns.db.ahSellSeeded = true
    end
end)

function ns.Revs()
    ns.db = ns.db or {}
    if type(ns.db.revs) ~= "table" then ns.db.revs = {} end
    if type(ns.db.revs.settings) ~= "number" then ns.db.revs.settings = 0 end
    if type(ns.db.revs.trainer) ~= "table" then ns.db.revs.trainer = {} end
    return ns.db.revs
end

function ns.Planned(prof)
    ns.cdb.planned[prof] = ns.cdb.planned[prof] or {}
    return ns.cdb.planned[prof]
end

-- Debounced callback helper.
function ns.Debounce(delay, fn)
    local pending = false
    return function()
        if pending then return end
        pending = true
        C_Timer.After(delay, function()
            pending = false
            fn()
        end)
    end
end

local function itemFromArg(arg)
    if not arg then return end
    local id = tonumber(arg) or tonumber(arg:match("item:(%d+)"))
    if id then return id end
    local lower = arg:lower()
    for _, list in pairs(ns.Data.recipes) do
        for _, rec in ipairs(list) do
            if rec.i and rec.n:lower() == lower then return rec.i end
        end
    end
end

local HELP = {
    "/cp - toggle the planner window",
    "/cp <profession> [start] [target] - plan a profession (e.g. /cp tailoring 120 250)",
    "/cp ahsell add|remove <item link, id or name> - value a crafted item at AH price",
    "/cp ahsell list",
    "/cp opt bags|books|rep|green on|off - count bag items as free / buy recipes / allow reputation recipes / allow green crafts",
}

SLASH_JEWILUI_PROFESSIONLEVELER1 = "/cp"
SLASH_JEWILUI_PROFESSIONLEVELER2 = "/cheapprof"
SlashCmdList.JEWILUI_PROFESSIONLEVELER = function(msg)
    msg = strtrim(msg or "")
    local cmd, rest = msg:match("^(%S*)%s*(.-)$")
    cmd = cmd:lower()
    if cmd == "" then
        ns.UI.Toggle()
    elseif cmd == "help" then
        for _, l in ipairs(HELP) do ns.Print(l) end
    elseif cmd == "ahsell" then
        local sub, arg = rest:match("^(%S*)%s*(.-)$")
        sub = sub:lower()
        if sub == "list" or sub == "" then
            ns.Print("Valued at AH price:")
            for id in pairs(ns.db.ahSell) do ns.Print("  ", ns.Prices.ItemName(id), "(" .. id .. ")") end
        elseif sub == "add" or sub == "remove" then
            if arg == "" then return ns.Print("Usage: /cp ahsell add|remove <item link, id or name>") end
            local id = itemFromArg(arg)
            if not id then return ns.Print("Unknown item:", arg) end
            ns.db.ahSell[id] = (sub == "add") or nil
            ns.Print(sub == "add" and "Added" or "Removed", ns.Prices.ItemName(id))
            ns.UI.SettingsChanged()
        else
            ns.Print("Usage: /cp ahsell list | /cp ahsell add|remove <item link, id or name>")
        end
    elseif cmd == "opt" then
        local name, val = rest:match("^(%S+)%s+(%S+)$")
        local map = { bags = "useBags", books = "includeBooks", rep = "includeRep", green = "avoidGreen" }
        local v = val and val:lower()
        if not (name and map[name:lower()] and (v == "on" or v == "off")) then
            return ns.Print("Usage: /cp opt bags|books|rep|green on|off")
        end
        local on = v == "on"
        if name:lower() == "green" then on = not on end -- "green on" = allow green crafts
        ns.db.opts[map[name:lower()]] = on
        ns.Print(name, "=", v)
        ns.UI.SettingsChanged()
    else
        local prof = ns.ProfKey(cmd)
        if not prof then
            for _, l in ipairs(HELP) do ns.Print(l) end
            return
        end
        local a, b = rest:match("^(%S*)%s*(%S*)")
        ns.UI.Show(prof, tonumber(a), tonumber(b))
    end
end
