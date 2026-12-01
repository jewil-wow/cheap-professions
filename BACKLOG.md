# Backlog Execution: Issues #36–#39

## Project Core Goal

`jewilUI_ProfessionLeveler` is a World of Warcraft (WoW: Forever / Classic) addon whose core goal is to produce the **lowest-cost, accurate, actionable profession leveling plan** (and matching shopping list) using live/Auctionator AH prices, vendor prices, trainer data, and the character's bags, bank, and known recipes — ensuring that reported costs and shopping lists match reality without hidden expenses, bait-auction traps, missing materials, or stale plans misleading the player.

## Execution Plan & Ordering

Dedicated branch: `backlog/issues-36-39` (branched from `master` at `1a1b727`, with uncommitted `ISSUES.md` additions for #36–#39 committed at `7ae15a0`).

1. **#36 — Failed commit leaks supply and drops materials from the shopping list** (`Planner.lua`): Foundational planner correctness invariant; touches `Planner.lua` supply/commit machinery, so it should land before #37.
2. **#37 — Unknown AH quantity is treated as infinite supply** (`Planner.lua`, `Prices.lua`): Builds on `Planner.lua` supply modeling and `Prices.lua` order-book depth handling; protects the core goal (accurate lowest cost, bait-auction immunity).
3. **#38 — Trainer scan & profession detection assume an English client** (`Core.lua`, `Scan.lua`): Independent localization fix in `Core.lua` / `Scan.lua`.
4. **#39 — "Plan is stale" notices are lost on `/reload`** (`UI.lua`): Independent UI state persistence fix in `UI.lua`.

---

## Completed: Issue #36 — Failed commit leaks supply and drops materials from the shopping list

- **Status:** Completed
- **Commit:** `375f0b1` (`Fix issue #36: roll back failed commits and replay craft tranches in order`)
- **Files modified:** `Planner.lua`, `Tools/dev/test.lua`, `ISSUES.md`
- **Tests:** `lua5.1 Tools/dev/test.lua` — 93 passed, 0 failed (4 new tests added).

### Material Decisions & Rationale
- **Selected Option A (Core Rollback Fix + Replay Craft Tranches in Order)** over Option B (Core Rollback Fix Only):
  - During analysis, the worker discovered a live, zero-mocking production trigger in Engineering (`Small Seaforium Charge` 145→146 with tiered AH depth) where dry run succeeded across two tranches while commit coalesced both tranches into a single bulk call and hit `INF` mid-craft.
  - Option A implements full atomic undo-mark rollback across `Ctx:PointCost`, `Ctx:OneCraft`, `Ctx:ReagentCost`, and staged metadata in `record()`, AND replays planned `(maker, take)` tranches in exact dry-run order during commit. This eliminates both the supply leak on any failed commit and the live false-gap trigger, directly serving the core goal (accurate lowest-cost plans with no false gaps or phantom shopping items).
- **Supervisor refinements applied to the worker's proposal:**
  - Coalesce `prepBatches` per maker (in first-seen order) after the tranche replay loop succeeds so fractional `prepGain` calculations in `record()` remain identical to prior behavior.
  - Guard `if self.prep then addTo(self.prep, item, mQty) end` and clean up `ctx.stepConsumed = nil` alongside `ctx.sink` in `record()`, plus restore `self.prepSpent` on hybrid nested prep rollback.
  - Tightened Test 4 to assert `#plan.gaps == 0` and exact AH total (`601c`) for the real Engineering scenario while Tests 1–3 continue forcing mid-commit failures to directly exercise rollback paths.

### Remaining Concerns
- None for rollback correctness. `Ctx:ReagentCost` still maintains separate dry-run and commit passes in the hybrid path, though tranche replay brings them into lockstep and undo marks now guarantee atomicity if any future divergence occurs.

### Initial Analysis (Issue Review, augmented with supervisor modifications)

#### Problem Description (Simplified Technical English)
When the planner commits a crafting step (or a required tool craft) and one reagent fails midway with `INF` (insufficient supply), the planner does not undo the changes made by earlier reagents in the same craft:
- Supply cursors (`usedStock`, `usedBags`, `usedAH`, `usedVendor`) for earlier reagents remain incremented in `ctx.supply`.
- Run-wide metadata (`ctx.consumed`, `ctx.prepTotal`, `ctx.prepRec`, `ctx.prepSpent`) for earlier reagents and prep crafts remain updated.
- `record()` discards step-local `ctx.sink` (the skill point becomes a gap or the required tool becomes `"nomats"`).
- Nuance vs. original issue text: because `plan.shopping` (Step 3) is built from `ctx.supply[item].used*` while Step 4 tooltips are built from `ctx.sink` (`cur.mats`), leaked AH/vendor/bag reagents appear as **phantom purchases in Step 3** (and inflate `totals.ah`/`totals.vendor`) even though no Step 4 step uses them; leaked `usedStock` silently reduces earlier steps' leftover `sales` (and falsely sets `st.keep`); leaked `prepTotal` adds phantom entries to `plan.crafted`; and leaked `prepRec` adds phantom recipes/fees to `plan.acquire`/`totals.recipes`. Later steps also see reduced supply.

**How to reproduce in-app:** On an Engineer at skill 145 who knows *Small Seaforium Charge* and owns an *Arclight Spanner* (target 146), with AH order-book depth: Coarse Blasting Powder 10 @ 1s, Light Leather 10 @ 50c, Copper Bar 4 @ 10c + 1 @ 30c, Handful of Copper Bolts 2 @ 25c, Linen Cloth 2 @ 1c + 20 @ 2c. Before the fix, planning `145 -> 146` produces 0 steps and 1 gap at 145, yet Step 3 tells the player to buy 4 Coarse Blasting Powder and 4 Copper Bars and `plan.crafted` lists 4 Handful of Copper Bolts.

**User impact:** Phantom shopping-list purchases / wasted gold, unnecessary gaps or inflated costs on later steps due to starved supply, and understated leftover sale value.

#### Diagnosis (Simplified Technical English)
1. **Top-level commit callers take no undo mark:** `Ctx:PointCost` and `Ctx:OneCraft` set `if not commit then mark = self.undoTop end`, skipping `self:RevertUsage(mark)` on commit failure.
2. **Committed `ReagentCost` calls do not log to `self.undo`:** Both the fast path and the hybrid commit path mutate `st.used*` without calling `self:SaveUsage(st)`.
3. **Hybrid nested prep commit returns `INF` without reverting:** Returning `INF` mid-loop clears `self.visiting[item]` and exits without calling `self:RevertUsage(outerMark)` (or restoring `self.prepSpent`).
4. **Run-wide metadata is mutated before the step succeeds:** `self.consumed`, `self.prepTotal`, `self.prepRec`, and `self.prepSpent` are written directly during commit instead of being staged per step in `record()`.
5. **Live dry-run vs. commit divergence:** `Ctx:ReagentCost`'s hybrid dry-run loop evaluates craft tranches sequentially (`(maker, take)`), but the commit loop coalesced all tranches of a maker into a single bulk call (`craftedByRec[maker]`), allowing reagent 1 (`Handful of Copper Bolts`) to greedily consume scarce `Copper Bars` that dry run had interleaved with reagent 2 (`Copper Bar`).

#### Implementation (Simplified Technical English)
1. Add `Ctx:CommitUsage(mark)` to clear undo table references and reset `self.undoTop = mark` on commit success.
2. Log `self:SaveUsage(st)` before incrementing `st.used*` in both fast and hybrid commit paths of `Ctx:ReagentCost`; on nested `INF` in the hybrid path, revert to `outerMark` and restore `self.prepSpent`.
3. Capture `local mark = self.undoTop` unconditionally in `Ctx:PointCost` and `Ctx:OneCraft`, reverting on `INF` and calling `CommitUsage(mark)` on commit success (`RevertUsage(mark)` on dry run).
4. Stage `ctx.stepConsumed` and `ctx.prepSpent` per step in `record()`, and merge `stepConsumed` → `ctx.consumed`, `batches` → `ctx.prepRec`, and `prep` → `ctx.prepTotal` only after confirming the step succeeded.
5. *(Option A, selected)* Record `(maker, take)` craft tranches in dry-run order when `commit` is true, replay them in order during commit, and coalesce `self.prepBatches` per maker (in first-seen order) after the tranche loop finishes so `prepGain` math is preserved.

#### Plain-Language Explanation (For a Smart 10-Year-Old)
Imagine packing a school lunch with bread, peanut butter, and jelly. You check the pantry first (dry run) and think you have everything. When you start taking things out (commit), you put the bread and peanut butter on the counter and then discover the fridge is out of jelly, so you skip the sandwich. The bug was leaving the bread and peanut butter on the counter instead of putting them back—so your shopping list told your parents to buy extra ingredients for a sandwich you weren't making, and later meals thought you were out of bread. On top of that, in Engineering, the practice check made two small batches one at a time while the real commit lumped them into one giant batch and ran out of Copper Bars halfway through. The fix keeps using the undo notebook during real commits so anything partially taken gets put right back on failure, writes prep/recipe notes on a scratchpad until the whole step succeeds, and replays the exact same small batches in the same order as the practice check.

---

## Completed: Issue #37 — Unknown AH quantity is treated as infinite supply

- **Status:** Completed
- **Commit:** `ddc37bd` (`Fix issue #37: per-item depth invalidation and cap/flag unknown AH quantity`)
- **Files modified:** `Core.lua`, `Prices.lua`, `Scan.lua`, `Planner.lua`, `UI.lua`, `Tools/dev/test.lua`, `ISSUES.md`
- **Tests:** `lua5.1 Tools/dev/test.lua` — 99 passed, 0 failed (6 new tests added).

### Material Decisions & Rationale
- **Part (a) — Selected `(a-strict)` per-item invalidation (`Scan.BrowseScan` + read-time snapshot check in `Prices.lua`):**
  - Verified against installed Auctionator source (`../Auctionator/Source_ModernAH/IncrementalScan/Mixins/Frame.lua`, `FullScan/Mixins/Frame.lua`) that Auctionator bumps `TimeOfLastBrowseScan` / `TimeOfLastReplicateScan` / `TimeOfLastGetAllScan` at scan *start* (even if aborted) and updates `Auctionator.Database` before firing `ScanComplete`.
  - `(a-strict)` invalidates `ahDepth` entries for every `itemID` present in `rawScan` when `Auctionator.IncrementalScan.Events.ScanComplete` fires (even if `minPrice` and `totalQuantity` match, preventing stale interior tiers), while leaving untouched items intact.
  - **Supervisor edge-case refinement:** In `Prices.lua` (`depthEntry`), when `lastAuc > ts + 60`, if Auctionator has no price for `itemID` (`aucPrice == nil`), do *not* invalidate captured tiers; store `aucP = aucPrice or false` and `aucQ = aucQ or false` at capture time to distinguish "absent at capture" (`false`) from legacy saved entries (`nil`).
- **Part (b) — Selected Option B1 (Conservative supply cap + explicit Step 3 `"supply unknown"` flag) with `unknownQtyCap = 1` in `DB_DEFAULTS.opts`:**
  - Chose Option B1 over Option B2 (flag-only, keeping `ahQty = INF`) because B1 directly protects the project's core goal (accurate lowest-cost plans with bait-auction immunity in Pass 1 and Pass 2). Auctionator's source confirms every real full/browse scan populates `available`, so `qty == nil` only occurs on isolated Selling-tab-only or legacy entries where at most 1 unit is evidenced.
  - Made `unknownQtyCap = 1` configurable in `Core.lua` (`DB_DEFAULTS.opts`) alongside `maxAgeDays` and `thinRatio`.
  - Separated `row.unknownSupply = row.ah > 0 and not st.qtyKnown` from `row.thin`, sorted both flagged categories ahead of unflagged items in Step 3, and added an orange `(supply unknown)` tag plus legend note in `UI.lua`.

### Remaining Concerns
- If a player has never run an Auctionator full/browse scan (or if a future Auctionator update breaks `Database:GetPriceHistory`) and only has Selling-tab prices (`qty == nil`), `unknownQtyCap = 1` will cap those reagents to 1 unit and produce gaps for multi-unit crafts until the player runs an AH scan (which Step 1 already prompts). Users can override `ns.db.opts.unknownQtyCap` if ever needed.

### Initial Analysis (Issue Review, augmented with supervisor modifications)

#### Problem Description (Simplified Technical English)
Two connected bugs affected Auction House supply handling:
1. **Global discard of order-book tiers:** Any newer Auctionator scan timestamp (`TimeOfLastReplicateScan`, `TimeOfLastBrowseScan`, `TimeOfLastGetAllScan`) discarded all captured order-book tiers in `ns.db.ahDepth` for every item, even items untouched by that scan or when the scan aborted early.
2. **Infinite supply assumed for unknown AH quantity:** When an item had no usable tiers and Auctionator's price history had no `available` count (`qty == nil`), `Ctx:Supply` set `ahQty = INF` at the single lowest buyout price, bypassing bait-auction protection (#17/#23). Step 3 merged unknown quantity into the `!` ("thin") flag whose legend inaccurately claimed the plan needed much of what was listed.

**How to reproduce in-app:**
- *(a)* Search a material on the AH (`Scan.CommoditySearch` captures tiers), wait >60s, start an Auctionator fast scan and abort mid-scan (or scan without that item), then Re-plan: captured tiers were wiped.
- *(b)* View/list an unscanned item on Auctionator's Selling tab (saves `SetPrice` with `available = nil`), ensure no fresh `ahDepth` entry exists, and Re-plan: planner treated that one price as infinite supply.

**User impact:** Bait-auction protection silently disappeared after unrelated or aborted scans; single cheap Selling-tab prices could lure Pass 1 into buying expensive patterns or choosing trap recipes; Step 3 displayed a misleading low-stock legend instead of saying supply is unknown.

#### Diagnosis (Simplified Technical English)
1. `Prices.lua` (`depthEntry`) compared `Prices.LastAuctionatorScanTime() > ts + 60` globally for every item. Auctionator (`IncrementalScan/Mixins/Frame.lua:66`, `FullScan/Mixins/Frame.lua:23`) sets `TimeOfLastBrowseScan` / `TimeOfLastReplicateScan` / `TimeOfLastGetAllScan` at scan start before any results arrive.
2. Auctionator's Selling tab (`SaleItem.lua`) calls `Database:SetPrice(key, price)` without `available`, yielding `qty == nil` from `Prices.AH`. `Ctx:Supply` converted `qty == nil` to `ahQty = INF` and `tiers = { ah, INF }`.
3. `Planner.lua` merged `not st.qtyKnown` into `row.thin` instead of tracking a distinct `row.unknownSupply` flag.

#### Implementation (Simplified Technical English)
1. Extract `auctionatorFlat` (`Prices.AuctionatorSnapshot`) in `Prices.lua` and snapshot `aucP = aucP or false`, `aucQ = aucQ or false` in `Scan.FullScan`, `Scan.CommoditySearch`, and `Scan.ItemSearch`.
2. Register `Scan.BrowseScan` on `Auctionator.IncrementalScan.Events.ScanComplete` to strictly delete `ahDepth` entries only for `itemID`s present in `rawScan`.
3. Replace `depthEntry`'s global discard with a per-item check against `auctionatorFlat(itemID)` (preserving tiers when `aucPrice == nil` or unchanged, invalidating on newer day, newly appearing price, or price/qty change).
4. Add `unknownQtyCap = 1` to `DB_DEFAULTS.opts` (`Core.lua`), apply it in `Ctx:Supply` (`Planner.lua`) when `qty == nil`, split `row.unknownSupply` from `row.thin` (sorting flagged rows first), and render `(supply unknown)` plus a legend note in Step 3 (`UI.lua`).

#### Plain-Language Explanation (For a Smart 10-Year-Old)
Think of checking LEGO brick prices at a giant yard sale. First, you wrote down detailed price tiers for red bricks in your notebook (*"5 for 1¢, 100 for \$1"*). Later, your helper started walking past a different table and stamped the time on their clipboard—and the planner saw a newer timestamp and threw away your *entire* notebook, even pages nobody checked. Second, when your helper wrote down *"blue brick: 1¢"* without counting how many existed, the planner assumed there were a *million* blue bricks and might tell you to buy expensive instructions for a trap recipe, while only putting a misleading *"low stock"* `!` on your list. The fix keeps untouched pages in your notebook (only erasing pages for items the newer scan actually saw or updated), assumes only 1 brick exists when the count is unknown instead of infinity, and labels it **"supply unknown"** on your shopping list so you know to double-check it.

---

## Completed: Issue #38 — Trainer scan & profession detection assume an English client

- **Status:** Completed
- **Commit:** `47d352d` (`Fix issue #38: support localized profession detection and ID-first trainer scanning`)
- **Files modified:** `Core.lua`, `Scan.lua`, `Tools/dev/test.lua`, `ISSUES.md`
- **Tests:** `lua5.1 Tools/dev/test.lua` — 104 passed, 0 failed (5 new tests added).

### Material Decisions & Rationale
- **Decision 1 — Selected Option 1A (`C_TooltipInfo.GetTrainerService` before `GetTrainerServiceItemLink`):**
  - Feature-detects `C_TooltipInfo.GetTrainerService(i)` (guarded with `pcall`) to extract crafting `spellID` or `itemID` first, falling through cleanly to `GetTrainerServiceItemLink(i)` → client-localized `C_Spell.GetSpellName`/`C_Item.GetItemInfo` → static English name/alias when `C_TooltipInfo` is absent or returns a wrapper teach-spell ID (`Effect = 36`).
  - Serves the core goal of accurate trainer fee/learn-level recording across all locales while preferring numeric IDs over text names.
- **Decision 2 — Selected Option 2A (Leave `Data/TrainerData.lua` and `Planner.lua` unchanged):**
  - Audit verified that `Planner.ShippedTrainer` and `Planner.ShippedSpec` compare static English keys in `Data/TrainerData.lua` against static English `rec.n` in `Data/Recipes.lua`, never touching localized client API strings; therefore shipped trainer data is already 100% locale-independent. Avoided silently expanding scope into a `build_trainers.py` / `TrainerData.lua` data-format migration.
- **Supervisor implementation refinements:**
  - Avoided permanent module-level caches for localized profession/recipe names: `ns.ProfKey` queries the 7 `ns.Data.skillLines` entries and learned `GetProfessions()` dynamically on English-lookup misses, and `Scan.Trainer()` builds localized spell/item maps lazily once per profession per trainer scan (no stale misses on uncached items and clean test isolation).
  - Preserved `itemID` narrowing when `ix.byItem[itemID]` has multiple recipes (e.g. Alchemy *Essence of Earth* ×2).

### Remaining Concerns
- Unverified live on a non-English WoW: Forever client (verified via unit tests mimicking `deDE` and `ruRU` APIs); specifically, whether WoW: Forever's `C_TooltipInfo.GetTrainerService` returns crafting spell IDs or wrapper teach-spell IDs is unconfirmed in-game, though both paths are tested and handled cleanly.
- Unrelated pre-existing finding noted during audit: `Data/TrainerData.lua` has 3 English-name mismatches in Alchemy (`Transmute: Iron to Gold`, `Transmute: Mithril to Truesilver`, `Major Discolored Healing Potion`, already partially noted in `TODO.md`). Not a localization bug; left out of Issue #38's scope.

### Initial Analysis (Issue Review, augmented with supervisor modifications)

#### Problem Description (Simplified Technical English)
The addon assumed profession names and trainer recipe names returned by WoW APIs are in English. On non-English clients (`deDE`, `frFR`, `ruRU`, `zhCN`, etc.):
1. **Trainer scanning recorded nothing:** `Scan.Trainer()` called `ns.ProfKey(skillName)` on `GetTrainerServiceSkillReq(i)` (e.g. `"Schneiderei"`), which returned `nil`, silently skipping every trainer row.
2. **Non-item trainer recipes and fallback profession lookups failed:** Non-item Enchanting recipes (`rec.i == nil`, 160 recipes) have no item link and only matched static English `rec.n`. Classic Era `GetSkillLineInfo`, name-only tradeskill profession lookup, and localized `/cp <profession>` commands also failed.

**How to reproduce in-app:** Run WoW: Forever (or Classic) in a non-English locale (e.g. `deDE`), open a Tailoring (`"Schneiderei"`) or Enchanting (`"Verzauberkunst"`) trainer, and inspect `jewilUI_ProfessionLevelerDB.trainer`: no `"Recorded N trainer recipes..."` message prints and `ns.db.trainer` stays empty.

**User impact:** Silent loss of trainer fees and exact learn levels (understating total budget and breaking trainer data for professions without complete shipped data like Cooking), plus broken character skill detection on Classic Era `GetSkillLineInfo` fallback.

#### Diagnosis (Simplified Technical English)
1. `Core.lua` (`ns.ProfKey`): Numeric skill line IDs worked, but string lookup only checked English slugs and hardcoded `ns.PROF_NAMES`, never querying `C_TradeSkillUI.GetTradeSkillDisplayName(line)` or `GetProfessions()`/`GetProfessionInfo(idx)`.
2. `Scan.lua` (`Scan.Trainer` / `trainerMatches`): Looked up profession only via `GetTrainerServiceSkillReq`'s localized name; matched recipes by English `ix.byName` / English alias *before* `GetTrainerServiceItemLink`, never checked `C_TooltipInfo.GetTrainerService`, and never resolved localized spell/item names via `C_Spell.GetSpellName(rec.sp)` / `C_Item.GetItemInfo(rec.i)`.
3. `Planner.lua` & `Data/TrainerData.lua`: Confirmed already locale-independent (static English vs. static English). All 2,045 recipes in `Data/Recipes.lua` have globally unique `rec.sp`; only 1 item ID (`18258`, *Gordok Ogre Suit*) collides across professions.

#### Implementation (Simplified Technical English)
1. **`Core.lua` (`ns.ProfKey`):** After English lookup misses, check `C_TradeSkillUI.GetTradeSkillDisplayName(line)` across `ns.Data.skillLines` and fall back to learned `GetProfessions()` / `GetProfessionInfo(idx)` with exact + ASCII-lowercase comparison (`a == b or a:lower() == b:lower()`) for UTF-8 safety under Lua 5.1.
2. **`Scan.lua` (`Scan.Trainer`, `Scan.TradeSkill`):**
   - Extract `(spellID, itemID)` via `trainerServiceIDs(i)` using `C_TooltipInfo.GetTrainerService(i)` (guarded) and `GetTrainerServiceItemLink(i)`.
   - Resolve trainer profession via `GetTrainerServiceSkillReq` → `GetTrainerServiceSkillLine` → unambiguous global `spellID`/`itemID` lookup (`buildGlobalIndex`, rejecting cross-profession collisions like `18258`).
   - Match trainer recipes ID-first (`bySpell` → unambiguous `byItem` → fresh per-scan localized `C_Spell.GetSpellName`/`C_Item.GetItemInfo` map → static English `byName`/alias), preserving `itemID` narrowing on multi-recipe items. Also add localized name fallback to `Scan.TradeSkill`.

#### Plain-Language Explanation (For a Smart 10-Year-Old)
Imagine keeping a notebook of what crafting teachers sell, using only English words like `"Tailoring"` and `"Linen Bag"`. When a friend plays in German, the teacher says `"Schneiderei"` and `"Leinentasche"`, and your addon doesn't recognize them and quietly ignores the whole teacher window. Instead of hardcoding every language by hand, we now ask the game *"What do you call profession #197 in this player's language?"* (`C_TradeSkillUI.GetTradeSkillDisplayName`) and check their learned professions (`GetProfessionInfo`). For recipes, we check the secret ID numbers first (spell ID from trainer tooltips and item ID from item links, which are identical in every language!), and for enchants that don't make an item, we ask the game for the local name of each spell ID (`C_Spell.GetSpellName`) so every recipe matches cleanly in any language.

---

## Completed: Issue #39 — "Plan is stale" notices are lost on `/reload`

- **Status:** Completed
- **Commit:** `644c657` (`Fix issue #39: persist plan stale notices across reload and alts`)
- **Files modified:** `Core.lua`, `Scan.lua`, `UI.lua`, `Tools/dev/test.lua`, `ISSUES.md`
- **Tests:** `lua5.1 Tools/dev/test.lua` — 110 passed, 0 failed (6 new tests added).

### Material Decisions & Rationale
- **Selected Option 2 (Hybrid: persisted `plan.staleReason` + account-wide monotonic revision counters `ns.db.revs`)** over Option 1 (`UI.lua`-only `plan.staleReason`) and over raw `time()` timestamps:
  - Raw `time()` timestamps suffer from 1-second wall-clock collisions (changes within the same second as `UI.Replan()` fail `>` or falsely trigger `>=`) and cannot represent build-time `Prices.HasPending()` staleness.
  - Option 2 persists `staleReason` directly on both `live[prof]` and `ns.cdb.plans[prof]` for per-character/build-time notices (`Scan.TradeSkill`, `Prices.HasPending()`, `UI.MarkStale`) AND tracks monotonic integer revision counters `ns.db.revs = { settings = 0, trainer = {} }` in account-wide `ns.db` for settings and trainer updates.
  - Directly serves the core goal by ensuring outdated saved plans warn the player after `/reload`, relog, or switching between alts after changing shared settings/trainer data, while remaining backward-compatible with pre-upgrade saved plans (`or 0`) and keeping distinct reasons from overwriting one another.

### Remaining Concerns
- If a player triggers multiple stale sources before pressing **Re-plan** (e.g., learns recipes, changes settings, visits a trainer, and scans the AH), up to 4 orange notice lines can appear above the plan. Each clears cleanly on **Re-plan**.
- `Scan.TradeSkill()` can also update account-wide `ns.db.yields[prof]` (rare now that static yields are baked into `Data/Recipes.lua` per #2), which currently marks only the active character's plan via `UI.MarkStale`.

### Initial Analysis (Issue Review, augmented with supervisor modifications)

#### Problem Description (Simplified Technical English)
When recipe data, trainer data, or addon settings changed, the planner kept the existing saved plan and showed an orange warning to press **Re-plan**. Running `/reload` or relogging cleared that warning while still showing the old saved plan (only the AH-scan warning survived because it compared saved timestamps).

**How to reproduce in-app:** Build saved plans for Tailoring and Alchemy; trigger any non-AH stale notice (toggle **Avoid green**, run `/cp opt bags off`, open the Tailoring window / learn a recipe, visit a trainer, or build a plan while `GetItemInfo` is still loading); run `/reload`; reopen `/cp`. The old saved plan appears with no warning.

**User impact:** After `/reload` or between play sessions, players see stale shopping lists and craft steps with no warning—risking buying already-known recipes, following outdated settings/trainer data, or relying on understated `0c` sale values.

#### Diagnosis (Simplified Technical English)
1. `UI.lua` stored `local stale = {}` only in memory, wiped on `/reload` or relog.
2. All four non-AH stale sources (`Scan.TradeSkill`, `Scan.Trainer`, `UI.SettingsChanged`, and `Prices.HasPending()` in `UI.Replan`) wrote only to `stale[prof]`.
3. `UI.Replan()` called `storePlan()` *before* setting `stale[state.prof]` from `Prices.HasPending()`.
4. Unloaded plans (`live[prof] == nil`, `ns.cdb.plans[prof]` on disk) and cross-character updates to account-wide `ns.db` (`opts`, `ahSell`, `trainer`) could not be tracked via in-memory `stale`.

#### Implementation (Simplified Technical English)
1. **`Core.lua`:** Add `revs = { settings = 0, trainer = {} }` to `DB_DEFAULTS` and add defensive helper `ns.Revs()` to guarantee valid tables/numbers on partial or pre-upgrade SavedVariables.
2. **`Scan.lua`:** In `Scan.Trainer()`, increment `ns.Revs().trainer[prof]` for each touched profession and call `ns.UI.Refresh()`.
3. **`UI.lua`:** Remove `local stale = {}`; add `setPlanStale(prof, reason)` updating both `live[prof].staleReason` and `ns.cdb.plans[prof].staleReason`; in `UI.Replan()`, snapshot `plan.builtAt`, `plan.settingsRev`, `plan.trainerRev`, and `plan.staleReason` (from `Prices.HasPending()`) before `storePlan()`; in `UI.SettingsChanged()`, bump `ns.Revs().settings` and replan the open tab; in `UI.Refresh()`, display notices for `plan.staleReason`, `settingsRev` mismatch, `trainerRev` mismatch, and AH scan timestamp.

#### Plain-Language Explanation (For a Smart 10-Year-Old)
Your crafting plan is saved inside a notebook (SavedVariables) so it's still there when you log back in, but the "Hey, your list is out of date — press Re-plan!" reminder was written on a chalkboard (`local stale = {}`) that got wiped clean on every `/reload`. The fix writes per-character reminders (like learned recipes or still-loading item info) directly onto the saved plan page like a sticky note, and keeps simple shared version numbers ("Settings version #1, #2..." and "Tailoring trainer version #1, #2...") in the account notebook. Every plan remembers which version numbers it was built with, so after a `/reload` or switching from another character, if the shared counter moved ahead, the warning still shows until you press **Re-plan**.

---

## Deferred Issues

None — all four requested issues (#36, #37, #38, #39) were resolved, verified with unit tests under `lua5.1`, and committed individually on `backlog/issues-36-39`.
