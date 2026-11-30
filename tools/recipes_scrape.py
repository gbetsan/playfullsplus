#!/usr/bin/env python3
"""Generate PlayfullsPlus/Data/Recipes.lua for Playfulls+ from warcraftmaps.com.

The WoW client only exposes recipes for a profession you have opened, and never
the tiers you have already passed, so the ladder has to be a static table. This
script scrapes the profession index pages (server-rendered HTML, one <tr> per
recipe) and then one page per recipe for the crafted item id and its count.

Usage:
    python tools/recipes_scrape.py --out PlayfullsPlus/Data/Recipes.lua

Exit codes:
    0  wrote the file, every configured profession yielded >= 1 recipe
    1  a configured profession yielded 0 recipes (file is still written)
    2  a profession index page could not be fetched

Only warcraftmaps.com is read. Pages are cached under tmp/recipe-cache/ so a
re-run does not hammer the site; delete that directory to force a refetch.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import html
import os
import re
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone

BASE = "https://warcraftmaps.com"
UA = ("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/131.0 Safari/537.36")

# key -> (display name, warcraftmaps slug). Order is the order written to the file.
PROFESSIONS = [
    ("alchemy", "Alchemy", "alchemy"),
    ("blacksmithing", "Blacksmithing", "blacksmithing"),
    ("cooking", "Cooking", "cooking"),
    ("enchanting", "Enchanting", "enchanting"),
    ("engineering", "Engineering", "engineering"),
    ("firstaid", "First Aid", "first-aid"),
    ("leatherworking", "Leatherworking", "leatherworking"),
    ("mining", "Mining", "mining"),
    ("tailoring", "Tailoring", "tailoring"),
]

WORKERS = 8
RETRIES = 3

ROW_RE = re.compile(r"<tr data-kat=.*?</tr>", re.S)
RECIPE_HREF_RE = re.compile(r'/recipe/(\d+)/([a-z0-9-]+)"')
ROW_NAME_RE = re.compile(r'/recipe/\d+/[a-z0-9-]+"\s+class="q-[a-z]+">([^<]+)</a>')
ROW_SKILL_RE = re.compile(r'data-farge="orange"[^>]*>(\d+)<')
ROW_MAT_RE = re.compile(r'<a class="sections_reagent" href="/item/(\d+)/[^"]*" title="(\d+) [^"]*"')
ROW_LEARNED_RE = re.compile(r'<td class="col-sm">([^<]*)</td>')
ROW_LAST_TD_RE = re.compile(r"</td>\s*</tr>")

PAGE_PROFESSION_RE = re.compile(r"<dt>Profession</dt><dd><a href=\"/professions/([a-z-]+)\"")
PAGE_MAKES_RE = re.compile(r"<dt>Makes</dt><dd>(.*?)</dd>", re.S)
PAGE_MAKES_LINK_RE = re.compile(r'/item/(\d+)/[^"]*"')
PAGE_MAKES_QTY_RE = re.compile(r"(\d+)\s*×")
PAGE_REAGENTS_RE = re.compile(r'<ul class="entity_reagents">(.*?)</ul>', re.S)
PAGE_REAGENT_RE = re.compile(
    r'<li>\s*<span class="entity_qty">(\d+)\s*×</span>.*?<a href="/item/(\d+)/[^"]*"',
    re.S,
)


def fetch(url: str, cache_dir: str, cache_name: str) -> str:
    """GET a URL through the on-disk cache, with retries."""
    path = os.path.join(cache_dir, cache_name)
    if os.path.exists(path):
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    last = None
    for attempt in range(RETRIES):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=45) as resp:
                body = resp.read().decode("utf-8", "replace")
            tmp = path + ".part"
            with open(tmp, "w", encoding="utf-8") as fh:
                fh.write(body)
            os.replace(tmp, path)
            return body
        except (urllib.error.URLError, TimeoutError, OSError) as exc:  # noqa: PERF203
            last = exc
            time.sleep(1.5 * (attempt + 1))
    raise last  # type: ignore[misc]


def text_of(fragment: str) -> str:
    return html.unescape(re.sub(r"<[^>]+>", " ", fragment)).strip()


def parse_index(page: str) -> list[dict]:
    """One dict per <tr>: recipe id, slug, table skill, table mats, learned-from."""
    out = []
    for row in ROW_RE.findall(page):
        href = RECIPE_HREF_RE.search(row)
        if not href:
            continue
        skill = ROW_SKILL_RE.search(row)
        name = ROW_NAME_RE.search(row)
        mats = [{"id": int(i), "n": int(n)} for i, n in ROW_MAT_RE.findall(row)]
        learned = ""
        for candidate in ROW_LEARNED_RE.findall(row):
            if candidate.strip():
                learned = text_of(candidate)
        out.append({
            "id": int(href.group(1)),
            "slug": href.group(2),
            "name": text_of(name.group(1)) if name else href.group(2).replace("-", " "),
            "skill": int(skill.group(1)) if skill else None,
            "mats": mats,
            "learned": learned,
        })
    # A recipe can be listed under more than one category; keep the first.
    seen, unique = set(), []
    for rec in out:
        if rec["id"] in seen:
            continue
        seen.add(rec["id"])
        unique.append(rec)
    return unique


def parse_recipe_page(page: str) -> dict:
    """Item id/count from the 'Makes' row and the authoritative reagent list."""
    makes = PAGE_MAKES_RE.search(page)
    item, count = None, None
    if makes:
        body = makes.group(1)
        links = PAGE_MAKES_LINK_RE.findall(body)
        qty = PAGE_MAKES_QTY_RE.search(body)
        count = int(qty.group(1)) if qty else 1
        if len(links) == 1:
            item = int(links[0])
        elif len(links) > 1:
            item = None  # multiple outputs: no single item id to record
    reagents = PAGE_REAGENTS_RE.search(page)
    mats = []
    if reagents:
        mats = [{"id": int(i), "n": int(n)}
                for n, i in PAGE_REAGENT_RE.findall(reagents.group(1))]
    prof = PAGE_PROFESSION_RE.search(page)
    return {
        "item": item,
        "count": count,
        "mats": mats,
        "profession": prof.group(1) if prof else None,
    }


def collect_profession(key, name, slug, cache_dir, fetched_at):
    index_url = f"{BASE}/professions/{slug}"
    index = fetch(index_url, cache_dir, f"index-{slug}.html")
    rows = parse_index(index)
    stats = {
        "rows": len(rows),
        "no_skill": 0, "no_mats": 0, "mismatch": 0,
        "unresolved": 0, "fetch_error": 0, "wrong_profession": 0,
        "no_item": 0,
    }
    keep = [r for r in rows if r["skill"] is not None]
    stats["no_skill"] = len(rows) - len(keep)

    def one(rec):
        try:
            page = fetch(f"{BASE}/recipe/{rec['id']}/{rec['slug']}",
                         cache_dir, f"recipe-{rec['id']}.html")
        except Exception:
            return rec, None
        return rec, parse_recipe_page(page)

    recipes = []
    with concurrent.futures.ThreadPoolExecutor(WORKERS) as pool:
        for rec, page in pool.map(one, keep):
            if page is None:
                stats["fetch_error"] += 1
                continue
            if page["profession"] and page["profession"] != slug:
                stats["wrong_profession"] += 1
                continue
            # Prefer the recipe page's reagent list; fall back to the index row.
            mats = page["mats"] or rec["mats"]
            if not mats:
                stats["no_mats"] += 1
                continue
            if any(m["id"] <= 0 or m["n"] <= 0 for m in mats):
                stats["unresolved"] += 1
                continue
            if page["mats"] and rec["mats"] and \
                    sorted((m["id"], m["n"]) for m in page["mats"]) != \
                    sorted((m["id"], m["n"]) for m in rec["mats"]):
                stats["mismatch"] += 1
            if page["item"] is None:
                stats["no_item"] += 1
            recipes.append({
                "name": rec["name"],
                "skill": rec["skill"],
                "item": page["item"],
                "count": page["count"] if page["count"] is not None else 1,
                "mats": mats,
                "trainer": "trainer" in rec["learned"].lower()
                           or "with the profession" in rec["learned"].lower(),
            })
    recipes.sort(key=lambda r: (r["skill"], r["name"].lower()))
    return {
        "key": key, "name": name, "source": index_url, "fetched": fetched_at,
        "recipes": recipes, "stats": stats,
    }


# --- Lua emission -----------------------------------------------------------

LUA_ESCAPES = {
    "\\": "\\\\", '"': '\\"', "\n": "\\n", "\r": "\\r", "\t": "\\t",
}


def lua_str(value: str) -> str:
    assert value is not None
    return '"' + "".join(LUA_ESCAPES.get(ch, ch) for ch in value) + '"'


def emit(professions, out_path):
    lines = [
        "-- GENERATED by tools/recipes_scrape.py — do not hand-edit.",
        "-- Source: warcraftmaps.com profession pages (see docs/DATA-SCHEMA.md).",
        "-- Regenerate: python tools/recipes_scrape.py --out PlayfullsPlus/Data/Recipes.lua",
        "",
        "local _, ns = ...",
        "",
        "ns.Data = ns.Data or {}",
        "ns.Data.recipes = {",
    ]
    for prof in professions:
        lines.append(f"  {prof['key']} = {{")
        lines.append(f"    name = {lua_str(prof['name'])},")
        lines.append(f"    source = {lua_str(prof['source'])},")
        lines.append(f"    fetched = {lua_str(prof['fetched'])},")
        lines.append("    recipes = {")
        for rec in prof["recipes"]:
            if not rec["name"] or not isinstance(rec["skill"], int) \
                    or not isinstance(rec["count"], int) or not rec["mats"]:
                raise ValueError(f"incomplete recipe row: {rec!r}")
            mats = ", ".join(f"{{ id = {m['id']}, n = {m['n']} }}" for m in rec["mats"])
            item = "nil" if rec["item"] is None else str(rec["item"])
            extra = ", trainer = true" if rec["trainer"] else ""
            lines.append(
                f"      {{ name = {lua_str(rec['name'])}, skill = {rec['skill']}, "
                f"item = {item}, count = {rec['count']}, mats = {{ {mats} }}{extra} }},"
            )
        lines.append("    },")
        lines.append("  },")
    lines.append("}")
    lines.append("")
    with open(out_path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines))


def main(argv=None):
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ap = argparse.ArgumentParser(
        description="Scrape warcraftmaps.com professions into PlayfullsPlus/Data/Recipes.lua")
    ap.add_argument("--out", default=os.path.join(root, "PlayfullsPlus", "Data", "Recipes.lua"))
    ap.add_argument("--cache", default=os.path.join(root, "tmp", "recipe-cache"))
    args = ap.parse_args(argv)

    os.makedirs(args.cache, exist_ok=True)
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    fetched_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    results, failed = [], False
    for key, name, slug in PROFESSIONS:
        try:
            prof = collect_profession(key, name, slug, args.cache, fetched_at)
        except Exception as exc:
            print(f"  {name:<15} FETCH FAILED: {exc}", file=sys.stderr)
            return 2
        results.append(prof)

    total = 0
    unresolved = 0
    for prof in results:
        n = len(prof["recipes"])
        total += n
        st = prof["stats"]
        unresolved += st["unresolved"]
        dropped = (st["no_skill"] + st["no_mats"] + st["unresolved"]
                   + st["fetch_error"] + st["wrong_profession"])
        print(f"  {prof['name']:<15} {n:>4} recipes  "
              f"(rows {st['rows']}, dropped {dropped}: "
              f"no-skill {st['no_skill']}, no-mats {st['no_mats']}, "
              f"bad-reagent {st['unresolved']}, fetch-error {st['fetch_error']}, "
              f"wrong-profession {st['wrong_profession']}; "
              f"no-item {st['no_item']}, mat-mismatch {st['mismatch']})")
        if n == 0:
            failed = True

    emit(results, args.out)
    print(f"  TOTAL {total} recipes in {len(results)} professions -> {args.out}")
    print(f"  unresolved reagents: {unresolved} (recipes skipped on a missing item id)")
    if failed:
        print("ERROR: at least one profession produced 0 rows", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
