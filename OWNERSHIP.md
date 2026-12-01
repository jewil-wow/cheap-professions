# Ownership notes

A condensed handover of how this addon works: shape, control flow, map, and working practices.
Known weak points live in [ISSUES.md](ISSUES.md).

## 1. The shape

**What it is.** A WoW Forever addon that answers: *what's the cheapest way to level this
profession from skill X to Y, given current AH prices and what's in my bags?* The result is a
four-step to-do list: scan the AH → choose optional recipes → shopping list → craft.

**Mental model: a snapshot calculator.** Game events keep feeding facts in, but those facts only
matter when you press Re-plan, which runs one large deterministic calculation and freezes the result.

```
 game events ──► fact stores ──(Re-plan)──► Planner ──► frozen Plan ──► UI renders it
 (trade skill,   (known recipes,                         (saved per char,   (4 steps)
  trainer, AH)    trainer levels,                         unchanged until
                  AH depth, opts)                         Re-plan)
                        ▲
 static data ───────────┘
 (recipe DB, trainer lists, vendor prices, required tools)
```

**Core concepts**
- **Recipe**: output, reagents, learn level, four colour thresholds (orange/yellow/green/grey).
  The thresholds set the skill-up chance: it falls after yellow and is zero at grey.
- **Acquisition**: what it costs to be *able* to use a recipe. Free (known/automatic/free trainer),
  a trainer fee, a pattern from AH/vendor, or unobtainable (rep, specialization, unpriced).
- **Supply**: where each reagent comes from, in priority order: crafted earlier in the plan →
  bags → AH price tiers (cheapest first, limited quantity) or vendor (unlimited), whichever is
  cheaper. Anything one step uses is gone for later steps.
- **Plan**: steps, recipes to acquire, shopping list, sales, totals, and "recipes you'd want if you
  could find them".
- **Prep craft**: an intermediate (leather, bolts, parts) crafted only because a later step
  needs it, not for its own skill-up.

Prices come from **Auctionator**. The addon also records its own per-price-tier AH depth so a single
cheap "bait" auction can't make a reagent look cheap.

## 2. How it runs

```
on Re-plan:                                            # UI.lua
    start  = typed start, else character's current skill
    target = saved target (default 300)

    base = Planner.Build(prof, start, target)          # without Step-2 ticks
    if recipes are ticked:
        plan = Planner.Build(..., ticked ones treated as free)
        plan.baseline = base

    Planner.Build:                                     # Planner.lua
        for every recipe: learn level + acquisition cost
        allowed = free recipes; schedule required tools

        PASS 1 - which paid recipes are worth buying?
            repeatedly buy the recipe with the biggest (saving - price) while positive
            unpriced recipes that would help -> "missed" list (Step 2)

        PASS 2 - allocation, up to 3 runs:
            for skill = start .. target:
                if a required tool is due: buy or craft it
                pick the cheapest allowed recipe for this point
                consume reagents (stock -> bags -> AH tiers / vendor, or prep-craft)
                put its output into stock
            next run uses this run's consumption as "future demand"; keep the cheapest

        PRUNE: drop each Pass-1 purchase in turn; keep the drop if the total doesn't get worse
        build shopping list, sales, totals

    freeze plan into SavedVariables (recipes stored by key)
    render 4 steps
```

**The key rule.** Every cost is *expected*: `(materials − value of output) / chance of skill-up`.
If a later step needs the output, it's valued at what you'd otherwise pay for it later, not its
vendor price. That's why needed intermediates get crafted while they still give skill-ups, and
why Pass 2 iterates.

**Dry run vs commit.** Each cost is computed as a tentative dry run (usage recorded on an undo
stack, then rolled back) and then committed for the chosen recipe. Commits are all-or-nothing.

**Other paths**
- Open window / switch tab → show the saved plan (no calculation); if none, Re-plan.
- Profession window → `Scan.lua` records known recipes and yields → plan marked stale.
- Trainer window → exact learn levels and fees → trainer revision bumped → stale notice.
- AH scan/search → per-tier depth recorded → "scan is newer than plan" notice.
- `/cp opt …` → settings revision bumped → open plan re-plans, others show stale.

**Pattern to remember:** events only write facts and mark the plan stale; only Re-plan reads facts,
and its output is frozen.

## 3. The map

**The brain: `Planner.lua`** (plan is wrong → start here)
- *Skill-up and learning rules* (top): chance, learn level (scan → shipped data → recipe data →
  guess), acquisition. Wrong learn level or "unobtainable" recipe → here.
- *Supply economics*: per-reagent usage tracking, undo stack, reagent costing (fast buy-only path
  plus hybrid buy-or-prep-craft path). Wrong quantities, shopping ≠ steps, odd prep crafts → here.
- *Pass 1*: which patterns to buy, plus the "missed" list. "Why did it buy / not suggest X?" → here.
- *Pass 2*: walk skill points, tools, step rows, shopping/sales/acquire lists, totals.
- *Pruning*: re-checks Pass 1 purchases against the full plan.

**Facts in**
- `Scan.lua`: profession window (known recipes, yields), trainer (levels, fees), AH depth (full
  scans, browse-scan invalidation, live searches). Matches by spell/item ID first, name last.
- `Prices.lua`: the one place that answers "what does this cost / what is it worth": captured
  depth vs Auctionator flat price, freshness rules, vendor seed fallback, sale value.
- `Core.lua`: SavedVariables defaults and migrations, event dispatcher, slash commands,
  profession ID/name mapping (incl. localized), revision counters.

**Static data (`Data/`)**
- `Recipes.lua`: **generated** by `Tools/build_recipes.py`. Never hand-edit.
- `TrainerData.lua`: **generated** by `Tools/build_trainers.py` from `Tools/trainer_raw/`.
- `VendorSeed.lua`, `RequiredTools.lua`: small hand-written tables.
- Wrong colours/reagents/missing recipe → regenerate the data. Don't patch the planner around it.

**Facts out**
- `UI.lua`: window, plan lifecycle (Re-plan, freeze/thaw saved plans, stale notices), and the
  four-step renderer. Display bugs, steps disagreeing, plan not updating → here.
- `Skin.lua`: visual widgets only.

**Dev / backlog**
- `Tools/dev/test.lua`: unit tests with stubbed WoW/Auctionator APIs.
- `Tools/dev/offline_test.lua` + `export_auctionator.py`: run the real planner on your real AH data.
- `ISSUES.md` (numbered engineering items), `TODO.md` (data chores), `BACKLOG.md` (execution reports).

## 5. How to work in it

**Running**
- No build step: edit, then `/reload`. `/cp` toggles; `/cp tailoring 120 250`; `/cp help`.
- The namespace is global as `jewilUI_ProfessionLeveler`, so `/dump` works on anything.
  Saved data: `/dump jewilUI_ProfessionLevelerDB`.
- Event errors go to the game's error handler. Turn on BugSack or `/console scriptErrors 1`
  to see them. Planner crashes during Re-plan show as a red "Planner error" line.

**Testing**
- `lua5.1 Tools/dev/test.lua` runs everything; `lua5.1 Tools/dev/test.lua "issue #37"` filters by name.
- For a real-world plan:
  `python3 -I Tools/dev/export_auctionator.py <Auctionator.lua SavedVariables> /tmp/auc_plain.lua`
  then `lua5.1 Tools/dev/offline_test.lua /tmp/auc_plain.lua <profession> [start] [tips|-] [target]`.
  Sale values are 0 offline.

**Conventions**
- One issue → one branch → failing test first → fix → check it off in `ISSUES.md`.
  Commit as "Fix issue #N: …".
- Never hand-edit generated data; run the Python tools with `python3 -I`.
- Recipes are identified by **key** (spell ID, else item ID) everywhere they're saved.
- Events never touch the plan: they write facts and mark it stale.
- New options: defaults in `Core.lua`, a `/cp opt` mapping, and call the UI's settings-changed
  hook (bumps the revision so plans on alts show stale).

**Traps**
- File load order is listed in **four places**: the `.toc`, two lists in `Tools/dev/test.lua`,
  and `Tools/dev/offline_test.lua`. New `.lua` files go in all four.
- Saved plans hold frozen recipe keys. After a data regen removes a recipe, old plans are dropped
  and rebuilt (with a chat message). That's expected.
- "Price is old" has several sources (Auctionator age, depth past `maxAgeDays`, depth invalidated
  by a newer scan). Check which one applies before blaming the planner.
- `skills/` holds agent tooling, not addon code.
