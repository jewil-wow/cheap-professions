-- Planner.lua: cheapest expected path from a skill level to the target.
--
-- Expected crafts for one skill point with recipe r at skill s = 1 / chance(r, s), where
-- chance is 1 below yellow, (grey - s) / (grey - yellow) between yellow and grey, 0 at grey.
--
-- Pass 1 (which recipes to acquire): using bags and tiered AH supply, start from the free
-- recipes (known, automatic, trainer) and repeatedly add the purchasable recipe (pattern
-- from AH/vendor, or a trainer fee — including grey intermediate makers for prep crafts)
-- that saves the most over the whole path, while it saves more than it costs.
--
-- Pass 2 (allocation): walk skill points in order and pick the cheapest recipe given what
-- has been used so far.
--   * Everything crafted goes into stock. Later steps take reagents from stock first
--     (free, already paid for), then bags, then the cheaper of AH (up to the listed
--     quantity) and vendor. Only stock still unused at the end is sold.
--   * When choosing a recipe, output that later steps will need is valued at what it would
--     cost to get it later (buy or craft), not at its vendor price. So crafting needed
--     intermediates (leather, bolts...) while they still give skill-ups is nearly free and
--     gets scheduled as steps.
--   * If stock runs short, the intermediate is crafted right before the step that needs it
--     ("prep" crafts, no skill-ups counted).
--   * Future need depends on the plan itself, so allocation runs a few times, each using the
--     previous run's usage, and the cheapest result is kept. Finally, paid recipes picked by
--     Pass 1 are verified against full Pass 2 economics and pruned if dropping them lowers
--     or ties net cost.
local _, ns = ...

local Planner = {}
ns.Planner = Planner

local INF = math.huge
local MAX_DEPTH = 8
local ITERATIONS = 3

function Planner.Chance(rec, skill)
    local y, gr = rec.k[2], rec.k[4]
    if skill >= gr then return 0 end
    if skill < y then return 1 end
    return (gr - skill) / (gr - y)
end

-- Trainer info shipped with the addon (Data/TrainerData.lua): skill to learn rec, or nil.
-- Names are matched ignoring case (the trainer shows "Double-stitched", the data "Double-Stitched").
function Planner.ShippedTrainer(prof, rec)
    local td = ns.Data.trainerData and ns.Data.trainerData[prof]
    if not td then return end
    if not td.lower then
        td.lower = {}
        for name, skill in pairs(td.recipes) do td.lower[name:lower()] = skill end
    end
    return td.lower[rec.n:lower()]
end

-- Specialization a trainer recipe needs ("Gnomish Engineer"...), or nil.
function Planner.ShippedSpec(prof, rec)
    local td = ns.Data.trainerData and ns.Data.trainerData[prof]
    if not (td and td.specs) then return end
    if not td.specsLower then
        td.specsLower = {}
        for name, spec in pairs(td.specs) do td.specsLower[name:lower()] = spec end
    end
    return td.specsLower[rec.n:lower()]
end

local function trainerComplete(prof)
    local td = ns.Data.trainerData and ns.Data.trainerData[prof]
    return td and td.complete
end

-- Skill needed to learn, and whether that number is exact.
-- Order: your own trainer scans, trainer data shipped with the addon, the recipe data, a guess.
function Planner.LearnLevel(prof, rec)
    local t = ns.db.trainer[prof] and ns.db.trainer[prof][ns.RecipeKey(rec)]
    if t and t.skill then return t.skill, true end
    local shipped = Planner.ShippedTrainer(prof, rec)
    if shipped then return shipped, true end
    if rec.k[1] then return rec.k[1], true end
    -- Trainer recipe with no trainer data yet: rough guess.
    return math.max(1, rec.k[2] - 20), false
end

-- What it takes to be able to craft rec: cost (nil = not obtainable / excluded) and how.
function Planner.Acquisition(prof, rec, known, planned)
    local key = ns.RecipeKey(rec)
    if known[key] then return 0, "known" end
    if planned and planned[key] then return 0, "planned" end
    if rec.src == "a" then return 0, "auto" end
    -- Needs a specialization: not assumed. It shows under Optional Recipes; tick it if you have it.
    if Planner.ShippedSpec(prof, rec) then return nil, "spec" end
    local scanned = ns.db.trainer[prof] and ns.db.trainer[prof][key]
    if scanned or Planner.ShippedTrainer(prof, rec) then
        -- taught by a trainer (some recipes that also have a pattern are, in Forever)
        return (scanned and scanned.cost) or 0, "trainer"
    end
    if rec.src == "t" then
        -- No pattern item. With a complete trainer list that doesn't include it, it comes
        -- from somewhere else (quest, specialization trainer...).
        if trainerComplete(prof) then return nil, "special" end
        return 0, "trainer"
    end
    local opts = ns.db.opts
    if rec.rep and not opts.includeRep then return nil, "rep" end
    if not opts.includeBooks then return nil, "books off" end
    local ah = ns.Prices.AH(rec.book)
    local v = ns.Prices.Vendor(rec.book)
    if v and (not ah or v <= ah) then return v, "vendor" end
    if ah then return ah, "AH" end
    return nil, "unpriced"
end

local function yieldOf(prof, rec)
    local y = ns.db.yields[prof] and ns.db.yields[prof][ns.RecipeKey(rec)]
    return y or rec.y or 1
end

local function addTo(t, k, v)
    t[k] = (t[k] or 0) + v
end

---------------------------------------------------------------------------
-- Plan context
---------------------------------------------------------------------------
local Ctx = {}
Ctx.__index = Ctx

local function resetUsage(st)
    st.usedBags, st.usedAH, st.usedVendor = 0, 0, 0
    st.stock, st.usedStock = 0, 0 -- crafted by earlier steps
end

function Ctx:Supply(item)
    local st = self.supply[item]
    if st then return st end
    local ah, age, qty, tiers = ns.Prices.AH(item)
    local vendor, seed = ns.Prices.Vendor(item)
    local cap = (ns.db and ns.db.opts and ns.db.opts.unknownQtyCap) or 1
    local ahQty = ah and (qty or cap) or 0
    st = {
        ah = ah, age = age, ahQty = ahQty, qtyKnown = qty ~= nil,
        tiers = tiers or (ah and { ah, ahQty } or nil),
        vendor = vendor, seed = seed,
        bags = ns.Prices.Bags(item),
    }
    resetUsage(st)
    self.supply[item] = st
    return st
end

function Ctx:SaleOf(item)
    local v = self.itemSale[item]
    if v == nil then
        local src, info
        v, src, info = ns.Prices.SaleValue(item)
        self.itemSale[item], self.itemSaleSrc[item] = v, src
        if info then
            info.src = src
            self.itemSaleInfo[item] = info
        end
    end
    return v, self.itemSaleSrc[item]
end

-- Walk st.tiers starting at cumulative offset `startUsed`, buying up to `want` units from
-- tiers strictly cheaper than `maxPrice` (when provided).
-- Returns cost, bought, minPrice, maxPrice, and (if collectTiers) `{ p1, q1, ... }`.
local function ahSliceCost(st, startUsed, want, maxPrice, collectTiers)
    local tiers = st.tiers
    if not tiers or want <= 1e-9 then return 0, 0 end
    local rem, cost, bought = want, 0, 0
    local minP, maxP, usedTiers
    local cum = 0
    for i = 1, #tiers, 2 do
        local p, q = tiers[i], tiers[i + 1]
        local tierStart = cum
        local tierEnd = cum + q
        cum = tierEnd
        if tierEnd > startUsed + 1e-9 then
            if maxPrice and p >= maxPrice then break end
            local avail = tierEnd - math.max(startUsed, tierStart)
            local take = math.min(rem, avail)
            cost = cost + take * p
            bought = bought + take
            rem = rem - take
            if not minP then minP = p end
            maxP = p
            if collectTiers then
                usedTiers = usedTiers or {}
                usedTiers[#usedTiers + 1] = p
                usedTiers[#usedTiers + 1] = take
            end
            if rem <= 1e-9 then break end
        end
    end
    return cost, bought, minP, maxP, usedTiers
end

-- Cheapest single remaining buy tranche (AH tier or vendor) starting at `startUsed`.
-- Returns unitPrice, availableQty, isVendor.
local function nextBuyTranche(st, startUsed)
    local tiers = st.tiers
    local vendor = st.vendor
    if tiers then
        local cum = 0
        for i = 1, #tiers, 2 do
            local p, q = tiers[i], tiers[i + 1]
            local tierStart = cum
            local tierEnd = cum + q
            cum = tierEnd
            if tierEnd > startUsed + 1e-9 then
                if vendor and vendor <= p then
                    return vendor, INF, true
                end
                return p, tierEnd - math.max(startUsed, tierStart), false
            end
        end
    end
    if vendor then return vendor, INF, true end
    return INF, 0, false
end

-- Average unit buy price for `qty` units starting from current `st.usedAH`.
function Ctx:BuyUnit(item, qty)
    qty = qty or 1
    if qty <= 1e-9 then return 0 end
    local st = self:Supply(item)
    if st.vendor then
        local ahCost, a = ahSliceCost(st, st.usedAH, qty, st.vendor)
        return (ahCost + (qty - a) * st.vendor) / qty
    end
    local ahCost, a = ahSliceCost(st, st.usedAH, qty, nil)
    if qty - a > 1e-9 then return INF end
    return ahCost / qty
end

-- Whether at least one allowed recipe can make `item` at skill s.
function Ctx:HasMaker(item, s)
    local list = self.makers[item]
    if not list then return false end
    for _, rec in ipairs(list) do
        if self.allowed[rec] and self.learn[rec] <= s then return true end
    end
    return false
end

-- Replacement unit cost of `qty` units of `item` at skill s (starting from current AH cursor):
-- buy, or craft via the cheapest allowed maker if cheaper.
function Ctx:UnitCost(item, s, depth, qty)
    qty = qty or 1
    local best = self:BuyUnit(item, qty)
    if depth >= MAX_DEPTH or self.visiting[item] then return best end
    local list = self.makers[item]
    if not list then return best end
    self.visiting[item] = true
    for _, maker in ipairs(list) do
        if self.allowed[maker] and self.learn[maker] <= s then
            local y = yieldOf(self.prof, maker)
            local crafts = qty / y
            local c = 0
            local rg = maker.rg
            for j = 1, #rg, 2 do
                local u = self:UnitCost(rg[j], s, depth + 1, rg[j + 1] * crafts)
                if u == INF then c = INF break end
                c = c + u * rg[j + 1]
            end
            if c < INF then
                c = c / y
                if c < best then best = c end
            end
        end
    end
    self.visiting[item] = nil
    return best
end

-- Free units available now: earlier crafts first, then bags.
local function freeSplit(st, n)
    local fromStock = math.min(n, math.max(0, st.stock - st.usedStock))
    local fromBags = math.min(n - fromStock, math.max(0, st.bags - st.usedBags))
    return fromStock, fromBags
end

-- Buy n units: walk AH tiers strictly cheaper than vendor, then vendor for remainder.
-- Returns totalCost, ahQty, vendorQty, ahMinPrice, ahMaxPrice (or INF if supply is insufficient).
local function buySplit(st, n)
    if n <= 1e-9 then return 0, 0, 0 end
    if st.vendor then
        local ahCost, a, minP, maxP = ahSliceCost(st, st.usedAH, n, st.vendor)
        local v = n - a
        return ahCost + v * st.vendor, a, v, minP, maxP
    end
    local ahCost, a, minP, maxP = ahSliceCost(st, st.usedAH, n, nil)
    if n - a > 1e-9 then return INF end
    return ahCost, a, 0, minP, maxP
end

-- Savepoint / undo stack for tentative supply usage during dry runs and atomic commits.
function Ctx:SaveUsage(st)
    local u, n = self.undo, self.undoTop
    u[n + 1] = st
    u[n + 2] = st.usedStock
    u[n + 3] = st.usedBags
    u[n + 4] = st.usedAH
    u[n + 5] = st.usedVendor
    self.undoTop = n + 5
end

function Ctx:RevertUsage(mark)
    local u = self.undo
    for i = self.undoTop, mark + 1, -5 do
        local st = u[i - 4]
        st.usedStock = u[i - 3]
        st.usedBags = u[i - 2]
        st.usedAH = u[i - 1]
        st.usedVendor = u[i]
        u[i - 4] = nil
    end
    self.undoTop = mark
end

function Ctx:CommitUsage(mark)
    local u = self.undo
    for i = self.undoTop, mark + 1, -5 do
        u[i - 4] = nil
    end
    self.undoTop = mark
end

-- Cheapest current marginal craft tranche (unitPrice, availQty, maker) across all allowed makers.
function Ctx:BestCraftTranche(item, s, depth, blocked)
    local list = self.makers[item]
    if not list or self.visiting[item] then return INF, 0, nil end
    self.visiting[item] = true
    local bestP, bestAvail, bestMaker = INF, 0, nil
    for _, rec in ipairs(list) do
        if self.allowed[rec] and self.learn[rec] <= s and not (blocked and blocked[rec]) then
            local p, avail = self:NextCraftTranche(rec, s, depth)
            if p < bestP or (p == bestP and p < INF and bestMaker and self.learn[rec] < self.learn[bestMaker]) then
                bestP, bestAvail, bestMaker = p, avail, rec
            end
        end
    end
    self.visiting[item] = nil
    return bestP, bestAvail, bestMaker
end

-- Cheapest current marginal tranche (unitPrice, availableQty) for obtaining `item`.
function Ctx:NextReagentTranche(item, s, depth)
    local st = self:Supply(item)
    local stockLeft = st.stock - st.usedStock
    if stockLeft > 1e-9 then
        if self.demand then
            local surplus = math.max(0, stockLeft - self:FutureNeed(item, s))
            if surplus > 1e-9 then return 0, surplus end
            local repl = self:UnitCost(item, s, depth, stockLeft)
            return repl < INF and repl or 0, stockLeft
        end
        return 0, stockLeft
    end
    local bagsLeft = st.bags - st.usedBags
    if bagsLeft > 1e-9 then return 0, bagsLeft end
    local buyP, buyAvail = nextBuyTranche(st, st.usedAH)
    if depth < MAX_DEPTH and not self.visiting[item] then
        local craftP, craftAvail = self:BestCraftTranche(item, s, depth)
        if craftP < buyP then return craftP, craftAvail end
    end
    return buyP, buyAvail
end

-- Cheapest current marginal tranche (unitCostPerOutput, maxOutputUnits) for crafting `maker`.
function Ctx:NextCraftTranche(maker, s, depth)
    local y = yieldOf(self.prof, maker)
    local unitCost, maxUnits = 0, INF
    local rg = maker.rg
    for j = 1, #rg, 2 do
        local perUnit = rg[j + 1] / y
        local p, avail = self:NextReagentTranche(rg[j], s, depth + 1)
        if p == INF or avail <= 1e-9 then return INF, 0 end
        unitCost = unitCost + p * perUnit
        local u = avail / perUnit
        if u < maxUnits then maxUnits = u end
    end
    return unitCost, maxUnits
end

-- Supply-aware cost of `qty` units of item at skill s, supporting tiered AH prices,
-- hybrid AH + vendor splits, and hybrid AH/vendor + prep-craft splits.
-- When commit is false, tentatively updates st.used* (logged to self.undo) so sibling
-- reagents in the same craft see reduced supply; callers revert self.undo after evaluating.
function Ctx:ReagentCost(item, qty, s, depth, commit)
    local st = self:Supply(item)
    local fromStock, fromBags = freeSplit(st, qty)
    local rest = qty - fromStock - fromBags
    local stockBefore = st.usedStock

    local canCraft = rest > 1e-9 and depth < MAX_DEPTH and not self.visiting[item] and self:HasMaker(item, s)

    -- Fast path: no prep-crafting possible (only stock/bags + tiered AH/vendor buy).
    if not canCraft then
        local buyCost, a, v, ahMinP, ahMaxP = 0, 0, 0, nil, nil
        if rest > 1e-9 then
            buyCost, a, v, ahMinP, ahMaxP = buySplit(st, rest)
            if buyCost == INF then return INF end
        end
        if fromStock > 0 or fromBags > 0 or a > 0 or v > 0 then
            self:SaveUsage(st)
            st.usedStock = st.usedStock + fromStock
            st.usedBags = st.usedBags + fromBags
            st.usedAH = st.usedAH + a
            st.usedVendor = st.usedVendor + v
        end
        if not commit then
            local cost = buyCost
            if fromStock > 1e-9 and self.demand then
                local surplus = math.max(0, (st.stock - stockBefore) - self:FutureNeed(item, s))
                local needed = math.max(0, fromStock - surplus)
                if needed > 0 then
                    local repl = self:UnitCost(item, s, depth, needed)
                    if repl < INF then cost = cost + needed * repl end
                end
            end
            return cost
        end
        if self.makers[item] then
            local consumed = self.stepConsumed or self.consumed
            if consumed then
                consumed[item] = consumed[item] or {}
                addTo(consumed[item], s, qty)
            end
        end
        if depth == 0 and self.sink then
            local r = self.sink[item] or { qty = 0, cost = 0, stock = 0, bags = 0, ah = 0, vendor = 0, craft = 0,
                ahPrice = st.ah, vendorPrice = st.vendor, seed = st.seed }
            self.sink[item] = r
            r.qty, r.cost = r.qty + qty, r.cost + buyCost
            r.stock, r.bags = r.stock + fromStock, r.bags + fromBags
            r.ah, r.vendor = r.ah + a, r.vendor + v
            if a > 1e-9 and ahMinP then
                r.ahPriceMin = r.ahPriceMin and math.min(r.ahPriceMin, ahMinP) or ahMinP
                r.ahPriceMax = r.ahPriceMax and math.max(r.ahPriceMax, ahMaxP) or ahMaxP
            end
        end
        return buyCost
    end

    -- Hybrid path: walk cheapest marginal buy and prep-craft tranches until `rest` is covered.
    local outerMark = self.undoTop
    if fromStock > 0 or fromBags > 0 then
        self:SaveUsage(st)
        st.usedStock = st.usedStock + fromStock
        st.usedBags = st.usedBags + fromBags
    end

    local rem = rest
    local boughtAH, boughtVendor, buySpent = 0, 0, 0
    local ahMinP, ahMaxP
    local craftedQty, craftEvalCost = 0, 0
    local craftTranches, blocked

    while rem > 1e-9 do
        local buyP, buyAvail, isVendor = nextBuyTranche(st, st.usedAH)
        local craftP, craftAvail, maker = self:BestCraftTranche(item, s, depth, blocked)
        if buyP == INF and craftP == INF then
            self:RevertUsage(outerMark)
            return INF
        end
        if buyP <= craftP then
            local take = math.min(rem, buyAvail)
            self:SaveUsage(st)
            if isVendor then
                st.usedVendor = st.usedVendor + take
                boughtVendor = boughtVendor + take
            else
                st.usedAH = st.usedAH + take
                boughtAH = boughtAH + take
                if not ahMinP or buyP < ahMinP then ahMinP = buyP end
                if not ahMaxP or buyP > ahMaxP then ahMaxP = buyP end
            end
            buySpent = buySpent + take * buyP
            rem = rem - take
        else
            local take = math.min(rem, craftAvail)
            local trancheMark = self.undoTop
            local y = yieldOf(self.prof, maker)
            local crafts = take / y
            local rg = maker.rg
            local c = 0
            self.visiting[item] = true
            for j = 1, #rg, 2 do
                c = c + self:ReagentCost(rg[j], rg[j + 1] * crafts, s, depth + 1, false)
                if c == INF then break end
            end
            self.visiting[item] = nil
            if c == INF then
                -- Shared base reagent exhaustion (Issue #4): revert this craft tranche and block this maker.
                self:RevertUsage(trancheMark)
                blocked = blocked or {}
                blocked[maker] = true
            else
                craftEvalCost = craftEvalCost + c
                craftedQty = craftedQty + take
                if commit then
                    craftTranches = craftTranches or {}
                    craftTranches[#craftTranches + 1] = maker
                    craftTranches[#craftTranches + 1] = take
                end
                rem = rem - take
            end
        end
    end

    if not commit then
        local cost = buySpent + craftEvalCost
        -- For choosing recipes, stock that later steps still need isn't free: using it now
        -- means replacing it later. Only surplus stock costs nothing.
        if fromStock > 1e-9 and self.demand then
            local surplus = math.max(0, (st.stock - stockBefore) - self:FutureNeed(item, s))
            local needed = math.max(0, fromStock - surplus)
            if needed > 0 then
                local repl = self:UnitCost(item, s, depth, needed)
                if repl < INF then cost = cost + needed * repl end
            end
        end
        return cost
    end

    self:RevertUsage(outerMark)

    if fromStock > 0 or fromBags > 0 or boughtAH > 0 or boughtVendor > 0 then
        self:SaveUsage(st)
        st.usedStock = st.usedStock + fromStock
        st.usedBags = st.usedBags + fromBags
        st.usedAH = st.usedAH + boughtAH
        st.usedVendor = st.usedVendor + boughtVendor
    end
    if self.makers[item] then
        -- remember when craftable items are consumed, to value earlier crafts of them
        local consumed = self.stepConsumed or self.consumed
        if consumed then
            consumed[item] = consumed[item] or {}
            addTo(consumed[item], s, qty)
        end
    end

    local craftActual = 0
    if craftTranches then
        local prepSpentStart = self.prepSpent
        local makerCrafts, makerOrder
        self.visiting[item] = true
        for t = 1, #craftTranches, 2 do
            local maker, mQty = craftTranches[t], craftTranches[t + 1]
            if mQty > 1e-9 then
                local y = yieldOf(self.prof, maker)
                local crafts = mQty / y
                local rg = maker.rg
                local spentBefore = self.prepSpent or 0
                local mActual = 0
                for j = 1, #rg, 2 do
                    local rc = self:ReagentCost(rg[j], rg[j + 1] * crafts, s, depth + 1, true)
                    if rc == INF then
                        self.visiting[item] = nil
                        self.prepSpent = prepSpentStart
                        self:RevertUsage(outerMark)
                        return INF
                    end
                    mActual = mActual + rc
                end
                craftActual = craftActual + mActual
                -- this craft's own materials cost (nested extra crafts are recorded separately)
                local own = mActual - ((self.prepSpent or 0) - spentBefore)
                self.prepSpent = (self.prepSpent or 0) + own
                if self.prepInfo then
                    local pi = self.prepInfo[item] or { qty = 0, crafts = 0, cost = 0, rec = maker }
                    pi.qty, pi.crafts, pi.cost = pi.qty + mQty, pi.crafts + crafts, pi.cost + own
                    self.prepInfo[item] = pi
                end
                if self.prep then addTo(self.prep, item, mQty) end
                if self.prepBatches then
                    if not makerCrafts then makerCrafts, makerOrder = {}, {} end
                    if not makerCrafts[maker] then
                        makerOrder[#makerOrder + 1] = maker
                        makerCrafts[maker] = 0
                    end
                    makerCrafts[maker] = makerCrafts[maker] + crafts
                end
            end
        end
        self.visiting[item] = nil
        if makerOrder then
            for _, maker in ipairs(makerOrder) do
                table.insert(self.prepBatches, { rec = maker, crafts = makerCrafts[maker], item = item })
            end
        end
    end

    local totalCost = buySpent + craftActual
    if depth == 0 and self.sink then
        local r = self.sink[item] or { qty = 0, cost = 0, stock = 0, bags = 0, ah = 0, vendor = 0, craft = 0,
            ahPrice = st.ah, vendorPrice = st.vendor, seed = st.seed }
        self.sink[item] = r
        r.qty, r.cost = r.qty + qty, r.cost + totalCost
        r.stock, r.bags = r.stock + fromStock, r.bags + fromBags
        r.ah, r.vendor, r.craft = r.ah + boughtAH, r.vendor + boughtVendor, r.craft + craftedQty
        if boughtAH > 1e-9 and ahMinP then
            r.ahPriceMin = r.ahPriceMin and math.min(r.ahPriceMin, ahMinP) or ahMinP
            r.ahPriceMax = r.ahPriceMax and math.max(r.ahPriceMax, ahMaxP) or ahMaxP
        end
    end
    return totalCost
end

-- Units of item that steps after skill s will consume (from the previous iteration).
function Ctx:FutureNeed(item, s)
    local d = self.demand and self.demand[item]
    return d and d[s + 1] or 0
end

-- Expected cost of one skill point with rec at skill s.
-- Returns the selection cost (output needed later valued at replacement cost, the rest at
-- sale value), then crafts, materials cost and units made.
function Ctx:PointCost(rec, s, commit)
    local ch = Planner.Chance(rec, s)
    if ch <= 0 then return INF end
    local crafts = 1 / ch
    local mark = self.undoTop
    local c = 0
    local rg = rec.rg
    for j = 1, #rg, 2 do
        c = c + self:ReagentCost(rg[j], rg[j + 1] * crafts, s, 0, commit)
        if c == INF then
            self:RevertUsage(mark)
            return INF
        end
    end
    local made, credit = 0, 0
    if rec.i then
        made = crafts * yieldOf(self.prof, rec)
        local st = self:Supply(rec.i)
        local saleU = self:SaleOf(rec.i)
        local keep = 0
        if self.demand then
            local inStock = st.stock - st.usedStock
            keep = math.max(0, math.min(made, self:FutureNeed(rec.i, s) - inStock))
        end
        local repl = saleU
        if keep > 0 then
            repl = self:UnitCost(rec.i, s, 0, keep)
            if repl == INF or repl < saleU then repl = saleU end
        end
        credit = keep * repl + (made - keep) * saleU
        if commit then st.stock = st.stock + made end
    end
    if commit then self:CommitUsage(mark) else self:RevertUsage(mark) end
    return c - credit, crafts, c, made
end

-- Materials cost of a single craft of rec at skill s (a required tool). Nothing made goes to stock.
function Ctx:OneCraft(rec, s, commit)
    local mark = self.undoTop
    local c = 0
    local rg = rec.rg
    for j = 1, #rg, 2 do
        c = c + self:ReagentCost(rg[j], rg[j + 1], s, 0, commit)
        if c == INF then
            self:RevertUsage(mark)
            return INF
        end
    end
    if commit then self:CommitUsage(mark) else self:RevertUsage(mark) end
    return c
end

-- Required tools (Data/RequiredTools.lua) that fall inside this plan, sorted by when they're due.
local function requiredTools(ctx, prof, startSkill, target, recipes)
    local defs = ns.Data.requiredTools and ns.Data.requiredTools[prof]
    local out = {}
    for _, def in ipairs(defs or {}) do
        if def.at < target and (not def.minTarget or target >= def.minTarget) then
            local rec
            for _, r in ipairs(recipes) do
                if r.i == def.item then rec = r break end
            end
            if rec then
                local at = math.max(def.at, ctx.learn[rec])
                out[#out + 1] = {
                    def = def, rec = rec, item = def.item, boe = def.boe,
                    at = at, maxAt = def.maxAt, by = math.max(def.by or at, at),
                    have = ns.Prices.Owned(def.item) > 0,
                }
            end
        end
    end
    table.sort(out, function(a, b) return a.at < b.at end)
    return out
end

---------------------------------------------------------------------------
-- Build
---------------------------------------------------------------------------
-- planned: optional set of recipe keys the player intends to obtain (treated as free).
function Planner.Build(prof, startSkill, target, planned)
    local recipes = ns.Data.recipes[prof]
    if not recipes then return nil, "unknown profession " .. tostring(prof) end
    target = math.min(target or ns.MAX_SKILL, ns.MAX_SKILL)
    startSkill = math.max(1, startSkill or 1)

    local known = ns.cdb.known[prof] or {}
    local ctx = setmetatable({
        prof = prof, supply = {}, makers = {}, allowed = {}, learn = {}, learnExact = {},
        sale = {}, saleSrc = {}, itemSale = {}, itemSaleSrc = {}, itemSaleInfo = {}, acq = {}, acqHow = {},
        undo = {}, undoTop = 0, visiting = {},
    }, Ctx)

    local candidates = {}
    for _, rec in ipairs(recipes) do
        local learn, exact = Planner.LearnLevel(prof, rec)
        ctx.learn[rec], ctx.learnExact[rec] = learn, exact
        ctx.sale[rec], ctx.saleSrc[rec] = 0, "none"
        if rec.i then ctx.sale[rec], ctx.saleSrc[rec] = ctx:SaleOf(rec.i) end
        local cost, how = Planner.Acquisition(prof, rec, known, planned)
        -- Recipes with a cooldown (Mooncloth, transmutes...) can't be repeated for levelling.
        if rec.cd then cost, how = nil, "cooldown" end
        ctx.acq[rec], ctx.acqHow[rec] = cost, how
        if rec.i then
            ctx.makers[rec.i] = ctx.makers[rec.i] or {}
            table.insert(ctx.makers[rec.i], rec)
        end
        -- only recipes that can give a skill-up somewhere in the range
        if rec.k[4] > startSkill and learn < target then
            table.insert(candidates, rec)
        end
        if cost == 0 then ctx.allowed[rec] = true end
    end

    -- Required tools: their recipe is needed whatever the options say (e.g. "buy recipes" off),
    -- so price a pattern directly when the usual rules excluded it.
    local tools = requiredTools(ctx, prof, startSkill, target, recipes)
    for _, t in ipairs(tools) do
        local rec = t.rec
        if not t.have then
            if ctx.acq[rec] == nil and rec.book and ctx.acqHow[rec] ~= "cooldown" then
                local ah = ns.Prices.AH(rec.book)
                local v = ns.Prices.Vendor(rec.book)
                if v and (not ah or v <= ah) then ctx.acq[rec], ctx.acqHow[rec] = v, "vendor"
                elseif ah then ctx.acq[rec], ctx.acqHow[rec] = ah, "AH"
                else ctx.acqHow[rec] = "unpriced" end
            end
            -- A tool you have to craft means getting its recipe anyway, so levelling may use it too
            -- (only when the recipe is actually priced/obtainable).
            if not t.boe and ctx.acq[rec] then ctx.allowed[rec] = true end
        end
    end

    -- With avoidGreen, a green craft (skill at or above its green threshold) is judged as if
    -- its output were worth nothing. So it is only used when it beats every orange/yellow
    -- option on materials alone, never because its output sells well.
    local avoidGreen = ns.db.opts.avoidGreen
    local function isGreen(rec, s)
        return s >= rec.k[3]
    end

    -- Pass 1: free recipes give the baseline; add paid recipes while they save more than they cost.
    -- Evaluates bags (when useBags is enabled) and AH price tiers sequentially so thin "bait"
    -- auctions cannot fool Pass 1 and free bagged reagents can justify cheap patterns. Also
    -- considers paid/grey intermediate makers that lower prep-craft costs.
    local function evalPass1(rec, s, keepUsage)
        local ch = Planner.Chance(rec, s)
        if ch <= 0 then return INF end
        local crafts = 1 / ch
        local mark = ctx.undoTop
        local mats = 0
        local rg = rec.rg
        for j = 1, #rg, 2 do
            mats = mats + ctx:ReagentCost(rg[j], rg[j + 1] * crafts, s, 0, false)
            if mats == INF then
                ctx:RevertUsage(mark)
                return INF
            end
        end
        local credit = (avoidGreen and isGreen(rec, s)) and 0 or (ctx.sale[rec] * crafts * yieldOf(prof, rec))
        if not keepUsage then ctx:RevertUsage(mark) end
        return mats - credit
    end

    -- Track which items are consumed as reagents and reverse maker edges for prep-craft screening.
    local usedAsReagent, usedByMaker = {}, {}
    for _, rec in ipairs(recipes) do
        local rg = rec.rg
        for j = 1, #rg, 2 do
            local item = rg[j]
            usedAsReagent[item] = true
            if rec.i then
                local list = usedByMaker[item]
                if not list then list = {}; usedByMaker[item] = list end
                list[#list + 1] = rec
            end
        end
    end

    local allowedList, paid, unpriced = {}, {}, {}
    local isCandidate = {}
    for _, rec in ipairs(candidates) do
        isCandidate[rec] = true
        if ctx.allowed[rec] then
            allowedList[#allowedList + 1] = rec
        elseif ctx.acq[rec] then
            paid[#paid + 1] = rec
        elseif ctx.acqHow[rec] == "unpriced" or ctx.acqHow[rec] == "special" or ctx.acqHow[rec] == "spec" then
            unpriced[#unpriced + 1] = rec
        end
    end
    -- Include grey intermediate makers so Pass 1 can buy (or flag in missed) patterns/trainer
    -- recipes that make prep crafts cheaper even when they give no direct skill-ups.
    for _, rec in ipairs(recipes) do
        if not isCandidate[rec] and not ctx.allowed[rec]
            and rec.i and usedAsReagent[rec.i] and ctx.learn[rec] < target then
            if ctx.acq[rec] then
                paid[#paid + 1] = rec
            elseif ctx.acqHow[rec] == "unpriced" or ctx.acqHow[rec] == "special" or ctx.acqHow[rec] == "spec" then
                unpriced[#unpriced + 1] = rec
            end
        end
    end

    local function buildBest(collectLimited)
        local baseMark = ctx.undoTop
        local b, total, gaps = {}, 0, 0
        for s = startSkill, target - 1 do
            local pick, pickCost
            for _, rec in ipairs(allowedList) do
                if ctx.learn[rec] <= s and rec.k[4] > s then
                    local c = evalPass1(rec, s, false)
                    if c < INF and (not pickCost or c < pickCost) then pick, pickCost = rec, c end
                end
            end
            if pick then
                b[s] = pickCost
                total = total + pickCost
                evalPass1(pick, s, true)
            else
                b[s] = INF
                gaps = gaps + 1
            end
        end
        local limited
        if collectLimited then
            limited = {}
            for item, st in pairs(ctx.supply) do
                if st.usedBags > 1e-9
                    or (st.usedAH > 1e-9 and ((st.tiers and #st.tiers > 2) or st.ahQty < INF)) then
                    limited[item] = true
                end
            end
        end
        ctx:RevertUsage(baseMark)
        return b, total, gaps, limited
    end

    -- Whether any currently-allowed leveling recipe transitively depends on `item`.
    local function hasDependentAllowed(item)
        local affected = { [item] = true }
        local queue = { item }
        local head = 1
        while head <= #queue do
            local u = queue[head]
            head = head + 1
            local makers = usedByMaker[u]
            if makers then
                for _, m in ipairs(makers) do
                    if ctx.allowed[m] and m.i and not affected[m.i] then
                        affected[m.i] = true
                        queue[#queue + 1] = m.i
                    end
                end
            end
        end
        for _, r in ipairs(allowedList) do
            local rg = r.rg
            for j = 1, #rg, 2 do
                if affected[rg[j]] then return true end
            end
        end
        return false
    end

    local best, baseCost, baseGaps = buildBest()

    -- Value of covering a skill point that nothing else covers.
    -- 2 * BIG ensures (gapDiff * 2 * BIG - cost) stays >= 1e9 for UI.lua's "fills a gap" threshold
    -- while still preferring cheaper gap-filling recipes.
    local BIG = 1e9
    local function fullGainOf(rec)
        local wasAllowed = ctx.allowed[rec]
        ctx.allowed[rec] = true
        if isCandidate[rec] then allowedList[#allowedList + 1] = rec end
        local newBest, newCost, newGaps = buildBest()
        if isCandidate[rec] then allowedList[#allowedList] = nil end
        ctx.allowed[rec] = wasAllowed
        local gain = (baseGaps - newGaps) * (2 * BIG) + (baseCost - newCost)
        return gain, newBest, newCost, newGaps
    end

    -- Fast screener for how much `rec` could save over `best`. For intermediate makers with
    -- active dependents, evaluates the full Pass 1 path directly so prep savings and shared
    -- supply are exact. Returns gain, isExact, [newBest, newCost, newGaps].
    local function savingsOf(rec)
        if rec.i and usedAsReagent[rec.i] then
            if hasDependentAllowed(rec.i) then
                local g, nb, nc, ng = fullGainOf(rec)
                return g, true, nb, nc, ng
            end
            if not isCandidate[rec] then return 0, true end
        end
        local from = math.max(startSkill, ctx.learn[rec])
        local to = math.min(target - 1, rec.k[4] - 1)
        if from > to then return 0, false end
        local candMark = ctx.undoTop
        local total = 0
        for s = from, to do
            local stepMark = ctx.undoTop
            local c = evalPass1(rec, s, true)
            if c < best[s] then
                if best[s] == INF then total = total + (2 * BIG - c)
                else total = total + (best[s] - c) end
            else
                ctx:RevertUsage(stepMark)
            end
        end
        ctx:RevertUsage(candMark)
        return total, false
    end

    local pass1Picked = {}
    local rejected = {}
    while true do
        local screened = {}
        for _, rec in ipairs(paid) do
            if not ctx.allowed[rec] and not rejected[rec] then
                local sav, exact, nb, nc, ng = savingsOf(rec)
                local estGain = sav - ctx.acq[rec]
                if estGain > 1e-6 then
                    screened[#screened + 1] = {
                        rec = rec, estGain = estGain, exact = exact,
                        newBest = nb, newCost = nc, newGaps = ng,
                    }
                end
            end
        end
        if #screened == 0 then break end
        table.sort(screened, function(a, b) return a.estGain > b.estGain end)

        -- Verify top screened candidates against the full Pass 1 path so bag/tier stealing
        -- cannot cause Pass 1 to buy a recipe that hurts later steps.
        local bestPick, bestActualGain, bestNewBest, bestNewCost, bestNewGaps
        for _, entry in ipairs(screened) do
            if bestActualGain and entry.estGain <= bestActualGain + 1e-6 then break end
            local actualGain, nb, nc, ng
            if entry.exact then
                actualGain, nb, nc, ng = entry.estGain, entry.newBest, entry.newCost, entry.newGaps
            else
                local g
                g, nb, nc, ng = fullGainOf(entry.rec)
                actualGain = g - ctx.acq[entry.rec]
            end
            if actualGain > 1e-6 then
                if not bestActualGain or actualGain > bestActualGain then
                    bestPick, bestActualGain = entry.rec, actualGain
                    bestNewBest, bestNewCost, bestNewGaps = nb, nc, ng
                end
            else
                rejected[entry.rec] = true
            end
        end
        if not bestPick then break end
        ctx.allowed[bestPick] = true
        pass1Picked[bestPick] = true
        if isCandidate[bestPick] then allowedList[#allowedList + 1] = bestPick end
        best, baseCost, baseGaps = bestNewBest, bestNewCost, bestNewGaps
        rejected = {}
    end

    -- Tools with a craft window (e.g. orange range) are placed at the costliest skill point
    -- in that window, so the guaranteed skill-up replaces the most expensive normal point.
    for _, t in ipairs(tools) do
        if t.maxAt and not t.have then
            local lo = math.max(t.at, startSkill)
            local hi = math.min(t.maxAt, target - 1)
            if lo <= hi then
                local pickS, pickCost = lo, best[lo]
                for s = lo + 1, hi do
                    if best[s] > pickCost then pickS, pickCost = s, best[s] end
                end
                t.at = pickS
                t.by = math.max(t.by, t.at)
            end
        end
    end
    table.sort(tools, function(a, b) return a.at < b.at end)

    -- Unpriced patterns that would have helped, if you can find them.
    local _, _, _, baseLimited = buildBest(true)
    local hasBaseLimited = next(baseLimited) ~= nil
    local function itemTouchesLimited(item, seen)
        if baseLimited[item] then return true end
        if seen[item] then return false end
        seen[item] = true
        local makers = ctx.makers[item]
        if makers then
            for _, m in ipairs(makers) do
                if ctx.allowed[m] then
                    local rg = m.rg
                    for j = 1, #rg, 2 do
                        if itemTouchesLimited(rg[j], seen) then return true end
                    end
                end
            end
        end
        return false
    end
    local function recTouchesLimited(rec)
        if not hasBaseLimited then return false end
        local seen = {}
        local rg = rec.rg
        for j = 1, #rg, 2 do
            if itemTouchesLimited(rg[j], seen) then return true end
        end
        return false
    end

    local missed = {}
    for _, rec in ipairs(unpriced) do
        local gain, exact = savingsOf(rec)
        if gain > 1e-6 then
            if not exact and recTouchesLimited(rec) then
                gain = fullGainOf(rec)
            end
            if gain > 1e-6 then
                table.insert(missed, { rec = rec, gain = gain })
            end
        end
    end
    table.sort(missed, function(a, b) return a.gain > b.gain end)

    -- Pass 2: allocate skill points.
    local usable = {}
    for _, rec in ipairs(candidates) do
        if ctx.allowed[rec] then table.insert(usable, rec) end
    end

    local thinRatio = ns.db.opts.thinRatio

    local function allocate(demand)
        for _, st in pairs(ctx.supply) do resetUsage(st) end
        ctx.undoTop = 0
        ctx.demand, ctx.consumed = demand, {}
        ctx.prepTotal, ctx.prepRec, ctx.prepSpent = {}, {}, 0

        local steps, gaps, used, madeTotal = {}, {}, {}, {}
        local toolsOut = {}
        local cur
        -- Skill is tracked as an expected (fractional) value: each step gives one point, and
        -- crafts made just before it ("prep") add their own expected skill-ups.
        local skill = startSkill

        -- Cheapest usable recipe for a skill point at s (selection cost).
        local function bestAt(s)
            local pick, pickCost
            for _, rec in ipairs(usable) do
                if ctx.allowed[rec] and ctx.learn[rec] <= s and rec.k[4] > s then
                    local c, _, mats = ctx:PointCost(rec, s, false)
                    if c < INF and avoidGreen and isGreen(rec, s) then c = mats end
                    if c < INF and (not pickCost or c < pickCost) then pick, pickCost = rec, c end
                end
            end
            return pick, pickCost
        end

        -- Commits one step: `run` spends the materials and returns crafts, materials cost and
        -- units made. A normal step gives one skill point; a tool craft gives its chance.
        local function record(pick, s, run, tool)
            local green = isGreen(pick, s)
            ctx.sink, ctx.prep, ctx.prepBatches, ctx.prepInfo = {}, {}, {}, {}
            ctx.stepConsumed, ctx.prepSpent = {}, 0
            local crafts, matsCost, made = run()
            local sink, prep, batches, prepInfo, stepConsumed =
                ctx.sink, ctx.prep, ctx.prepBatches, ctx.prepInfo, ctx.stepConsumed
            ctx.prepInfo, ctx.stepConsumed = nil, nil
            ctx.sink, ctx.prep, ctx.prepBatches = nil, nil, nil
            if not crafts or matsCost == INF then return false end

            for item, bySkill in pairs(stepConsumed) do
                local dst = ctx.consumed[item]
                if not dst then dst = {}; ctx.consumed[item] = dst end
                for sk, q in pairs(bySkill) do addTo(dst, sk, q) end
            end

            -- Prep crafts happen first, at the current skill, and may give skill-ups.
            local prepGain = {}
            local x = skill
            for _, b in ipairs(batches) do
                ctx.prepRec[b.rec] = true
                local g, left = 0, b.crafts
                while left > 1e-9 do
                    local w = math.min(1, left)
                    local ch = Planner.Chance(b.rec, math.floor(x + g))
                    if ch <= 0 then break end
                    g = g + w * ch
                    left = left - w
                end
                if g > 0 then
                    addTo(prepGain, b.item, g)
                    x = x + g
                end
            end
            local newSkill, newTo
            if tool then
                newSkill = math.min(target, x + Planner.Chance(pick, math.floor(x)))
                newTo = math.max(s, math.floor(newSkill))
            else
                newSkill = math.min(target, x + 1)
                newTo = math.max(s + 1, math.floor(newSkill))
            end
            used[pick] = true
            if pick.i and made > 0 then addTo(madeTotal, pick.i, made) end
            if tool or not (cur and cur.rec == pick and cur.to == s and not cur.tool) then
                cur = {
                    from = s, to = newTo, rec = pick, crafts = 0, reagents = 0, made = 0, tool = tool,
                    mats = {}, prep = {}, prepGain = {}, prepInfo = {}, chanceFrom = Planner.Chance(pick, s),
                }
                table.insert(steps, cur)
            else
                cur.to = newTo
            end
            for item, g in pairs(prepGain) do addTo(cur.prepGain, item, g) end
            skill = newSkill
            cur.chanceTo = Planner.Chance(pick, s)
            if green and not tool then cur.green = true end
            for item, r in pairs(sink) do
                local m = cur.mats[item]
                if not m then
                    cur.mats[item] = r
                else
                    for _, k in ipairs({ "qty", "cost", "stock", "bags", "ah", "vendor", "craft" }) do
                        m[k] = m[k] + r[k]
                    end
                    if r.ahPriceMin then
                        m.ahPriceMin = m.ahPriceMin and math.min(m.ahPriceMin, r.ahPriceMin) or r.ahPriceMin
                    end
                    if r.ahPriceMax then
                        m.ahPriceMax = m.ahPriceMax and math.max(m.ahPriceMax, r.ahPriceMax) or r.ahPriceMax
                    end
                end
            end
            for item, q in pairs(prep) do
                addTo(cur.prep, item, q)
                addTo(ctx.prepTotal, item, q)
            end
            for item, pi in pairs(prepInfo) do
                local c = cur.prepInfo[item] or { qty = 0, crafts = 0, cost = 0, rec = pi.rec }
                c.qty, c.crafts, c.cost = c.qty + pi.qty, c.crafts + pi.crafts, c.cost + pi.cost
                cur.prepInfo[item] = c
            end
            cur.crafts = cur.crafts + crafts
            cur.reagents = cur.reagents + matsCost
            cur.made = cur.made + made
            return true
        end

        -- A required tool: already owned, bought (if it can be and that's cheaper), or crafted.
        local function doTool(t, s)
            local out = { item = t.item, rec = t.rec, at = s, by = t.by, boe = t.boe,
                how = ctx.acqHow[t.rec], acqCost = ctx.acq[t.rec] }
            toolsOut[#toolsOut + 1] = out
            if t.have then
                out.action = "have"
                return
            end
            if t.boe then
                local st = ctx:Supply(t.item)
                local buyCost, a, v = buySplit(st, 1)
                local mats = ctx:OneCraft(t.rec, s, false)
                -- Crafting also gives a skill-up (worth what the point would cost otherwise),
                -- and may need the recipe first.
                local _, pointCost = bestAt(s)
                local craftNet = mats + (ctx.acq[t.rec] or 0)
                    - Planner.Chance(t.rec, s) * math.max(0, pointCost or 0)
                out.buyCost, out.craftNet = buyCost < INF and buyCost or nil, craftNet
                if buyCost < INF and (mats == INF or buyCost <= craftNet) then
                    st.usedAH, st.usedVendor = st.usedAH + a, st.usedVendor + v
                    out.action, out.cost = "buy", buyCost
                    return
                end
            end
            if not ctx.acq[t.rec] and ctx.acqHow[t.rec] ~= "unpriced" then
                -- e.g. needs a specialization: can't plan the craft
                out.action = "blocked"
                return
            end
            if ctx:OneCraft(t.rec, s, false) == INF then
                out.action = "nomats" -- a material has no AH or vendor price
                return
            end
            if record(t.rec, s, function()
                local c = ctx:OneCraft(t.rec, s, true)
                if c == INF then return nil, INF, 0 end
                out.cost = c
                return 1, c, 0
            end, true) then
                out.action = "craft"
            else
                out.action = "nomats"
            end
            cur = nil
        end

        local nextTool = 1
        while skill < target do
            local s = math.floor(skill)
            local t = tools[nextTool]
            if t and s >= t.at then
                nextTool = nextTool + 1
                doTool(t, s)
            else
                local pick = bestAt(s)
                if not pick then
                    table.insert(gaps, s)
                    cur = nil
                    skill = s + 1
                else
                    if not record(pick, s, function()
                        local _, crafts, matsCost, made = ctx:PointCost(pick, s, true)
                        return crafts, matsCost, made
                    end) then
                        table.insert(gaps, s)
                        cur = nil
                        skill = s + 1
                    end
                end
            end
        end

        -- How many of each step's crafts later steps use (oldest crafts used first).
        local usedLeft = {}
        for item in pairs(madeTotal) do
            local st = ctx.supply[item]
            usedLeft[item] = st and st.usedStock or 0
        end
        for _, st in ipairs(steps) do
            local item = st.rec.i
            if item and usedLeft[item] and usedLeft[item] > 1e-6 then
                st.keep = math.min(st.made, usedLeft[item])
                usedLeft[item] = usedLeft[item] - st.keep
            end
        end

        -- Recipes to acquire that this plan actually uses (steps and prep crafts).
        local acquire, seen = {}, {}
        local function addAcq(rec)
            if seen[rec] or ctx.acqHow[rec] == "known" or ctx.acqHow[rec] == "auto" then return end
            seen[rec] = true
            table.insert(acquire, {
                rec = rec, cost = ctx.acq[rec], how = ctx.acqHow[rec],
                learn = ctx.learn[rec], exact = ctx.learnExact[rec],
            })
        end
        for _, rec in ipairs(candidates) do
            if used[rec] then addAcq(rec) end
        end
        for _, t in ipairs(tools) do
            if used[t.rec] then addAcq(t.rec) end
        end
        for rec in pairs(ctx.prepRec) do addAcq(rec) end
        table.sort(acquire, function(a, b) return a.learn < b.learn end)

        -- Shopping list.
        local shopping = {}
        local totals = { ah = 0, vendor = 0, recipes = 0, sale = 0 }
        for item, st in pairs(ctx.supply) do
            local need = st.usedBags + st.usedAH + st.usedVendor
            if need > 1e-6 then
                local ahCount = math.ceil(st.usedAH - 1e-6)
                local vendorCount = math.ceil(st.usedVendor - 1e-6)
                local ahCost, ahBought, ahMinP, ahMaxP, ahTiers = 0, 0
                if ahCount > 0 then
                    ahCost, ahBought, ahMinP, ahMaxP, ahTiers = ahSliceCost(st, 0, ahCount, nil, true)
                    if ahCount - ahBought > 1e-9 then
                        local fallbackP = ahMaxP or st.ah or 0
                        ahCost = ahCost + (ahCount - ahBought) * fallbackP
                    end
                end
                local row = {
                    item = item,
                    bags = st.usedBags,
                    ah = ahCount,
                    vendor = vendorCount,
                    ahPrice = ahMinP or st.ah,
                    ahPriceMin = ahMinP,
                    ahPriceMax = ahMaxP,
                    ahTiers = (ahTiers and #ahTiers > 2) and ahTiers or nil,
                    vendorPrice = st.vendor, seed = st.seed,
                    ahQty = st.qtyKnown and st.ahQty or nil, age = st.age,
                }
                row.ahCost = ahCost
                row.vendorCost = row.vendor * (st.vendor or 0)
                row.unknownSupply = row.ah > 0 and not st.qtyKnown
                row.thin = row.ah > 0 and st.qtyKnown and row.ah > st.ahQty * thinRatio
                row.stale = row.ah > 0 and st.age and st.age >= 1
                totals.ah = totals.ah + row.ahCost
                totals.vendor = totals.vendor + row.vendorCost
                if row.bags > 1e-6 or row.ah > 0 or row.vendor > 0 then table.insert(shopping, row) end
            end
        end
        table.sort(shopping, function(a, b)
            local af = (a.thin or a.unknownSupply) and true or false
            local bf = (b.thin or b.unknownSupply) and true or false
            if af ~= bf then return af end
            return (a.ahCost + a.vendorCost) > (b.ahCost + b.vendorCost)
        end)
        for _, a in ipairs(acquire) do totals.recipes = totals.recipes + (a.cost or 0) end

        -- Crafted items: how many were used by later steps, and the leftovers that get sold.
        local sales, crafted = {}, {}
        for item, made in pairs(madeTotal) do
            local st = ctx.supply[item]
            local usedLater = st and st.usedStock or 0
            local left = made - usedLater
            if left > 1e-6 then
                local unit, src = ctx:SaleOf(item)
                if unit > 0 then
                    table.insert(sales, { item = item, count = left, unit = unit, value = left * unit, src = src })
                    totals.sale = totals.sale + left * unit
                end
            end
            if usedLater > 1e-6 then
                crafted[item] = { item = item, inSteps = made, usedLater = usedLater, prep = 0 }
            end
        end
        for item, q in pairs(ctx.prepTotal) do
            local c = crafted[item] or { item = item, inSteps = madeTotal[item] or 0, usedLater = 0, prep = 0 }
            c.prep = q
            crafted[item] = c
        end
        local craftedList = {}
        for _, c in pairs(crafted) do craftedList[#craftedList + 1] = c end
        table.sort(craftedList, function(a, b) return (a.inSteps + a.prep) > (b.inSteps + b.prep) end)
        table.sort(sales, function(a, b) return a.value > b.value end)
        totals.net = totals.ah + totals.vendor + totals.recipes - totals.sale

        local estimated = 0
        for _, a in ipairs(acquire) do if not a.exact then estimated = estimated + 1 end end

        return {
            steps = steps, gaps = gaps, acquire = acquire, tools = toolsOut, shopping = shopping,
            sales = sales, crafted = craftedList, saleInfo = ctx.itemSaleInfo, totals = totals, estimatedLearn = estimated,
            consumed = ctx.consumed,
        }
    end

    -- Turn consumption by skill into "units needed after skill s" lookups.
    local function toDemand(consumed)
        local demand = {}
        for item, bySkill in pairs(consumed) do
            local d, acc = {}, 0
            for s = target, startSkill, -1 do
                acc = acc + (bySkill[s] or 0)
                d[s] = acc
            end
            demand[item] = d
        end
        return demand
    end

    local function sameDemand(a, b)
        if a == b then return true end
        local aEmpty = not a or next(a) == nil
        local bEmpty = not b or next(b) == nil
        if aEmpty and bEmpty then return true end
        if aEmpty or bEmpty then return false end
        for item, da in pairs(a) do
            local db = b[item]
            if not db then return false end
            for s, v in pairs(da) do
                if math.abs(v - (db[s] or 0)) > 1e-6 then return false end
            end
            for s in pairs(db) do
                if da[s] == nil and math.abs(db[s]) > 1e-6 then return false end
            end
        end
        for item in pairs(b) do
            if a[item] == nil then return false end
        end
        return true
    end

    local function runPass2()
        local bestPlan, demand
        for iter = 1, ITERATIONS do
            local run = allocate(demand)
            if not bestPlan or #run.gaps < #bestPlan.gaps
                or (#run.gaps == #bestPlan.gaps and run.totals.net < bestPlan.totals.net - 1) then
                bestPlan = run
            end
            if iter < ITERATIONS then
                local nextDemand = toDemand(run.consumed)
                if sameDemand(nextDemand, demand) then break end
                demand = nextDemand
            end
        end
        return bestPlan
    end

    -- Verify Pass 1 paid recipes under full Pass 2 economics (stock reuse, prep skill-ups,
    -- tools, integer shopping rounding) and prune any whose removal lowers or ties net cost.
    -- Tests least-used patterns first and accepts profitable drops immediately, looping until
    -- every remaining Pass 1 recipe in plan.acquire has been verified against the final plan.
    local plan = runPass2()
    local verified = {}
    while true do
        local stepPoints = {}
        for _, st in ipairs(plan.steps) do
            stepPoints[st.rec] = (stepPoints[st.rec] or 0) + math.max(1, (st.to or st.from) - st.from)
        end
        local toCheck = {}
        for _, a in ipairs(plan.acquire) do
            local rec = a.rec
            if pass1Picked[rec] and not verified[rec] then
                toCheck[#toCheck + 1] = rec
            end
        end
        if #toCheck == 0 then break end
        table.sort(toCheck, function(a, b)
            local pa, pb = stepPoints[a] or 0, stepPoints[b] or 0
            if pa ~= pb then return pa < pb end
            return (ctx.acq[a] or 0) > (ctx.acq[b] or 0)
        end)
        local dropped = false
        for _, rec in ipairs(toCheck) do
            ctx.allowed[rec] = nil
            local alt = runPass2()
            local better = #alt.gaps < #plan.gaps
                or (#alt.gaps == #plan.gaps and alt.totals.net <= plan.totals.net + 1e-6)
            if better then
                plan = alt
                verified = {}
                dropped = true
                break
            else
                ctx.allowed[rec] = true
                verified[rec] = true
            end
        end
        if not dropped then break end
    end

    local knownCount = 0
    for _ in pairs(known) do knownCount = knownCount + 1 end
    plan.prof, plan.start, plan.target = prof, startSkill, target
    plan.missed = missed
    plan.knownCount = knownCount
    plan.consumed = nil
    return plan
end
