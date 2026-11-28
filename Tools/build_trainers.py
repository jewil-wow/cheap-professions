#!/usr/bin/env python3
"""Build Data/TrainerData.lua from trainer lists pasted out of the game.

    python3 -I Tools/build_trainers.py Tools/trainer_raw Data/TrainerData.lua

Each file in Tools/trainer_raw is named after the profession key (leatherworking.txt,
tailoring.txt, ...) and holds two comma-separated lists copied from the trainer window:

    # optional comment lines
    Handstitched Leather Pants, Camp Tent, ..., Leatherworking, ...
    ---
    Leatherworking 15, Leatherworking 20, ..., Leatherworking 50, ...

The first list is every service the trainer offers, the second the skill each one needs,
in the same order. A requirement can name a specialization ("Engineering Gnomish Engineer 240"); those recipes
are recorded in `specs` and only count as learnable with that specialization.
Entries named after the profession itself are rank trainings
(Journeyman, Expert, ...). A requirement of "??" means the game didn't show it.

Mark a list as the profession's complete trainer offering by adding a line "complete".

When the trainer's name for a recipe differs from the recipe data's name (the trainer shows
the spell, the data the item it makes), add a line "alias: Trainer Name = Data Name", e.g.
    alias: Enchanted Thorium = Enchanted Thorium Bar
Then recipes the data thinks are trainer-taught but that aren't on the list are treated
as not taught by trainers (quest, specialization, or other sources).
"""
import os
import re
import sys

PROF_NAMES = {
    "alchemy": "Alchemy", "blacksmithing": "Blacksmithing", "enchanting": "Enchanting",
    "engineering": "Engineering", "leatherworking": "Leatherworking", "tailoring": "Tailoring",
    "cooking": "Cooking",
}


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def parse(path, prof):
    lines = [l.strip() for l in open(path, encoding="utf-8") if l.strip() and not l.strip().startswith("#")]
    complete = any(l.lower() == "complete" for l in lines)
    aliases = {}
    for l in lines:
        m = re.fullmatch(r"alias:\s*(.+?)\s*=\s*(.+)", l, re.I)
        if m:
            aliases[m.group(1)] = m.group(2)
    lines = [l for l in lines if l.lower() != "complete" and not l.lower().startswith("alias:")]
    if "---" not in lines:
        raise SystemExit(f"{path}: expected a '---' line between the two lists")
    sep = lines.index("---")
    names = [n.strip() for n in " ".join(lines[:sep]).split(",") if n.strip()]
    reqs = [r.strip() for r in " ".join(lines[sep + 1:]).split(",") if r.strip()]
    if len(names) != len(reqs):
        raise SystemExit(f"{path}: {len(names)} services but {len(reqs)} requirements")
    pname = PROF_NAMES[prof]
    recipes, ranks, specs = {}, [], {}
    for name, req in zip(names, reqs):
        m = re.fullmatch(re.escape(pname) + r"(?:\s+(.+?))?\s+(\d+|\?\?)", req)
        if not m:
            raise SystemExit(f"{path}: can't read requirement {req!r} for {name!r}")
        spec = m.group(1)
        skill = None if m.group(2) == "??" else int(m.group(2))
        if name == pname:
            ranks.append(skill)
        elif skill is not None:
            name = aliases.get(name, name)
            recipes[name] = min(skill, recipes.get(name, skill))
            if spec:
                specs[name] = spec
    return recipes, ranks, complete, specs, aliases


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    src, out = sys.argv[1], sys.argv[2]
    blocks = []
    for fn in sorted(os.listdir(src)):
        prof, ext = os.path.splitext(fn)
        if ext != ".txt" or prof not in PROF_NAMES:
            continue
        recipes, ranks, complete, specs, aliases = parse(os.path.join(src, fn), prof)
        spec_rows = "\n".join(f"        [{lua_str(n)}] = {lua_str(sp)}," for n, sp in sorted(specs.items()))
        alias_rows = "\n".join(f"        [{lua_str(k)}] = {lua_str(v)}," for k, v in sorted(aliases.items()))
        rows = "\n".join(f"        [{lua_str(n)}] = {s}," for n, s in sorted(recipes.items(), key=lambda x: (x[1], x[0])))
        # ranks in skill order (unknown "??" last), whatever order the paste was in
        ranks = sorted(ranks, key=lambda r: (r is None, r or 0))
        rank_txt = ", ".join("nil" if r is None else str(r) for r in ranks)
        blocks.append(
            f"D.trainerData.{prof} = {{\n"
            f"    complete = {'true' if complete else 'false'},\n"
            f"    ranks = {{ {rank_txt} }}, -- skill needed to train each next rank\n"
            f"    recipes = {{\n{rows}\n    }},\n"
            + (f"    -- recipes that need a specialization\n    specs = {{\n{spec_rows}\n    }},\n" if specs else "")
            + (f"    -- trainer spell name -> Data/Recipes.lua name\n    aliases = {{\n{alias_rows}\n    }},\n" if aliases else "")
            + "}\n")
        print(f"{prof}: {len(recipes)} recipes ({len(specs)} need a specialization, {len(aliases)} aliases), ranks {ranks}, complete={complete}", file=sys.stderr)
    with open(out, "w", encoding="utf-8") as f:
        f.write("-- GENERATED by Tools/build_trainers.py from Tools/trainer_raw/*.txt (trainer lists from the game).\n")
        f.write("-- recipes: name -> skill needed to learn it from the trainer.\n")
        f.write("local _, ns = ...\nlocal D = ns.Data\n\nD.trainerData = {}\n\n")
        f.write("\n".join(blocks))


if __name__ == "__main__":
    main()
