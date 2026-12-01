-- Baseline test suite for jewilUI_ProfessionLeveler.
--
-- Usage:
--   lua5.1 Tools/dev/test.lua              -- run all tests
--   lua5.1 Tools/dev/test.lua planner      -- run tests whose name matches "planner"
--
-- Add 1-2 regression tests here whenever tackling an item from ISSUES.md.
local root = (debug.getinfo(1, "S").source:sub(2):match("^(.*)/Tools/dev/") or ".") .. "/"
local filter = arg[1] and arg[1]:lower()

-- Minimal test harness -----------------------------------------------------
local passed, failed, skipped = 0, 0, 0
local failures = {}

local function eq(got, want, msg)
    if got ~= want then
        error(("%s: expected %s, got %s"):format(msg or "eq", tostring(want), tostring(got)), 2)
    end
end

local function near(got, want, tol, msg)
    if type(got) ~= "number" or math.abs(got - want) > (tol or 1e-4) then
        error(("%s: expected ~%s, got %s"):format(msg or "near", tostring(want), tostring(got)), 2)
    end
end

local function ok(cond, msg)
    if not cond then error(msg or "assertion failed", 2) end
end

local function stripColor(s)
    return (tostring(s):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
end

-- WoW & Auctionator stubs --------------------------------------------------
local noop = function() end
local function stubObject(frameType, name, parent)
    local scripts = {}
    local obj = {
        scripts = scripts,
        _type = frameType,
        _name = name,
        _parent = parent,
        _shown = true,
        _w = 660,
        _h = 600,
        _text = "",
        _checked = false,
        _val = 0,
        _min = 0,
        _max = 0,
    }
    local methods = {
        SetScript = function(self, ev, fn) scripts[ev] = fn end,
        GetScript = function(self, ev) return scripts[ev] end,
        HookScript = function(self, ev, fn)
            local prev = scripts[ev]
            scripts[ev] = prev and function(...) prev(...) fn(...) end or fn
        end,
        GetParent = function(self) return self._parent end,
        Show = function(self)
            self._shown = true
            if scripts.OnShow then scripts.OnShow(self) end
        end,
        Hide = function(self) self._shown = false end,
        SetShown = function(self, b) self._shown = b and true or false end,
        IsShown = function(self) return self._shown end,
        SetSize = function(self, w, h) self._w, self._h = w, h end,
        SetWidth = function(self, w) self._w = w end,
        SetHeight = function(self, h) self._h = h end,
        GetWidth = function(self) return self._w end,
        GetHeight = function(self) return self._h end,
        GetLeft = function() return 0 end,
        GetTop = function() return 0 end,
        SetText = function(self, s)
            self._text = tostring(s or "")
            if self._type == "EditBox" and scripts.OnTextChanged then
                scripts.OnTextChanged(self, false)
            end
        end,
        GetText = function(self) return self._text end,
        SetChecked = function(self, v) self._checked = v and true or false end,
        GetChecked = function(self) return self._checked end,
        SetValue = function(self, v) self._val = v end,
        GetValue = function(self) return self._val end,
        SetMinMaxValues = function(self, lo, hi) self._min, self._max = lo, hi end,
        GetMinMaxValues = function(self) return self._min, self._max end,
        IsMouseOver = function() return false end,
        HasFocus = function() return false end,
        SetFont = function() return true end,
        GetStringWidth = function() return 50 end,
        GetStringHeight = function() return 14 end,
        CreateTexture = function(self) return stubObject("Texture", nil, self) end,
        CreateFontString = function(self) return stubObject("FontString", nil, self) end,
    }
    return setmetatable(obj, {
        __index = function(_, k)
            if methods[k] ~= nil then return methods[k] end
            if type(k) == "string" and k:match("^[A-Z]") then return noop end
        end,
    })
end

local frames = {}
function CreateFrame(frameType, name, parent)
    local f = stubObject(frameType, name, parent)
    frames[#frames + 1] = f
    return f
end
function CreateFont(name) return stubObject("Font", name) end
function IsControlKeyDown() return false end
function IsShiftKeyDown() return false end
C_Timer = { After = function(_, fn) fn() end }
function CopyTable(t) local r = {} for k, v in pairs(t) do r[k] = type(v) == "table" and CopyTable(v) or v end return r end
function strtrim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
function geterrorhandler() return function(e) error("ADDON ERROR: " .. tostring(e)) end end
function debugprofilestop() return os.clock() * 1000 end
function tinsert(t, v) table.insert(t, v) end
date = os.date
UISpecialFrames, SlashCmdList, UIParent = {}, {}, {}

-- Mutable mock state reset before each test
local fakeNow = 1700000000
local mockBags = {}
local mockSellPrice = {}
local mockItemName = {}
local mockAucPrice, mockAucAge, mockAucQty, mockVendor = {}, {}, {}, {}
local mockTrainerServices = {}
local mockTradeSkill = { prof = nil, profID = nil, linked = false, recipes = {} }
local mockCharProfs = {}
local mockSkillLines = {}
local mockDisplayNames = {}
local mockSpellName = {}
local mockTrainerTooltips = {}
local prints = {}
local mockTooltip = { lines = {}, itemID = nil, shown = false }
local mockShoppingLists = {}
local mockConvertedTerms = {}
local mockCommodityResults = {}
local mockAucConfig = { replicate_scan_3 = true }
local mockItemResults = {}
local mockEventBusListeners = {}

GameTooltip = {
    SetOwner = function() mockTooltip.lines = {}; mockTooltip.itemID = nil end,
    SetItemByID = function(_, id) mockTooltip.itemID = id end,
    AddLine = function(_, text) mockTooltip.lines[#mockTooltip.lines + 1] = tostring(text) end,
    AddDoubleLine = function(_, l, r) mockTooltip.lines[#mockTooltip.lines + 1] = tostring(l) .. " | " .. tostring(r) end,
    Show = function() mockTooltip.shown = true end,
    Hide = function() mockTooltip.shown = false end,
}

function time() return fakeNow end

-- Silence addon chat prints during tests (still captured in `prints`)
local realPrint = print
print = function(...)
    local t = {}
    for i = 1, select("#", ...) do t[i] = tostring(select(i, ...)) end
    prints[#prints + 1] = table.concat(t, "\t")
end

C_Item = {
    GetItemInfo = function(id)
        local n, sell = mockItemName[id], mockSellPrice[id]
        if n == nil and sell == nil then return nil end
        return n or ("item:" .. id), nil, nil, nil, nil, nil, nil, nil, nil, nil, sell or 0
    end,
    GetItemCount = function(id) return mockBags[id] or 0 end,
    RequestLoadItemDataByID = noop,
}

Enum = {
    TooltipDataType = {
        Item = 0,
        Spell = 1,
    },
}

C_TooltipInfo = {
    GetTrainerService = function(i) return mockTrainerTooltips[i] end,
}

C_Spell = {
    GetSpellName = function(id) return mockSpellName[id] end,
}

C_TradeSkillUI = {
    IsTradeSkillLinked = function() return mockTradeSkill.linked end,
    IsNPCCrafting = function() return false end,
    IsTradeSkillGuild = function() return false end,
    GetTradeSkillDisplayName = function(line) return mockDisplayNames[line] end,
    GetBaseProfessionInfo = function()
        if not mockTradeSkill.prof and not mockTradeSkill.profID then return nil end
        return { professionID = mockTradeSkill.profID, professionName = mockTradeSkill.prof }
    end,
    GetAllRecipeIDs = function()
        local ids = {}
        for id in pairs(mockTradeSkill.recipes) do ids[#ids + 1] = id end
        return ids
    end,
    GetRecipeInfo = function(id)
        local r = mockTradeSkill.recipes[id]
        return r and { name = r.name, learned = r.learned } or nil
    end,
    GetRecipeSchematic = function(id)
        local r = mockTradeSkill.recipes[id]
        if not r then return nil end
        local qMin = r.yieldMin or r.yield or 1
        local qMax = r.yieldMax or r.yield or qMin
        return { outputItemID = r.item, quantityMin = qMin, quantityMax = qMax }
    end,
}

function GetProfessions()
    if #mockCharProfs == 0 then return end
    local idxs = {}
    for i = 1, #mockCharProfs do idxs[i] = i end
    return unpack(idxs)
end
function GetProfessionInfo(idx)
    local p = mockCharProfs[idx]
    if not p then return end
    return p.name, nil, p.rank, p.maxRank, nil, nil, p.line
end
function GetNumSkillLines() return #mockSkillLines end
function GetSkillLineInfo(i)
    local s = mockSkillLines[i]
    if not s then return end
    return s.name, s.isHeader or false, true, s.rank or 0, 0, 0, s.maxRank or 0
end

function GetNumTrainerServices() return #mockTrainerServices end
function GetTrainerServiceInfo(i) local s = mockTrainerServices[i] return s and s.name end
function GetTrainerServiceSkillReq(i) local s = mockTrainerServices[i] return s and s.skill, s and s.rank end
function GetTrainerServiceSkillLine(i) local s = mockTrainerServices[i] return s and s.skillLine end
function GetTrainerServiceCost(i) local s = mockTrainerServices[i] return s and s.cost end
function GetTrainerServiceItemLink(i) local s = mockTrainerServices[i] return s and s.link end

function GetRealmName() return "TestRealm" end

C_AuctionHouse = {
    HasFullCommoditySearchResults = function(itemID)
        return mockCommodityResults[itemID] ~= nil
    end,
    GetNumCommoditySearchResults = function(itemID)
        local list = mockCommodityResults[itemID]
        return list and #list or 0
    end,
    GetCommoditySearchResultInfo = function(itemID, i)
        local list = mockCommodityResults[itemID]
        return list and list[i] or nil
    end,
    HasFullItemSearchResults = function(itemKey)
        local id = itemKey and itemKey.itemID
        return id ~= nil and mockItemResults[id] ~= nil
    end,
    GetNumItemSearchResults = function(itemKey)
        local id = itemKey and itemKey.itemID
        local list = id and mockItemResults[id]
        return list and #list or 0
    end,
    GetItemSearchResultInfo = function(itemKey, i)
        local id = itemKey and itemKey.itemID
        local list = id and mockItemResults[id]
        return list and list[i] or nil
    end,
}

Auctionator = {
    SavedState = {},
    Constants = { IsLegacyAH = false },
    Config = {
        Options = { REPLICATE_SCAN = "replicate_scan_3" },
        Get = function(opt) return mockAucConfig[opt] end,
        Set = function(opt, val) mockAucConfig[opt] = val end,
    },
    FullScan = {
        Events = {
            ScanComplete = "replicate_scan_complete",
        },
    },
    IncrementalScan = {
        Events = {
            ScanComplete = "full_incremental_scan_complete",
        },
    },
    EventBus = {
        Register = function(_, listener, events)
            for _, ev in ipairs(events) do
                mockEventBusListeners[ev] = mockEventBusListeners[ev] or {}
                table.insert(mockEventBusListeners[ev], listener)
            end
        end,
        Fire = function(_, _, ev, ...)
            for _, l in ipairs(mockEventBusListeners[ev] or {}) do
                l:ReceiveEvent(ev, ...)
            end
        end,
    },
    API = { v1 = {
        GetAuctionPriceByItemID = function(_, id) return mockAucPrice[id] end,
        GetAuctionAgeByItemID = function(_, id) return mockAucAge[id] or 0 end,
        GetVendorPriceByItemID = function(_, id) return mockVendor[id] end,
        ConvertToSearchString = function(callerID, term)
            assert(type(callerID) == "string" and callerID ~= "", "ConvertToSearchString requires callerID")
            assert(type(term) == "table" and type(term.searchString) == "string", "ConvertToSearchString requires term.searchString")
            mockConvertedTerms[#mockConvertedTerms + 1] = CopyTable(term)
            local q = term.isExact and ("\"" .. term.searchString .. "\"") or term.searchString
            local qty = (term.quantity and term.quantity ~= 0) and tostring(term.quantity) or ""
            return table.concat({
                q, term.categoryKey or "",
                tostring(term.minItemLevel or ""), tostring(term.maxItemLevel or ""),
                tostring(term.minLevel or ""), tostring(term.maxLevel or ""),
                tostring(term.minCraftedLevel or ""), tostring(term.maxCraftedLevel or ""),
                tostring(term.minPrice and (term.minPrice / 10000) or ""),
                tostring(term.maxPrice and (term.maxPrice / 10000) or ""),
                tostring(term.quality or ""), tostring(term.tier or "#"),
                tostring(term.expansion or ""), qty,
            }, ";")
        end,
        CreateShoppingList = function(callerID, name, searchStrings)
            assert(type(callerID) == "string" and callerID ~= "", "CreateShoppingList requires callerID")
            assert(type(name) == "string" and name ~= "", "CreateShoppingList requires name")
            assert(type(searchStrings) == "table", "CreateShoppingList requires searchStrings table")
            mockShoppingLists[#mockShoppingLists + 1] = {
                callerID = callerID,
                name = name,
                items = CopyTable(searchStrings),
            }
        end,
    } },
    Database = {
        GetPriceHistory = function(_, key)
            local q = mockAucQty[tonumber(key)]
            return q and { { available = q } } or {}
        end,
    },
}

-- Load addon files once ----------------------------------------------------
local ns = {}
local ADDON_FILES = {
    "Core.lua", "Data/Recipes.lua", "Data/TrainerData.lua",
    "Data/VendorSeed.lua", "Data/RequiredTools.lua",
    "Prices.lua", "Scan.lua", "Planner.lua", "Skin.lua", "UI.lua",
}
for _, file in ipairs(ADDON_FILES) do
    local chunk = assert(loadfile(root .. file))
    chunk("jewilUI_ProfessionLeveler", ns)
end
local onEvent = frames[1].scripts.OnEvent
onEvent(frames[1], "ADDON_LOADED", "jewilUI_ProfessionLeveler")

-- Helpers ------------------------------------------------------------------
local function resetEnv()
    fakeNow = 1700000000
    mockBags, mockSellPrice, mockItemName = {}, {}, {}
    mockAucPrice, mockAucAge, mockAucQty, mockVendor = {}, {}, {}, {}
    mockTrainerServices = {}
    mockTradeSkill = { prof = nil, profID = nil, linked = false, recipes = {} }
    mockCharProfs = {}
    mockSkillLines = {}
    mockDisplayNames = {}
    mockSpellName = {}
    mockTrainerTooltips = {}
    prints = {}
    mockTooltip = { lines = {}, itemID = nil, shown = false }
    mockShoppingLists = {}
    mockConvertedTerms = {}
    mockCommodityResults = {}
    mockItemResults = {}
    Auctionator.SavedState = {}
    Auctionator.Constants.IsLegacyAH = false
    mockAucConfig = { replicate_scan_3 = true }
    jewilUI_ProfessionLevelerDB = nil
    jewilUI_ProfessionLevelerCharDB = nil
    if ns.UI and ns.UI._live then
        for k in pairs(ns.UI._live) do ns.UI._live[k] = nil end
    end
    for _, f in ipairs(frames) do
        if f._name == "jewilUI_ProfessionLevelerFrame" then f:Hide() end
    end
    onEvent(frames[1], "ADDON_LOADED", "jewilUI_ProfessionLeveler")
end

local function test(name, fn)
    if filter and not name:lower():find(filter, 1, true) then
        skipped = skipped + 1
        return
    end
    resetEnv()
    local success, err = pcall(fn)
    if success then
        passed = passed + 1
        realPrint("  PASS  " .. name)
    else
        failed = failed + 1
        failures[#failures + 1] = { name = name, err = err }
        realPrint("  FAIL  " .. name .. "\n        " .. tostring(err))
    end
end

local function allKnownItems()
    local items, books = {}, {}
    for _, list in pairs(ns.Data.recipes) do
        for _, rec in ipairs(list) do
            if rec.i then items[rec.i] = true end
            if rec.book then items[rec.book] = true; books[rec.book] = true end
            for j = 1, #rec.rg, 2 do items[rec.rg[j]] = true end
        end
    end
    for _, defs in pairs(ns.Data.requiredTools or {}) do
        for _, def in ipairs(defs) do items[def.item] = true end
    end
    return items, books
end

local function setAH(id, price, qty, age)
    mockAucPrice[id] = price
    mockAucQty[id] = qty
    mockAucAge[id] = age or 0
end

local function findShopRow(plan, itemID)
    for _, r in ipairs(plan.shopping) do
        if r.item == itemID then return r end
    end
end

local function findRecipe(prof, name)
    for _, rec in ipairs(ns.Data.recipes[prof]) do
        if rec.n == name then return rec end
    end
end

-- =========================================================================
-- 1. Core helpers, character skill & slash commands
-- =========================================================================
test("core: ProfKey, RecipeKey, CharSkill, and default seed", function()
    eq(ns.ProfKey(197), "tailoring", "skill line id -> key")
    eq(ns.ProfKey("Leatherworking"), "leatherworking", "display name -> key")
    eq(ns.ProfKey("blacksmithing"), "blacksmithing", "slug -> key")
    eq(ns.ProfKey("nonexistent"), nil, "unknown returns nil")

    eq(ns.RecipeKey({ i = 2996 }), "i:2996", "item recipe key")
    eq(ns.RecipeKey({ sp = 7418 }), "s:7418", "spell recipe key")

    -- Default ahSell seed includes Hillman's Cloak
    local cloak = assert(findRecipe("leatherworking", "Hillman's Cloak"))
    eq(ns.db.ahSell[cloak.i], true, "Hillman's Cloak seeded in ahSell")

    -- CharSkill reads GetProfessions / GetProfessionInfo
    eq(ns.CharSkill("tailoring"), nil, "unlearned profession returns nil")
    mockCharProfs = { { name = "Tailoring", rank = 135, maxRank = 225, line = 197 } }
    local rank, maxRank = ns.CharSkill("tailoring")
    eq(rank, 135, "rank")
    eq(maxRank, 225, "maxRank")
end)

test("core: slash commands toggle options and manage ahSell", function()
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt bags off")
    eq(ns.db.opts.useBags, false, "bags off")
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt books off")
    eq(ns.db.opts.includeBooks, false, "books off")
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt rep on")
    eq(ns.db.opts.includeRep, true, "rep on")
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt green on")
    eq(ns.db.opts.avoidGreen, false, "green on => avoidGreen false")
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt green off")
    eq(ns.db.opts.avoidGreen, true, "green off => avoidGreen true")

    SlashCmdList.JEWILUI_PROFESSIONLEVELER("ahsell add 2996")
    eq(ns.db.ahSell[2996], true, "ahsell add by id")
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("ahsell remove 2996")
    eq(ns.db.ahSell[2996], nil, "ahsell remove by id")
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("ahsell add Bolt of Linen Cloth")
    eq(ns.db.ahSell[2996], true, "ahsell add by item name")
end)

-- =========================================================================
-- 2. Prices
-- =========================================================================
test("prices: Money, Vendor seed vs Auctionator, Bags vs Owned, SaleValue, AH", function()
    eq(stripColor(ns.Prices.Money(45)), "45c", "copper only")
    eq(stripColor(ns.Prices.Money(205)), "2s 05c", "silver + copper")
    eq(stripColor(ns.Prices.Money(12345)), "1g 23s", "gold + silver")
    eq(stripColor(ns.Prices.Money(-10500)), "-1g 05s", "negative gold")

    -- Vendor seed fallback vs Auctionator vendor override
    local p, seed = ns.Prices.Vendor(2320) -- Coarse Thread seed = 10c
    eq(p, 10, "vendor seed price")
    eq(seed, true, "marked as seed")
    mockVendor[2320] = 9
    p, seed = ns.Prices.Vendor(2320)
    eq(p, 9, "Auctionator vendor price wins over seed")
    eq(seed, false, "not seed")

    -- Bags respect useBags; Owned ignores useBags
    mockBags[2589] = 42
    eq(ns.Prices.Bags(2589), 42, "Bags returns count when useBags=true")
    ns.db.opts.useBags = false
    eq(ns.Prices.Bags(2589), 0, "Bags returns 0 when useBags=false")
    eq(ns.Prices.Owned(2589), 42, "Owned ignores useBags")

    -- AH price, age, qty, and staleness filter
    setAH(2589, 150, 80, 1)
    local ap, age, qty = ns.Prices.AH(2589)
    eq(ap, 150, "AH price")
    eq(age, 1, "AH age")
    eq(qty, 80, "AH qty from GetPriceHistory")
    mockAucAge[2589] = ns.db.opts.maxAgeDays + 1
    eq(ns.Prices.AH(2589), nil, "stale AH price ignored")

    -- SaleValue: vendor by default, AH minus cut when on ahSell
    mockSellPrice[2996] = 100
    setAH(2996, 1000, 20, 0)
    local v, src = ns.Prices.SaleValue(2996)
    eq(v, 100, "defaults to vendor sell price")
    eq(src, "vendor", "src = vendor")
    ns.db.ahSell[2996] = true
    local info
    v, src, info = ns.Prices.SaleValue(2996)
    eq(v, 950, "ahSell applies 5% cut")
    eq(src, "ah", "src = ah")
    eq(info.ah, 1000, "sale info preserves raw AH price")
    eq(info.vendor, 100, "sale info preserves vendor price")
end)

-- =========================================================================
-- 3. Scanning (tradeskill window & trainer window)
-- =========================================================================
test("scan: TradeSkill records known recipes & multi-yields, ignores linked windows", function()
    local bolt = assert(findRecipe("tailoring", "Bolt of Linen Cloth"))
    local bag = assert(findRecipe("tailoring", "Linen Bag"))
    mockTradeSkill = {
        prof = "Tailoring",
        linked = false,
        recipes = {
            [1001] = { name = "Bolt of Linen Cloth", item = bolt.i, learned = true, yield = 1 },
            [1002] = { name = "Linen Bag", item = bag.i, learned = false, yield = 2 },
        },
    }
    ns.Scan.TradeSkill()
    eq(ns.cdb.known.tailoring[ns.RecipeKey(bolt)], true, "learned recipe recorded")
    eq(ns.cdb.known.tailoring[ns.RecipeKey(bag)], nil, "unlearned recipe not marked known")
    eq(ns.db.yields.tailoring[ns.RecipeKey(bolt)], nil, "yield 1 not stored redundantly")
    eq(ns.db.yields.tailoring[ns.RecipeKey(bag)], 2, "yield > 1 recorded")

    -- Linked tradeskill window (e.g. guildmate's chat link) must NOT overwrite known
    mockTradeSkill.linked = true
    mockTradeSkill.recipes = { [1002] = { name = "Linen Bag", item = bag.i, learned = true } }
    ns.Scan.TradeSkill()
    eq(ns.cdb.known.tailoring[ns.RecipeKey(bolt)], true, "linked window ignored")
    eq(ns.cdb.known.tailoring[ns.RecipeKey(bag)], nil, "linked window did not leak")
end)

test("scan: Trainer records exact learn levels and fees", function()
    local bag = assert(findRecipe("tailoring", "Linen Bag"))
    mockTrainerServices = {
        { name = "Linen Bag", skill = "Tailoring", rank = 45, cost = 150 },
    }
    ns.Scan.Trainer()
    local info = ns.db.trainer.tailoring and ns.db.trainer.tailoring[ns.RecipeKey(bag)]
    ok(info, "recorded in ns.db.trainer")
    eq(info.skill, 45, "learn level recorded")
    eq(info.cost, 150, "trainer cost recorded")
    local learn, exact = ns.Planner.LearnLevel("tailoring", bag)
    eq(learn, 45, "LearnLevel uses scanned trainer skill")
    eq(exact, true, "marked exact")
end)

-- =========================================================================
-- 4. Planner: chance curve, acquisition, Pass 1, Pass 2, bags, tools, sales
-- =========================================================================
test("planner: Chance curve handles orange, yellow, green, grey, and yellow==grey", function()
    local rec = { k = { 10, 50, 70, 90 } }
    eq(ns.Planner.Chance(rec, 10), 1, "orange = 100%")
    eq(ns.Planner.Chance(rec, 49), 1, "just below yellow = 100%")
    eq(ns.Planner.Chance(rec, 50), 1, "at yellow = 100%")
    near(ns.Planner.Chance(rec, 70), 0.5, 1e-6, "halfway = 50%")
    eq(ns.Planner.Chance(rec, 90), 0, "at grey = 0%")
    eq(ns.Planner.Chance(rec, 120), 0, "above grey = 0%")

    local flat = { k = { 200, 205, 205, 205 } }
    eq(ns.Planner.Chance(flat, 204), 1, "yellow==grey below threshold = 100%")
    eq(ns.Planner.Chance(flat, 205), 0, "yellow==grey at threshold = 0% (no NaN)")
end)

test("planner: Acquisition respects known, planned, rep, books off, vendor vs AH", function()
    local rec = { i = 999100, n = "Test Pattern Craft", k = { 50, 70, 80, 90 }, src = "b", book = 999101, rep = "Thorium Brotherhood", rg = { 2589, 1 } }
    local key = ns.RecipeKey(rec)

    local c, how = ns.Planner.Acquisition("tailoring", rec, { [key] = true }, nil)
    eq(c, 0, "known is free"); eq(how, "known", "how = known")

    c, how = ns.Planner.Acquisition("tailoring", rec, {}, { [key] = true })
    eq(c, 0, "planned is free"); eq(how, "planned", "how = planned")

    c, how = ns.Planner.Acquisition("tailoring", rec, {}, nil)
    eq(c, nil, "rep blocked by default"); eq(how, "rep", "how = rep")

    ns.db.opts.includeRep = true
    ns.db.opts.includeBooks = false
    c, how = ns.Planner.Acquisition("tailoring", rec, {}, nil)
    eq(c, nil, "books off blocks purchase"); eq(how, "books off", "how = books off")

    ns.db.opts.includeBooks = true
    c, how = ns.Planner.Acquisition("tailoring", rec, {}, nil)
    eq(c, nil, "unpriced when neither AH nor vendor"); eq(how, "unpriced", "how = unpriced")

    setAH(999101, 5000, 1)
    c, how = ns.Planner.Acquisition("tailoring", rec, {}, nil)
    eq(c, 5000, "uses AH price"); eq(how, "AH", "how = AH")

    mockVendor[999101] = 3000
    c, how = ns.Planner.Acquisition("tailoring", rec, {}, nil)
    eq(c, 3000, "prefers cheaper vendor"); eq(how, "vendor", "how = vendor")
end)

test("planner: Pass 1 buys profitable pattern, skips overpriced one, lists unpriced in missed", function()
    setAH(2589, 1000, 500) -- Linen Cloth expensive (10s)
    setAH(2996, 2000, 500) -- Bolt of Linen Cloth (20s)
    setAH(2320, 10, 500)   -- Coarse Thread

    local customRec = { i = 999201, n = "Test Cheap Pattern", k = { 40, 50, 55, 60 }, src = "b", book = 999202, req = 40, rg = { 999203, 1 } }
    table.insert(ns.Data.recipes.tailoring, customRec)
    setAH(999203, 50, 500) -- dirt cheap reagent (50c vs 20s+)

    -- (a) Unpriced pattern shows up in plan.missed
    local planMissed = assert(ns.Planner.Build("tailoring", 40, 50))
    local inMissed = false
    for _, m in ipairs(planMissed.missed) do if m.rec == customRec then inMissed = true end end
    ok(inMissed, "unpriced helpful pattern listed in plan.missed")

    -- (b) Cheap pattern (5s) saves > 5s over 10 points -> bought in plan.acquire
    setAH(999202, 500, 1)
    local planBuy = assert(ns.Planner.Build("tailoring", 40, 50))
    local bought = false
    for _, a in ipairs(planBuy.acquire) do if a.rec == customRec and a.how == "AH" then bought = true end end
    ok(bought, "profitable pattern acquired")

    -- (c) Absurdly expensive pattern (500g) -> skipped
    setAH(999202, 5000000, 1)
    local planSkip = assert(ns.Planner.Build("tailoring", 40, 50))
    local skippedBuy = true
    for _, a in ipairs(planSkip.acquire) do if a.rec == customRec then skippedBuy = false end end
    ok(skippedBuy, "unprofitable pattern skipped")

    table.remove(ns.Data.recipes.tailoring)
end)

test("planner: stock reuse, prep crafting, and AH-to-vendor supply spill", function()
    -- Tailoring 1 -> 50: crafts Bolts of Linen Cloth early and reuses them in later steps
    setAH(2589, 100, 500)  -- Linen Cloth @ 1s
    setAH(2996, 1000, 500) -- Bolt of Linen Cloth @ 10s (much pricier than crafting from 2x Linen)
    -- Coarse Thread: vendor is 10c; AH has only 5 @ 4c -> buys 5 on AH, remainder from vendor
    setAH(2320, 4, 5)

    local plan = assert(ns.Planner.Build("tailoring", 1, 50))
    eq(#plan.gaps, 0, "no gaps")

    local thread = assert(findShopRow(plan, 2320), "Coarse Thread in shopping")
    eq(thread.ah, 5, "bought all 5 cheap Coarse Thread from AH")
    ok(thread.vendor > 0, "spilled remaining Coarse Thread to vendor")

    -- Bolts should be crafted (not bought at 10s on AH)
    local boltsShop = findShopRow(plan, 2996)
    eq(boltsShop, nil, "expensive AH Bolts not bought; crafted from Linen Cloth instead")

    -- At skill 50->55 (Bolts are grey), expensive AH Bolts trigger prep crafts from Linen Cloth
    local planPrep = assert(ns.Planner.Build("tailoring", 50, 55))
    local clothPrep = assert(findShopRow(planPrep, 2589), "bought Linen Cloth for prep-crafted Bolts")
    ok(clothPrep.ah > 0, "Linen Cloth bought on AH for prep")
    eq(findShopRow(planPrep, 2996), nil, "did not buy overpriced Bolts on AH")
end)

test("planner: bag inventory counts as free when useBags=true and totals reconcile", function()
    setAH(2589, 500, 500)
    setAH(2320, 10, 500)
    mockSellPrice[2996] = 40
    mockBags[2589] = 10

    local planOn = assert(ns.Planner.Build("tailoring", 1, 20))
    local linenOn = assert(findShopRow(planOn, 2589))
    eq(linenOn.bags, 10, "used 10 Linen Cloth from bags")
    eq(linenOn.ah, 10, "only bought remaining 10 on AH")

    -- Totals identity: net == ah + vendor + recipes - sale
    local t = planOn.totals
    near(t.net, t.ah + t.vendor + t.recipes - t.sale, 1e-4, "totals.net identity")

    ns.db.opts.useBags = false
    local planOff = assert(ns.Planner.Build("tailoring", 1, 20))
    local linenOff = assert(findShopRow(planOff, 2589))
    eq(linenOff.bags, 0, "bags ignored when useBags=false")
    eq(linenOff.ah, 20, "bought all 20 on AH")
end)

test("planner: required tools (owned, soulbound craft, BoE buy vs craft)", function()
    local items = allKnownItems()
    for id in pairs(items) do setAH(id, 200, 500) end

    -- Enchanting: Runed Copper Rod (6218) is soulbound at skill 1
    local planCraft = assert(ns.Planner.Build("enchanting", 1, 20))
    eq(planCraft.tools[1].item, 6218, "Runed Copper Rod listed")
    eq(planCraft.tools[1].action, "craft", "scheduled for craft when unowned")

    mockBags[6218] = 1
    local planHave = assert(ns.Planner.Build("enchanting", 1, 20))
    eq(planHave.tools[1].action, "have", "skipped when already owned")

    -- Engineering: Arclight Spanner (6219) is BoE — cheap on AH => buy instead of craft
    mockBags = {}
    setAH(6219, 50, 5)
    local planBuy = assert(ns.Planner.Build("engineering", 45, 70))
    local spanner
    for _, tl in ipairs(planBuy.tools) do if tl.item == 6219 then spanner = tl end end
    ok(spanner, "Arclight Spanner listed")
    eq(spanner.action, "buy", "bought on AH when cheaper than crafting")

    -- Expensive on AH => craft instead of buy
    setAH(6219, 500000, 5)
    local planCraftBoE = assert(ns.Planner.Build("engineering", 45, 70))
    local spanner2
    for _, tl in ipairs(planCraftBoE.tools) do if tl.item == 6219 then spanner2 = tl end end
    eq(spanner2.action, "craft", "crafted when AH price exceeds craft cost")
end)

-- =========================================================================
-- 5. UI Compute, Render, tooltips & freeze/thaw serialization
-- =========================================================================
test("ui: Compute baseline, Render, step tooltips, and freeze/thaw roundtrip", function()
    setAH(2589, 100, 500)
    setAH(2320, 4, 5)

    local plan = assert(ns.UI.Compute("tailoring", 1, 45))
    eq(plan.baseline, nil, "no baseline when no optional recipes ticked")
    local lines = ns.UI.Render(plan)
    ok(#lines > 15, "rendered plan lines")

    -- Invoke every line tooltip to confirm none error and step tips include Materials total
    local sawStepTip = false
    local tt = {
        buf = {},
        AddLine = function(self, s) self.buf[#self.buf + 1] = stripColor(s) end,
        AddDoubleLine = function(self, l, r) self.buf[#self.buf + 1] = stripColor(l) .. " | " .. stripColor(r) end,
    }
    for _, l in ipairs(lines) do
        if l.tip then
            tt.buf = {}
            l.tip(tt)
            for _, s in ipairs(tt.buf) do
                if s:find("Materials total") then sawStepTip = true end
            end
        end
    end
    ok(sawStepTip, "step tooltip includes 'Materials total'")

    -- Freeze & thaw roundtrip produces identical rendered line count
    local frozen = ns.UI._freeze(plan, "tailoring")
    local byKey = {}
    for _, rec in ipairs(ns.Data.recipes.tailoring) do byKey[ns.RecipeKey(rec)] = rec end
    local thawed = ns.UI._thaw(frozen, byKey)
    local lines2 = ns.UI.Render(thawed)
    eq(#lines2, #lines, "thawed plan renders identical line count")

    -- With an optional recipe ticked, UI.Compute attaches plan.baseline
    local bag = assert(findRecipe("tailoring", "Linen Bag"))
    ns.Planned("tailoring")[ns.RecipeKey(bag)] = true
    local planWithOpt = assert(ns.UI.Compute("tailoring", 1, 45))
    ok(planWithOpt.baseline, "baseline attached when planned recipes exist")
    ok(#ns.UI.Render(planWithOpt) > 15, "plan with baseline renders cleanly")
end)

-- =========================================================================
-- 6. End-to-end 7-profession smoke test (1 -> 300)
-- =========================================================================
test("smoke: all 7 professions plan 1->300 cleanly, render, and freeze/thaw", function()
    local items, books = allKnownItems()
    for id in pairs(items) do
        setAH(id, books[id] and 20000 or 300, 2000)
    end
    for _, prof in ipairs(ns.PROFESSIONS) do
        local plan = assert(ns.UI.Compute(prof, 1, 300), prof)
        eq(#plan.gaps, 0, prof .. " has 0 gaps")
        ok(#plan.steps > 0, prof .. " has steps")
        local lines = ns.UI.Render(plan)
        ok(#lines > 10, prof .. " renders")
        local frozen = ns.UI._freeze(plan, prof)
        local byKey = {}
        for _, rec in ipairs(ns.Data.recipes[prof]) do byKey[ns.RecipeKey(rec)] = rec end
        local thawed = ns.UI._thaw(frozen, byKey)
        eq(#ns.UI.Render(thawed), #lines, prof .. " freeze/thaw parity")
    end
end)

-- =========================================================================
-- 7. Regression tests (ISSUES.md)
-- =========================================================================
local function findRecipeByBook(prof, bookID)
    for _, rec in ipairs(ns.Data.recipes[prof]) do
        if rec.book == bookID then return rec end
    end
end

local function findRecipeByItem(prof, itemID)
    for _, rec in ipairs(ns.Data.recipes[prof]) do
        if rec.i == itemID then return rec end
    end
end

test("issue #1: every recipe in Data/Recipes.lua has a unique RecipeKey per profession", function()
    for prof, list in pairs(ns.Data.recipes) do
        local seen = {}
        for _, rec in ipairs(list) do
            local key = ns.RecipeKey(rec)
            ok(type(key) == "string" and key ~= "", prof .. ": RecipeKey must be a non-empty string")
            if seen[key] then
                error(("%s: duplicate RecipeKey %q shared by %q (book=%s) and %q (book=%s)"):format(
                    prof, key, seen[key].n, tostring(seen[key].book), rec.n, tostring(rec.book)))
            end
            seen[key] = rec
        end
    end
end)

test("issue #1: duplicate-output recipes do not collide in known, planned, or freeze/thaw", function()
    local fireToEarth = assert(findRecipeByBook("alchemy", 13483), "Transmute Fire to Earth")
    local lifeToEarth = assert(findRecipeByBook("alchemy", 13488), "Transmute Life to Earth")
    ok(ns.RecipeKey(fireToEarth) ~= ns.RecipeKey(lifeToEarth), "Essence of Earth recipes have distinct keys")

    -- Marking only Fire->Earth as known must not mark Life->Earth as known
    local known = { [ns.RecipeKey(fireToEarth)] = true }
    local _, howFire = ns.Planner.Acquisition("alchemy", fireToEarth, known, nil)
    local _, howLife = ns.Planner.Acquisition("alchemy", lifeToEarth, known, nil)
    eq(howFire, "known", "Fire->Earth is known")
    ok(howLife ~= "known", "Life->Earth must not be marked known")

    -- Marking only Fire->Earth as planned must not mark Life->Earth as planned
    local planned = { [ns.RecipeKey(fireToEarth)] = true }
    local _, howFireP = ns.Planner.Acquisition("alchemy", fireToEarth, {}, planned)
    local _, howLifeP = ns.Planner.Acquisition("alchemy", lifeToEarth, {}, planned)
    eq(howFireP, "planned", "Fire->Earth is planned")
    ok(howLifeP ~= "planned", "Life->Earth must not be marked planned")

    -- Freeze/thaw must preserve the exact recipe object for both entries
    local sample = { steps = { { rec = fireToEarth }, { rec = lifeToEarth } } }
    local frozen = ns.UI._freeze(sample, "alchemy")
    local byKey = {}
    for _, rec in ipairs(ns.Data.recipes.alchemy) do byKey[ns.RecipeKey(rec)] = rec end
    local thawed = ns.UI._thaw(frozen, byKey)
    eq(thawed.steps[1].rec, fireToEarth, "thawed step 1 preserves Fire->Earth")
    eq(thawed.steps[2].rec, lifeToEarth, "thawed step 2 preserves Life->Earth")
end)

test("issue #1: Scan.TradeSkill distinguishes duplicate-output recipes by spell ID", function()
    local fireToEarth = assert(findRecipeByBook("alchemy", 13483), "Transmute Fire to Earth")
    local lifeToEarth = assert(findRecipeByBook("alchemy", 13488), "Transmute Life to Earth")
    ok(fireToEarth.sp and lifeToEarth.sp, "duplicate-output item recipes must have spell IDs (sp)")
    ok(fireToEarth.sp ~= lifeToEarth.sp, "duplicate-output item recipes must have distinct spell IDs")

    mockTradeSkill = {
        prof = "Alchemy",
        linked = false,
        recipes = {
            [lifeToEarth.sp] = { name = "Transmute: Life to Earth", item = 7076, learned = true, yield = 1 },
        },
    }
    ns.Scan.TradeSkill()
    eq(ns.cdb.known.alchemy[ns.RecipeKey(lifeToEarth)], true, "learned Life->Earth recorded as known")
    eq(ns.cdb.known.alchemy[ns.RecipeKey(fireToEarth)], nil, "unlearned Fire->Earth not marked known")
end)

test("issue #1: Scan.Trainer records skill and cost for all duplicate-name recipes", function()
    local banner1 = assert(findRecipeByItem("tailoring", 279972), "Faction Banner 279972")
    local banner2 = assert(findRecipeByItem("tailoring", 279973), "Faction Banner 279973")
    mockTrainerServices = {
        { name = "Faction Banner", skill = "Tailoring", rank = 20, cost = 500 },
        { name = "Faction Banner", skill = "Tailoring", rank = 20, cost = 500 },
    }
    ns.Scan.Trainer()

    local info1 = ns.db.trainer.tailoring and ns.db.trainer.tailoring[ns.RecipeKey(banner1)]
    local info2 = ns.db.trainer.tailoring and ns.db.trainer.tailoring[ns.RecipeKey(banner2)]
    ok(info1, "first Faction Banner recorded in ns.db.trainer")
    ok(info2, "second Faction Banner recorded in ns.db.trainer")
    eq(info1.cost, 500, "first Faction Banner trainer cost")
    eq(info2.cost, 500, "second Faction Banner trainer cost")

    local cost2, how2 = ns.Planner.Acquisition("tailoring", banner2, {}, nil)
    eq(how2, "trainer", "second Faction Banner acquisition = trainer")
    eq(cost2, 500, "second Faction Banner uses scanned trainer fee")
end)

test("issue #1: ADDON_LOADED migrates unambiguous legacy i: keys and drops ambiguous ones", function()
    local bolt = assert(findRecipe("tailoring", "Bolt of Linen Cloth"))
    local bag = assert(findRecipe("tailoring", "Linen Bag"))
    local fireToEarth = assert(findRecipeByBook("alchemy", 13483))
    local lifeToEarth = assert(findRecipeByBook("alchemy", 13488))

    jewilUI_ProfessionLevelerDB = {
        trainer = { tailoring = { ["i:" .. bag.i] = { skill = 45, cost = 200 } } },
        yields = { tailoring = { ["i:" .. bolt.i] = 3, [ns.RecipeKey(bolt)] = 2 } },
    }
    jewilUI_ProfessionLevelerCharDB = {
        known = {
            tailoring = { ["i:" .. bolt.i] = true },
            alchemy = { ["i:7076"] = true },
        },
        planned = {
            tailoring = { ["i:" .. bag.i] = true },
            alchemy = { ["i:7076"] = true },
        },
    }
    onEvent(frames[1], "ADDON_LOADED", "jewilUI_ProfessionLeveler")

    -- Unambiguous keys migrate to s:<sp> and old i: keys are removed
    eq(ns.db.trainer.tailoring[ns.RecipeKey(bag)].cost, 200, "trainer migrated to spell key")
    eq(ns.db.trainer.tailoring["i:" .. bag.i], nil, "legacy trainer key removed")
    eq(ns.db.yields.tailoring[ns.RecipeKey(bolt)], 2, "existing spell key not overwritten by legacy key")
    eq(ns.db.yields.tailoring["i:" .. bolt.i], nil, "legacy yield key removed")
    eq(ns.cdb.known.tailoring[ns.RecipeKey(bolt)], true, "known migrated to spell key")
    eq(ns.cdb.known.tailoring["i:" .. bolt.i], nil, "legacy known key removed")
    eq(ns.cdb.planned.tailoring[ns.RecipeKey(bag)], true, "planned migrated to spell key")
    eq(ns.cdb.planned.tailoring["i:" .. bag.i], nil, "legacy planned key removed")

    -- Ambiguous legacy key i:7076 is dropped, not copied to either Essence of Earth recipe
    eq(ns.cdb.known.alchemy["i:7076"], nil, "ambiguous known key dropped")
    eq(ns.cdb.known.alchemy[ns.RecipeKey(fireToEarth)], nil, "Fire->Earth not guessed from ambiguous key")
    eq(ns.cdb.known.alchemy[ns.RecipeKey(lifeToEarth)], nil, "Life->Earth not guessed from ambiguous key")
    eq(ns.cdb.planned.alchemy["i:7076"], nil, "ambiguous planned key dropped")
end)

test("issue #1: legacy saved plans thaw unambiguous i: keys and reject ambiguous ones; trainer link disambiguates", function()
    local bolt = assert(findRecipe("tailoring", "Bolt of Linen Cloth"))
    local thawed = ns.UI._thaw({ steps = { { rec = { __rec = "i:" .. bolt.i } } } }, ns.UI._byKey("tailoring"))
    eq(thawed.steps[1].rec, bolt, "unambiguous legacy i: key thaws cleanly")

    local okAmbig = pcall(ns.UI._thaw, { steps = { { rec = { __rec = "i:7076" } } } }, ns.UI._byKey("alchemy"))
    eq(okAmbig, false, "ambiguous legacy i:7076 fails thaw so savedPlan discards stale plan")

    local banner1 = assert(findRecipeByItem("tailoring", 279972))
    local banner2 = assert(findRecipeByItem("tailoring", 279973))
    mockTrainerServices = {
        { name = "Faction Banner", skill = "Tailoring", rank = 20, cost = 400, link = "|Hitem:279972|h[Faction Banner]|h" },
        { name = "Faction Banner", skill = "Tailoring", rank = 25, cost = 600, link = "|Hitem:279973|h[Faction Banner]|h" },
    }
    ns.Scan.Trainer()
    eq(ns.db.trainer.tailoring[ns.RecipeKey(banner1)].cost, 400, "banner 1 cost matched via item link")
    eq(ns.db.trainer.tailoring[ns.RecipeKey(banner2)].cost, 600, "banner 2 cost matched via item link")
    eq(ns.db.trainer.tailoring[ns.RecipeKey(banner2)].skill, 25, "banner 2 skill matched via item link")
end)

test("issue #2: fresh profile uses baked static yields for step output and sale credit", function()
    local roughDyn = assert(findRecipe("engineering", "Rough Dynamite"))
    local lightShot = assert(findRecipe("engineering", "Crafted Light Shot"))
    local coarseDyn = assert(findRecipe("engineering", "Coarse Dynamite"))

    -- Fixed yield = 2 (Rough Dynamite): 10 orange crafts -> 20 items, sale credit = 20 * 30c
    setAH(4357, 50, 500) -- Rough Blasting Powder
    setAH(2589, 50, 500) -- Linen Cloth
    mockSellPrice[roughDyn.i] = 30
    local planDyn = assert(ns.Planner.Build("engineering", 1, 11))
    eq(#planDyn.steps, 1, "single Rough Dynamite step")
    eq(planDyn.steps[1].rec, roughDyn, "chose Rough Dynamite")
    near(planDyn.steps[1].crafts, 10, 1e-6, "10 crafts")
    near(planDyn.steps[1].made, 20, 1e-6, "Rough Dynamite makes 2 per craft without scan")
    near(planDyn.totals.sale, 600, 1e-6, "sale credit uses baked yield 2")

    -- Fixed yield = 200 (Crafted Light Shot): 10 orange crafts -> 2000 items, sale credit = 2000 * 1c
    resetEnv()
    setAH(4357, 50, 500) -- Rough Blasting Powder
    setAH(2840, 50, 500) -- Copper Bar
    mockSellPrice[lightShot.i] = 1
    local planShot = assert(ns.Planner.Build("engineering", 1, 11))
    eq(#planShot.steps, 1, "single Crafted Light Shot step")
    eq(planShot.steps[1].rec, lightShot, "chose Crafted Light Shot")
    near(planShot.steps[1].crafts, 10, 1e-6, "10 crafts")
    near(planShot.steps[1].made, 2000, 1e-6, "Crafted Light Shot makes 200 per craft without scan")
    near(planShot.totals.sale, 2000, 1e-6, "sale credit uses baked yield 200")

    -- Variable yield 1-3, expected average = 2 (Coarse Dynamite): 10 orange crafts -> 20 items
    resetEnv()
    mockBags[6219] = 1   -- Arclight Spanner already owned
    setAH(4364, 50, 500) -- Coarse Blasting Powder
    setAH(2589, 50, 500) -- Linen Cloth
    mockSellPrice[coarseDyn.i] = 20
    local planCoarse = assert(ns.Planner.Build("engineering", 75, 85))
    eq(#planCoarse.steps, 1, "single Coarse Dynamite step")
    eq(planCoarse.steps[1].rec, coarseDyn, "chose Coarse Dynamite")
    near(planCoarse.steps[1].crafts, 10, 1e-6, "10 crafts")
    near(planCoarse.steps[1].made, 20, 1e-6, "Coarse Dynamite expected yield is 2 without scan")
    near(planCoarse.totals.sale, 400, 1e-6, "sale credit uses baked expected yield 2")
end)

test("issue #2: fresh profile uses baked static yields for intermediate costing and prep crafts", function()
    -- Fire Oil (yield = 2) uses 2x Firefin Snapper (100c) + 1x Empty Vial (4c vendor seed) = 204c/craft = 102c/unit.
    -- AH price for Fire Oil is 150c: cheaper to craft at yield=2 (102c < 150c), but looks pricier at yield=1 (204c > 150c).
    local fireProt = assert(findRecipe("alchemy", "Fire Protection Potion"))
    ns.cdb.known.alchemy = { [ns.RecipeKey(fireProt)] = true }
    setAH(4402, 100, 500) -- Small Flame Sac
    setAH(6359, 100, 500) -- Firefin Snapper
    setAH(6371, 150, 500) -- Fire Oil on AH (between 102c and 204c)

    -- Alchemy 170->180: Fire Oil is grey (170); Fire Protection Potion is orange (10 crafts = 10 Fire Oil needed)
    local plan = assert(ns.Planner.Build("alchemy", 170, 180))
    eq(#plan.gaps, 0, "no gaps")
    eq(plan.steps[1].rec, fireProt, "chose Fire Protection Potion")
    eq(findShopRow(plan, 6371), nil, "Fire Oil prep-crafted instead of bought at 150c")

    -- 10 Fire Oil at yield=2 requires 5 crafts = 10 Firefin Snapper + 5 Empty Vial (not 20 / 10)
    local snapper = assert(findShopRow(plan, 6359), "bought Firefin Snapper for prep-crafted Fire Oil")
    near(snapper.ah, 10, 1e-6, "10 Firefin Snapper for 5 Fire Oil crafts")
    local vial = assert(findShopRow(plan, 3371), "bought Empty Vial for prep-crafted Fire Oil")
    near(vial.vendor, 5, 1e-6, "5 Empty Vial for 5 Fire Oil crafts")
end)

test("issue #2: Scan.TradeSkill averages variable yields and does not downgrade static yields", function()
    local bolt = assert(findRecipe("tailoring", "Bolt of Linen Cloth"))
    local bag = assert(findRecipe("tailoring", "Linen Bag"))
    mockTradeSkill = {
        prof = "Tailoring",
        linked = false,
        recipes = {
            [bolt.sp] = { name = bolt.n, item = bolt.i, learned = true, yieldMin = 1, yieldMax = 3 },
            [bag.sp] = { name = bag.n, item = bag.i, learned = true, yieldMin = 2, yieldMax = 5 },
        },
    }
    ns.Scan.TradeSkill()
    near(ns.db.yields.tailoring[ns.RecipeKey(bolt)], 2, 1e-6, "1-3 averages to 2")
    near(ns.db.yields.tailoring[ns.RecipeKey(bag)], 3.5, 1e-6, "2-5 averages to 3.5")

    -- Scanning Iron Grenade (2-4, avg 3) clears any stale pre-fix yield and keeps effective yield at 3
    local grenade = assert(findRecipe("engineering", "Iron Grenade"))
    ns.db.yields.engineering = { [ns.RecipeKey(grenade)] = 2 }
    mockTradeSkill = {
        prof = "Engineering",
        linked = false,
        recipes = {
            [grenade.sp] = { name = grenade.n, item = grenade.i, learned = true, yieldMin = 2, yieldMax = 4 },
        },
    }
    ns.Scan.TradeSkill()
    eq(ns.db.yields.engineering[ns.RecipeKey(grenade)], nil, "stale pre-fix yield cleared when live average matches static yield")
    mockBags[6219] = 1   -- Arclight Spanner
    setAH(3575, 100, 500) -- Iron Bar
    setAH(4377, 100, 500) -- Heavy Blasting Powder
    setAH(4306, 100, 500) -- Silk Cloth
    local plan = assert(ns.Planner.Build("engineering", 175, 176))
    eq(plan.steps[1].rec, grenade, "chose Iron Grenade")
    near(plan.steps[1].crafts, 1, 1e-6, "1 craft at skill 175")
    near(plan.steps[1].made, 3, 1e-6, "Iron Grenade yields average 3 after scanning 2-4")
end)

test("issue #2: scanned tradeskill yields override baked static yields", function()
    local roughDyn = assert(findRecipe("engineering", "Rough Dynamite"))
    setAH(4357, 50, 500) -- Rough Blasting Powder
    setAH(2589, 50, 500) -- Linen Cloth

    -- Live scan reports higher yield (4 instead of static 2)
    mockTradeSkill = {
        prof = "Engineering",
        linked = false,
        recipes = {
            [roughDyn.sp] = { name = roughDyn.n, item = roughDyn.i, learned = true, yieldMin = 4, yieldMax = 4 },
        },
    }
    ns.Scan.TradeSkill()
    local planHigh = assert(ns.Planner.Build("engineering", 1, 11))
    near(planHigh.steps[1].made, 40, 1e-6, "scanned yield 4 overrides static yield 2")

    -- Live scan reports lower yield (1 instead of static 2)
    mockTradeSkill.recipes[roughDyn.sp] = { name = roughDyn.n, item = roughDyn.i, learned = true, yieldMin = 1, yieldMax = 1 }
    ns.Scan.TradeSkill()
    local planLow = assert(ns.Planner.Build("engineering", 1, 11))
    near(planLow.steps[1].made, 10, 1e-6, "scanned yield 1 overrides static yield 2")
end)

-- Issue #3: a saved plan that names a recipe key the current data no longer has.
local function stalePlan(key)
    return { start = 1, target = 45, builtAt = 1, steps = { { rec = { __rec = key }, crafts = 3 } } }
end

test("issue #3: savedPlan returns nil for a stored plan with an unknown recipe key", function()
    ns.UI._live.tailoring = nil
    ns.cdb.plans = { tailoring = stalePlan("s:999999999") }
    eq(ns.UI._savedPlan("tailoring"), nil, "stale plan is not returned")
    eq(ns.UI._live.tailoring, nil, "stale plan is not cached as live")
end)

test("issue #3: savedPlan discards a stored plan with an unknown recipe key", function()
    ns.UI._live.tailoring = nil
    ns.cdb.plans = { tailoring = stalePlan("s:999999999") }
    ns.UI._savedPlan("tailoring")
    eq(ns.cdb.plans.tailoring, nil, "stale plan is removed from saved variables")
    eq(#prints, 1, "one chat message")
    ok(stripColor(prints[1]):find("Saved Tailoring plan used a recipe that no longer exists", 1, true),
        "chat message explains the missing recipe: " .. tostring(prints[1]))
    -- Second lookup finds nothing stored: no re-thaw, no repeated message
    eq(ns.UI._savedPlan("tailoring"), nil, "nothing left to load")
    eq(#prints, 1, "message is not repeated")
end)

test("issue #3: savedPlan discards a stored plan that has no steps", function()
    ns.UI._live.tailoring = nil
    ns.cdb.plans = { tailoring = { start = 1, target = 45, builtAt = 1 } }
    eq(ns.UI._savedPlan("tailoring"), nil, "plan without steps is not returned")
    eq(ns.cdb.plans.tailoring, nil, "plan without steps is removed from saved variables")
    ok(stripColor(prints[1] or ""):find("Saved Tailoring plan could not be read", 1, true),
        "chat message for unreadable plan: " .. tostring(prints[1]))
end)

test("issue #3: one stale profession plan does not affect other professions", function()
    ns.UI._live.tailoring, ns.UI._live.alchemy = nil, nil
    local bolt = assert(findRecipe("tailoring", "Bolt of Linen Cloth"))
    ns.cdb.plans = {
        tailoring = stalePlan(ns.RecipeKey(bolt)),
        alchemy = stalePlan("s:999999999"),
    }
    local plan = ns.UI._savedPlan("tailoring")
    ok(plan, "valid tailoring plan loads")
    eq(plan.steps[1].rec, bolt, "valid tailoring plan resolves its recipe")
    eq(ns.UI._savedPlan("alchemy"), nil, "stale alchemy plan is rejected")
    eq(ns.cdb.plans.alchemy, nil, "stale alchemy plan is removed")
    ok(ns.cdb.plans.tailoring, "valid tailoring plan stays stored")
    eq(#prints, 1, "only the stale alchemy plan prints a message")
    ns.UI._live.tailoring = nil
end)


-- Issue #4: shared scarce base materials across reagents and nested prep crafts.
test("issue #4: direct and prep-crafted reagents sharing scarce base material do not crash", function()
    local silverContact = assert(findRecipe("engineering", "Silver Contact"))
    -- Skill 110->111: Copper Modulator (chance 0.5 => 2 crafts) needs 4x Handful of Copper Bolts
    -- (4 Copper Bars via prep) + 2x Copper Bar directly = 6 Copper Bars total. Only 4 exist.
    mockBags[6219] = 1     -- Arclight Spanner already owned
    setAH(2840, 10, 4)     -- Copper Bar: enough for Bolts OR direct bars, not both
    setAH(2589, 10, 50)    -- Linen Cloth

    -- (a) No alternative recipe: must return a clean gap with no leaked shopping items
    local planGap = assert(ns.Planner.Build("engineering", 110, 111))
    eq(#planGap.steps, 0, "impossible Copper Modulator is not scheduled")
    eq(#planGap.gaps, 1, "skill 110 recorded as a gap")
    eq(planGap.gaps[1], 110, "gap is at skill 110")
    eq(#planGap.shopping, 0, "no partial materials leaked into shopping list")

    -- (b) Valid pricier alternative exists: must skip impossible Copper Modulator and pick it
    setAH(2842, 500, 10)   -- Silver Bar for Silver Contact (1 craft @ 500c)
    local planAlt = assert(ns.Planner.Build("engineering", 110, 111))
    eq(#planAlt.gaps, 0, "no gaps when valid alternative exists")
    eq(planAlt.steps[1].rec, silverContact, "fell back to valid Silver Contact")
    eq(findShopRow(planAlt, 2840), nil, "no Copper Bars leaked from rejected Copper Modulator")
end)

test("issue #4: nested prep craft sharing scarce base material does not silently drop reagents", function()
    local seaforium = assert(findRecipe("engineering", "Small Seaforium Charge"))
    -- Skill 125->126: Small Seaforium Charge (1 craft) needs 1x Copper Modulator (grey at 125).
    -- Prep-crafting Copper Modulator needs 2x Handful of Copper Bolts (2 Copper Bars) + 1x Copper Bar
    -- directly = 3 Copper Bars total, while only 2 Copper Bars exist on AH.
    ns.cdb.known.engineering = { [ns.RecipeKey(seaforium)] = true }
    mockBags[6219] = 1     -- Arclight Spanner
    setAH(2840, 100, 2)    -- Copper Bar: only 2 available (need 3)
    setAH(2589, 50, 50)    -- Linen Cloth
    setAH(4364, 100, 50)   -- Coarse Blasting Powder
    setAH(2318, 100, 50)   -- Light Leather

    -- (a) Copper Modulator not on AH: prep craft is impossible, must not drop the 3rd Copper Bar
    local planGap = assert(ns.Planner.Build("engineering", 125, 126))
    eq(#planGap.steps, 0, "must not schedule Small Seaforium Charge with impossible prep craft")
    eq(#planGap.gaps, 1, "skill 125 recorded as a gap")
    eq(#planGap.shopping, 0, "no partial materials leaked into shopping list")

    -- (b) Copper Modulator IS on AH (2000c): impossible prep must fall back to buying on AH
    setAH(4363, 2000, 5)   -- Copper Modulator on AH
    local planBuy = assert(ns.Planner.Build("engineering", 125, 126))
    eq(#planBuy.gaps, 0, "no gaps when Copper Modulator can be bought on AH")
    eq(planBuy.steps[1].rec, seaforium, "crafted Small Seaforium Charge")
    local modRow = assert(findShopRow(planBuy, 4363), "bought Copper Modulator on AH")
    eq(modRow.ah, 1, "bought 1 Copper Modulator on AH")
    eq(findShopRow(planBuy, 2840), nil, "did not attempt partial prep craft with Copper Bars")
end)

test("issue #4: sibling prep crafts sharing scarce base material do not crash or lose reagents", function()
    local sheep = assert(findRecipe("engineering", "Explosive Sheep"))
    -- Skill 195->196: Explosive Sheep (chance 0.2 => 5 crafts) needs 5x Bronze Framework
    -- (10 Bronze Bars) and 5x Whirring Bronze Gizmo (10 Bronze Bars) = 20 Bronze Bars total.
    mockBags[6219] = 1     -- Arclight Spanner
    setAH(2841, 100, 10)   -- Bronze Bar: enough for 5 Frameworks OR 5 Gizmos, not both
    setAH(2319, 50, 50)    -- Medium Leather
    setAH(2592, 50, 50)    -- Wool Cloth
    setAH(4377, 50, 50)    -- Heavy Blasting Powder

    -- (a) Neither intermediate on AH: must not crash in record
    local planGap = assert(ns.Planner.Build("engineering", 195, 196))
    eq(#planGap.steps, 0, "impossible Explosive Sheep is not scheduled")
    eq(#planGap.gaps, 1, "skill 195 recorded as a gap")
    eq(#planGap.shopping, 0, "no partial materials leaked into shopping list")

    -- (b) Whirring Bronze Gizmo on AH: prep-crafts 5 Frameworks (10 Bronze Bars) and buys 5 Gizmos
    setAH(4375, 1000, 10)  -- Whirring Bronze Gizmo on AH
    local planMixed = assert(ns.Planner.Build("engineering", 195, 196))
    eq(#planMixed.gaps, 0, "no gaps when second intermediate can be bought on AH")
    eq(planMixed.steps[1].rec, sheep, "crafted Explosive Sheep")
    local barRow = assert(findShopRow(planMixed, 2841), "bought Bronze Bars for Frameworks")
    eq(barRow.ah, 10, "used all 10 Bronze Bars for 5 Bronze Frameworks")
    local gizmoRow = assert(findShopRow(planMixed, 4375), "bought Whirring Bronze Gizmos on AH")
    eq(gizmoRow.ah, 5, "bought 5 Whirring Bronze Gizmos on AH")
end)

test("issue #4: dry run does not double-count shared bagged supply across reagents", function()
    local silverContact = assert(findRecipe("engineering", "Silver Contact"))
    -- Skill 110->111: Copper Modulator (chance 0.5 => 2 crafts) needs 4x Bolts (4 Copper Bars) +
    -- 2x Copper Bar + 4x Linen Cloth. With 4 free Copper Bars in bags and AH Copper Bars at 1000c,
    -- real cost is 2040c, not 40c. Silver Contact (1x Silver Bar @ 500c) is much cheaper.
    mockBags[6219] = 1     -- Arclight Spanner
    mockBags[2840] = 4     -- 4 free Copper Bars in bags
    setAH(2840, 1000, 50)  -- Additional Copper Bars cost 1000c each
    setAH(2589, 10, 50)    -- Linen Cloth
    setAH(2842, 500, 10)   -- Silver Bar for Silver Contact

    local plan = assert(ns.Planner.Build("engineering", 110, 111))
    eq(#plan.gaps, 0, "no gaps")
    eq(plan.steps[1].rec, silverContact, "chose cheaper Silver Contact instead of double-counted Copper Modulator")
    eq(plan.totals.ah, 500, "spent 500c instead of 2040c")
end)


test("planner: alchemy crafts Philosopher's Stone when target >= 275 (orange 225-239)", function()
    local items, books = allKnownItems()
    for id in pairs(items) do setAH(id, books[id] and 5000 or 200, 500) end
    local stone = assert(findRecipe("alchemy", "Philosopher's Stone"))

    -- Target 274: below 275 threshold -> not scheduled
    local planBelow = assert(ns.Planner.Build("alchemy", 200, 274))
    eq(#planBelow.tools, 0, "no required tools when target < 275")

    -- Target 275: scheduled as a required tool while orange (225-239)
    local plan275 = assert(ns.Planner.Build("alchemy", 200, 275))
    eq(#plan275.tools, 1, "Philosopher's Stone listed at target 275")
    eq(plan275.tools[1].item, 9149, "item is Philosopher's Stone")
    eq(plan275.tools[1].action, "craft", "scheduled for craft when unowned")
    ok(plan275.tools[1].at >= 225 and plan275.tools[1].at <= 239,
        "scheduled in orange window 225-239 (got " .. tostring(plan275.tools[1].at) .. ")")

    local toolStep
    for _, st in ipairs(plan275.steps) do
        if st.tool and st.rec == stone then toolStep = st end
    end
    ok(toolStep, "Philosopher's Stone craft step present")
    eq(toolStep.chanceFrom, 1, "crafted while orange (100% skill-up)")
    eq(toolStep.to, toolStep.from + 1, "gives 1 skill point")
    near(toolStep.crafts, 1, 1e-6, "crafts exactly 1")

    -- Recipe: Philosopher's Stone included in acquire even when includeBooks=false
    ns.db.opts.includeBooks = false
    local planNoBooks = assert(ns.Planner.Build("alchemy", 200, 300))
    eq(planNoBooks.tools[1].action, "craft", "still crafted when includeBooks=false")
    local hasBook = false
    for _, a in ipairs(planNoBooks.acquire) do
        if a.rec == stone and a.how == "AH" and a.cost == 5000 then hasBook = true end
    end
    ok(hasBook, "Recipe: Philosopher's Stone included in plan.acquire")

    -- Already owned (even with useBags=false): marked 'have', not crafted
    ns.db.opts.useBags = false
    mockBags[9149] = 1
    local planHave = assert(ns.Planner.Build("alchemy", 200, 300))
    eq(planHave.tools[1].action, "have", "skipped when already owned")
    for _, st in ipairs(planHave.steps) do
        ok(st.rec ~= stone, "no craft step when already owned")
    end
end)

test("planner: Philosopher's Stone picks costliest orange skill in 225-239 and handles grey start >= 280", function()
    local items, books = allKnownItems()
    for id in pairs(items) do setAH(id, books[id] and 5000 or 1000, 500) end
    local stone = assert(findRecipe("alchemy", "Philosopher's Stone"))

    -- Make Draught of Detect Undead (learn 230, orange 230-244: Arthas' Tears 8836 + Crystal Vial 8925)
    -- super cheap, while 225-229 uses Greater Mana Potion (yellow 220, rising cost through 229).
    -- Costliest point in 225-239 should be 229 (right before Detect Undead unlocks at 230).
    setAH(8836, 10, 500)   -- Arthas' Tears (cheap!)
    setAH(3358, 500, 500)  -- Khadgar's Whisker
    setAH(3821, 500, 500)  -- Goldthorn
    setAH(7972, 5000, 500) -- Ichor of Undeath (expensive)
    setAH(249274, 5000, 500) -- Viridian Dye mat (expensive)
    setAH(8831, 5000, 500) -- Purple Lotus (expensive)
    setAH(4625, 5000, 500) -- Firebloom (expensive)
    setAH(3575, 5000, 500) -- Iron Bar
    setAH(9262, 5000, 500) -- Black Vitriol
    ns.db.opts.includeBooks = false -- only trainer recipes + required tool

    local planOpt = assert(ns.Planner.Build("alchemy", 220, 275))
    eq(planOpt.tools[1].at, 229, "placed at costliest orange skill (229, right before cheaper 230 recipe)")

    -- Starting at 280 (grey for Philosopher's Stone) without owning it:
    -- still crafts it at 280, includes its recipe in acquire & totals.recipes, and renders tooltip cleanly.
    local planGrey = assert(ns.Planner.Build("alchemy", 280, 300))
    eq(planGrey.tools[1].action, "craft", "crafted even when starting at 280")
    eq(planGrey.tools[1].at, 280, "crafted at start skill 280")
    local hasBook = false
    for _, a in ipairs(planGrey.acquire) do
        if a.rec == stone and a.cost == 5000 then hasBook = true end
    end
    ok(hasBook, "Recipe: Philosopher's Stone still in plan.acquire when starting past grey threshold")
    ok(planGrey.totals.recipes >= 5000, "recipe cost counted in totals.recipes")

    local lines = ns.UI.Render(planGrey)
    local tt = {
        buf = {},
        AddLine = function(self, s) self.buf[#self.buf + 1] = stripColor(s) end,
        AddDoubleLine = function(self, l, r) self.buf[#self.buf + 1] = stripColor(l) .. " | " .. stripColor(r) end,
    }
    local sawGreyTip = false
    for _, l in ipairs(lines) do
        ok(stripColor(l.text or "") ~= "Required tools", "Required tools section removed from shopping list")
        if l.tip then
            tt.buf = {}
            l.tip(tt)
            if tt.buf[1] == "Philosopher's Stone  (280)" then
                sawGreyTip = true
                eq(tt.buf[2], "Chance to skill up: 0% at 280", "grey tool tooltip shows single skill")
            end
        end
    end
    ok(sawGreyTip, "rendered tooltip for grey Philosopher's Stone step")

    -- Unpriced required-tool recipe still appears in Recipes table as Not on AH
    mockAucPrice[9303] = nil
    local planUnpriced = assert(ns.Planner.Build("alchemy", 220, 275))
    local sawUnpricedBook = false
    for _, l in ipairs(ns.UI.Render(planUnpriced)) do
        if l.item == 9303 and l.cols and stripColor(l.cols[3][1]) == "Not on AH" then
            sawUnpricedBook = true
        end
    end
    ok(sawUnpricedBook, "unpriced required-tool recipe shown in Recipes table")
end)

-- Issue #5: grey required tool recipes in acquire & unpriced tool recipes excluded from regular leveling.
test("issue #5: unowned grey required tool includes its recipe in acquire and totals.recipes", function()
    local items, books = allKnownItems()
    for id in pairs(items) do setAH(id, books[id] and 5000 or 200, 500) end

    -- (a) Alchemy 280->300: Philosopher's Stone is grey at 280 (k[4]=280) with AH pattern 9303 @ 5000c
    local stone = assert(findRecipe("alchemy", "Philosopher's Stone"))
    local planGrey = assert(ns.Planner.Build("alchemy", 280, 300))
    eq(planGrey.tools[1].action, "craft", "grey Philosopher's Stone is crafted")
    local acqStone
    for _, a in ipairs(planGrey.acquire) do if a.rec == stone then acqStone = a end end
    ok(acqStone, "grey Philosopher's Stone recipe included in plan.acquire")
    eq(acqStone.how, "AH", "acquired via AH")
    eq(acqStone.cost, 5000, "recipe cost preserved")
    ok(planGrey.totals.recipes >= 5000, "grey tool recipe cost included in totals.recipes")

    -- (b) Unpriced grey tool recipe still appears in plan.acquire as unpriced
    mockAucPrice[9303] = nil
    local planGreyUnpriced = assert(ns.Planner.Build("alchemy", 280, 300))
    local acqUnpriced
    for _, a in ipairs(planGreyUnpriced.acquire) do if a.rec == stone then acqUnpriced = a end end
    ok(acqUnpriced, "unpriced grey tool recipe still included in plan.acquire")
    eq(acqUnpriced.how, "unpriced", "marked unpriced")

    -- (c) Enchanting 170->200: Runed Silver Rod is grey at 170 (k[4]=170) with scanned trainer fee 500c
    local silverRod = assert(findRecipe("enchanting", "Runed Silver Rod"))
    mockBags[6218] = 1 -- already own Runed Copper Rod
    ns.db.trainer.enchanting = { [ns.RecipeKey(silverRod)] = { skill = 100, cost = 500 } }
    local planRod = assert(ns.Planner.Build("enchanting", 170, 200))
    local acqRod
    for _, a in ipairs(planRod.acquire) do if a.rec == silverRod then acqRod = a end end
    ok(acqRod, "grey Runed Silver Rod trainer recipe included in plan.acquire")
    eq(acqRod.how, "trainer", "acquired via trainer")
    eq(acqRod.cost, 500, "trainer fee preserved")
    ok(planRod.totals.recipes >= 500, "grey trainer tool fee included in totals.recipes")
end)

test("issue #5: unpriced required tool recipe is never used for regular leveling steps", function()
    local items, books = allKnownItems()

    -- (a) Enchanting 290->300: Formula: Runed Arcanite Rod (16243) is unpriced, its mats are cheap
    for id in pairs(items) do
        if not books[id] then setAH(id, 5000, 500) end
    end
    local arcRod = assert(findRecipe("enchanting", "Runed Arcanite Rod"))
    mockBags[6218], mockBags[6339], mockBags[11130], mockBags[11145] = 1, 1, 1, 1
    for j = 1, #arcRod.rg, 2 do setAH(arcRod.rg[j], 10, 500) end

    local planEnch = assert(ns.Planner.Build("enchanting", 290, 300))
    local toolSteps, regularSteps = 0, 0
    for _, st in ipairs(planEnch.steps) do
        if st.rec == arcRod then
            if st.tool then toolSteps = toolSteps + 1 else regularSteps = regularSteps + 1 end
        end
    end
    eq(toolSteps, 1, "Runed Arcanite Rod still scheduled once as required tool")
    eq(regularSteps, 0, "unpriced Runed Arcanite Rod must not be used for regular leveling steps")
    local acqArc
    for _, a in ipairs(planEnch.acquire) do if a.rec == arcRod then acqArc = a end end
    ok(acqArc and acqArc.how == "unpriced", "unpriced Runed Arcanite Rod formula still listed in acquire")

    -- (b) Alchemy 235->275: Recipe: Philosopher's Stone (9303) is unpriced, its mats are cheap
    resetEnv()
    for id in pairs(items) do
        if not books[id] then setAH(id, 5000, 500) end
    end
    local stone = assert(findRecipe("alchemy", "Philosopher's Stone"))
    for j = 1, #stone.rg, 2 do setAH(stone.rg[j], 10, 500) end

    local planAlch = assert(ns.Planner.Build("alchemy", 235, 275))
    local stoneTool, stoneReg = 0, 0
    for _, st in ipairs(planAlch.steps) do
        if st.rec == stone then
            if st.tool then stoneTool = stoneTool + 1 else stoneReg = stoneReg + 1 end
        end
    end
    eq(stoneTool, 1, "Philosopher's Stone still scheduled once as required tool")
    eq(stoneReg, 0, "unpriced Philosopher's Stone must not be used for regular leveling steps")
    local acqStone
    for _, a in ipairs(planAlch.acquire) do if a.rec == stone then acqStone = a end end
    ok(acqStone and acqStone.how == "unpriced", "unpriced Philosopher's Stone recipe still listed in acquire")
end)

test("issue #5: unpriced required tool recipe does not distort Pass 1 recipe selection", function()
    local items, books = allKnownItems()
    for id in pairs(items) do
        if not books[id] then setAH(id, 10000, 500) end
    end
    local stone = assert(findRecipe("alchemy", "Philosopher's Stone"))
    local stoneshield = assert(findRecipe("alchemy", "Lesser Stoneshield Potion"))

    -- Philosopher's Stone (9303) is unpriced, with cheap mats (130c/craft).
    for j = 1, #stone.rg, 2 do setAH(stone.rg[j], 10, 500) end
    -- Lesser Stoneshield Potion (book 4624, k={215,230,250,270}) uses Mithril Ore + Goldthorn + Leaded Vial (40c vendor).
    -- At 240c/craft + 5000c book, it vastly beats trainer recipes (2530c+ with Crystal Vial) across 225-270,
    -- but is pricier than Philosopher's Stone (130c/craft) if Pass 1 wrongly treats the unpriced tool as allowed.
    setAH(stoneshield.book, 5000, 1)
    setAH(3858, 100, 500) -- Mithril Ore
    setAH(3821, 100, 500) -- Goldthorn

    local plan = assert(ns.Planner.Build("alchemy", 225, 275))
    local boughtShield = false
    for _, a in ipairs(plan.acquire) do
        if a.rec == stoneshield and a.how == "AH" then boughtShield = true end
    end
    ok(boughtShield, "Pass 1 must still buy profitable AH recipe instead of relying on unpriced tool recipe")
    for _, st in ipairs(plan.steps) do
        if st.rec == stone then
            ok(st.tool, "unpriced Philosopher's Stone only appears as a required tool step")
        end
    end
end)

test("issue #5: priced required tool remains allowed for leveling; owned tool respects includeBooks=false", function()
    local items, books = allKnownItems()
    for id in pairs(items) do
        if not books[id] then setAH(id, 10000, 500) end
    end
    local stone = assert(findRecipe("alchemy", "Philosopher's Stone"))
    for j = 1, #stone.rg, 2 do setAH(stone.rg[j], 10, 500) end
    setAH(stone.book, 5000, 1)

    -- (a) When Recipe: Philosopher's Stone IS priced on AH and unowned, leveling may use it too
    local planPriced = assert(ns.Planner.Build("alchemy", 225, 275))
    local regularStone = 0
    for _, st in ipairs(planPriced.steps) do
        if st.rec == stone and not st.tool then regularStone = regularStone + 1 end
    end
    ok(regularStone > 0, "priced unowned required tool recipe can still be used for leveling")

    -- (b) When Philosopher's Stone is already owned and includeBooks=false, its pattern is not bought
    ns.db.opts.includeBooks = false
    mockBags[9149] = 1
    local planOwned = assert(ns.Planner.Build("alchemy", 225, 275))
    eq(planOwned.tools[1].action, "have", "tool marked have")
    for _, a in ipairs(planOwned.acquire) do
        ok(a.rec ~= stone, "owned tool pattern is not forced when includeBooks=false")
    end
end)

-- Issue #6: learned optional recipes clear from planned and disappear from Step 2.
local function step2Checks(lines)
    local out = {}
    for _, l in ipairs(lines) do
        if l.check then out[#out + 1] = stripColor(l.text or "") end
    end
    return out
end

test("issue #6: Scan.TradeSkill clears learned recipes from planned while preserving unlearned ones", function()
    local agility = assert(findRecipe("alchemy", "Elixir of Minor Agility"))
    local swift = assert(findRecipe("alchemy", "Swiftness Potion"))
    local bag = assert(findRecipe("tailoring", "Linen Bag"))
    local keyAgility = ns.RecipeKey(agility)
    local keySwift = ns.RecipeKey(swift)
    local keyBag = ns.RecipeKey(bag)

    ns.Planned("alchemy")[keyAgility] = true
    ns.Planned("alchemy")[keySwift] = true
    ns.Planned("tailoring")[keyBag] = true

    -- Linked window must not clear planned
    mockTradeSkill = {
        prof = "Alchemy",
        linked = true,
        recipes = {
            [agility.sp] = { name = agility.n, item = agility.i, learned = true },
        },
    }
    ns.Scan.TradeSkill()
    eq(ns.cdb.planned.alchemy[keyAgility], true, "linked tradeskill window does not clear planned")

    -- Own tradeskill scan clears learned recipe from planned, keeps unlearned and other professions
    mockTradeSkill = {
        prof = "Alchemy",
        linked = false,
        recipes = {
            [agility.sp] = { name = agility.n, item = agility.i, learned = true },
            [swift.sp] = { name = swift.n, item = swift.i, learned = false },
        },
    }
    ns.Scan.TradeSkill()
    eq(ns.cdb.known.alchemy[keyAgility], true, "Elixir of Minor Agility marked known")
    eq(ns.cdb.planned.alchemy[keyAgility], nil, "learned recipe cleared from planned")
    eq(ns.cdb.planned.alchemy[keySwift], true, "unlearned planned recipe preserved")
    eq(ns.cdb.planned.tailoring[keyBag], true, "other profession planned recipe untouched")
end)

test("issue #6: learned optional recipe disappears from Step 2 without red warning", function()
    local items, books = allKnownItems()
    for id in pairs(items) do
        if not books[id] then setAH(id, 5000, 500) end
    end
    local agility = assert(findRecipe("alchemy", "Elixir of Minor Agility"))
    local keyAgility = ns.RecipeKey(agility)
    mockItemName[agility.book] = "Recipe: Elixir of Minor Agility"
    -- Make Elixir of Minor Agility's reagents dirt cheap so it's a top Step 2 optional recipe
    setAH(2452, 10, 500) -- Swiftthistle
    setAH(765, 10, 500)  -- Silverleaf

    -- Before learning: unticked recipe appears in Step 2; ticking it uses it in the plan
    local planUnticked = assert(ns.UI.Compute("alchemy", 50, 80))
    local sawBefore = false
    for _, txt in ipairs(step2Checks(ns.UI.Render(planUnticked))) do
        if txt:find("Recipe: Elixir of Minor Agility", 1, true) then sawBefore = true end
    end
    ok(sawBefore, "unlearned optional recipe appears in Step 2")

    ns.Planned("alchemy")[keyAgility] = true
    local planTicked = assert(ns.UI.Compute("alchemy", 50, 80))
    ok(planTicked.baseline, "baseline attached while optional recipe is ticked")
    local sawTicked, sawTickedErr = false, false
    for _, txt in ipairs(step2Checks(ns.UI.Render(planTicked))) do
        if txt:find("Recipe: Elixir of Minor Agility", 1, true) then
            sawTicked = true
            if txt:find("not used by the plan", 1, true) then sawTickedErr = true end
        end
    end
    ok(sawTicked, "ticked optional recipe appears in Step 2")
    eq(sawTickedErr, false, "used ticked recipe has no red warning")

    -- (a) Learn via Scan.TradeSkill: disappears from Step 2 immediately on old plan AND after Re-plan
    mockTradeSkill = {
        prof = "Alchemy",
        linked = false,
        recipes = {
            [agility.sp] = { name = agility.n, item = agility.i, learned = true },
        },
    }
    ns.Scan.TradeSkill()
    for _, txt in ipairs(step2Checks(ns.UI.Render(planTicked))) do
        ok(not txt:find("Recipe: Elixir of Minor Agility", 1, true),
            "learned recipe disappears from Step 2 even on stale pre-replan view: " .. txt)
    end

    local planAfter = assert(ns.UI.Compute("alchemy", 50, 80))
    eq(planAfter.baseline, nil, "no baseline once the only planned recipe is cleared")
    for _, txt in ipairs(step2Checks(ns.UI.Render(planAfter))) do
        ok(not txt:find("Recipe: Elixir of Minor Agility", 1, true),
            "learned recipe does not appear in Step 2 after replan: " .. txt)
        ok(not txt:find("not used by the plan", 1, true),
            "no red warning in Step 2 after replan: " .. txt)
    end
    local usedInSteps = false
    for _, st in ipairs(planAfter.steps) do
        if st.rec == agility then usedInSteps = true end
    end
    ok(usedInSteps, "learned recipe is still used in the leveling plan")

    -- (b) Defensive: if both known and planned contain the key (e.g. direct state / pre-fix DB),
    -- UI.Render still omits it from Step 2 and UI.Compute skips redundant baseline.
    ns.Planned("alchemy")[keyAgility] = true
    local planBoth = assert(ns.UI.Compute("alchemy", 50, 80))
    eq(planBoth.baseline, nil, "known-only planned recipe does not trigger a redundant baseline")
    for _, txt in ipairs(step2Checks(ns.UI.Render(planBoth))) do
        ok(not txt:find("Recipe: Elixir of Minor Agility", 1, true),
            "known recipe filtered out of Step 2 even if still in planned: " .. txt)
        ok(not txt:find("not used by the plan", 1, true),
            "no red warning when known recipe is still in planned: " .. txt)
    end
end)

test("issue #6: ADDON_LOADED prunes already-known recipes from planned", function()
    local agility = assert(findRecipe("alchemy", "Elixir of Minor Agility"))
    local swift = assert(findRecipe("alchemy", "Swiftness Potion"))
    local keyAgility = ns.RecipeKey(agility)
    local keySwift = ns.RecipeKey(swift)

    jewilUI_ProfessionLevelerCharDB = {
        known = { alchemy = { [keyAgility] = true } },
        planned = { alchemy = { [keyAgility] = true, [keySwift] = true } },
    }
    onEvent(frames[1], "ADDON_LOADED", "jewilUI_ProfessionLeveler")

    eq(ns.cdb.planned.alchemy[keyAgility], nil, "already-known recipe pruned from planned on load")
    eq(ns.cdb.planned.alchemy[keySwift], true, "unlearned planned recipe kept on load")
end)

-- Issue #8: clicking Re-plan must preserve a custom Start skill until cleared or tab-switched.
local function uiWidgets()
    local editBoxes, replanBtn, tabsByName = {}, nil, {}
    for _, f in ipairs(frames) do
        if f._type == "EditBox" then
            editBoxes[#editBoxes + 1] = f
        elseif f._type == "Button" then
            local txt = f:GetText()
            if txt == "Re-plan" then
                replanBtn = f
            elseif txt ~= "" then
                tabsByName[txt] = f
            end
        end
    end
    return {
        startBox = assert(editBoxes[1], "startBox not found"),
        targetBox = assert(editBoxes[2], "targetBox not found"),
        replan = assert(replanBtn, "Re-plan button not found"),
        tabs = tabsByName,
    }
end

local function typeInBox(box, text)
    box._text = tostring(text or "")
    local onChange = box:GetScript("OnTextChanged")
    if onChange then onChange(box, true) end
end

local function pressEnter(box)
    local fn = assert(box:GetScript("OnEnterPressed"), "OnEnterPressed script missing")
    fn(box)
end

local function click(btn)
    local fn = assert(btn:GetScript("OnClick"), "OnClick script missing")
    fn(btn)
end

local function seedTailoringAndAlchemyPrices()
    local items, books = allKnownItems()
    for id in pairs(items) do
        setAH(id, books[id] and 20000 or 200, 1000)
    end
end

test("issue #8: custom Start skill entered via Enter persists across Re-plan clicks", function()
    seedTailoringAndAlchemyPrices()
    mockCharProfs = { { name = "Tailoring", rank = 50, maxRank = 150, line = 197 } }

    ns.UI.Show("tailoring")
    eq(ns.UI._live.tailoring.start, 50, "initial plan uses character current skill")

    local w = uiWidgets()
    typeInBox(w.startBox, "150")
    pressEnter(w.startBox)
    eq(ns.UI._live.tailoring.start, 150, "Enter builds plan from custom start skill 150")

    click(w.replan)
    eq(ns.UI._live.tailoring.start, 150, "first Re-plan click keeps custom start skill 150")

    click(w.replan)
    eq(ns.UI._live.tailoring.start, 150, "second Re-plan click keeps custom start skill 150")
end)

test("issue #8: custom Start skill typed before Re-plan persists across repeated Re-plan clicks", function()
    seedTailoringAndAlchemyPrices()
    mockCharProfs = { { name = "Tailoring", rank = 50, maxRank = 150, line = 197 } }

    ns.UI.Show("tailoring")
    eq(ns.UI._live.tailoring.start, 50, "initial plan uses character current skill")

    local w = uiWidgets()
    typeInBox(w.startBox, "150")
    click(w.replan)
    eq(ns.UI._live.tailoring.start, 150, "first Re-plan uses newly typed custom start skill 150")

    click(w.replan)
    eq(ns.UI._live.tailoring.start, 150, "second Re-plan still keeps custom start skill 150")
end)

test("issue #8: custom Start skill from slash command persists across Re-plan clicks", function()
    seedTailoringAndAlchemyPrices()
    mockCharProfs = { { name = "Tailoring", rank = 50, maxRank = 150, line = 197 } }

    SlashCmdList.JEWILUI_PROFESSIONLEVELER("tailoring 150")
    eq(ns.UI._live.tailoring.start, 150, "slash command builds plan from custom start skill 150")

    local w = uiWidgets()
    click(w.replan)
    eq(ns.UI._live.tailoring.start, 150, "Re-plan keeps slash-command custom start skill 150")
end)

test("issue #8: blanking Start skill or switching tabs clears custom override; default tracks skill-ups", function()
    seedTailoringAndAlchemyPrices()
    mockCharProfs = {
        { name = "Tailoring", rank = 50, maxRank = 150, line = 197 },
        { name = "Alchemy", rank = 80, maxRank = 150, line = 171 },
    }

    ns.UI.Show("tailoring")
    local w = uiWidgets()

    -- Without a custom start skill, leveling up and clicking Re-plan picks up the new character skill
    mockCharProfs[1].rank = 75
    click(w.replan)
    eq(ns.UI._live.tailoring.start, 75, "Re-plan without custom start tracks increased character skill")

    -- Setting a custom start skill, then blanking the box and clicking Re-plan reverts to current skill
    typeInBox(w.startBox, "150")
    pressEnter(w.startBox)
    eq(ns.UI._live.tailoring.start, 150, "custom start skill 150 active")
    typeInBox(w.startBox, "")
    click(w.replan)
    eq(ns.UI._live.tailoring.start, 75, "blanking Start skill and clicking Re-plan reverts to current skill")

    -- Setting a custom start skill, then blanking the box and pressing Enter reverts to current skill
    typeInBox(w.startBox, "150")
    pressEnter(w.startBox)
    eq(ns.UI._live.tailoring.start, 150, "custom start skill 150 active again")
    typeInBox(w.startBox, "")
    pressEnter(w.startBox)
    eq(ns.UI._live.tailoring.start, 75, "blanking Start skill and pressing Enter reverts to current skill")

    -- Setting a custom start skill on Tailoring and switching to Alchemy clears the override
    typeInBox(w.startBox, "150")
    pressEnter(w.startBox)
    eq(ns.UI._live.tailoring.start, 150, "custom start skill 150 set on Tailoring")
    click(assert(w.tabs["Alchemy"], "Alchemy tab not found"))
    eq(ns.UI._live.alchemy.start, 80, "switching to Alchemy tab uses Alchemy current skill, not 150")
    mockCharProfs[2].rank = 95
    click(w.replan)
    eq(ns.UI._live.alchemy.start, 95, "Re-plan after tab switch continues tracking current skill")
end)

test("issue #8: custom Start skill updates when re-typed and survives window toggle", function()
    seedTailoringAndAlchemyPrices()
    mockCharProfs = { { name = "Tailoring", rank = 50, maxRank = 150, line = 197 } }

    ns.UI.Show("tailoring")
    local w = uiWidgets()
    eq(w.startBox:GetText(), "50", "startBox displays current plan start")

    -- Set custom 150, then update to 200 by typing + Re-plan
    typeInBox(w.startBox, "150")
    pressEnter(w.startBox)
    eq(ns.UI._live.tailoring.start, 150, "custom start 150 active")
    eq(w.startBox:GetText(), "150", "startBox displays custom start 150")

    typeInBox(w.startBox, "200")
    click(w.replan)
    eq(ns.UI._live.tailoring.start, 200, "re-typing custom start updates to 200")

    -- Closing and reopening the window with /cp preserves custom start across Re-plan
    ns.UI.Toggle()
    ns.UI.Toggle()
    click(w.replan)
    eq(ns.UI._live.tailoring.start, 200, "Re-plan after hide/reopen still keeps custom start 200")
end)

-- =========================================================================
-- Issues #11-#16 (Small Polish Batch)
-- =========================================================================

local function findAvoidGreenCheck()
    for _, f in ipairs(frames) do
        if f._type == "CheckButton" and f._parent and f._parent._name == "jewilUI_ProfessionLevelerFrame" then
            return f
        end
    end
end

local function visibleRowTexts()
    local out = {}
    for _, f in ipairs(frames) do
        if f._type == "Button" and f._shown and f.fs then
            local txt = stripColor(f.fs:GetText())
            if txt ~= "" and txt ~= " " then out[#out + 1] = txt end
        end
    end
    return out
end

local function hasVisibleText(needle)
    for _, txt in ipairs(visibleRowTexts()) do
        if txt:find(needle, 1, true) then return true end
    end
    return false
end

local function hasPrint(needle)
    for _, p in ipairs(prints) do
        if stripColor(p):find(needle, 1, true) then return true end
    end
    return false
end

local function findItemRow(itemID)
    for _, f in ipairs(frames) do
        if f._type == "Button" and f._shown and f.item == itemID then
            return f
        end
    end
    error("visible row not found for item " .. tostring(itemID))
end

local function hoverItemRow(itemID)
    local found = findItemRow(itemID)
    mockTooltip = { lines = {}, itemID = nil, shown = false }
    local onEnter = assert(found:GetScript("OnEnter"), "row OnEnter missing")
    onEnter(found)
    return mockTooltip
end

local function shiftClickItemRow(itemID)
    local found = findItemRow(itemID)
    local searched
    local origSearch = ns.UI.SearchItem
    local origShift = IsShiftKeyDown
    ns.UI.SearchItem = function(id) searched = id end
    IsShiftKeyDown = function() return true end
    local okCall, err = pcall(function() click(found) end)
    ns.UI.SearchItem = origSearch
    IsShiftKeyDown = origShift
    if not okCall then error(err) end
    return searched
end

local function tooltipHasLine(tt, needle)
    for _, line in ipairs(tt.lines) do
        if stripColor(line):find(needle, 1, true) then return true end
    end
    return false
end

test("issue #11: toggling Avoid green in UI marks other professions' saved plans stale", function()
    seedTailoringAndAlchemyPrices()
    ns.UI.Show("alchemy")
    ns.UI.Show("tailoring")

    local w = uiWidgets()
    local green = assert(findAvoidGreenCheck(), "Avoid green checkbox not found")
    eq(ns.db.opts.avoidGreen, true, "avoidGreen starts true")

    green:SetChecked(false)
    click(green)
    eq(ns.db.opts.avoidGreen, false, "avoidGreen toggled to false")

    -- Switching to Alchemy should show the stale-settings notice on its saved plan
    click(assert(w.tabs["Alchemy"], "Alchemy tab not found"))
    ok(hasVisibleText("Settings changed since this plan was made."),
        "Alchemy saved plan should be marked stale after toggling Avoid green on Tailoring")
end)

test("issue #12: Scan.Trainer only marks professions updated in that trainer visit stale", function()
    seedTailoringAndAlchemyPrices()

    -- Build fresh plans for both Alchemy and Tailoring, with pre-existing Alchemy trainer data
    ns.db.trainer.alchemy = { ["s:2329"] = { skill = 1, cost = 10 } }
    ns.UI.Show("alchemy")
    ns.UI.Show("tailoring")

    -- Visit a Tailoring trainer only
    mockTrainerServices = {
        { name = "Bolt of Linen Cloth", skill = "Tailoring", rank = 1, cost = 50 },
    }
    onEvent(frames[1], "TRAINER_SHOW")

    ok(hasVisibleText("New trainer data was recorded."),
        "Tailoring plan should be marked stale after scanning a Tailoring trainer")

    local w = uiWidgets()
    click(assert(w.tabs["Alchemy"], "Alchemy tab not found"))
    ok(not hasVisibleText("New trainer data was recorded."),
        "Alchemy plan should NOT be marked stale when only Tailoring trainer data was scanned")
end)

test("issue #13: /cp ahsell rejects unknown subcommands without removing items", function()
    seedTailoringAndAlchemyPrices()
    ns.UI.Show("alchemy")
    ns.UI.Show("tailoring")

    SlashCmdList.JEWILUI_PROFESSIONLEVELER("ahsell add 2996")
    eq(ns.db.ahSell[2996], true, "2996 added to ahSell")

    -- Replan Alchemy so we can also confirm invalid commands don't mark plans stale
    local w = uiWidgets()
    click(assert(w.tabs["Alchemy"], "Alchemy tab not found"))
    click(w.replan)
    click(assert(w.tabs["Tailoring"], "Tailoring tab not found"))

    prints = {}
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("ahsell ad 2996")
    eq(ns.db.ahSell[2996], true, "typo 'ad' must not remove 2996 from ahSell")
    ok(not hasPrint("Removed"), "typo 'ad' must not print Removed")

    prints = {}
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("ahsell bogus 2996")
    eq(ns.db.ahSell[2996], true, "unknown subcommand must not remove 2996 from ahSell")
    ok(not hasPrint("Removed"), "unknown subcommand must not print Removed")

    -- Invalid subcommands should not have marked other saved plans stale
    click(assert(w.tabs["Alchemy"], "Alchemy tab not found"))
    ok(not hasVisibleText("Settings changed since this plan was made."),
        "invalid ahsell subcommand should not mark other plans stale")

    -- Valid remove still works
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("ahsell remove 2996")
    eq(ns.db.ahSell[2996], nil, "valid 'remove' removes 2996 from ahSell")
end)

test("issue #13: /cp opt requires on or off and ignores invalid values", function()
    eq(ns.db.opts.useBags, true, "useBags defaults to true")
    eq(ns.db.opts.avoidGreen, true, "avoidGreen defaults to true")

    prints = {}
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt bags yes")
    eq(ns.db.opts.useBags, true, "'opt bags yes' must not flip useBags to false")
    ok(hasPrint("Usage:"), "'opt bags yes' should print usage")

    prints = {}
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt bags 1")
    eq(ns.db.opts.useBags, true, "'opt bags 1' must not flip useBags to false")

    SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt green on")
    eq(ns.db.opts.avoidGreen, false, "'opt green on' sets avoidGreen false")

    prints = {}
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt green maybe")
    eq(ns.db.opts.avoidGreen, false, "'opt green maybe' must not flip avoidGreen to true")
    ok(hasPrint("Usage:"), "'opt green maybe' should print usage")

    -- Case-insensitive on/off still works
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt bags OFF")
    eq(ns.db.opts.useBags, false, "'opt bags OFF' works")
    SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt bags ON")
    eq(ns.db.opts.useBags, true, "'opt bags ON' works")
end)

test("issue #14: Materials tooltip omits AH search hint for vendor-only items", function()
    seedTailoringAndAlchemyPrices()
    -- Coarse Thread (2320) has vendorSeed = 10c (< 200c AH), so it is vendor-only.
    -- Linen Cloth (2589) is bought on AH.
    ns.UI.Show("tailoring", 1, 75)

    local plan = assert(ns.UI._live.tailoring)
    local linen = assert(findShopRow(plan, 2589), "Linen Cloth in shopping list")
    local thread = assert(findShopRow(plan, 2320), "Coarse Thread in shopping list")
    ok(linen.ah > 0, "Linen Cloth bought on AH")
    eq(thread.ah, 0, "Coarse Thread not bought on AH")
    ok(thread.vendor > 0, "Coarse Thread bought from vendor")

    local ttLinen = hoverItemRow(2589)
    eq(ttLinen.itemID, 2589, "Linen Cloth tooltip shows item")
    ok(tooltipHasLine(ttLinen, "Shift-click to search the AH"),
        "AH material should show Shift-click AH search hint")

    local ttThread = hoverItemRow(2320)
    eq(ttThread.itemID, 2320, "Coarse Thread tooltip still shows item")
    ok(not tooltipHasLine(ttThread, "Shift-click to search the AH"),
        "vendor-only material should omit Shift-click AH search hint")

    eq(shiftClickItemRow(2589), 2589, "Shift-clicking AH material searches AH")
    eq(shiftClickItemRow(2320), nil, "Shift-clicking vendor-only material does not search AH")
end)

test("issue #14: Recipes tooltip omits AH search hint for vendor and unpriced books", function()
    seedTailoringAndAlchemyPrices()
    -- Philosopher's Stone recipe book (9303) is required for Alchemy 220->275.
    -- Case 1: unpriced ("Not on AH")
    mockAucPrice[9303] = nil
    mockVendor[9303] = nil
    ns.UI.Show("alchemy", 220, 275)
    local ttUnpriced = hoverItemRow(9303)
    eq(ttUnpriced.itemID, 9303, "unpriced book still shows item tooltip")
    ok(not tooltipHasLine(ttUnpriced, "Shift-click to search the AH"),
        "unpriced ('Not on AH') recipe book should omit Shift-click AH search hint")
    eq(shiftClickItemRow(9303), nil, "Shift-clicking unpriced book does not search AH")

    -- Case 2: vendor-only recipe book
    mockVendor[9303] = 8000
    ns.UI.Replan()
    local ttVendor = hoverItemRow(9303)
    eq(ttVendor.itemID, 9303, "vendor book still shows item tooltip")
    ok(not tooltipHasLine(ttVendor, "Shift-click to search the AH"),
        "vendor recipe book should omit Shift-click AH search hint")
    eq(shiftClickItemRow(9303), nil, "Shift-clicking vendor book does not search AH")

    -- Case 3: AH recipe book
    mockVendor[9303] = nil
    setAH(9303, 5000, 5)
    ns.UI.Replan()
    local ttAH = hoverItemRow(9303)
    eq(ttAH.itemID, 9303, "AH book shows item tooltip")
    ok(tooltipHasLine(ttAH, "Shift-click to search the AH"),
        "AH recipe book should show Shift-click AH search hint")
    eq(shiftClickItemRow(9303), 9303, "Shift-clicking AH book searches AH")
end)

test("issue #16: .toc makes jewilUI an optional dependency", function()
    local f = assert(io.open(root .. "jewilUI_ProfessionLeveler.toc", "r"), "cannot open .toc")
    local content = f:read("*a")
    f:close()

    local deps = content:match("##%s*Dependencies:%s*([^\r\n]+)") or ""
    local optDeps = content:match("##%s*OptionalDeps:%s*([^\r\n]+)") or ""

    ok(deps:find("Auctionator", 1, true) ~= nil, "Auctionator remains in Dependencies")
    ok(deps:find("jewilUI", 1, true) == nil, "jewilUI must not be a hard Dependency")
    ok(optDeps:find("jewilUI", 1, true) ~= nil, "jewilUI should be listed in OptionalDeps")
end)

-- =========================================================================
-- Issue #25: Auctionator Shopping List export
-- =========================================================================
local function isEffectivelyShown(f)
    while f do
        if f.IsShown and not f:IsShown() then return false end
        f = f._parent
    end
    return true
end

local function findExportButton()
    for _, f in ipairs(frames) do
        if f._type == "Button" and isEffectivelyShown(f) then
            local txt = stripColor(f:GetText() or "")
            if txt:lower():find("auctionator", 1, true) then
                return f
            end
        end
    end
end

local function parseSearchString(s)
    local parts = {}
    local idx = 1
    while true do
        local sep = s:find(";", idx, true)
        if not sep then
            parts[#parts + 1] = s:sub(idx)
            break
        end
        parts[#parts + 1] = s:sub(idx, sep - 1)
        idx = sep + 1
    end
    local raw = parts[1] or ""
    local exact = raw:match("^\"(.*)\"$")
    return {
        name = exact or raw,
        isExact = exact ~= nil,
        quantity = tonumber(parts[14]),
    }
end

test("issue #25: Step 3 export button pushes AH materials to an Auctionator shopping list", function()
    seedTailoringAndAlchemyPrices()
    -- Coarse Thread (2320) is vendor-only (10c vendorSeed < 200c AH); Linen Cloth (2589) is AH.
    ns.UI.Show("tailoring", 1, 75)

    local plan = assert(ns.UI._live.tailoring)
    local linen = assert(findShopRow(plan, 2589), "Linen Cloth in shopping list")
    local thread = assert(findShopRow(plan, 2320), "Coarse Thread in shopping list")
    ok(linen.ah > 0, "Linen Cloth bought on AH")
    eq(thread.ah, 0, "Coarse Thread is vendor-only")

    local btn = assert(findExportButton(), "visible Auctionator export button should exist in Step 3")
    eq(btn:GetText(), "Search with Auctionator", "button text matches requested label")
    eq(btn._kind, "primary", "button uses primary (white/dark-text) style")
    eq(btn:GetHeight(), 32, "button matches Re-plan height")
    click(btn)

    eq(#mockShoppingLists, 1, "CreateShoppingList called once")
    local list = mockShoppingLists[1]
    eq(list.callerID, "jewilUI_ProfessionLeveler", "callerID is addon name")
    ok(list.name:lower():find("tailoring", 1, true) ~= nil, "list name identifies profession: " .. list.name)

    local byName = {}
    for _, s in ipairs(list.items) do
        local p = parseSearchString(s)
        byName[p.name] = p
    end
    local linenTerm = assert(byName["Linen Cloth"], "Linen Cloth should be in exported shopping list")
    eq(linenTerm.isExact, true, "exported search term should use exact match")
    eq(linenTerm.quantity, linen.ah, "exported quantity should match AH quantity")
    eq(byName["Coarse Thread"], nil, "vendor-only material must not be exported to Auctionator")
    ok(hasPrint("Created an Auctionator shopping list with required materials. Open the auctionator shopping tab to search in bulk."),
        "prints expected chat confirmation message")
end)

test("issue #25: export uses AH-only quantity for split AH+vendor and bagged materials", function()
    -- Tailoring 1->50 uses Bolt of Linen Cloth (2x Linen Cloth 2589).
    -- Put 10 Linen Cloth in bags, 20 cheap on AH, and the rest from vendor.
    mockBags[2589] = 10
    setAH(2589, 50, 20)
    mockVendor[2589] = 500
    -- Coarse Thread (2320) fully covered by bags so it has ah == 0.
    mockBags[2320] = 500
    ns.UI.Show("tailoring", 1, 50)

    local plan = assert(ns.UI._live.tailoring)
    local linen = assert(findShopRow(plan, 2589), "Linen Cloth in shopping list")
    ok(linen.bags > 0 and linen.ah > 0 and linen.vendor > 0, "Linen Cloth split across bags, AH, and vendor")

    local btn = assert(findExportButton(), "export button should be visible when AH items exist")
    click(btn)

    eq(#mockShoppingLists, 1, "CreateShoppingList called once")
    local byName = {}
    for _, s in ipairs(mockShoppingLists[1].items) do
        local p = parseSearchString(s)
        byName[p.name] = p
    end
    local linenTerm = assert(byName["Linen Cloth"], "Linen Cloth exported")
    eq(linenTerm.quantity, linen.ah, "quantity must be AH portion only, not AH+vendor or bags")
    eq(byName["Coarse Thread"], nil, "bags-only item must not be exported")
end)

test("issue #25: export does not create an empty list when nothing is bought on the AH", function()
    -- Everything needed for Tailoring 1->50 is in bags.
    mockBags[2589] = 500
    mockBags[2320] = 500
    ns.UI.Show("tailoring", 1, 50)

    local plan = assert(ns.UI._live.tailoring)
    for _, row in ipairs(plan.shopping) do
        eq(row.ah, 0, "no AH purchases needed")
    end

    ok(type(ns.UI.ExportShoppingList) == "function", "ns.UI.ExportShoppingList helper exists")
    local exported = ns.UI.ExportShoppingList(plan)
    ok(not exported, "export returns false/nil when there are no AH items")
    eq(#mockShoppingLists, 0, "CreateShoppingList must not be called for an empty AH list")
end)

test("issue #25: export handles missing Auctionator shopping list API cleanly", function()
    seedTailoringAndAlchemyPrices()
    ns.UI.Show("tailoring", 1, 75)
    local plan = assert(ns.UI._live.tailoring)

    ok(type(ns.UI.ExportShoppingList) == "function", "ns.UI.ExportShoppingList helper exists")
    local savedCreate = Auctionator.API.v1.CreateShoppingList
    Auctionator.API.v1.CreateShoppingList = nil
    prints = {}
    local callOk, exported = pcall(ns.UI.ExportShoppingList, plan)
    Auctionator.API.v1.CreateShoppingList = savedCreate

    ok(callOk, "missing Auctionator API should not throw an error: " .. tostring(exported))
    ok(not exported, "export returns false/nil when Auctionator API is unavailable")
    ok(#prints > 0, "prints a user-facing notice when Auctionator API is unavailable")
end)

test("issue #25: export includes AH recipe books first and excludes vendor/unpriced books", function()
    seedTailoringAndAlchemyPrices()
    -- Case 1: Recipe: Philosopher's Stone (9303) bought on AH
    mockVendor[9303] = nil
    setAH(9303, 5000, 5)
    ns.UI.Show("alchemy", 220, 275)

    local btn = assert(findExportButton(), "export button visible for Alchemy plan")
    click(btn)

    eq(#mockShoppingLists, 1, "CreateShoppingList called once")
    local list = mockShoppingLists[1]
    eq(list.name, "Profession Leveler - Alchemy", "list name is per-profession")
    local first = parseSearchString(list.items[1])
    eq(first.name, "Recipe: Philosopher's Stone", "AH recipe book exported first")
    eq(first.isExact, true, "recipe book uses exact search")
    eq(first.quantity, 1, "recipe book quantity is 1")

    -- Case 2: vendor-only recipe book is excluded
    mockShoppingLists = {}
    mockVendor[9303] = 4000
    ns.UI.Replan()
    click(assert(findExportButton()))
    eq(#mockShoppingLists, 1, "CreateShoppingList called for remaining AH materials")
    for _, s in ipairs(mockShoppingLists[1].items) do
        ok(parseSearchString(s).name ~= "Recipe: Philosopher's Stone",
            "vendor-only recipe book must not be exported")
    end

    -- Case 3: unpriced ('Not on AH') recipe book is excluded
    mockShoppingLists = {}
    mockVendor[9303] = nil
    mockAucPrice[9303] = nil
    ns.UI.Replan()
    click(assert(findExportButton()))
    eq(#mockShoppingLists, 1, "CreateShoppingList called for remaining AH materials")
    for _, s in ipairs(mockShoppingLists[1].items) do
        ok(parseSearchString(s).name ~= "Recipe: Philosopher's Stone",
            "unpriced recipe book must not be exported")
    end
end)

test("issue #25: Step 3 hides export button when no AH items exist and shows tooltip when visible", function()
    -- Everything in bags => button hidden
    mockBags[2589] = 500
    mockBags[2320] = 500
    ns.UI.Show("tailoring", 1, 50)
    eq(findExportButton(), nil, "export button hidden when plan has no AH items")

    -- Add an AH recipe book only (all Alchemy 220->275 mats in bags, Philosopher's Stone book on AH)
    local items, books = allKnownItems()
    for id in pairs(items) do
        if not books[id] then mockBags[id] = 5000 end
    end
    mockBags[9149] = nil -- do not already own Philosopher's Stone
    setAH(9303, 5000, 5)
    ns.UI.Show("alchemy", 220, 275)

    local btn = assert(findExportButton(), "export button visible when only an AH recipe book is needed")
    local onEnter = assert(btn:GetScript("OnEnter"), "export button has OnEnter")
    onEnter(btn)
    ok(tooltipHasLine(mockTooltip, "Profession Leveler - Alchemy"), "tooltip names target Auctionator list")
    click(btn)
    eq(#mockShoppingLists, 1, "CreateShoppingList called for AH recipe book")
    eq(#mockShoppingLists[1].items, 1, "exactly 1 item exported")
    eq(parseSearchString(mockShoppingLists[1].items[1]).name, "Recipe: Philosopher's Stone", "book exported")
end)

test("issue #25: export clicks Auctionator Shopping tab before creating list when AH is open", function()
    seedTailoringAndAlchemyPrices()
    ns.UI.Show("tailoring", 1, 75)
    local plan = assert(ns.UI._live.tailoring)

    local events = {}
    local origCreate = Auctionator.API.v1.CreateShoppingList
    Auctionator.API.v1.CreateShoppingList = function(callerID, name, searchStrings)
        events[#events + 1] = "create"
        return origCreate(callerID, name, searchStrings)
    end
    AuctionatorTabs_Shopping = {
        Click = function() events[#events + 1] = "tab" end,
    }

    -- AH closed: should NOT click Shopping tab
    AuctionFrame = { IsShown = function() return false end }
    AuctionHouseFrame = nil
    ns.UI.ExportShoppingList(plan)
    eq(#events, 1, "only create runs when AH is closed")
    eq(events[1], "create", "create ran without tab click")

    -- Legacy AH (AuctionFrame) open: clicks Shopping tab BEFORE CreateShoppingList
    events = {}
    AuctionFrame = { IsShown = function() return true end }
    ns.UI.ExportShoppingList(plan)
    eq(#events, 2, "tab click and create both ran when AuctionFrame is open")
    eq(events[1], "tab", "AuctionatorTabs_Shopping:Click runs first")
    eq(events[2], "create", "CreateShoppingList runs second")

    -- Modern AH (AuctionHouseFrame) open: also clicks Shopping tab first
    events = {}
    AuctionFrame = nil
    AuctionHouseFrame = { IsShown = function() return true end }
    ns.UI.ExportShoppingList(plan)
    eq(#events, 2, "tab click and create both ran when AuctionHouseFrame is open")
    eq(events[1], "tab", "AuctionatorTabs_Shopping:Click runs first")
    eq(events[2], "create", "CreateShoppingList runs second")

    -- Cleanup globals
    AuctionFrame, AuctionHouseFrame, AuctionatorTabs_Shopping = nil, nil, nil
    Auctionator.API.v1.CreateShoppingList = origCreate
end)

-- =========================================================================
-- Issue #9: Live trainer scan name aliases
-- =========================================================================
test("issue #9: Scan.Trainer matches aliased Enchanting trainer name (Enchanted Thorium)", function()
    local bar = assert(findRecipe("enchanting", "Enchanted Thorium Bar"))
    mockTrainerServices = {
        { name = "Enchanted Thorium", skill = "Enchanting", rank = 250, cost = 4500 },
    }
    ns.Scan.Trainer()

    local info = ns.db.trainer.enchanting and ns.db.trainer.enchanting[ns.RecipeKey(bar)]
    ok(info, "Enchanted Thorium alias recorded under Enchanted Thorium Bar")
    eq(info.skill, 250, "recorded learn level")
    eq(info.cost, 4500, "recorded trainer fee")

    local cost, how = ns.Planner.Acquisition("enchanting", bar, {}, nil)
    eq(how, "trainer", "acquisition = trainer")
    eq(cost, 4500, "Planner.Acquisition uses scanned trainer fee")

    local learn, exact = ns.Planner.LearnLevel("enchanting", bar)
    eq(learn, 250, "Planner.LearnLevel uses scanned trainer skill")
    eq(exact, true, "learn level marked exact")
end)

test("issue #9: Scan.Trainer matches aliased Engineering trainer names", function()
    local fuel = assert(findRecipe("engineering", "Recipe: Goblin Rocket Fuel"))
    local cyl = assert(findRecipe("engineering", "Plans: Inlaid Mithril Cylinder"))
    mockTrainerServices = {
        { name = "Goblin Rocket Fuel Recipe", skill = "Engineering", rank = 205, cost = 2000 },
        { name = "Inlaid Mithril Cylinder Plans", skill = "Engineering", rank = 205, cost = 2500 },
    }
    ns.Scan.Trainer()

    local infoFuel = ns.db.trainer.engineering and ns.db.trainer.engineering[ns.RecipeKey(fuel)]
    local infoCyl = ns.db.trainer.engineering and ns.db.trainer.engineering[ns.RecipeKey(cyl)]
    ok(infoFuel, "Goblin Rocket Fuel Recipe recorded under Recipe: Goblin Rocket Fuel")
    ok(infoCyl, "Inlaid Mithril Cylinder Plans recorded under Plans: Inlaid Mithril Cylinder")
    eq(infoFuel.skill, 205, "Goblin Rocket Fuel learn level")
    eq(infoFuel.cost, 2000, "Goblin Rocket Fuel trainer fee")
    eq(infoCyl.skill, 205, "Inlaid Mithril Cylinder learn level")
    eq(infoCyl.cost, 2500, "Inlaid Mithril Cylinder trainer fee")

    local learnFuel, exactFuel = ns.Planner.LearnLevel("engineering", fuel)
    eq(learnFuel, 205, "LearnLevel for Recipe: Goblin Rocket Fuel")
    eq(exactFuel, true, "exact learn level")
end)

test("issue #9: Scan.Trainer alias matching is case-insensitive and TrainerData aliases resolve cleanly", function()
    local bar = assert(findRecipe("enchanting", "Enchanted Thorium Bar"))
    mockTrainerServices = {
        { name = "enchanted thorium", skill = "Enchanting", rank = 255, cost = 5000 },
    }
    ns.Scan.Trainer()

    local info = ns.db.trainer.enchanting and ns.db.trainer.enchanting[ns.RecipeKey(bar)]
    ok(info, "lowercase alias matched Enchanted Thorium Bar")
    eq(info.skill, 255, "recorded skill from lowercase alias")
    eq(info.cost, 5000, "recorded cost from lowercase alias")

    ok(ns.Data.trainerData.enchanting and ns.Data.trainerData.enchanting.aliases,
        "enchanting TrainerData exports aliases table")
    ok(ns.Data.trainerData.engineering and ns.Data.trainerData.engineering.aliases,
        "engineering TrainerData exports aliases table")
    for prof, td in pairs(ns.Data.trainerData) do
        if td.aliases then
            local byName = ns.Scan.Index(prof).byName
            for alias, target in pairs(td.aliases) do
                ok(byName[target:lower()],
                    prof .. ": alias " .. tostring(alias) .. " target " .. tostring(target) .. " exists in Recipes.lua")
            end
        end
    end
end)

test("issue #9: Scan.Trainer falls back to unambiguous item link for unaliased trainer names", function()
    -- Gold Bar (3577) is taught as "Transmute: Iron to Gold" and has no alias entry in TrainerData.
    local gold = assert(findRecipe("alchemy", "Gold Bar"))
    local fireToEarth = assert(findRecipeByBook("alchemy", 13483))
    local lifeToEarth = assert(findRecipeByBook("alchemy", 13488))

    mockTrainerServices = {
        -- Unambiguous item link: should match Gold Bar even without a static alias
        { name = "Transmute: Iron to Gold", skill = "Alchemy", rank = 225, cost = 3500, link = "|Hitem:3577|h[Gold Bar]|h" },
        -- Ambiguous item link (2 recipes make Essence of Earth 7076): must NOT guess
        { name = "Transmute: Unknown to Earth", skill = "Alchemy", rank = 275, cost = 9000, link = "|Hitem:7076|h[Essence of Earth]|h" },
    }
    ns.Scan.Trainer()

    local infoGold = ns.db.trainer.alchemy and ns.db.trainer.alchemy[ns.RecipeKey(gold)]
    ok(infoGold, "unaliased service matched via unambiguous item link")
    eq(infoGold.skill, 225, "recorded skill via item link")
    eq(infoGold.cost, 3500, "recorded cost via item link")

    eq(ns.db.trainer.alchemy[ns.RecipeKey(fireToEarth)], nil, "ambiguous item link did not guess Fire->Earth")
    eq(ns.db.trainer.alchemy[ns.RecipeKey(lifeToEarth)], nil, "ambiguous item link did not guess Life->Earth")
end)

local function rankCapBanners(lines)
    local caps = {}
    for _, l in ipairs(lines) do
        if l.cols then
            for _, c in ipairs(l.cols) do
                local text = stripColor(c[1])
                local cap = text:match("Train the next rank.- before (%d+)")
                if cap then caps[#caps + 1] = tonumber(cap) end
            end
        end
    end
    return caps
end

local function eqList(got, want, msg)
    eq(#got, #want, (msg or "list") .. " count")
    for i = 1, #want do
        eq(got[i], want[i], (msg or "list") .. "[" .. i .. "]")
    end
end

test("issue #10: planning 125->225 with maxRank 225 omits the 150 rank cap banner", function()
    seedTailoringAndAlchemyPrices()
    mockCharProfs = { { name = "Tailoring", rank = 125, maxRank = 225, line = 197 } }

    local plan = assert(ns.UI.Compute("tailoring", 125, 225))
    eqList(rankCapBanners(ns.UI.Render(plan)), {}, "125->225 with maxRank 225 has no rank banners")

    local frozen = ns.UI._freeze(plan, "tailoring")
    local thawed = ns.UI._thaw(frozen, ns.UI._byKey("tailoring"))
    eqList(rankCapBanners(ns.UI.Render(thawed)), {}, "thawed 125->225 plan still omits 150 banner")
end)

test("issue #10: planning 125->300 with maxRank 225 omits 150 banner but keeps 225 banner", function()
    seedTailoringAndAlchemyPrices()
    mockCharProfs = { { name = "Tailoring", rank = 125, maxRank = 225, line = 197 } }

    local plan = assert(ns.UI.Compute("tailoring", 125, 300))
    eqList(rankCapBanners(ns.UI.Render(plan)), { 225 }, "125->300 with maxRank 225 shows only 225 banner")
end)

test("issue #10: Journeyman (50/150) skips 75 banner and Artisan (200/300) skips 225 banner", function()
    seedTailoringAndAlchemyPrices()

    mockCharProfs = { { name = "Tailoring", rank = 50, maxRank = 150, line = 197 } }
    local plan1 = assert(ns.UI.Compute("tailoring", 50, 225))
    eqList(rankCapBanners(ns.UI.Render(plan1)), { 150 }, "50->225 with maxRank 150 shows only 150 banner")

    mockCharProfs = { { name = "Tailoring", rank = 200, maxRank = 300, line = 197 } }
    local plan2 = assert(ns.UI.Compute("tailoring", 200, 300))
    eqList(rankCapBanners(ns.UI.Render(plan2)), {}, "200->300 with maxRank 300 has no rank banners")
end)

test("issue #10: Apprentice (1/75) and unlearned profession still show all rank cap banners", function()
    seedTailoringAndAlchemyPrices()

    mockCharProfs = { { name = "Tailoring", rank = 1, maxRank = 75, line = 197 } }
    local plan1 = assert(ns.UI.Compute("tailoring", 1, 300))
    eqList(rankCapBanners(ns.UI.Render(plan1)), { 75, 150, 225 }, "1->300 with maxRank 75 shows all 3 banners")

    mockCharProfs = {}
    local plan2 = assert(ns.UI.Compute("tailoring", 1, 300))
    eqList(rankCapBanners(ns.UI.Render(plan2)), { 75, 150, 225 }, "1->300 unlearned shows all 3 banners")
end)

local function visibleRankBanners()
    local caps = {}
    for _, f in ipairs(frames) do
        if f._shown and f.cols then
            for _, fs in ipairs(f.cols) do
                if fs._shown then
                    local cap = stripColor(fs:GetText()):match("Train the next rank.- before (%d+)")
                    if cap then caps[#caps + 1] = tonumber(cap) end
                end
            end
        end
    end
    return caps
end

test("issue #10: training a higher rank hides obsolete rank banner on live refresh without replanning", function()
    seedTailoringAndAlchemyPrices()
    mockCharProfs = { { name = "Tailoring", rank = 125, maxRank = 150, line = 197 } }

    ns.UI.Show("tailoring", 125, 225)
    local plan = assert(ns.UI._live.tailoring, "live plan created")
    eqList(visibleRankBanners(), { 150 }, "125/150 displays 150 banner in window before training Expert")

    -- Character trains Expert (maxRank -> 225); SKILL_LINES_CHANGED refreshes the window without rebuilding plan
    mockCharProfs[1].maxRank = 225
    onEvent(frames[1], "SKILL_LINES_CHANGED")
    eq(ns.UI._live.tailoring, plan, "SKILL_LINES_CHANGED keeps existing plan instance")
    eqList(visibleRankBanners(), {}, "150 banner disappears from window once maxRank is 225")
end)

-- =========================================================================
-- Issue #17: Tiered AH pricing (order-book depth)
-- =========================================================================

-- Simulates an Auctionator Replicate Full Scan: updates Auctionator's flat min/qty DB
-- and fires Auctionator.FullScan.Events.ScanComplete with individual auction entries.
local function fireFullScan(entries)
    local scanData = {}
    local minPrice, totalQty = {}, {}
    for _, e in ipairs(entries) do
        local qty = e.qty or 1
        local buyout = e.buyout or ((e.unitPrice or 0) * qty)
        local rep = {}
        rep[3] = qty
        rep[10] = buyout
        rep[17] = e.item
        scanData[#scanData + 1] = { replicateInfo = rep }
        if qty > 0 and buyout > 0 then
            local unit = math.ceil(buyout / qty)
            if not minPrice[e.item] or unit < minPrice[e.item] then minPrice[e.item] = unit end
            totalQty[e.item] = (totalQty[e.item] or 0) + qty
        end
    end
    for id, p in pairs(minPrice) do
        setAH(id, p, totalQty[id], 0)
    end
    Auctionator.EventBus:Fire(nil, Auctionator.FullScan.Events.ScanComplete, scanData)
end

-- Simulates a live WoW commodity AH search (COMMODITY_SEARCH_RESULTS_UPDATED).
-- tiers = { { unitPrice, qty }, ... }
local function fireCommoditySearch(itemID, tiers)
    local results = {}
    local minP, totalQ = nil, 0
    for _, t in ipairs(tiers) do
        results[#results + 1] = { unitPrice = t[1], quantity = t[2] }
        if t[1] > 0 and t[2] > 0 then
            if not minP or t[1] < minP then minP = t[1] end
            totalQ = totalQ + t[2]
        end
    end
    mockCommodityResults[itemID] = results
    if minP then setAH(itemID, minP, totalQ, 0) end
    onEvent(frames[1], "COMMODITY_SEARCH_RESULTS_UPDATED", itemID)
end

-- Simulates a live WoW non-commodity item AH search (ITEM_SEARCH_RESULTS_UPDATED).
-- listings = { { buyout = copper_or_nil, qty = n }, ... }
local function fireItemSearch(itemID, listings)
    local results = {}
    local minP, totalQ = nil, 0
    for _, l in ipairs(listings) do
        local qty = l.qty or 1
        results[#results + 1] = { buyoutAmount = l.buyout, quantity = qty }
        if l.buyout and l.buyout > 0 and qty > 0 then
            local unit = math.ceil(l.buyout / qty)
            if not minP or unit < minP then minP = unit end
            totalQ = totalQ + qty
        end
    end
    mockItemResults[itemID] = results
    if minP then setAH(itemID, minP, totalQ, 0) end
    onEvent(frames[1], "ITEM_SEARCH_RESULTS_UPDATED", { itemID = itemID })
end

local function findMaterialRowCols(lines, itemName)
    for _, l in ipairs(lines) do
        if l.cols and #l.cols == 4 and stripColor(l.cols[1][1]):find(itemName, 1, true) then
            return l.cols
        end
    end
end

test("issue #17: FullScan captures per-tier depth and Planner computes exact tiered AH cost & price range", function()
    -- Tailoring 1->21: 10 crafts of Bolt of Linen Cloth (20 Linen Cloth) + 10 shirts reusing them.
    -- Two stacks at 50c (2 + 3 = 5), then 10 @ 200c, then 100 @ 500c.
    -- Exact cost for 20 units: 5*50 + 10*200 + 5*500 = 250 + 2000 + 2500 = 4750c.
    fireFullScan({
        { item = 2589, unitPrice = 50, qty = 2 },
        { item = 2589, unitPrice = 50, qty = 3 },
        { item = 2589, unitPrice = 200, qty = 10 },
        { item = 2589, unitPrice = 500, qty = 100 },
        { item = 999999, unitPrice = 10, qty = 50 }, -- irrelevant non-profession item
    })

    local plan = assert(ns.Planner.Build("tailoring", 1, 21))
    eq(#plan.gaps, 0, "no gaps")
    local linen = assert(findShopRow(plan, 2589), "Linen Cloth in shopping list")
    eq(linen.ah, 20, "buys 20 Linen Cloth")
    eq(linen.ahCost, 4750, "exact tiered AH cost (5*50 + 10*200 + 5*500)")
    eq(plan.totals.ah, 4750, "totals.ah equals tiered AH cost")
    near(plan.totals.net, plan.totals.ah + plan.totals.vendor + plan.totals.recipes - plan.totals.sale,
        1e-4, "totals.net identity")

    local lines = ns.UI.Render(plan)
    local cols = assert(findMaterialRowCols(lines, "Linen Cloth"), "Linen Cloth row rendered")
    local unitCol = stripColor(cols[3][1])
    ok(unitCol:find("50c", 1, true) and unitCol:find("5s 00c", 1, true),
        "Cost per Item displays price range (50c - 5s 00c), got: " .. unitCol)

    -- Freeze/thaw preserves tiered pricing and rendered output
    local frozen = ns.UI._freeze(plan, "tailoring")
    local thawed = ns.UI._thaw(frozen, ns.UI._byKey("tailoring"))
    local cols2 = assert(findMaterialRowCols(ns.UI.Render(thawed), "Linen Cloth"))
    eq(stripColor(cols2[3][1]), unitCol, "thawed price range matches")
end)

test("issue #17: Pass 1 is immune to bait auctions on paid patterns and baseline recipes", function()
    -- Baseline at skill 40->50: crafted Bolts (2x Linen @ 500c = 1000c) + Coarse Thread (10c) ~= 1010c/pt.
    setAH(2589, 500, 500)  -- Linen Cloth
    setAH(2996, 2000, 500) -- Bolt of Linen Cloth
    setAH(2320, 10, 500)   -- Coarse Thread

    -- (a) Bait auction on a paid pattern's reagent (Silk Cloth 4306): 1 @ 10c, 200 @ 5000c.
    -- Pattern costs 2000c. True savings from 1 cheap Silk Cloth is ~1000c (< 2000c), so MUST NOT buy.
    local baitPaid = {
        i = 999301, n = "Test Bait Pattern", k = { 40, 50, 55, 60 },
        src = "b", book = 999302, req = 40, rg = { 4306, 1 },
    }
    -- (b) Bait auction on a free recipe's reagent (Mageweave Cloth 4338): 1 @ 10c, 200 @ 5000c.
    -- Real deal paid pattern uses Runecloth (14047) @ 200c (plentiful), book costs 1000c.
    -- Over 9 remaining points it genuinely saves ~9*(1010 - 200) = ~7290c > 1000c, so MUST buy.
    local baitFree = {
        i = 999303, n = "Test Bait Free", k = { 40, 50, 55, 60 },
        src = "a", rg = { 4338, 1 },
    }
    local realDeal = {
        i = 999304, n = "Test Real Deal", k = { 40, 50, 55, 60 },
        src = "b", book = 999305, req = 40, rg = { 14047, 1 },
    }

    local baseLen = #ns.Data.recipes.tailoring
    local function cleanup()
        while #ns.Data.recipes.tailoring > baseLen do
            table.remove(ns.Data.recipes.tailoring)
        end
    end

    local okRun, err = pcall(function()
        table.insert(ns.Data.recipes.tailoring, baitPaid)
        setAH(999302, 2000, 1)
        fireCommoditySearch(4306, { { 10, 1 }, { 5000, 200 } })

        local planA = assert(ns.Planner.Build("tailoring", 40, 50))
        for _, a in ipairs(planA.acquire) do
            ok(a.rec ~= baitPaid, "Pass 1 must not buy pattern fooled by 1-unit bait auction")
        end

        -- Now test (b): bait auction on a free recipe must not hide a genuinely profitable pattern
        table.insert(ns.Data.recipes.tailoring, baitFree)
        table.insert(ns.Data.recipes.tailoring, realDeal)
        setAH(999305, 1000, 1)
        fireCommoditySearch(4338, { { 10, 1 }, { 5000, 200 } })
        fireCommoditySearch(14047, { { 200, 200 } })

        local planB = assert(ns.Planner.Build("tailoring", 40, 50))
        local boughtReal = false
        for _, a in ipairs(planB.acquire) do
            if a.rec == realDeal then boughtReal = true end
        end
        ok(boughtReal, "Pass 1 buys profitable pattern even when a free recipe has a 1-unit bait auction")
    end)
    cleanup()
    if not okRun then error(err, 0) end
end)

test("issue #17: hybrid AH + vendor split buys only AH tiers cheaper than vendor", function()
    -- Coarse Thread (2320) vendor price is 10c (VendorSeed).
    -- AH has 5 @ 4c (cheaper than vendor) and 50 @ 25c (pricier than vendor).
    -- Tailoring 40->55 uses >= 14 Coarse Thread.
    setAH(2589, 100, 500)  -- Linen Cloth
    setAH(2996, 1000, 500) -- Bolt of Linen Cloth (crafted from Linen instead)
    fireCommoditySearch(2320, { { 4, 5 }, { 25, 50 } })

    local plan = assert(ns.Planner.Build("tailoring", 40, 55))
    eq(#plan.gaps, 0, "no gaps")
    local thread = assert(findShopRow(plan, 2320), "Coarse Thread in shopping list")
    eq(thread.ah, 5, "buys only the 5 AH units priced below vendor (4c < 10c)")
    ok(thread.vendor >= 5, "buys remaining Coarse Thread from vendor instead of 25c AH tier")
    eq(thread.ahCost, 20, "AH cost is 5 * 4c = 20c")
    eq(thread.vendorCost, thread.vendor * 10, "vendor cost is vendor qty * 10c")
end)

test("issue #17: hybrid AH + prep-craft split buys cheap AH tiers and prep-crafts the rest", function()
    -- Tailoring 50->56: Bolts of Linen Cloth (2996) are grey at 50 and prep-craftable from 2x Linen (2589).
    -- Linen Cloth = 100c -> prep-crafting 1 Bolt costs 200c.
    -- Bolts on AH: 3 @ 120c (cheaper than crafting) + 50 @ 500c (pricier than crafting).
    -- Linen Belt (50->56) needs ~7 Bolts total.
    setAH(2589, 100, 500) -- Linen Cloth @ 100c (200c per crafted Bolt)
    fireCommoditySearch(2996, { { 120, 3 }, { 500, 50 } })

    local plan = assert(ns.Planner.Build("tailoring", 50, 56))
    eq(#plan.gaps, 0, "no gaps")
    local bolts = assert(findShopRow(plan, 2996), "buys cheap AH Bolts")
    local linen = assert(findShopRow(plan, 2589), "buys Linen Cloth to prep-craft remaining Bolts")
    eq(bolts.ah, 3, "buys exactly the 3 Bolts priced below craft cost (120c < 200c)")
    eq(bolts.ahCost, 360, "3 cheap AH Bolts cost 360c")
    ok(linen.ah >= 6, "prep-crafts remaining Bolts from Linen Cloth")
    -- Total AH cost must be strictly cheaper than crafting all Bolts (every bought Bolt saves 80c)
    local totalBolts = bolts.ah + linen.ah / 2
    ok(plan.totals.ah < totalBolts * 200, "hybrid AH + prep-craft beats all-craft cost")
end)

test("issue #17: live item search (ITEM_SEARCH_RESULTS_UPDATED) captures depth and ignores bid-only listings", function()
    -- Copper Bar (2840): 1 @ 500c buyout, 1 @ 2000c buyout, plus 5 bid-only (must be ignored).
    -- Engineering 30->32 with Handful of Copper Bolts (1 Copper Bar per craft, orange 30..45) = 2 Copper Bars.
    mockBags[6219] = 1 -- Arclight Spanner
    fireItemSearch(2840, {
        { buyout = 500, qty = 1 },
        { buyout = 2000, qty = 1 },
        { buyout = nil, qty = 5 }, -- bid-only, no buyout
    })

    local plan = assert(ns.Planner.Build("engineering", 30, 32))
    eq(#plan.gaps, 0, "no gaps")
    local copper = assert(findShopRow(plan, 2840), "Copper Bar in shopping list")
    eq(copper.ah, 2, "buys 2 Copper Bars")
    eq(copper.ahCost, 2500, "exact tiered buyout cost (500 + 2000) ignoring bid-only listing")
end)

test("issue #17: graceful fallback when depth is absent, expired, or superseded by a newer Auctionator scan", function()
    -- (a) No depth data: flat Auctionator prices work unchanged
    setAH(2589, 100, 500)
    local planFlat = assert(ns.Planner.Build("tailoring", 1, 21))
    local linenFlat = assert(findShopRow(planFlat, 2589))
    eq(linenFlat.ah, 20, "flat fallback buys 20 Linen Cloth")
    eq(linenFlat.ahCost, 2000, "flat fallback costs 20 * 100c")
    local colsFlat = assert(findMaterialRowCols(ns.UI.Render(planFlat), "Linen Cloth"))
    ok(not stripColor(colsFlat[3][1]):find("-", 1, true), "flat price does not show a range")

    -- (b) Depth data expires after maxAgeDays while Auctionator has fresh flat price
    fireCommoditySearch(2589, { { 50, 5 }, { 500, 100 } })
    fakeNow = fakeNow + (ns.db.opts.maxAgeDays + 1) * 86400
    setAH(2589, 150, 100, 0) -- fresh flat Auctionator price
    local planExpired = assert(ns.Planner.Build("tailoring", 1, 21))
    local linenExpired = assert(findShopRow(planExpired, 2589))
    eq(linenExpired.ahCost, 3000, "expired depth falls back to fresh flat Auctionator price (20 * 150c)")

    -- (c) Depth data superseded by a newer Auctionator browse scan falls back to flat Auctionator price
    fireCommoditySearch(2589, { { 50, 5 }, { 500, 100 } })
    Auctionator.SavedState.TimeOfLastBrowseScan = fakeNow + 300
    setAH(2589, 300, 100, 0)
    local planSuperseded = assert(ns.Planner.Build("tailoring", 1, 21))
    local linenSuperseded = assert(findShopRow(planSuperseded, 2589))
    eq(linenSuperseded.ahCost, 6000, "depth older than newer Auctionator scan falls back to flat price (20 * 300c)")
end)

test("issue #17: Step 3 Materials tooltip shows tier breakdown and Step 4 stepTip shows AH range", function()
    -- Multi-tier Linen Cloth: 5 @ 50c, 10 @ 200c, 100 @ 500c -> Tailoring 1->21 buys 20 Linen Cloth.
    fireFullScan({
        { item = 2589, unitPrice = 50, qty = 5 },
        { item = 2589, unitPrice = 200, qty = 10 },
        { item = 2589, unitPrice = 500, qty = 100 },
    })
    -- Also test hybrid AH+vendor on Coarse Thread (5 @ 4c AH, 50 @ 25c AH, 10c vendor)
    fireCommoditySearch(2320, { { 4, 5 }, { 25, 50 } })

    ns.UI.Show("tailoring", 1, 21)
    local plan = assert(ns.UI._live.tailoring)

    -- Find the rendered Materials row button for Linen Cloth and Coarse Thread and trigger OnEnter
    local function hoverMaterialRow(itemID)
        for _, f in ipairs(frames) do
            if f._shown and f.item == itemID and f.scripts and f.scripts.OnEnter then
                mockTooltip = { lines = {}, itemID = nil, shown = false }
                f.scripts.OnEnter(f)
                return mockTooltip
            end
        end
    end

    local ttLinen = assert(hoverMaterialRow(2589), "Linen Cloth row found")
    local joinedLinen = stripColor(table.concat(ttLinen.lines, "\n"))
    ok(joinedLinen:find("Price breakdown", 1, true), "Linen tooltip has Price breakdown")
    ok(joinedLinen:find("5 AH @ 50c", 1, true), "Linen tooltip lists tier 1 (5 @ 50c)")
    ok(joinedLinen:find("10 AH @ 2s 00c", 1, true), "Linen tooltip lists tier 2 (10 @ 2s 00c)")
    ok(joinedLinen:find("5 AH @ 5s 00c", 1, true), "Linen tooltip lists tier 3 (5 @ 5s 00c)")
    ok(joinedLinen:find("Average per item", 1, true), "Linen tooltip lists average")
    ok(joinedLinen:find("Shift-click to search the AH", 1, true), "Linen tooltip keeps Shift-click hint")

    local ttThread = assert(hoverMaterialRow(2320), "Coarse Thread row found")
    local joinedThread = stripColor(table.concat(ttThread.lines, "\n"))
    ok(joinedThread:find("Price breakdown", 1, true), "Coarse Thread tooltip has Price breakdown")
    ok(joinedThread:find("5 AH @ 4c", 1, true), "Coarse Thread tooltip lists AH tier")
    ok(joinedThread:find("vendor @ ~10c", 1, true), "Coarse Thread tooltip lists vendor portion")
    ok(joinedThread:find("Shift-click to search the AH", 1, true), "Coarse Thread tooltip keeps Shift-click hint")

    -- Step 4 stepTip shows min-max AH range when a step spans multiple price tiers
    local function findStepTipText(p, needle)
        local tt = {
            buf = {},
            AddLine = function(self, s) self.buf[#self.buf + 1] = stripColor(s) end,
            AddDoubleLine = function(self, l, r) self.buf[#self.buf + 1] = stripColor(l) .. " | " .. stripColor(r) end,
        }
        for _, l in ipairs(ns.UI.Render(p)) do
            if l.tip then
                tt.buf = {}
                l.tip(tt)
                local txt = table.concat(tt.buf, "\n")
                if txt:find(needle, 1, true) then return txt end
            end
        end
    end
    ok(findStepTipText(plan, "2 AH @ 50c-2s 00c"), "Step 4 stepTip shows range for craft spanning 2 tiers")

    -- Merged multi-skill step (Engineering 30->38 Handful of Copper Bolts = 8 Copper Bars) merges min/max across tiers
    mockBags[6219] = 1
    fireCommoditySearch(2840, { { 50, 2 }, { 200, 3 }, { 500, 50 } })
    local engPlan = assert(ns.Planner.Build("engineering", 30, 38))
    ok(findStepTipText(engPlan, "8 AH @ 50c-5s 00c"), "merged Step 4 stepTip shows full 50c-5s 00c range across 3 tiers")
end)

test("issue #17: interleaved multi-tier intermediate and base reagent finds exact global split", function()
    -- Tailoring 50->60 (Linen Belt needs ~11 Bolts of Linen Cloth, grey at 50):
    -- Bolts on AH: 3 @ 120c, 5 @ 220c, 50 @ 500c
    -- Linen Cloth on AH: 8 @ 80c (crafts 4 Bolts @ 160c each), 100 @ 150c (crafts Bolts @ 300c each)
    -- Optimal order: 3 AH @ 120c -> 4 craft @ 160c (8 Linen @ 80c) -> remaining AH @ 220c!
    fireCommoditySearch(2996, { { 120, 3 }, { 220, 5 }, { 500, 50 } })
    fireCommoditySearch(2589, { { 80, 8 }, { 150, 100 } })

    local plan = assert(ns.Planner.Build("tailoring", 50, 60))
    eq(#plan.gaps, 0, "no gaps")
    local bolts = assert(findShopRow(plan, 2996), "bought AH Bolts across 120c and 220c tiers")
    local linen = assert(findShopRow(plan, 2589), "bought cheap Linen Cloth for 4 crafted Bolts")
    eq(linen.ah, 8, "bought exactly the 8 cheap Linen Cloth @ 80c (not the 150c tier)")
    eq(linen.ahCost, 640, "8 Linen Cloth @ 80c = 640c")
    ok(bolts.ah >= 7 and bolts.ah <= 8, "bought 3 @ 120c plus 4-5 @ 220c (never touched 500c tier)")
    eq(bolts.ahCost, 3 * 120 + (bolts.ah - 3) * 220, "exact interleaved Bolt AH cost")
end)

test("issue #17: LegacyAH auctionInfo format, full-scan replacement, and irrelevant item filtering", function()
    -- Fire LegacyAH-formatted full scan (auctionInfo instead of replicateInfo)
    local legacy1 = {
        { auctionInfo = { [3] = 4, [10] = 400, [17] = 2589 } },   -- Linen Cloth: 4 @ 100c
        { auctionInfo = { [3] = 10, [10] = 3000, [17] = 2589 } }, -- Linen Cloth: 10 @ 300c
        { auctionInfo = { [3] = 5, [10] = 500, [17] = 4306 } },   -- Silk Cloth: 5 @ 100c
        { auctionInfo = { [3] = 50, [10] = 500, [17] = 999999 } }, -- non-profession item
    }
    Auctionator.EventBus:Fire(nil, Auctionator.FullScan.Events.ScanComplete, legacy1)

    local items = ns.db.ahDepth.TestRealm and ns.db.ahDepth.TestRealm.items
    ok(items, "realm depth table created")
    eq(items[999999], nil, "irrelevant non-profession item ignored")
    ok(items[2589], "Linen Cloth recorded from LegacyAH auctionInfo")
    ok(items[4306], "Silk Cloth recorded from LegacyAH auctionInfo")
    local p, _, q = ns.Prices.AH(2589)
    eq(p, 100, "Linen Cloth min price 100c")
    eq(q, 14, "Linen Cloth total qty 14")

    -- Second full scan without Silk Cloth replaces realm items so sold-out entries don't linger
    local legacy2 = {
        { auctionInfo = { [3] = 20, [10] = 4000, [17] = 2589 } }, -- Linen Cloth: 20 @ 200c
    }
    Auctionator.EventBus:Fire(nil, Auctionator.FullScan.Events.ScanComplete, legacy2)
    eq(ns.db.ahDepth.TestRealm.items[4306], nil, "subsequent full scan clears items absent from scan")
    p, _, q = ns.Prices.AH(2589)
    eq(p, 200, "Linen Cloth updated to 200c")
    eq(q, 20, "Linen Cloth updated to qty 20")
end)

test("issue #17: live AH search updates LastScanTime so UI.Refresh shows rescan notice", function()
    setAH(2589, 100, 500)
    ns.UI.Show("tailoring", 1, 21)
    local plan = assert(ns.UI._live.tailoring)
    eq(plan.builtAt, fakeNow, "plan builtAt recorded")

    -- Later live commodity search updates depth timestamp
    fakeNow = fakeNow + 120
    fireCommoditySearch(2589, { { 50, 5 }, { 200, 50 } })
    eq(ns.Prices.LastScanTime(), fakeNow, "LastScanTime reflects live search timestamp")

    ns.UI.Refresh()
    local sawNotice = false
    for _, f in ipairs(frames) do
        if f._shown and f.fs and stripColor(f.fs:GetText()):find("Press Re-plan to use the new prices", 1, true) then
            sawNotice = true
        end
    end
    ok(sawNotice, "UI.Refresh shows new-prices notice after live AH search")
end)

test("issue #17: Step 1 warns and offers one-click button when Auctionator replicate scan is off", function()
    setAH(2589, 100, 500)
    local function findDepthWarning()
        for _, f in ipairs(frames) do
            if f._shown and f.fs and stripColor(f.fs:GetText()):find("You have Auctionator's fast scan mode enabled.", 1, true) then
                return f
            end
        end
    end
    local function findEnableBtn()
        for _, f in ipairs(frames) do
            if f._type == "Button" and isEffectivelyShown(f) and f:GetText() == "Enable slow scans" then
                return f
            end
        end
    end

    -- Off on ModernAH -> warning and button shown
    mockAucConfig.replicate_scan_3 = false
    ns.UI.Show("tailoring", 1, 21)
    ok(findDepthWarning() ~= nil, "Step 1 shows warning when REPLICATE_SCAN is false")
    local btn = assert(findEnableBtn(), "Step 1 shows 'Enable slow scans' button")
    eq(btn._kind, "primary", "enable button uses primary (white/dark-text) style")
    eq(btn:GetHeight(), 32, "enable button matches Re-plan height")
    local onEnter = assert(btn:GetScript("OnEnter"), "enable button has hover tooltip")
    onEnter(btn)
    ok(tooltipHasLine(mockTooltip, "Use alternate slower scan mode by default"),
        "tooltip names the Auctionator Advanced setting")

    -- Clicking the button enables Auctionator's setting, prints confirmation, and hides the warning
    click(btn)
    eq(mockAucConfig.replicate_scan_3, true, "clicking button sets REPLICATE_SCAN to true")
    ok(hasPrint("Enabled Auctionator's alternate scan mode"), "prints confirmation message")
    eq(findDepthWarning(), nil, "Step 1 warning disappears after enabling")
    eq(findEnableBtn(), nil, "Step 1 enable button disappears after enabling")

    -- On LegacyAH -> warning suppressed even if REPLICATE_SCAN is false
    mockAucConfig.replicate_scan_3 = false
    Auctionator.Constants.IsLegacyAH = true
    ns.UI.Refresh()
    eq(findDepthWarning(), nil, "LegacyAH does not show ModernAH replicate scan warning")
    eq(findEnableBtn(), nil, "LegacyAH does not show enable button")
end)


local function withTempProf(key, recipes, fn)
    ns.Data.recipes[key] = recipes
    local prevName = ns.PROF_NAMES[key]
    if not prevName then ns.PROF_NAMES[key] = key end
    local success, err = pcall(fn)
    ns.Data.recipes[key] = nil
    ns.PROF_NAMES[key] = prevName
    if not success then error(err, 0) end
end

test("issue #22: Ctx:Maker picks cheapest recipe instead of lowest learn-level recipe", function()
    -- All intermediate makers are grey by skill 60 so Final Gadget is the only leveling step at 60->61.
    local recEarly = { n = "Early Widget", i = 90001, sp = 990001, src = "a", k = { 10, 20, 30, 40 }, rg = { 90010, 1 } }
    local recCheap = { n = "Cheap Widget", i = 90001, sp = 990002, src = "a", k = { 45, 50, 55, 60 }, rg = { 90011, 1 } }
    local recYield = { n = "Bulk Widget",  i = 90001, sp = 990003, src = "a", k = { 50, 54, 57, 60 }, y = 2, rg = { 90012, 1 } }
    local recFinal = { n = "Final Gadget", i = 90009, sp = 990009, src = "a", k = { 60, 80, 90, 100 }, rg = { 90001, 2 } }

    withTempProf("test_maker_cost", { recEarly, recCheap, recFinal }, function()
        -- (a) Both makers priced: recCheap (100c) beats recEarly (1000c) despite higher learn level
        setAH(90010, 1000, 50)
        setAH(90011, 100, 50)
        local plan = assert(ns.Planner.Build("test_maker_cost", 60, 61))
        eq(#plan.gaps, 0, "no gaps when both makers are priced")
        eq(plan.totals.ah, 200, "used Cheap Widget (2 x 100c = 200c) instead of Early Widget (2000c)")
        ok(findShopRow(plan, 90011), "bought Cheap Widget reagent")
        eq(findShopRow(plan, 90010), nil, "did not buy Early Widget reagent")
        eq(plan.steps[1].prepInfo[90001].rec, recCheap, "prepInfo recorded Cheap Widget")

        -- (b) Earlier maker's reagent is unpriced (INF): must still craft via recCheap
        mockAucPrice[90010], mockAucQty[90010] = nil, nil
        local planUnpriced = assert(ns.Planner.Build("test_maker_cost", 60, 61))
        eq(#planUnpriced.gaps, 0, "falls back to priced higher-learn maker when earlier maker is unpriced")
        eq(planUnpriced.totals.ah, 200, "crafted 2x via Cheap Widget for 200c")
    end)

    withTempProf("test_maker_yield", { recEarly, recCheap, recYield, recFinal }, function()
        -- (c) Higher-yield maker: 150c for 2 units (75c/unit) beats 100c for 1 unit
        setAH(90010, 1000, 50)
        setAH(90011, 100, 50)
        setAH(90012, 150, 50)
        local plan = assert(ns.Planner.Build("test_maker_yield", 60, 61))
        eq(#plan.gaps, 0, "no gaps with bulk maker")
        eq(plan.totals.ah, 150, "picked Bulk Widget (150c for 2 units) over Cheap Widget (200c)")
        ok(findShopRow(plan, 90012), "bought Bulk Widget reagent")
        eq(findShopRow(plan, 90011), nil, "did not buy Cheap Widget reagent")
    end)
end)

test("issue #22: multi-maker prep crafting switches makers across scarce reagent tranches and acquires all used makers", function()
    -- Both intermediate makers are grey by skill 50 so Widget Assembly is the only leveling step at 50->51.
    local recA = { n = "Standard Widget", i = 90002, sp = 990011, src = "t", k = { 10, 20, 30, 40 }, rg = { 90020, 1 } }
    local recB = { n = "Efficient Widget", i = 90002, sp = 990012, src = "t", k = { 35, 40, 45, 50 }, y = 2, rg = { 90021, 1 } }
    local recFinal = { n = "Widget Assembly", i = 90029, sp = 990019, src = "a", k = { 50, 70, 80, 90 }, rg = { 90002, 6 } }

    withTempProf("test_maker_split", { recA, recB, recFinal }, function()
        -- recB makes 2 per 90021 @ 100c (50c/unit), but only 2x 90021 exist -> covers 4 units.
        -- recA makes 1 per 90020 @ 200c (200c/unit), unlimited -> covers remaining 2 units.
        setAH(90020, 200, 100)
        setAH(90021, 100, 2)

        local plan = assert(ns.Planner.Build("test_maker_split", 50, 51))
        eq(#plan.gaps, 0, "no gaps when second maker covers remainder after first maker exhausts reagent")
        local rB = assert(findShopRow(plan, 90021), "bought scarce reagent for Efficient Widget")
        local rA = assert(findShopRow(plan, 90020), "bought fallback reagent for Standard Widget")
        eq(rB.ah, 2, "used all 2 units of scarce Efficient Widget reagent (4 widgets)")
        eq(rA.ah, 2, "used 2 units of Standard Widget reagent for remaining 2 widgets")
        eq(plan.totals.ah, 600, "total AH cost = 2*100c + 2*200c = 600c")

        local acqRecs = {}
        for _, a in ipairs(plan.acquire) do acqRecs[a.rec] = true end
        ok(acqRecs[recA], "Standard Widget included in plan.acquire")
        ok(acqRecs[recB], "Efficient Widget included in plan.acquire")
    end)
end)

test("issue #22: Engineering 3-step prep craft chain (MAX_DEPTH > 2)", function()
    local masterGoggles = assert(findRecipe("engineering", "Master Engineer's Goggles"))
    ns.cdb.known.engineering = { [ns.RecipeKey(masterGoggles)] = true }
    mockBags[6219] = 1 -- Arclight Spanner already owned

    -- Chain: Master Engineer's Goggles -> Fire Goggles (d=0) -> Green Tinted Goggles (d=1)
    --        -> Flying Tiger Goggles (d=2) -> 6x Light Leather + 2x Tigerseye (d=3).
    -- Price ONLY the base reagents (no intermediate goggles on AH).
    setAH(2318, 10, 100)  -- Light Leather (6 -> 60c)
    setAH(818, 20, 100)   -- Tigerseye (2 -> 40c)
    setAH(2319, 30, 100)  -- Medium Leather (4 -> 120c)
    setAH(1206, 40, 100)  -- Moss Agate (2 -> 80c)
    setAH(3864, 50, 100)  -- Citrine (2 -> 100c)
    setAH(7068, 60, 100)  -- Elemental Fire (2 -> 120c)
    setAH(4234, 70, 100)  -- Heavy Leather (4 -> 280c)
    setAH(12364, 80, 100) -- Huge Emerald (2 -> 160c)
    setAH(12810, 90, 100) -- Enchanted Leather (4 -> 360c)

    -- (a) Flying Tiger Goggles absent from AH: must prep-craft all 3 tiers without a gap
    local plan = assert(ns.Planner.Build("engineering", 290, 291))
    eq(#plan.gaps, 0, "no gap when 3-step Engineering chain can be prep-crafted from base mats")
    eq(plan.steps[1].rec, masterGoggles, "crafted Master Engineer's Goggles")
    eq(assert(findShopRow(plan, 2318), "bought Light Leather").ah, 6, "bought 6 Light Leather for depth-3 Flying Tiger Goggles")
    eq(assert(findShopRow(plan, 818), "bought Tigerseye").ah, 2, "bought 2 Tigerseye for depth-3 Flying Tiger Goggles")
    ok(plan.steps[1].prepInfo[10500], "prepInfo includes Fire Goggles")
    ok(plan.steps[1].prepInfo[4385], "prepInfo includes Green Tinted Goggles")
    ok(plan.steps[1].prepInfo[4368], "prepInfo includes Flying Tiger Goggles")
    eq(plan.totals.ah, 1320, "exact base-reagent AH total across 3-step chain")

    -- (b) Overpriced Flying Tiger Goggles on AH (50000c) vs 100c to craft: must still prep-craft it
    setAH(4368, 50000, 5)
    local planCheap = assert(ns.Planner.Build("engineering", 290, 291))
    eq(#planCheap.gaps, 0, "no gaps with overpriced depth-3 intermediate on AH")
    eq(findShopRow(planCheap, 4368), nil, "did not buy overpriced Flying Tiger Goggles on AH")
    eq(planCheap.totals.ah, 1320, "still crafted Flying Tiger Goggles for 100c instead of buying for 50000c")
    ok(#ns.UI.Render(planCheap) > 0, "UI.Render succeeds on 3-step prep craft plan")
end)

test("issue #22: deep Leatherworking prep chain (depth 5) and crafting cycle termination", function()
    -- (a) Wicked Leather Bracers (250->251, orange) from Ruined Leather Scraps + vendor dye/thread:
    -- 8 Rugged <- 48 Thick <- 288 Heavy <- 1440 Medium <- 5760 Light <- 17280 Ruined Leather Scraps.
    local bracers = assert(findRecipe("leatherworking", "Wicked Leather Bracers"))
    ns.cdb.known.leatherworking = { [ns.RecipeKey(bracers)] = true }
    setAH(2934, 1, 50000) -- Ruined Leather Scraps @ 1c
    local lwPlan = assert(ns.Planner.Build("leatherworking", 250, 251))
    eq(#lwPlan.gaps, 0, "no gaps for 5-step Leatherworking prep chain")
    eq(lwPlan.steps[1].rec, bracers, "crafted Wicked Leather Bracers via 5-step leather chain")
    local scraps = assert(findShopRow(lwPlan, 2934), "bought Ruined Leather Scraps")
    eq(scraps.ah, 17280, "bought exact 17280 Ruined Leather Scraps for 8 Rugged Leather")
    eq(lwPlan.totals.ah, 17280, "exact AH total for 5-step chain")

    -- (b) Cyclic maker graph (90030 <-> 90031) must terminate cleanly without infinite recursion
    local recXY = { n = "Make X from Y", i = 90030, sp = 990030, src = "a", k = { 1, 10, 20, 30 }, rg = { 90031, 1 } }
    local recYX = { n = "Make Y from X", i = 90031, sp = 990031, src = "a", k = { 1, 10, 20, 30 }, rg = { 90030, 1 } }
    local recUse = { n = "Use X",        i = 90032, sp = 990032, src = "a", k = { 50, 70, 80, 90 }, rg = { 90030, 1 } }

    withTempProf("test_cycle", { recXY, recYX, recUse }, function()
        local planGap = assert(ns.Planner.Build("test_cycle", 50, 51))
        eq(#planGap.gaps, 1, "unpriced cycle terminates cleanly with a gap")

        setAH(90031, 50, 10)
        local planOk = assert(ns.Planner.Build("test_cycle", 50, 51))
        eq(#planOk.gaps, 0, "cycle with one priced node resolves cleanly")
        eq(planOk.totals.ah, 50, "crafts X from AH Y for 50c")
    end)
end)

test("issue #23: Pass 1 buys cheap pattern that uses free bagged reagents and respects useBags", function()
    local recFree   = { n = "Free Craft",      i = 91008, sp = 991001, src = "a", k = { 1, 20, 25, 30 }, rg = { 91001, 1 } }
    local recBagPat = { n = "Bag Mat Pattern", i = 91009, sp = 991002, src = "b", book = 91010, k = { 1, 20, 25, 30 }, rg = { 91002, 1 } }

    withTempProf("test_p1_bags", { recFree, recBagPat }, function()
        setAH(91001, 500, 100)  -- baseline reagent: 10 x 500c = 5000c
        setAH(91002, 1000, 100) -- expensive on AH, so unprofitable without bags
        setAH(91010, 400, 1)    -- cheap pattern book (400c)
        mockBags[91002] = 10    -- 10 free units sitting in bags/bank

        -- (a) With useBags=true, Pass 1 buys recBagPat to burn free bagged mats (400c vs 5000c)
        ns.db.opts.useBags = true
        local planBags = assert(ns.Planner.Build("test_p1_bags", 1, 11))
        eq(#planBags.gaps, 0, "no gaps")
        local bought = false
        for _, a in ipairs(planBags.acquire) do
            if a.rec == recBagPat and a.how == "AH" then bought = true end
        end
        ok(bought, "Pass 1 buys cheap pattern that burns free bagged mats")
        eq(planBags.totals.ah, 0, "spent 0c on AH materials")
        eq(planBags.totals.recipes, 400, "spent 400c on pattern")
        eq(planBags.totals.net, 400, "total net cost is 400c instead of 5000c")

        -- (b) Bagged reagent not listed on AH at all: still buys pattern using bagged supply
        mockAucPrice[91002], mockAucQty[91002] = nil, nil
        local planUnlisted = assert(ns.Planner.Build("test_p1_bags", 1, 11))
        eq(#planUnlisted.gaps, 0, "no gaps with unlisted bagged reagent")
        eq(planUnlisted.totals.net, 400, "buys pattern and uses unlisted bagged reagent for 400c")

        -- (c) With useBags=false, Pass 1 ignores bags and skips recBagPat
        setAH(91002, 1000, 100)
        ns.db.opts.useBags = false
        local planOff = assert(ns.Planner.Build("test_p1_bags", 1, 11))
        for _, a in ipairs(planOff.acquire) do
            ok(a.rec ~= recBagPat, "must not buy bag-dependent pattern when useBags=false")
        end
        eq(planOff.totals.net, 5000, "uses free recipe when useBags=false")

        -- (d) Insufficient bagged qty (1 unit saves 500c < 800c book): must not buy
        ns.db.opts.useBags = true
        mockBags[91002] = 1
        setAH(91010, 800, 1)
        local planTooFew = assert(ns.Planner.Build("test_p1_bags", 1, 11))
        for _, a in ipairs(planTooFew.acquire) do
            ok(a.rec ~= recBagPat, "must not buy pattern when bagged supply saves less than book cost")
        end
        eq(planTooFew.totals.net, 5000, "keeps free recipe when bagged savings < book cost")
    end)
end)

test("issue #23: Pass 1 buys grey AH pattern and paid trainer recipe for cheap prep crafts", function()
    -- Intermediate 91020 is grey at skill 50 (k[4]=40); Leveling Craft at 50->60 needs 10x 91020.
    local recGreyBook = { n = "Grey Prep Book",    i = 91020, sp = 991020, src = "b", book = 91021, k = { 10, 20, 30, 40 }, rg = { 91022, 1 } }
    local recLevel    = { n = "High Level Craft",  i = 91029, sp = 991029, src = "a", k = { 50, 70, 80, 90 }, rg = { 91020, 1 } }

    withTempProf("test_grey_prep_book", { recGreyBook, recLevel }, function()
        setAH(91020, 500, 100) -- expensive intermediate on AH: 10 x 500c = 5000c
        setAH(91022, 50, 100)  -- cheap base mat: 10 x 50c = 500c
        setAH(91021, 300, 1)   -- grey pattern book: 300c (total 800c vs 5000c)

        -- (a) Profitable grey AH pattern for prep crafts
        local plan = assert(ns.Planner.Build("test_grey_prep_book", 50, 60))
        eq(#plan.gaps, 0, "no gaps")
        local boughtBook = false
        for _, a in ipairs(plan.acquire) do
            if a.rec == recGreyBook and a.how == "AH" then boughtBook = true end
        end
        ok(boughtBook, "Pass 1 buys grey pattern for cheap prep crafts")
        eq(findShopRow(plan, 91020), nil, "did not buy expensive intermediate on AH")
        eq(assert(findShopRow(plan, 91022), "bought cheap base mat").ah, 10, "bought 10 base mats")
        eq(plan.totals.net, 800, "net cost = 300c book + 500c base mats = 800c")

        -- (b) Overpriced grey pattern (10000c > 4500c savings): skipped, buys intermediate on AH
        setAH(91021, 10000, 1)
        local planSkip = assert(ns.Planner.Build("test_grey_prep_book", 50, 60))
        for _, a in ipairs(planSkip.acquire) do
            ok(a.rec ~= recGreyBook, "skips overpriced grey prep pattern")
        end
        eq(planSkip.totals.net, 5000, "buys intermediate directly on AH for 5000c")
    end)

    -- (c) Grey trainer recipe with a recorded non-zero trainer fee
    local recGreyTrainer = { n = "Grey Trainer Prep", i = 91025, sp = 991025, src = "t", k = { 10, 20, 30, 40 }, rg = { 91026, 1 } }
    local recLevelT      = { n = "High Level Craft T", i = 91028, sp = 991028, src = "a", k = { 50, 70, 80, 90 }, rg = { 91025, 1 } }

    withTempProf("test_grey_prep_trainer", { recGreyTrainer, recLevelT }, function()
        ns.db.trainer.test_grey_prep_trainer = {
            [ns.RecipeKey(recGreyTrainer)] = { skill = 10, cost = 200 },
        }
        setAH(91025, 500, 100)
        setAH(91026, 50, 100)

        local planT = assert(ns.Planner.Build("test_grey_prep_trainer", 50, 60))
        eq(#planT.gaps, 0, "no gaps")
        local trained = false
        for _, a in ipairs(planT.acquire) do
            if a.rec == recGreyTrainer and a.how == "trainer" and a.cost == 200 then trained = true end
        end
        ok(trained, "buys grey trainer recipe with non-zero fee for cheap prep crafts")
        eq(planT.totals.net, 700, "net cost = 200c trainer fee + 500c base mats = 700c")
    end)
end)

test("issue #23: Pass 2 verifies pattern profitability and drops patterns that lose money after stock reuse", function()
    -- Skills 1->19:
    --   recInter (free, orange 1..10, grey 11): makes 91030 from 91031 @ 100c (vendor sell 0c).
    --   recUse   (free, orange 11..18): needs 8x 91030.
    --   recPaid  (book 150c, orange 1..10, grey 11): uses 91033 @ 60c.
    -- Pass 1 ignores stock reuse so recPaid looks like it saves 10*(100-60) = 400c > 150c book.
    -- Pass 2 crafts 8x recInter for free reuse at 1..8, leaving only 2 points (9..10) where recPaid
    -- saves 2*40c = 80c while costing 150c -> net loss of 70c (1070c vs 1000c without recPaid).
    local recInter = { n = "Useful Intermediate", i = 91030, sp = 991030, src = "a", k = { 1, 11, 11, 11 }, rg = { 91031, 1 } }
    local recUse   = { n = "Consumer Craft",      i = 91039, sp = 991039, src = "a", k = { 11, 25, 30, 35 }, rg = { 91030, 1 } }
    local recPaid  = { n = "Trap Pattern",        i = 91038, sp = 991038, src = "b", book = 91032, k = { 1, 11, 11, 11 }, rg = { 91033, 1 } }

    withTempProf("test_p2_verify", { recInter, recUse, recPaid }, function()
        setAH(91031, 100, 100)  -- recInter mat
        setAH(91030, 1000, 100) -- intermediate overpriced on AH so crafting it is preferred
        setAH(91033, 60, 100)   -- recPaid mat
        setAH(91032, 150, 1)    -- recPaid book

        local plan = assert(ns.Planner.Build("test_p2_verify", 1, 19))
        eq(#plan.gaps, 0, "no gaps")
        for _, a in ipairs(plan.acquire) do
            ok(a.rec ~= recPaid, "Pass 2 verification must drop recPaid when stock reuse makes it unprofitable")
        end
        eq(plan.totals.recipes, 0, "no unprofitable pattern purchased")
        eq(plan.totals.net, 1000, "net cost is 1000c without recPaid instead of 1070c with recPaid")
    end)
end)

test("issue #23: Pass 1 bag awareness does not steal bagged reagents needed by later steps", function()
    -- Bags hold 10x Item X (91041, AH = 500c).
    -- Free F2 (1..10) uses Item Y (91042, AH = 200c) -> 2000c.
    -- Free F1 (11..20) uses Item X (91041) -> 0c using the 10 bagged units.
    -- Paid P1 (1..10, book 300c) uses Item X (91041): steals bags from F1, raising total from 2000c to 5300c!
    -- Paid P2 (1..10, book 400c) uses Item Z (91043, AH = 100c): genuinely saves 600c (total 1400c).
    local recF2 = { n = "Early Free",      i = 91048, sp = 991041, src = "a", k = { 1, 11, 11, 11 }, rg = { 91042, 1 } }
    local recF1 = { n = "Late Bag Free",   i = 91049, sp = 991042, src = "a", k = { 11, 21, 21, 21 }, rg = { 91041, 1 } }
    local recP1 = { n = "Bag Thief Book",  i = 91050, sp = 991043, src = "b", book = 91045, k = { 1, 11, 11, 11 }, rg = { 91041, 1 } }
    local recP2 = { n = "Real Saver Book", i = 91051, sp = 991044, src = "b", book = 91046, k = { 1, 11, 11, 11 }, rg = { 91043, 1 } }

    withTempProf("test_bag_steal", { recF2, recF1, recP1, recP2 }, function()
        mockBags[91041] = 10
        setAH(91041, 500, 100)
        setAH(91042, 200, 100)
        setAH(91043, 100, 100)
        setAH(91045, 300, 1)
        setAH(91046, 400, 1)

        local plan = assert(ns.Planner.Build("test_bag_steal", 1, 21))
        eq(#plan.gaps, 0, "no gaps")
        local boughtP1, boughtP2 = false, false
        for _, a in ipairs(plan.acquire) do
            if a.rec == recP1 then boughtP1 = true end
            if a.rec == recP2 then boughtP2 = true end
        end
        ok(not boughtP1, "must not buy bag-stealing pattern P1")
        ok(boughtP2, "must still buy genuinely profitable pattern P2")
        eq(plan.totals.net, 1400, "optimal net cost is 1400c (1000c Item Z + 400c P2 + 0c bagged Item X)")
    end)
end)

test("issue #23: missed (Step 2) lists grey prep patterns & unused-bag patterns, omits bag-stealers, and keeps gap label", function()
    -- (a) Unpriced grey prep maker appears in missed and works cleanly when ticked in planned
    local recGreyUnpriced = { n = "Grey Prep Drop", i = 91060, sp = 991060, src = "b", book = 91061, k = { 10, 20, 30, 40 }, rg = { 91062, 1 } }
    local recConsumer     = { n = "High Consumer",  i = 91069, sp = 991069, src = "a", k = { 50, 70, 80, 90 }, rg = { 91060, 1 } }

    withTempProf("test_missed_grey", { recGreyUnpriced, recConsumer }, function()
        setAH(91060, 500, 100) -- expensive intermediate on AH
        setAH(91062, 50, 100)  -- cheap base mat (book 91061 unpriced)

        local plan = assert(ns.Planner.Build("test_missed_grey", 50, 60))
        local found
        for _, m in ipairs(plan.missed) do
            if m.rec == recGreyUnpriced then found = m end
        end
        ok(found, "unpriced grey prep pattern listed in plan.missed")
        near(found.gain, 4500, 1, "grey prep pattern gain reflects 10*(500-50) = 4500c savings")

        -- When player ticks it as planned, Pass 2 prep-crafts with it and includes it in acquire
        local planned = { [ns.RecipeKey(recGreyUnpriced)] = true }
        local planWith = assert(ns.Planner.Build("test_missed_grey", 50, 60, planned))
        local acqPlanned = false
        for _, a in ipairs(planWith.acquire) do
            if a.rec == recGreyUnpriced and a.how == "planned" then acqPlanned = true end
        end
        ok(acqPlanned, "ticked grey prep pattern is used and recorded in plan.acquire as planned")
        eq(planWith.totals.net, 500, "net cost drops from 5000c to 500c")
    end)

    -- (b) Unpriced pattern using unused bagged mats IS in missed; bag-stealing unpriced pattern is NOT
    local recF2      = { n = "Early Free",     i = 91071, sp = 991071, src = "a", k = { 1, 11, 11, 11 }, rg = { 91075, 1 } }
    local recF1      = { n = "Late Bag Free",  i = 91072, sp = 991072, src = "a", k = { 11, 21, 21, 21 }, rg = { 91076, 1 } }
    local recThief   = { n = "Unpriced Thief", i = 91073, sp = 991073, src = "b", book = 91077, k = { 1, 11, 11, 11 }, rg = { 91076, 1 } }
    local recUnusedB = { n = "Unused Bag Pat", i = 91074, sp = 991074, src = "b", book = 91078, k = { 1, 11, 11, 11 }, rg = { 91079, 1 } }

    withTempProf("test_missed_bags", { recF2, recF1, recThief, recUnusedB }, function()
        mockBags[91076] = 10 -- used by recF1 at 11..20
        mockBags[91079] = 10 -- unused by baseline
        setAH(91075, 200, 100)
        setAH(91076, 500, 100)
        setAH(91079, 500, 100)

        local plan = assert(ns.Planner.Build("test_missed_bags", 1, 21))
        local sawThief, sawUnused = false, false
        for _, m in ipairs(plan.missed) do
            if m.rec == recThief then sawThief = true end
            if m.rec == recUnusedB then sawUnused = true end
        end
        ok(not sawThief, "bag-stealing unpriced pattern must not appear in plan.missed")
        ok(sawUnused, "unpriced pattern using unused bagged mats appears in plan.missed")
    end)

    -- (c) Gap-filling unpriced pattern retains gain >= 1e9 so UI.Render shows "fills a gap"
    local recGapFill = { n = "Gap Filler Pat", i = 91081, sp = 991081, src = "b", book = 91082, k = { 1, 11, 11, 11 }, rg = { 91083, 1 } }
    withTempProf("test_missed_gap", { recGapFill }, function()
        setAH(91083, 500, 100)
        mockItemName[91082] = "Pattern: Gap Filler"
        local plan = assert(ns.Planner.Build("test_missed_gap", 1, 5))
        eq(#plan.gaps, 4, "4 gaps without pattern")
        eq(#plan.missed, 1, "gap-filling pattern listed in missed")
        ok(plan.missed[1].gain >= 1e9, "gap-filling gain stays >= 1e9 for UI 'fills a gap' label")
        local lines = ns.UI.Render(plan)
        local sawGapLabel = false
        for _, l in ipairs(lines) do
            if l.text and stripColor(l.text):find("fills a gap", 1, true) then sawGapLabel = true end
        end
        ok(sawGapLabel, "UI.Render displays 'fills a gap' for gap-filling missed pattern")
    end)
end)

test("issue #23: Pass 2 pruning drops break-even patterns and handles grey prep with bagged mats", function()
    -- (a) Break-even pattern (Pass 1 expects 200c savings vs 180c book; Pass 2 stock reuse cuts it to 180c == 180c)
    local recBreak = { n = "Break Even Pat", i = 91092, sp = 991092, src = "b", book = 91093, k = { 1, 11, 11, 11 }, rg = { 91094, 1 } }
    local recInter = { n = "Stock Inter", i = 91095, sp = 991095, src = "a", k = { 1, 11, 11, 11 }, rg = { 91091, 1 } }
    local recUse1  = { n = "Use 1 Inter", i = 91096, sp = 991096, src = "a", k = { 11, 20, 25, 30 }, rg = { 91095, 1 } }
    -- At 1..10 (10 pts), recInter costs 100c, recBreak costs 80c (saves 20c/pt). Book costs 180c.
    -- Pass 1 thinks 10*20 = 200c > 180c -> buys recBreak.
    -- Pass 2 uses recInter for 1 pt (reused by recUse1 at 11) and recBreak for 9 pts -> saves 9*20 = 180c == 180c book (break-even).
    -- Pass 2 verification must drop the break-even pattern!
    withTempProf("test_p2_breakeven", { recInter, recUse1, recBreak }, function()
        setAH(91091, 100, 100)
        setAH(91095, 1000, 100)
        setAH(91094, 80, 100)
        setAH(91093, 180, 1)

        local plan = assert(ns.Planner.Build("test_p2_breakeven", 1, 12))
        eq(#plan.gaps, 0, "no gaps")
        for _, a in ipairs(plan.acquire) do
            ok(a.rec ~= recBreak, "Pass 2 verification drops break-even paid pattern")
        end
        eq(plan.totals.recipes, 0, "0c spent on break-even pattern")
        eq(plan.totals.net, 1000, "net cost is 1000c without break-even pattern")
    end)

    -- (b) Grey pattern that uses free bagged base mats to craft an expensive intermediate
    local recGreyBag = { n = "Grey Bag Prep",  i = 91100, sp = 991100, src = "b", book = 91101, k = { 10, 20, 30, 40 }, rg = { 91102, 1 } }
    local recHigh    = { n = "High Consumer2", i = 91109, sp = 991109, src = "a", k = { 50, 70, 80, 90 }, rg = { 91100, 1 } }

    withTempProf("test_grey_bag_prep", { recGreyBag, recHigh }, function()
        setAH(91100, 500, 100) -- expensive intermediate on AH
        setAH(91102, 900, 100) -- base mat pricier than intermediate on AH, so unprofitable without bags!
        setAH(91101, 400, 1)   -- cheap grey pattern book
        mockBags[91102] = 10   -- 10 free base mats in bags

        local plan = assert(ns.Planner.Build("test_grey_bag_prep", 50, 60))
        eq(#plan.gaps, 0, "no gaps")
        local bought = false
        for _, a in ipairs(plan.acquire) do
            if a.rec == recGreyBag and a.how == "AH" then bought = true end
        end
        ok(bought, "Pass 1 buys grey prep pattern that burns free bagged base mats")
        eq(plan.totals.ah, 0, "0c AH materials")
        eq(plan.totals.recipes, 400, "400c grey prep book")
        eq(plan.totals.net, 400, "net cost = 400c instead of 5000c")
    end)
end)


-- Issue #36: failed commits must roll back all supply cursors and prep/consumed metadata.
local function hasLocalInFrame(level, name, wantVal)
    local i = 1
    while true do
        local k, v = debug.getlocal(level + 1, i)
        if not k then return false end
        if k == name then
            if wantVal == nil then return true end
            return v == wantVal
        end
        i = i + 1
    end
end

test("issue #36: failed PointCost commit reverts supply cursors, stock, prep state, and matches shopping list", function()
    -- Skill 9:  recMakeStock crafts 1x StockItem (92005, sell 100c) using 1x CheapMat (92006 @ 10c).
    -- Skill 10: recFail passes dry run (crafts=1), then fails mid-commit (crafts=2) on ScarceMat (92003)
    --           after committing StockItem (stock), BagAHMat (bags+AH), VendorMat (vendor), and
    --           PrepInter (prep-crafted by trainer recipe recPrepMaker using PrepBase).
    -- Skill 11: recNext needs 2x BagAHMat and 2x PrepBase — succeeds only if skill 10 fully reverted.
    local recMakeStock = { n = "Make Stock", i = 92005, sp = 992001, src = "a", k = { 9, 10, 10, 10 }, rg = { 92006, 1 } }
    local recPrepMaker = { n = "Prep Maker", i = 92002, sp = 992002, src = "t", k = { 1, 5, 7, 9 },    rg = { 92004, 2 } }
    local recFail      = { n = "Mid Fail",   i = 92007, sp = 992003, src = "a", k = { 10, 11, 11, 11 },
        rg = { 92005, 1, 92001, 2, 92008, 1, 92002, 1, 92003, 1 } }
    local recNext      = { n = "Next Step",  i = 92009, sp = 992004, src = "a", k = { 11, 15, 18, 20 },
        rg = { 92001, 2, 92004, 2 } }

    withTempProf("test_commit_rollback_point", { recMakeStock, recPrepMaker, recFail, recNext }, function()
        ns.db.trainer.test_commit_rollback_point = {
            [ns.RecipeKey(recPrepMaker)] = { skill = 1, cost = 0 },
        }
        mockSellPrice[92005] = 100
        setAH(92006, 10, 10)   -- CheapMat
        mockBags[92001] = 2    -- BagAHMat: 2 in bags + 2 on AH
        setAH(92001, 100, 2)
        mockVendor[92008] = 15 -- VendorMat
        setAH(92004, 50, 4)    -- PrepBase: 4 on AH (enough for 2 prep crafts OR 1 prep + recNext)
        setAH(92003, 10, 1)    -- ScarceMat: only 1 on AH (passes crafts=1, fails crafts=2)

        local forcedFail = 0
        local origChance = ns.Planner.Chance
        ns.Planner.Chance = function(rec, s)
            if rec == recFail and hasLocalInFrame(2, "commit", true) then
                forcedFail = forcedFail + 1
                return 0.5 -- crafts = 2 during commit -> commits first 4 reagents, fails on ScarceMat
            end
            return origChance(rec, s)
        end
        local okRun, planOrErr = pcall(ns.Planner.Build, "test_commit_rollback_point", 9, 12)
        ns.Planner.Chance = origChance
        assert(okRun, planOrErr)
        local plan = assert(planOrErr)

        ok(forcedFail > 0, "forced mid-commit failure in PointCost actually triggered")
        eq(#plan.gaps, 1, "only skill 10 should gap; skill 11 must not starve from leaked supply")
        eq(plan.gaps[1], 10, "gap is at skill 10")
        eq(#plan.steps, 2, "both skill 9 and skill 11 steps planned")
        eq(plan.steps[1].rec, recMakeStock, "step 1 is Make Stock")
        eq(plan.steps[2].rec, recNext, "step 2 is Next Step")
        eq(plan.steps[1].keep, nil, "StockItem usedStock reverted so step 1 is not marked kept")
        near(plan.totals.sale, 100, 1e-6, "StockItem retains full 100c leftover sale value")

        -- Shopping list must exactly match the sum of materials for step 1 + step 2
        local rCheap = assert(findShopRow(plan, 92006), "CheapMat in shopping")
        eq(rCheap.ah, 1, "bought 1 CheapMat for step 1")
        local rBagAH = assert(findShopRow(plan, 92001), "BagAHMat in shopping")
        eq(rBagAH.bags, 2, "used 2 bagged BagAHMat for step 2")
        eq(rBagAH.ah, 0, "did not leak AH BagAHMat from failed step 10")
        local rPrepBase = assert(findShopRow(plan, 92004), "PrepBase in shopping")
        eq(rPrepBase.ah, 2, "bought only 2 PrepBase for step 2 (not 4 leaked from failed prep)")
        eq(findShopRow(plan, 92008), nil, "VendorMat from failed step 10 not in shopping")
        eq(findShopRow(plan, 92003), nil, "ScarceMat not in shopping")
        eq(plan.totals.ah, 110, "AH total = 10c CheapMat + 100c PrepBase")
        eq(plan.totals.vendor, 0, "no leaked vendor spend")
        eq(#plan.crafted, 0, "no leaked prepTotal entries in plan.crafted")
        eq(#plan.acquire, 0, "no leaked prepRec trainer recipe in plan.acquire")
    end)
end)

test("issue #36: failed nested prep commit in ReagentCost hybrid path reverts partial supply and prep state", function()
    -- recOuter (skill 50) needs 2x InterA (92010): 1 from bags (direct hybrid commit), 1 prep-crafted
    -- by recMakerA (scanned yield=2 -> 0.5 crafts -> 1 Base1 + 1 Base2).
    -- During ReagentCost's hybrid commit loop, yield drops to 1 -> crafts=1 -> commits 2 Base1,
    -- then hits INF on Base2 (only 1 on AH).
    -- Skill 51 (recFollow) needs 1x InterA and 2x Base1 — succeeds only if hybrid commit fully reverted.
    local recMakerA = { n = "Maker A",   i = 92010, sp = 992011, src = "t", k = { 1, 10, 20, 30 },  rg = { 92011, 2, 92012, 2 } }
    local recOuter  = { n = "Outer 50",  i = 92018, sp = 992012, src = "a", k = { 50, 51, 51, 51 }, rg = { 92010, 2 } }
    local recFollow = { n = "Follow 51", i = 92019, sp = 992013, src = "a", k = { 51, 52, 52, 52 }, rg = { 92010, 1, 92011, 2 } }

    withTempProf("test_commit_rollback_prep", { recMakerA, recOuter, recFollow }, function()
        ns.db.trainer.test_commit_rollback_prep = {
            [ns.RecipeKey(recMakerA)] = { skill = 1, cost = 0 },
        }
        ns.db.yields.test_commit_rollback_prep = {
            [ns.RecipeKey(recMakerA)] = 2,
        }
        mockBags[92010] = 1  -- 1 InterA in bags
        setAH(92011, 50, 2)  -- Base1: exact 2 on AH
        setAH(92012, 50, 1)  -- Base2: exact 1 on AH (enough at yield=2, INF at yield=1)

        local forcedFail = 0
        local origRecipeKey = ns.RecipeKey
        ns.RecipeKey = function(rec)
            -- Frame 2 = yieldOf, frame 3 = Ctx:ReagentCost; craftActual exists only in hybrid commit loop.
            if rec == recMakerA and hasLocalInFrame(3, "craftActual") then
                forcedFail = forcedFail + 1
                return "__force_yield_miss__"
            end
            return origRecipeKey(rec)
        end
        local okRun, planOrErr = pcall(ns.Planner.Build, "test_commit_rollback_prep", 50, 52)
        ns.RecipeKey = origRecipeKey
        assert(okRun, planOrErr)
        local plan = assert(planOrErr)

        ok(forcedFail > 0, "forced mid-commit failure in ReagentCost hybrid loop actually triggered")
        eq(#plan.gaps, 1, "only skill 50 gaps; skill 51 sees reverted bags and AH supply")
        eq(plan.gaps[1], 50, "gap is at skill 50")
        eq(#plan.steps, 1, "skill 51 Follow step planned")
        eq(plan.steps[1].rec, recFollow, "step 1 is Follow 51")
        local rInter = assert(findShopRow(plan, 92010), "InterA used from bags by skill 51")
        eq(rInter.bags, 1, "bagged InterA reverted from failed skill 50 and used by skill 51")
        eq(rInter.ah, 0, "0 AH InterA")
        local rBase1 = assert(findShopRow(plan, 92011), "Base1 bought by skill 51")
        eq(rBase1.ah, 2, "only 2 Base1 bought for skill 51 (not leaked by failed nested prep)")
        eq(findShopRow(plan, 92012), nil, "Base2 not in shopping")
        eq(plan.totals.ah, 100, "AH total = 2 * 50c = 100c")
        eq(#plan.crafted, 0, "no leaked prepTotal in plan.crafted")
        eq(#plan.acquire, 0, "no leaked Maker A in plan.acquire")
    end)
end)

test("issue #36: failed OneCraft commit for a required tool reverts earlier reagents", function()
    local recToolMaker = { n = "Tool Inter Maker", i = 92022, sp = 992021, src = "t", k = { 1, 5, 7, 9 }, rg = { 92023, 2, 92024, 2 } }
    local recTool      = { n = "Required Tool",    i = 92020, sp = 992022, src = "a", k = { 1, 5, 7, 9 }, rg = { 92021, 2, 92022, 1 } }
    local recLevel     = { n = "Level Step",       i = 92029, sp = 992023, src = "a", k = { 10, 15, 18, 20 }, rg = { 92021, 2, 92023, 2 } }

    withTempProf("test_commit_rollback_tool", { recToolMaker, recTool, recLevel }, function()
        ns.Data.requiredTools.test_commit_rollback_tool = {
            { at = 10, item = 92020, boe = false },
        }
        ns.db.trainer.test_commit_rollback_tool = {
            [ns.RecipeKey(recToolMaker)] = { skill = 1, cost = 0 },
        }
        ns.db.yields.test_commit_rollback_tool = {
            [ns.RecipeKey(recToolMaker)] = 2,
        }
        setAH(92021, 100, 2) -- ToolMat1: exact 2 on AH
        setAH(92023, 50, 2)  -- ToolBase1: exact 2 on AH
        setAH(92024, 50, 1)  -- ToolBase2: exact 1 on AH (passes dry run at yield=2, fails commit at yield=1)

        local forcedFail = 0
        local origRecipeKey = ns.RecipeKey
        ns.RecipeKey = function(rec)
            if rec == recToolMaker and hasLocalInFrame(3, "craftActual") then
                forcedFail = forcedFail + 1
                return "__force_yield_miss__"
            end
            return origRecipeKey(rec)
        end
        local okRun, planOrErr = pcall(ns.Planner.Build, "test_commit_rollback_tool", 10, 11)
        ns.RecipeKey = origRecipeKey
        ns.Data.requiredTools.test_commit_rollback_tool = nil
        assert(okRun, planOrErr)
        local plan = assert(planOrErr)

        ok(forcedFail > 0, "forced mid-commit failure in OneCraft tool actually triggered")
        eq(#plan.tools, 1, "required tool entry recorded")
        eq(plan.tools[1].action, "nomats", "failed tool commit falls back to nomats")
        eq(#plan.gaps, 0, "leveling step at skill 10 succeeds after failed tool commit reverts supply")
        eq(#plan.steps, 1, "one leveling step planned")
        eq(plan.steps[1].rec, recLevel, "step is Level Step")
        eq(assert(findShopRow(plan, 92021), "ToolMat1 in shopping").ah, 2, "only 2 ToolMat1 bought for Level Step")
        eq(assert(findShopRow(plan, 92023), "ToolBase1 in shopping").ah, 2, "only 2 ToolBase1 bought for Level Step")
        eq(findShopRow(plan, 92024), nil, "ToolBase2 not in shopping")
        eq(plan.totals.ah, 300, "AH total = 2*100c + 2*50c = 300c")
        eq(#plan.crafted, 0, "no leaked tool prep in plan.crafted")
        eq(#plan.acquire, 0, "no leaked tool prep maker in plan.acquire")
    end)
end)

test("issue #36: real Engineering tiered prep-craft commits cleanly in tranche order and matches shopping list", function()
    -- Real in-app trigger (zero monkey-patching):
    -- Skill 145->146 Small Seaforium Charge (chance 0.5 => 2 crafts) needs 4 Coarse Blasting Powder
    -- + 2 Copper Modulators + 2 Light Leather + 2 Refreshing Spring Water.
    -- Copper Modulator needs 2 Handful of Copper Bolts + 1 Copper Bar + 2 Linen Cloth.
    -- Tiered Linen Cloth (2 @ 1c, 20 @ 2c) splits dry run into two 1-unit tranches (using 5 Copper
    -- Bars + 1 AH Bolt). Replaying craft tranches in dry-run order commits cleanly with 0 gaps.
    local seaforium = assert(findRecipe("engineering", "Small Seaforium Charge"))
    ns.cdb.known.engineering = { [ns.RecipeKey(seaforium)] = true }
    mockBags[6219] = 1 -- Arclight Spanner
    setAH(4364, 100, 10) -- Coarse Blasting Powder
    setAH(2318, 50, 10)  -- Light Leather
    fireCommoditySearch(2840, { { 10, 4 }, { 30, 1 } })  -- Copper Bar: 4 @ 10c, 1 @ 30c
    fireCommoditySearch(4359, { { 25, 2 } })             -- Handful of Copper Bolts: 2 @ 25c
    fireCommoditySearch(2589, { { 1, 2 }, { 2, 20 } })   -- Linen Cloth: 2 @ 1c, 20 @ 2c

    local plan = assert(ns.Planner.Build("engineering", 145, 146))
    eq(#plan.gaps, 0, "no gaps when craft tranches replay in dry-run order")
    eq(#plan.steps, 1, "single Small Seaforium Charge step committed")
    eq(plan.steps[1].rec, seaforium, "committed Small Seaforium Charge")
    eq(assert(findShopRow(plan, 4364), "Coarse Blasting Powder").ah, 4, "4 Coarse Blasting Powder")
    eq(assert(findShopRow(plan, 2318), "Light Leather").ah, 2, "2 Light Leather")
    eq(assert(findShopRow(plan, 2840), "Copper Bar").ah, 5, "all 5 Copper Bars accounted for (4 @ 10c + 1 @ 30c)")
    eq(assert(findShopRow(plan, 4359), "Handful of Copper Bolts").ah, 1, "1 AH Bolt accounted for @ 25c")
    eq(assert(findShopRow(plan, 2589), "Linen Cloth").ah, 4, "4 Linen Cloth (2 @ 1c + 2 @ 2c)")
    eq(assert(findShopRow(plan, 159), "Refreshing Spring Water").vendor, 2, "2 vendor Refreshing Spring Water")
    eq(plan.totals.ah, 601, "exact AH total = 400 + 100 + 70 + 25 + 6 = 601c")
end)


-- =========================================================================
-- Issue #37: Unknown AH quantity and per-item tier invalidation
-- =========================================================================
test("issue #37: browse scan not touching an item keeps its captured tiers while invalidating touched items", function()
    -- Capture order-book depth for Linen Cloth (2589) and Silk Cloth (4306).
    fireCommoditySearch(2589, { { 50, 5 }, { 500, 100 } })
    fireCommoditySearch(4306, { { 100, 5 }, { 400, 50 } })

    -- Later Auctionator browse scan bumps TimeOfLastBrowseScan and updates ONLY Silk Cloth (4306).
    fakeNow = fakeNow + 300
    Auctionator.SavedState.TimeOfLastBrowseScan = fakeNow
    setAH(4306, 250, 80, 0)

    -- Untouched Linen Cloth must keep its captured order-book tiers and exact tiered cost.
    local pLinen, _, qLinen, tiersLinen = ns.Prices.AH(2589)
    eq(pLinen, 50, "untouched Linen Cloth keeps min price 50c")
    eq(qLinen, 105, "untouched Linen Cloth keeps total tiered qty 105")
    ok(tiersLinen and #tiersLinen == 4, "untouched Linen Cloth keeps captured order-book tiers")

    local plan = assert(ns.Planner.Build("tailoring", 1, 21))
    local linen = assert(findShopRow(plan, 2589), "Linen Cloth in shopping list")
    eq(linen.ah, 20, "buys 20 Linen Cloth")
    eq(linen.ahCost, 7750, "untouched Linen Cloth uses tiered cost (5*50 + 15*500 = 7750c), not flat 1000c")

    -- Touched Silk Cloth must invalidate its old tiers and use the newer flat browse price.
    local pSilk, _, qSilk, tiersSilk = ns.Prices.AH(4306)
    eq(pSilk, 250, "touched Silk Cloth uses new flat price 250c")
    eq(qSilk, 80, "touched Silk Cloth uses new qty 80")
    eq(tiersSilk, nil, "touched Silk Cloth invalidates superseded tiers")
end)

test("issue #37: flat AH price with unknown quantity is capped instead of treated as infinite supply", function()
    -- (a) Bait-auction trap in Pass 1:
    -- Baseline free craft uses 93001 @ 500c (qty 200) across 20 points (10000c).
    -- Paid pattern (book 93003 @ 5000c) uses 93002 @ 10c with UNKNOWN quantity (qty = nil).
    -- Treating unknown quantity as infinite makes savings look like 20*490 = 9800c > 5000c book.
    local recBase = { n = "Known Mat Craft", i = 93008, sp = 993001, src = "a", k = { 1, 25, 30, 35 }, rg = { 93001, 1 } }
    local recBait = { n = "Unknown Bait Pat", i = 93009, sp = 993002, src = "b", book = 93003, k = { 1, 25, 30, 35 }, rg = { 93002, 1 } }

    withTempProf("test_unknown_qty_bait", { recBase, recBait }, function()
        setAH(93001, 500, 200)
        setAH(93002, 10, nil) -- flat price, no available count in Auctionator history
        setAH(93003, 5000, 1)

        local plan = assert(ns.Planner.Build("test_unknown_qty_bait", 1, 21))
        eq(#plan.gaps, 0, "no gaps")
        for _, a in ipairs(plan.acquire) do
            ok(a.rec ~= recBait, "Pass 1 must not buy paid pattern relying on unknown-quantity AH reagent")
        end
    end)

    -- (b) Vendor spill: item with cheap unknown-qty AH price (10c) and vendor fallback (100c).
    -- Planner must not assume all 20 units are available on the AH at 10c.
    local recSpill = { n = "Vendor Fallback Craft", i = 93019, sp = 993003, src = "a", k = { 1, 25, 30, 35 }, rg = { 93004, 1 } }
    withTempProf("test_unknown_qty_spill", { recSpill }, function()
        setAH(93004, 10, nil)
        mockVendor[93004] = 100

        local plan = assert(ns.Planner.Build("test_unknown_qty_spill", 1, 21))
        eq(#plan.gaps, 0, "no gaps with vendor fallback")
        local row = assert(findShopRow(plan, 93004), "reagent in shopping list")
        ok(row.ah < 20, "unknown-quantity AH supply must be capped below full 20 units (got ah=" .. tostring(row.ah) .. ")")
        ok(row.vendor > 0, "remaining units spill to vendor when AH quantity is unknown")
    end)
end)

test("issue #37: Step 3 flags AH reagent with unknown quantity as supply unknown", function()
    local recSingle = { n = "Single Mystery Craft", i = 93029, sp = 993004, src = "a", k = { 1, 10, 15, 20 }, rg = { 93010, 1 } }
    withTempProf("test_unknown_qty_flag", { recSingle }, function()
        mockItemName[93010] = "Mystery Dust"
        setAH(93010, 100, nil) -- flat price, unknown AH quantity

        local plan = assert(ns.Planner.Build("test_unknown_qty_flag", 1, 2))
        eq(#plan.gaps, 0, "no gaps for 1-unit craft")
        local row = assert(findShopRow(plan, 93010), "Mystery Dust in shopping list")
        eq(row.ah, 1, "buys 1 Mystery Dust on AH")
        eq(row.ahQty, nil, "ahQty remains nil when quantity is unknown")

        local lines = ns.UI.Render(plan)
        local sawUnknown = false
        for _, l in ipairs(lines) do
            if l.text and stripColor(l.text):lower():find("supply unknown", 1, true) then
                sawUnknown = true
            end
            if l.cols then
                for _, c in ipairs(l.cols) do
                    if stripColor(c[1]):lower():find("supply unknown", 1, true) then
                        sawUnknown = true
                    end
                end
            end
        end
        ok(sawUnknown, "Step 3 must explicitly flag unknown-quantity AH reagent as supply unknown")
    end)
end)

test("issue #37: IncrementalScan.Events.ScanComplete (Scan.BrowseScan) invalidates only seen items even at same price", function()
    -- Capture depth for Linen Cloth (2589) and Silk Cloth (4306).
    fireCommoditySearch(2589, { { 50, 5 }, { 500, 100 } })
    fireCommoditySearch(4306, { { 100, 5 }, { 400, 50 } })

    -- Browse scan finishes and reports ONLY Silk Cloth (4306) at the EXACT SAME minPrice (100) and qty (55).
    -- Under strict per-item invalidation, Silk Cloth tiers must be cleared while Linen Cloth keeps its tiers.
    fakeNow = fakeNow + 300
    Auctionator.SavedState.TimeOfLastBrowseScan = fakeNow
    Auctionator.EventBus:Fire(nil, Auctionator.IncrementalScan.Events.ScanComplete, {
        { itemKey = { itemID = 4306 }, minPrice = 100, totalQuantity = 55 },
    })

    local pSilk, _, qSilk, tiersSilk = ns.Prices.AH(4306)
    eq(pSilk, 100, "seen Silk Cloth falls back to flat Auctionator price 100c")
    eq(qSilk, 55, "seen Silk Cloth keeps Auctionator qty 55")
    eq(tiersSilk, nil, "seen Silk Cloth tiers invalidated even when minPrice/qty matched")

    local pLinen, _, qLinen, tiersLinen = ns.Prices.AH(2589)
    eq(pLinen, 50, "unseen Linen Cloth keeps min price 50c")
    eq(qLinen, 105, "unseen Linen Cloth keeps total tiered qty 105")
    ok(tiersLinen and #tiersLinen == 4, "unseen Linen Cloth keeps captured order-book tiers")
end)

test("issue #37: depthEntry edge cases (no Auctionator price, newly appearing price, legacy entry, newer day)", function()
    -- (a) Live commodity search for an item absent from Auctionator DB (aucP = false):
    -- an unrelated later browse scan must keep its tiers when Auctionator still has no price.
    mockCommodityResults[2589] = { { unitPrice = 50, quantity = 5 }, { unitPrice = 500, quantity = 100 } }
    onEvent(frames[1], "COMMODITY_SEARCH_RESULTS_UPDATED", 2589)
    eq(ns.db.ahDepth.TestRealm.items[2589].aucP, false, "absent Auctionator price recorded as false")

    fakeNow = fakeNow + 300
    Auctionator.SavedState.TimeOfLastBrowseScan = fakeNow
    local p1, _, q1, t1 = ns.Prices.AH(2589)
    eq(p1, 50, "keeps captured min price when Auctionator still has no price")
    eq(q1, 105, "keeps captured qty when Auctionator still has no price")
    ok(t1 and #t1 == 4, "keeps captured tiers when Auctionator still has no price")

    -- Once Auctionator later gains a price (even matching tiers[1] = 50), aucP == false invalidates old tiers.
    setAH(2589, 50, 105, 0)
    local p2, _, q2, t2 = ns.Prices.AH(2589)
    eq(p2, 50, "uses new Auctionator price")
    eq(q2, 105, "uses new Auctionator qty")
    eq(t2, nil, "invalidates tiers once item newly appears in Auctionator after capture")

    -- (b) Legacy saved depth entry (no aucP/aucQ): keeps tiers when aucPrice == tiers[1], invalidates if changed.
    ns.db.ahDepth.TestRealm.items[4306] = { t = fakeNow - 600, tiers = { 100, 5, 400, 50 } }
    setAH(4306, 100, 55, 0)
    local _, _, _, tLegacyKeep = ns.Prices.AH(4306)
    ok(tLegacyKeep and #tLegacyKeep == 4, "legacy entry kept when Auctionator price matches tiers[1]")
    setAH(4306, 120, 55, 0)
    local _, _, _, tLegacyDrop = ns.Prices.AH(4306)
    eq(tLegacyDrop, nil, "legacy entry invalidated when Auctionator price differs from tiers[1]")

    -- (c) Newer Auctionator day (aucAge < depthAge) invalidates even with same price & qty.
    fireCommoditySearch(2589, { { 50, 5 }, { 500, 100 } })
    fakeNow = fakeNow + 86400 + 300 -- 1 day later (depthAge = 1)
    Auctionator.SavedState.TimeOfLastBrowseScan = fakeNow
    setAH(2589, 50, 105, 0) -- seen today (aucAge = 0 < depthAge = 1)
    local _, _, _, tNewDay = ns.Prices.AH(2589)
    eq(tNewDay, nil, "newer Auctionator day invalidates older-day tiers even at identical price/qty")
end)

test("issue #37: unknownSupply is separated from thin, sorts first, enforces unknownQtyCap=1, and survives freeze/thaw", function()
    eq(ns.db.opts.unknownQtyCap, 1, "unknownQtyCap defaults to 1")
    local recMix = {
        n = "Mixed Known Unknown", i = 93039, sp = 993005, src = "a",
        k = { 1, 10, 15, 20 }, rg = { 93031, 1, 93032, 1 },
    }
    withTempProf("test_unknown_sort", { recMix }, function()
        mockItemName[93031] = "Unknown Cheap Mat"
        mockItemName[93032] = "Known Costly Mat"
        setAH(93031, 50, nil)   -- unknown quantity (capped at 1)
        setAH(93032, 5000, 500) -- plentiful known quantity, much pricier

        -- 1 -> 2 needs 1 of each: succeeds, flags Unknown Cheap Mat as unknownSupply (not thin), sorts it first
        local plan = assert(ns.Planner.Build("test_unknown_sort", 1, 2))
        eq(#plan.gaps, 0, "1-unit craft succeeds under unknownQtyCap=1")
        eq(plan.shopping[1].item, 93031, "unknownSupply row sorts ahead of costlier unflagged row")
        eq(plan.shopping[1].unknownSupply, true, "unknownSupply flag set")
        eq(plan.shopping[1].thin, false, "thin flag not set when quantity is unknown")
        eq(plan.shopping[2].item, 93032, "unflagged row sorts second")
        eq(plan.shopping[2].unknownSupply, false, "known-supply row has unknownSupply=false")

        -- Rendered row shows (supply unknown) and legend, without misleading thin ! legend
        local lines = ns.UI.Render(plan)
        local cols = assert(findMaterialRowCols(lines, "Unknown Cheap Mat"), "material row rendered")
        local col1 = stripColor(cols[1][1])
        ok(col1:find("(supply unknown)", 1, true), "item row displays (supply unknown): " .. col1)
        ok(not col1:find("^! "), "item row does not show thin ! prefix: " .. col1)

        -- Freeze/thaw preserves unknownSupply flag and rendered label
        local frozen = ns.UI._freeze(plan, "test_unknown_sort")
        local thawed = ns.UI._thaw(frozen, ns.UI._byKey("test_unknown_sort"))
        eq(thawed.shopping[1].unknownSupply, true, "thawed row preserves unknownSupply")
        local cols2 = assert(findMaterialRowCols(ns.UI.Render(thawed), "Unknown Cheap Mat"))
        eq(stripColor(cols2[1][1]), col1, "thawed rendering matches")

        -- 1 -> 3 needs 2 units of 93031: capped at 1 -> second skill point is a gap (not infinite)
        local plan2 = assert(ns.Planner.Build("test_unknown_sort", 1, 3))
        eq(#plan2.gaps, 1, "unknownQtyCap=1 stops after 1 unit instead of assuming infinite supply")
    end)
end)

-- =========================================================================
-- Issue #38: Localized trainer scan & profession detection
-- =========================================================================
test("issue #38: Scan.Trainer records tailoring trainer data with localized skill name (Schneiderei)", function()
    local bag = assert(findRecipe("tailoring", "Linen Bag"))
    mockDisplayNames[197] = "Schneiderei"
    mockTrainerServices = {
        {
            name = "Leinentasche",
            skill = "Schneiderei",
            rank = 45,
            cost = 150,
            link = "|Hitem:" .. bag.i .. "|h[Leinentasche]|h",
        },
    }
    ns.Scan.Trainer()

    local info = ns.db.trainer.tailoring and ns.db.trainer.tailoring[ns.RecipeKey(bag)]
    ok(info, "localized tailoring service recorded in ns.db.trainer.tailoring")
    eq(info.skill, 45, "learn level recorded")
    eq(info.cost, 150, "trainer cost recorded")
    local learn, exact = ns.Planner.LearnLevel("tailoring", bag)
    eq(learn, 45, "LearnLevel uses scanned localized trainer skill")
    eq(exact, true, "learn level marked exact")

    -- Also works when GetTradeSkillDisplayName is unavailable but GetProfessionInfo provides the mapping
    ns.db.trainer.tailoring = {}
    mockDisplayNames = {}
    mockCharProfs = { { name = "Schneiderei", rank = 20, maxRank = 75, line = 197 } }
    ns.Scan.Trainer()
    local info2 = ns.db.trainer.tailoring and ns.db.trainer.tailoring[ns.RecipeKey(bag)]
    ok(info2, "localized tailoring service recorded via GetProfessionInfo mapping")
    eq(info2.skill, 45, "learn level recorded via GetProfessionInfo")
    eq(info2.cost, 150, "trainer cost recorded via GetProfessionInfo")
end)

test("issue #38: Scan.Trainer records non-item Enchanting recipes on a localized client via spell name", function()
    local ench = assert(findRecipe("enchanting", "Enchant Chest - Inferior Stamina"))
    eq(ench.i, nil, "enchanting recipe has no output item (no trainer item link)")
    ok(ench.sp, "enchanting recipe has a crafting spell ID")

    mockDisplayNames[333] = "Verzauberkunst"
    mockSpellName[ench.sp] = "Brust - Schwache Ausdauer"
    mockTrainerServices = {
        {
            name = "Brust - Schwache Ausdauer",
            skill = "Verzauberkunst",
            rank = 15,
            cost = 250,
        },
    }
    ns.Scan.Trainer()

    local info = ns.db.trainer.enchanting and ns.db.trainer.enchanting[ns.RecipeKey(ench)]
    ok(info, "localized non-item enchant recorded in ns.db.trainer.enchanting")
    eq(info.skill, 15, "enchant learn level recorded")
    eq(info.cost, 250, "enchant trainer fee recorded")
end)

test("issue #38: Scan.Trainer resolves unambiguous item link even without localized profession API, and ignores ambiguous items", function()
    local bag = assert(findRecipe("tailoring", "Linen Bag"))
    -- Neither GetTradeSkillDisplayName nor GetProfessions knows "Schneiderei" (e.g. unlearned profession)
    mockDisplayNames = {}
    mockCharProfs = {}
    mockTrainerServices = {
        -- Item 4238 (Linen Bag) uniquely belongs to tailoring across all professions
        {
            name = "Leinentasche",
            skill = "Schneiderei",
            rank = 5,
            cost = 100,
            link = "|Hitem:" .. bag.i .. "|h[Leinentasche]|h",
        },
    }
    ns.Scan.Trainer()

    local info = ns.db.trainer.tailoring and ns.db.trainer.tailoring[ns.RecipeKey(bag)]
    ok(info, "unambiguous item link resolves profession and recipe without localized profession API")
    eq(info.skill, 5, "learn level recorded")
    eq(info.cost, 100, "cost recorded")

    -- Separate trainer visit: item 18258 (Gordok Ogre Suit) is shared by tailoring and leatherworking -> must NOT guess
    mockTrainerServices = {
        {
            name = "Ogeranzug der Gordok",
            skill = "Unbekannt",
            rank = 275,
            cost = 999,
            link = "|Hitem:18258|h[Ogeranzug der Gordok]|h",
        },
    }
    ns.Scan.Trainer()

    local suitTailor = assert(findRecipeByItem("tailoring", 18258))
    local suitLW = assert(findRecipeByItem("leatherworking", 18258))
    eq(ns.db.trainer.tailoring and ns.db.trainer.tailoring[ns.RecipeKey(suitTailor)], nil,
        "cross-profession ambiguous item not guessed for tailoring")
    eq(ns.db.trainer.leatherworking and ns.db.trainer.leatherworking[ns.RecipeKey(suitLW)], nil,
        "cross-profession ambiguous item not guessed for leatherworking")
end)

test("issue #38: ProfKey, CharSkill (SkillLine fallback), and TradeSkill resolve localized profession names", function()
    mockDisplayNames[197] = "Schneiderei"
    mockDisplayNames[171] = "Alchemie"
    eq(ns.ProfKey("Schneiderei"), "tailoring", "localized German display name resolves to tailoring")
    eq(ns.ProfKey("schneiderei"), "tailoring", "lowercase localized display name resolves to tailoring")

    -- Non-ASCII UTF-8 localized name (Cyrillic)
    mockDisplayNames[164] = "Кузнечное дело"
    eq(ns.ProfKey("Кузнечное дело"), "blacksmithing", "UTF-8 localized display name resolves to blacksmithing")

    -- Classic GetNumSkillLines / GetSkillLineInfo fallback (returns only localized name, no line ID)
    mockCharProfs = {}
    mockSkillLines = {
        { name = "Berufe", isHeader = true },
        { name = "Alchemie", isHeader = false, rank = 110, maxRank = 150 },
    }
    local rank, maxRank = ns.CharSkill("alchemy")
    eq(rank, 110, "CharSkill SkillLine fallback reads localized rank")
    eq(maxRank, 150, "CharSkill SkillLine fallback reads localized maxRank")

    -- TradeSkill window with localized professionName (no professionID)
    local bolt = assert(findRecipe("tailoring", "Bolt of Linen Cloth"))
    mockTradeSkill = {
        prof = "Schneiderei",
        linked = false,
        recipes = {
            [bolt.sp] = { name = "Leinenstoffballen", item = bolt.i, learned = true, yield = 1 },
        },
    }
    ns.Scan.TradeSkill()
    eq(ns.cdb.known.tailoring and ns.cdb.known.tailoring[ns.RecipeKey(bolt)], true,
        "Scan.TradeSkill records known recipe when professionName is localized")
end)

test("issue #38: Scan.Trainer uses C_TooltipInfo.GetTrainerService spell/item IDs and falls through on wrapper teach-spell IDs", function()
    local ench1 = assert(findRecipe("enchanting", "Enchant Chest - Inferior Stamina"))
    local ench2 = assert(findRecipe("enchanting", "Enchant Bracer - Minor Stamina"))
    local bag = assert(findRecipe("tailoring", "Linen Bag"))
    local bolt = assert(findRecipe("tailoring", "Bolt of Linen Cloth"))
    local fireToEarth = assert(findRecipeByBook("alchemy", 13483))
    local lifeToEarth = assert(findRecipeByBook("alchemy", 13488))

    -- (a) Direct crafting spell ID via C_TooltipInfo resolves both profession and recipe even with
    --     no GetTradeSkillDisplayName, no GetTrainerServiceItemLink, and no C_Spell.GetSpellName
    mockDisplayNames = {}
    mockCharProfs = {}
    mockSpellName = {}
    mockTrainerServices = {
        { name = "Brust - Schwache Ausdauer", skill = "Verzauberkunst", rank = 15, cost = 300 },
        { name = "Leinentasche", skill = "Schneiderei", rank = 5, cost = 120 },
    }
    mockTrainerTooltips = {
        [1] = { type = Enum.TooltipDataType.Spell, id = ench1.sp },
        [2] = { type = Enum.TooltipDataType.Item, id = bag.i },
    }
    ns.Scan.Trainer()

    local infoEnch1 = ns.db.trainer.enchanting and ns.db.trainer.enchanting[ns.RecipeKey(ench1)]
    ok(infoEnch1, "direct crafting spell ID via C_TooltipInfo recorded enchant without display/spell names")
    eq(infoEnch1.skill, 15, "direct spell ID skill")
    eq(infoEnch1.cost, 300, "direct spell ID cost")

    local infoBag = ns.db.trainer.tailoring and ns.db.trainer.tailoring[ns.RecipeKey(bag)]
    ok(infoBag, "item ID via C_TooltipInfo recorded item recipe without item link")
    eq(infoBag.skill, 5, "C_TooltipInfo item ID skill")
    eq(infoBag.cost, 120, "C_TooltipInfo item ID cost")

    -- (b) Unknown wrapper teach-spell IDs in C_TooltipInfo must fall through cleanly to:
    --     (1) GetTrainerServiceItemLink, (2) localized C_Spell.GetSpellName, and
    --     (3) ambiguous itemID narrowed by localized spell name
    mockDisplayNames = { [333] = "Verzauberkunst", [171] = "Alchemie" }
    mockSpellName = {
        [ench2.sp] = "Armschiene - Schwache Ausdauer",
        [fireToEarth.sp] = "Transmutieren: Feuer zu Erde",
        [lifeToEarth.sp] = "Transmutieren: Leben zu Erde",
    }
    mockTrainerServices = {
        {
            name = "Leinenstoffballen",
            skill = "Schneiderei",
            rank = 1,
            cost = 50,
            link = "|Hitem:" .. bolt.i .. "|h[Leinenstoffballen]|h",
        },
        {
            name = "Armschiene - Schwache Ausdauer",
            skill = "Verzauberkunst",
            rank = 50,
            cost = 400,
        },
        {
            name = "Transmutieren: Feuer zu Erde",
            skill = "Alchemie",
            rank = 275,
            cost = 5000,
            link = "|Hitem:7076|h[Essenz der Erde]|h",
        },
    }
    mockTrainerTooltips = {
        [1] = { type = Enum.TooltipDataType.Spell, id = 9998881 }, -- unknown wrapper teach spell
        [2] = { type = Enum.TooltipDataType.Spell, id = 9998882 }, -- unknown wrapper teach spell
        [3] = { type = Enum.TooltipDataType.Spell, id = 9998883 }, -- unknown wrapper teach spell
    }
    ns.Scan.Trainer()

    local infoBolt = ns.db.trainer.tailoring and ns.db.trainer.tailoring[ns.RecipeKey(bolt)]
    ok(infoBolt, "wrapper teach-spell ID fell through to GetTrainerServiceItemLink")
    eq(infoBolt.skill, 1, "bolt learn level")
    eq(infoBolt.cost, 50, "bolt trainer cost")

    local infoEnch2 = ns.db.trainer.enchanting and ns.db.trainer.enchanting[ns.RecipeKey(ench2)]
    ok(infoEnch2, "wrapper teach-spell ID fell through to localized C_Spell.GetSpellName")
    eq(infoEnch2.skill, 50, "ench2 learn level")
    eq(infoEnch2.cost, 400, "ench2 trainer cost")

    local infoFire = ns.db.trainer.alchemy and ns.db.trainer.alchemy[ns.RecipeKey(fireToEarth)]
    ok(infoFire, "ambiguous itemID 7076 narrowed cleanly via localized spell name")
    eq(infoFire.skill, 275, "Fire->Earth skill")
    eq(infoFire.cost, 5000, "Fire->Earth cost")
    eq(ns.db.trainer.alchemy[ns.RecipeKey(lifeToEarth)], nil, "Life->Earth not overwritten by Fire->Earth")
end)

-- =========================================================================
-- Issue #39: "Plan is stale" notices survive /reload
-- =========================================================================
local function withReloadableSession(fn)
    local savedFrames = frames
    local savedListeners = mockEventBusListeners
    local savedSpecial = UISpecialFrames
    local savedSlash = SlashCmdList
    local savedGlobal = _G.jewilUI_ProfessionLeveler

    local function loadInstance()
        frames = {}
        mockEventBusListeners = {}
        UISpecialFrames = {}
        SlashCmdList = {}
        local inst = {}
        local files = { "Core.lua", "Prices.lua", "Scan.lua", "Planner.lua", "Skin.lua", "UI.lua" }
        for _, file in ipairs(files) do
            local chunk = assert(loadfile(root .. file))
            chunk("jewilUI_ProfessionLeveler", inst)
            if file == "Core.lua" then inst.Data = ns.Data end
        end
        local instOnEvent = frames[1].scripts.OnEvent
        instOnEvent(frames[1], "ADDON_LOADED", "jewilUI_ProfessionLeveler")
        return inst, instOnEvent
    end

    local function reload(nextCharDB)
        jewilUI_ProfessionLevelerDB = jewilUI_ProfessionLevelerDB and CopyTable(jewilUI_ProfessionLevelerDB) or nil
        if nextCharDB ~= nil then
            jewilUI_ProfessionLevelerCharDB = nextCharDB and CopyTable(nextCharDB) or nil
        else
            jewilUI_ProfessionLevelerCharDB = jewilUI_ProfessionLevelerCharDB and CopyTable(jewilUI_ProfessionLevelerCharDB) or nil
        end
        return loadInstance()
    end

    local okCall, err = pcall(function()
        local inst, instOnEvent = loadInstance()
        fn(inst, instOnEvent, reload)
    end)

    frames = savedFrames
    mockEventBusListeners = savedListeners
    UISpecialFrames = savedSpecial
    SlashCmdList = savedSlash
    _G.jewilUI_ProfessionLeveler = savedGlobal

    if not okCall then error(err, 0) end
end

local function seedPricesWithSellValues()
    local items, books = allKnownItems()
    for id in pairs(items) do
        setAH(id, books[id] and 20000 or 200, 1000)
        mockSellPrice[id] = 10
    end
end

test("issue #39: MarkStale notice survives /reload and clears on Re-plan", function()
    seedPricesWithSellValues()
    withReloadableSession(function(inst, _, reload)
        inst.UI.Show("tailoring")
        inst.UI.MarkStale("tailoring", "Your known recipes were updated.")
        ok(hasVisibleText("Your known recipes were updated."),
            "stale notice visible before reload")

        -- Simulate /reload: wipes in-memory live/stale tables, keeps SavedVariables
        local inst2 = reload()
        inst2.UI.Show("tailoring")
        ok(hasVisibleText("Your known recipes were updated."),
            "MarkStale notice must still show after /reload")

        -- Clicking Re-plan clears the notice, and it stays cleared across another reload
        click(uiWidgets().replan)
        ok(not hasVisibleText("Your known recipes were updated."),
            "stale notice clears after Re-plan")

        local inst3 = reload()
        inst3.UI.Show("tailoring")
        ok(not hasVisibleText("Your known recipes were updated."),
            "cleared stale notice stays gone after subsequent /reload")
    end)
end)

test("issue #39: known-recipe scan and trainer scan stale notices survive /reload (including unloaded plans)", function()
    seedPricesWithSellValues()
    withReloadableSession(function(inst, _, reload)
        inst.UI.Show("alchemy")
        inst.UI.Show("tailoring")

        -- Reload first so neither plan is thawed in `live` yet when scans arrive
        local inst2, onEv2 = reload()

        -- Scan known Tailoring recipes while planner window is closed and live.tailoring is nil
        local bolt = assert(findRecipe("tailoring", "Bolt of Linen Cloth"))
        mockTradeSkill = {
            prof = "Tailoring",
            linked = false,
            recipes = {
                [bolt.sp] = { name = "Bolt of Linen Cloth", item = bolt.i, learned = true, yield = 1 },
            },
        }
        inst2.Scan.TradeSkill()

        -- Scan Alchemy trainer while planner window is closed and live.alchemy is nil
        local healPot = assert(findRecipe("alchemy", "Elixir of Minor Strength"))
        mockTrainerServices = {
            { name = healPot.n, skill = "Alchemy", rank = 1, cost = 50 },
        }
        onEv2(frames[1], "TRAINER_SHOW")

        -- Simulate /reload before the user ever opens the planner window
        local inst3 = reload()
        inst3.UI.Show("tailoring")
        ok(hasVisibleText("Your known recipes were updated."),
            "known-recipe stale notice must survive /reload even when plan was not thawed in live")
        ok(not hasVisibleText("New trainer data was recorded."),
            "Tailoring must not show Alchemy trainer stale notice")

        local w3 = uiWidgets()
        click(assert(w3.tabs["Alchemy"], "Alchemy tab not found"))
        ok(hasVisibleText("New trainer data was recorded."),
            "trainer scan stale notice must survive /reload even when plan was not thawed in live")
        ok(not hasVisibleText("Your known recipes were updated."),
            "Alchemy must not show Tailoring known-recipe stale notice")

        -- Re-planning Alchemy clears its trainer notice across reloads
        click(w3.replan)
        ok(not hasVisibleText("New trainer data was recorded."),
            "trainer stale notice clears on Re-plan")
        local inst4 = reload()
        inst4.UI.Show("alchemy")
        ok(not hasVisibleText("New trainer data was recorded."),
            "cleared trainer stale notice stays gone after /reload")
    end)
end)

test("issue #39: SettingsChanged stale notices survive /reload (window open and closed)", function()
    seedPricesWithSellValues()
    withReloadableSession(function(inst, _, reload)
        inst.UI.Show("alchemy")
        inst.UI.Show("tailoring")

        -- Toggle Avoid green while Tailoring is shown: Tailoring replans, Alchemy becomes stale
        local green = assert(findAvoidGreenCheck(), "Avoid green checkbox not found")
        green:SetChecked(false)
        click(green)

        -- Simulate /reload before viewing Alchemy
        local inst2 = reload()
        inst2.UI.Show("tailoring")
        ok(not hasVisibleText("Settings changed since this plan was made."),
            "Tailoring was replanned on setting toggle so it must not be stale after /reload")

        local w2 = uiWidgets()
        click(assert(w2.tabs["Alchemy"], "Alchemy tab not found"))
        ok(hasVisibleText("Settings changed since this plan was made."),
            "Alchemy saved plan must still show settings-changed notice after /reload")

        -- Re-plan Alchemy to clear its notice, then hide window and change setting via /cp opt
        click(w2.replan)
        ok(not hasVisibleText("Settings changed since this plan was made."),
            "Alchemy settings notice clears after Re-plan")
        inst2.UI.Toggle() -- close window
        SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt bags off")

        -- Simulate /reload and verify both saved plans show the settings-changed notice
        local inst3 = reload()
        inst3.UI.Show("tailoring")
        ok(hasVisibleText("Settings changed since this plan was made."),
            "Tailoring must show settings-changed notice after closed-window /cp opt and /reload")
        click(assert(uiWidgets().tabs["Alchemy"], "Alchemy tab not found"))
        ok(hasVisibleText("Settings changed since this plan was made."),
            "Alchemy must show settings-changed notice after closed-window /cp opt and /reload")
    end)
end)

test("issue #39: Prices.HasPending stale notice during Re-plan survives /reload", function()
    -- Seed AH prices but leave mockSellPrice / mockItemName empty so GetItemInfo returns nil
    seedTailoringAndAlchemyPrices()
    withReloadableSession(function(inst, _, reload)
        inst.UI.Show("tailoring")
        ok(hasVisibleText("Some item details were still loading"),
            "pending-item stale notice visible right after build with uncached items")

        -- Now items finish loading into client cache before /reload
        seedPricesWithSellValues()

        local inst2 = reload()
        inst2.UI.Show("tailoring")
        ok(hasVisibleText("Some item details were still loading"),
            "pending-item stale notice must survive /reload until Re-planned")

        -- Re-planning with cached item details clears the notice permanently
        click(uiWidgets().replan)
        ok(not hasVisibleText("Some item details were still loading"),
            "pending-item notice clears once Re-planned with loaded item data")

        local inst3 = reload()
        inst3.UI.Show("tailoring")
        ok(not hasVisibleText("Some item details were still loading"),
            "cleared pending-item notice stays gone after /reload")
    end)
end)

test("issue #39: cross-character account-wide setting & trainer changes mark Character A's saved plans stale", function()
    seedPricesWithSellValues()
    withReloadableSession(function(instA, _, reload)
        -- Character A builds and saves Tailoring and Alchemy plans
        instA.UI.Show("alchemy")
        instA.UI.Show("tailoring")
        local charADB = CopyTable(jewilUI_ProfessionLevelerCharDB)

        -- Switch to Character B (fresh per-character DB, shared account-wide DB)
        local instB, onEvB = reload(false)
        SlashCmdList.JEWILUI_PROFESSIONLEVELER("opt books off")
        local bolt = assert(findRecipe("tailoring", "Bolt of Linen Cloth"))
        mockTrainerServices = {
            { name = bolt.n, skill = "Tailoring", rank = 1, cost = 50 },
        }
        onEvB(frames[1], "TRAINER_SHOW")

        -- Switch back to Character A
        local instA2 = reload(charADB)
        instA2.UI.Show("tailoring")
        ok(hasVisibleText("Settings changed since this plan was made."),
            "Character A Tailoring plan must show settings-changed notice after Character B changed /cp opt")
        ok(hasVisibleText("New trainer data was recorded."),
            "Character A Tailoring plan must show trainer notice after Character B scanned Tailoring trainer")

        local wA2 = uiWidgets()
        click(assert(wA2.tabs["Alchemy"], "Alchemy tab not found"))
        ok(hasVisibleText("Settings changed since this plan was made."),
            "Character A Alchemy plan must show settings-changed notice after Character B changed /cp opt")
        ok(not hasVisibleText("New trainer data was recorded."),
            "Character A Alchemy plan must NOT show trainer notice when Character B only scanned Tailoring")

        -- Re-planning Tailoring on Character A clears both notices permanently
        click(assert(wA2.tabs["Tailoring"], "Tailoring tab not found"))
        click(wA2.replan)
        ok(not hasVisibleText("Settings changed since this plan was made."),
            "Character A Tailoring settings notice clears on Re-plan")
        ok(not hasVisibleText("New trainer data was recorded."),
            "Character A Tailoring trainer notice clears on Re-plan")

        local instA3 = reload()
        instA3.UI.Show("tailoring")
        ok(not hasVisibleText("Settings changed since this plan was made."),
            "cleared settings notice stays gone after reload")
        ok(not hasVisibleText("New trainer data was recorded."),
            "cleared trainer notice stays gone after reload")
    end)
end)

test("issue #39: pre-upgrade saved plans and missing ns.db.revs degrade safely without false warnings", function()
    seedPricesWithSellValues()
    withReloadableSession(function(inst, _, reload)
        inst.UI.Show("tailoring")
        -- Simulate pre-upgrade SavedVariables: strip rev fields from saved plan and account DB
        jewilUI_ProfessionLevelerCharDB.plans.tailoring.settingsRev = nil
        jewilUI_ProfessionLevelerCharDB.plans.tailoring.trainerRev = nil
        jewilUI_ProfessionLevelerDB.revs = nil

        local inst2 = reload()
        inst2.UI.Show("tailoring")
        ok(not hasVisibleText("Settings changed since this plan was made."),
            "pre-upgrade saved plan must not falsely show settings notice before any setting changes")
        ok(not hasVisibleText("New trainer data was recorded."),
            "pre-upgrade saved plan must not falsely show trainer notice before any trainer scan")

        -- Deleting ns.db.revs at runtime before SettingsChanged / Refresh must not error
        inst2.db.revs = nil
        inst2.UI.Toggle()
        SlashCmdList.JEWILUI_PROFESSIONLEVELER("ahsell add 2996")
        inst2.UI.Show("tailoring")
        ok(hasVisibleText("Settings changed since this plan was made."),
            "defensive revs init still flags pre-upgrade plan stale once a setting actually changes")
    end)
end)

-- Summary ------------------------------------------------------------------
local elapsed = os.clock() * 1000
realPrint(("\n%d passed, %d failed%s (%.0f ms)"):format(
    passed, failed, skipped > 0 and (", " .. skipped .. " skipped") or "", elapsed))
if failed > 0 then os.exit(1) end
