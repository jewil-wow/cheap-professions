-- Scan.lua: learn facts the static data lacks from the game's own windows.
--   * profession window: which recipes this character knows, and live craft yield overrides
--   * trainer window: the exact skill needed to learn each trainer recipe, and its cost
--   * auction house: per-price-tier order-book depth from full scans and live searches
local _, ns = ...

local Scan = {}
ns.Scan = Scan

-- index[prof] = { byItem = {itemID = {rec, ...}}, bySpell = {spellID = rec}, byName = {lowername = {rec, ...}} }
local index = {}
function Scan.Index(prof)
    if index[prof] then return index[prof] end
    local ix = { byItem = {}, bySpell = {}, byName = {} }
    for _, rec in ipairs(ns.Data.recipes[prof] or {}) do
        if rec.sp then ix.bySpell[rec.sp] = rec end
        if rec.i then
            ix.byItem[rec.i] = ix.byItem[rec.i] or {}
            table.insert(ix.byItem[rec.i], rec)
        end
        local lname = rec.n:lower()
        ix.byName[lname] = ix.byName[lname] or {}
        table.insert(ix.byName[lname], rec)
    end
    index[prof] = ix
    return ix
end

local function onlyOne(list)
    return list and #list == 1 and list[1] or nil
end

local function getSpellName(spellID)
    if not spellID then return end
    if C_Spell and C_Spell.GetSpellName then
        local ok, name = pcall(C_Spell.GetSpellName, spellID)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
    if GetSpellInfo then
        local ok, name = pcall(GetSpellInfo, spellID)
        if ok and type(name) == "string" and name ~= "" then return name end
    end
end

local function getItemName(itemID)
    if not itemID then return end
    local fn = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    if not fn then return end
    local ok, name = pcall(fn, itemID)
    if ok and type(name) == "string" and name ~= "" then return name end
end

local function addUnique(map, key, rec)
    local list = map[key]
    if not list then
        map[key] = { rec }
    else
        for i = 1, #list do
            if list[i] == rec then return end
        end
        list[#list + 1] = rec
    end
end

-- Build a fresh localized spell/item name lookup for `prof` (exact + ASCII lowercase).
local function buildLocalNames(prof)
    local exact, lower = {}, {}
    for _, rec in ipairs(ns.Data.recipes[prof] or {}) do
        local sname = getSpellName(rec.sp)
        if sname then
            addUnique(exact, sname, rec)
            addUnique(lower, sname:lower(), rec)
        end
        local iname = getItemName(rec.i)
        if iname then
            addUnique(exact, iname, rec)
            addUnique(lower, iname:lower(), rec)
        end
    end
    return { exact = exact, lower = lower }
end

local function buildGlobalIndex()
    local bySpell, byItem = {}, {}
    for prof, list in pairs(ns.Data.recipes or {}) do
        for _, rec in ipairs(list) do
            if rec.sp then
                if bySpell[rec.sp] == nil then
                    bySpell[rec.sp] = { prof = prof, rec = rec }
                else
                    bySpell[rec.sp] = false
                end
            end
            if rec.i then
                if byItem[rec.i] == nil then
                    byItem[rec.i] = { prof = prof, rec = rec }
                else
                    byItem[rec.i] = false
                end
            end
        end
    end
    return { bySpell = bySpell, byItem = byItem }
end

local function tradeSkillProf()
    local C = C_TradeSkillUI
    if not C then return end
    if (C.IsTradeSkillLinked and C.IsTradeSkillLinked()) or (C.IsNPCCrafting and C.IsNPCCrafting())
        or (C.IsTradeSkillGuild and C.IsTradeSkillGuild()) then
        return
    end
    if C.GetBaseProfessionInfo then
        local info = C.GetBaseProfessionInfo()
        if info then
            local key = ns.ProfKey(info.professionID) or ns.ProfKey(info.professionName)
            if key then return key end
        end
    end
    if C.GetTradeSkillLine then
        local id, name = C.GetTradeSkillLine()
        return ns.ProfKey(id) or ns.ProfKey(name)
    end
end

function Scan.TradeSkill()
    local C = C_TradeSkillUI
    if not (C and C.GetAllRecipeIDs) then return end
    local prof = tradeSkillProf()
    if not prof then return end
    local ix = Scan.Index(prof)
    local known = {}
    ns.db.yields[prof] = ns.db.yields[prof] or {}
    local yields = ns.db.yields[prof]
    local matched = 0
    local localNames
    for _, id in ipairs(C.GetAllRecipeIDs() or {}) do
        local info = C.GetRecipeInfo(id)
        local okS, schem = pcall(C.GetRecipeSchematic, id, false)
        local out = okS and schem and schem.outputItemID
        local rec = ix.bySpell[id]
            or (out and onlyOne(ix.byItem[out]))
        if not rec and info and info.name then
            localNames = localNames or buildLocalNames(prof)
            rec = onlyOne(localNames.exact[info.name] or localNames.lower[info.name:lower()])
                or onlyOne(ix.byName[info.name:lower()])
        end
        if rec then
            local key = ns.RecipeKey(rec)
            if info and info.learned then
                known[key] = true
                matched = matched + 1
            end
            local qMin = okS and schem and schem.quantityMin
            local qMax = okS and schem and schem.quantityMax
            if qMin and qMin > 0 then
                local made = (qMax and qMax > qMin) and ((qMin + qMax) / 2) or qMin
                local base = rec.y or 1
                if math.abs(made - base) > 1e-6 then
                    yields[key] = made
                else
                    yields[key] = nil
                end
            end
        end
    end
    -- Only overwrite when the list actually loaded (it can be empty on the first event).
    if matched > 0 then
        ns.cdb.known[prof] = known
        local planned = ns.cdb.planned and ns.cdb.planned[prof]
        if planned then
            for key in pairs(known) do planned[key] = nil end
        end
        if ns.UI then ns.UI.MarkStale(prof, "Your known recipes were updated.") end
    end
end

local scanSoon = ns.Debounce(0.3, Scan.TradeSkill)
ns.On("TRADE_SKILL_SHOW", scanSoon)
ns.On("TRADE_SKILL_LIST_UPDATE", scanSoon)
ns.On("NEW_RECIPE_LEARNED", scanSoon)

local function trainerAlias(prof, lowerName)
    local td = ns.Data.trainerData and ns.Data.trainerData[prof]
    if not (td and td.aliases) then return end
    if not td.aliasesLower then
        td.aliasesLower = {}
        for alias, target in pairs(td.aliases) do
            td.aliasesLower[alias:lower()] = target:lower()
        end
    end
    return td.aliasesLower[lowerName]
end

local function trainerServiceIDs(i)
    local spellID, itemID
    if C_TooltipInfo and C_TooltipInfo.GetTrainerService then
        local ok, data = pcall(C_TooltipInfo.GetTrainerService, i)
        if ok and type(data) == "table" and type(data.id) == "number" then
            local spellType = (Enum and Enum.TooltipDataType and Enum.TooltipDataType.Spell) or 1
            local itemType = (Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item) or 0
            if data.type == spellType then
                spellID = data.id
            elseif data.type == itemType then
                itemID = data.id
            end
        end
    end
    if not itemID and GetTrainerServiceItemLink then
        local link = GetTrainerServiceItemLink(i)
        itemID = link and tonumber(link:match("item:(%d+)"))
    end
    return spellID, itemID
end

local function lookupLocalName(prof, name, localNamesCache)
    local lx = localNamesCache[prof]
    if not lx then
        lx = buildLocalNames(prof)
        localNamesCache[prof] = lx
    end
    return lx.exact[name] or lx.lower[name:lower()]
end

local function trainerMatches(prof, name, spellID, itemID, localNamesCache)
    local ix = Scan.Index(prof)

    -- 1. Crafting spell ID (exact, locale-independent)
    if spellID and ix.bySpell[spellID] then
        return { ix.bySpell[spellID] }
    end

    -- 2. Unambiguous item ID (exact, locale-independent)
    if itemID then
        local rec = onlyOne(ix.byItem[itemID])
        if rec then return { rec } end
    end

    if not name or name == "" then return nil end

    -- 3. Localized client spell/item name (non-item enchants & multi-recipe items)
    local list = lookupLocalName(prof, name, localNamesCache)

    -- 4. Static English name & TrainerData alias fallback
    if not list then
        local lower = name:lower()
        list = ix.byName[lower]
        if not list then
            local alias = trainerAlias(prof, lower)
            if alias then list = ix.byName[alias] end
        end
    end

    if not list then return nil end

    -- Narrow by itemID when present (essential when ix.byItem[itemID] had multiple recipes)
    if itemID then
        local matched = {}
        for _, rec in ipairs(list) do
            if rec.i == itemID then matched[#matched + 1] = rec end
        end
        if #matched > 0 then return matched end
        if ix.byItem[itemID] then return nil end
    end

    return list
end

local lastTrainerCount
function Scan.Trainer()
    if not GetNumTrainerServices then return end
    local n = GetNumTrainerServices() or 0
    local updated = 0
    local touched = {}
    local localNamesCache = {}
    local globalIdx
    for i = 1, n do
        local name = GetTrainerServiceInfo and GetTrainerServiceInfo(i)
        local skillName, skillRank
        if GetTrainerServiceSkillReq then
            skillName, skillRank = GetTrainerServiceSkillReq(i)
        end
        local spellID, itemID = trainerServiceIDs(i)
        local prof = skillName and ns.ProfKey(skillName)
        if not prof and GetTrainerServiceSkillLine then
            local skillLine = GetTrainerServiceSkillLine(i)
            prof = skillLine and ns.ProfKey(skillLine)
        end
        local recs
        if prof then
            recs = trainerMatches(prof, name, spellID, itemID, localNamesCache)
        elseif spellID or itemID then
            globalIdx = globalIdx or buildGlobalIndex()
            local hit = (spellID and globalIdx.bySpell[spellID])
                or (itemID and globalIdx.byItem[itemID])
            if hit then
                prof = hit.prof
                recs = { hit.rec }
            end
        end
        if prof and recs then
            ns.db.trainer[prof] = ns.db.trainer[prof] or {}
            local skill = skillRank or 0
            local cost = GetTrainerServiceCost and GetTrainerServiceCost(i) or nil
            for _, rec in ipairs(recs) do
                ns.db.trainer[prof][ns.RecipeKey(rec)] = {
                    skill = skill,
                    cost = cost,
                }
            end
            touched[prof] = true
            updated = updated + 1
        end
    end
    if updated > 0 and updated ~= lastTrainerCount then
        lastTrainerCount = updated
        ns.Print(("Recorded %d trainer recipes (learn levels and costs)."):format(updated))
        local trainerRevs = ns.Revs and ns.Revs().trainer
        if trainerRevs then
            for prof in pairs(touched) do
                trainerRevs[prof] = (trainerRevs[prof] or 0) + 1
            end
        end
        if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    end
end

local trainerSoon = ns.Debounce(0.3, Scan.Trainer)
ns.On("TRAINER_SHOW", function() lastTrainerCount = nil; trainerSoon() end)
ns.On("TRAINER_UPDATE", trainerSoon)

---------------------------------------------------------------------------
-- AH order-book depth capture (Auctionator full scans & live AH searches)
---------------------------------------------------------------------------
local relevantItems
local function isRelevantItem(itemID)
    if type(itemID) ~= "number" then return false end
    if not relevantItems then
        relevantItems = {}
        for _, list in pairs(ns.Data.recipes or {}) do
            for _, rec in ipairs(list) do
                if rec.i then relevantItems[rec.i] = true end
                if rec.book then relevantItems[rec.book] = true end
                if rec.rg then
                    for j = 1, #rec.rg, 2 do relevantItems[rec.rg[j]] = true end
                end
            end
        end
        for _, defs in pairs(ns.Data.requiredTools or {}) do
            for _, def in ipairs(defs) do
                if def.item then relevantItems[def.item] = true end
            end
        end
    end
    return relevantItems[itemID] == true
end

local function buildTiers(byPrice)
    local prices = {}
    for p, q in pairs(byPrice) do
        if p > 0 and q > 0 then prices[#prices + 1] = p end
    end
    if #prices == 0 then return nil end
    table.sort(prices)
    local tiers = {}
    for i = 1, #prices do
        local p = prices[i]
        tiers[#tiers + 1] = p
        tiers[#tiers + 1] = byPrice[p]
    end
    return tiers
end

local function realmDepth()
    ns.db.ahDepth = ns.db.ahDepth or {}
    local key = ns.RealmKey()
    local r = ns.db.ahDepth[key]
    if type(r) ~= "table" then
        r = { items = {} }
        ns.db.ahDepth[key] = r
    elseif type(r.items) ~= "table" then
        r.items = {}
    end
    return r
end

local function makeDepthEntry(itemID, now, tiers)
    local aucP, _, aucQ
    if ns.Prices and ns.Prices.AuctionatorSnapshot then
        aucP, _, aucQ = ns.Prices.AuctionatorSnapshot(itemID)
    end
    return {
        t = now,
        tiers = tiers,
        aucP = aucP or false,
        aucQ = aucQ or false,
    }
end

-- Process Auctionator's full-scan results (ModernAH replicateInfo or LegacyAH auctionInfo).
function Scan.FullScan(scanData)
    if type(scanData) ~= "table" or #scanData == 0 or not ns.db then return end
    local byItem = {}
    for i = 1, #scanData do
        local entry = scanData[i]
        local info = entry and (entry.replicateInfo or entry.auctionInfo)
        if info then
            local count, buyout, itemID = info[3], info[10], info[17]
            if isRelevantItem(itemID) and count and count > 0 and buyout and buyout > 0 then
                local unitPrice = math.ceil(buyout / count)
                local byPrice = byItem[itemID]
                if not byPrice then
                    byPrice = {}
                    byItem[itemID] = byPrice
                end
                byPrice[unitPrice] = (byPrice[unitPrice] or 0) + count
            end
        end
    end
    local now = time and time() or 0
    local items = {}
    for itemID, byPrice in pairs(byItem) do
        local tiers = buildTiers(byPrice)
        if tiers then items[itemID] = makeDepthEntry(itemID, now, tiers) end
    end
    local r = realmDepth()
    r.items = items
    r.updatedAt = now
end

-- Invalidate captured order-book tiers only for items seen in an Auctionator browse scan.
function Scan.BrowseScan(rawScan)
    if type(rawScan) ~= "table" or #rawScan == 0 or not ns.db then return end
    local all = ns.db.ahDepth
    local realm = type(all) == "table" and all[ns.RealmKey()]
    local items = realm and realm.items
    if type(items) ~= "table" then return end
    for i = 1, #rawScan do
        local entry = rawScan[i]
        local itemKey = entry and entry.itemKey
        local itemID = (type(itemKey) == "table" and itemKey.itemID) or (entry and entry.itemID)
        if itemID and items[itemID] then
            items[itemID] = nil
        end
    end
end

function Scan.CommoditySearch(itemID)
    if not (C_AuctionHouse and C_AuctionHouse.GetNumCommoditySearchResults and C_AuctionHouse.GetCommoditySearchResultInfo) then return end
    if not ns.db or not isRelevantItem(itemID) then return end
    local n = C_AuctionHouse.GetNumCommoditySearchResults(itemID) or 0
    if n <= 0 then return end
    local byPrice = {}
    for i = 1, n do
        local info = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
        if info and info.unitPrice and info.unitPrice > 0 and info.quantity and info.quantity > 0 then
            byPrice[info.unitPrice] = (byPrice[info.unitPrice] or 0) + info.quantity
        end
    end
    local tiers = buildTiers(byPrice)
    if not tiers then return end
    local now = time and time() or 0
    local r = realmDepth()
    r.items[itemID] = makeDepthEntry(itemID, now, tiers)
    r.updatedAt = now
end

function Scan.ItemSearch(itemKey)
    if not (C_AuctionHouse and C_AuctionHouse.GetNumItemSearchResults and C_AuctionHouse.GetItemSearchResultInfo) then return end
    local itemID = type(itemKey) == "table" and itemKey.itemID or nil
    if not ns.db or not isRelevantItem(itemID) then return end
    local n = C_AuctionHouse.GetNumItemSearchResults(itemKey) or 0
    if n <= 0 then return end
    local byPrice = {}
    for i = 1, n do
        local info = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
        local buyout = info and info.buyoutAmount
        local qty = info and info.quantity or 1
        if buyout and buyout > 0 and qty > 0 then
            local unitPrice = math.ceil(buyout / qty)
            byPrice[unitPrice] = (byPrice[unitPrice] or 0) + qty
        end
    end
    local tiers = buildTiers(byPrice)
    if not tiers then return end
    local now = time and time() or 0
    local r = realmDepth()
    r.items[itemID] = makeDepthEntry(itemID, now, tiers)
    r.updatedAt = now
end

ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", Scan.CommoditySearch)
ns.On("ITEM_SEARCH_RESULTS_UPDATED", Scan.ItemSearch)

if Auctionator and Auctionator.EventBus and Auctionator.FullScan
    and Auctionator.FullScan.Events and Auctionator.FullScan.Events.ScanComplete then
    local fullScanListener = {
        ReceiveEvent = function(_, eventName, scanData)
            if eventName == Auctionator.FullScan.Events.ScanComplete then
                Scan.FullScan(scanData)
            end
        end,
    }
    Auctionator.EventBus:Register(fullScanListener, { Auctionator.FullScan.Events.ScanComplete })
end

if Auctionator and Auctionator.EventBus and Auctionator.IncrementalScan
    and Auctionator.IncrementalScan.Events and Auctionator.IncrementalScan.Events.ScanComplete then
    local browseScanListener = {
        ReceiveEvent = function(_, eventName, rawScan)
            if eventName == Auctionator.IncrementalScan.Events.ScanComplete then
                Scan.BrowseScan(rawScan)
            end
        end,
    }
    Auctionator.EventBus:Register(browseScanListener, { Auctionator.IncrementalScan.Events.ScanComplete })
end
