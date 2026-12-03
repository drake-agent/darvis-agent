#!/usr/bin/env python3
"""darvis-recall.py — eve-side search window for Darvis (memory bridge ③, Alex's decision 2026-09-28).

Darvis (Mac app) asks over ssh; the query arrives on stdin (never argv). Every distilled store is searched
(distilled/*/*.md — judge-gated knowledge only; the raw _inbox is never read). Everything Darvis receives is handed
to ChatGPT (OpenAI); the filter lives here, not in the app, so changing the rule never needs an app deploy.

Visibility rule (Alex's decision 2026-09-28, "증류된 데이터는 전부 다 볼 수 있게" / "열어줘"):
  every distilled record is visible, except a record whose frontmatter says `darvis: hidden` (the opt-out).
  Hidden records are never printed, not even their titles.
  The opt-out fails closed: the tag is read tolerantly (key in any case, spaces around the colon, quotes, a ` #`
  comment, a one-item `[hidden]` or block list), and anything the script cannot read is hidden too: an unknown value,
  a duplicate or indented `darvis:` key, a `darvis:` line in a file without frontmatter or behind an odd line break,
  an unterminated frontmatter, a file that is not UTF-8. Only no tag, `darvis: visible` and `darvis: hot` stay visible. `--explain` shows the
  reason for each hidden record.
  (The default-deny rule of the same morning — `darvis: visible` or a Darvis-sourced claim — was replaced by this.)

`--hot` (bridge ②) prints the small set Darvis keeps in its local memory.json at all times: records tagged
`darvis: hot`, plus promoted records that cite an inbox claim whose source.agent is darvis (facts Alex told Darvis and
the judge-gate promoted). Never hidden records. At most 10, 200 characters each, newest first (schema darvis-hot/1).

Output: one JSON object (schema darvis-recall/1). `--explain` prints every distilled record with its store and
visibility so Alex can audit; `--explain` is for humans, Darvis never calls it. `--wiki DIR` overrides the wiki root
(tests); WIKI_DIR does the same.
Install: ~/.wiki/bin/darvis-recall.py (copy kept in the Darvis repo at scripts/eve/darvis-recall.py).
"""
import glob
import json
import math
import os
import re
import sys
import time

WIKI = os.environ.get("WIKI_DIR") or os.path.expanduser("~/.wiki")
STORES_GLOB = os.path.join("distilled", "*", "*.md")
MAX_RESULTS = 5
TEXT_LIMIT = 300
SCHEMA = "darvis-recall/1"
HOT_SCHEMA = "darvis-hot/1"
HOT_LIMIT = 10
HOT_TEXT_LIMIT = 200


VISIBLE_REASON = "distilled (all visible; opt-out with darvis: hidden)"
DARVIS_KEY = re.compile(r"^(\s*)(?:darvis|\"darvis\"|'darvis')\s*:(.*)$", re.IGNORECASE)
BLOCK_ITEM = re.compile(r"^\s*-\s*(.*)$")
BLANK_OR_COMMENT = re.compile(r"^\s*(#.*)?$")
ODD_BREAKS = set("\r\v\f\x1c\x1d\x1e\x85\u2028\u2029")


def split_frontmatter(text):
    """(frontmatter lines or None, body, problem). Frontmatter needs a first line `---` (trailing spaces allowed) and a
    closing line that is exactly `---`. Lines end at "\n" (an "\r" before it is dropped)."""
    lines = text.split("\n")
    if lines[0].rstrip(" \t\r") != "---":
        return None, text, ""
    lines = [l[:-1] if l.endswith("\r") else l for l in lines]
    for index in range(1, len(lines)):
        if lines[index] == "---":
            return lines[1:index], "\n".join(lines[index + 1:]), ""
    return None, "", "unterminated frontmatter"


def normalise_tag(raw):
    """Value of a `darvis:` tag: cut a ` #` comment outside quotes, strip spaces, one pair of quotes, one pair of [ ]
    (and quotes inside it), lower-case."""
    quote = ""
    for index, char in enumerate(raw):
        if quote:
            if char == quote:
                quote = ""
        elif char in "'\"":
            quote = char
        elif char == "#" and index > 0 and raw[index - 1].isspace():
            raw = raw[:index]
            break
    value = unquote(raw.strip())
    if len(value) >= 2 and value[0] == "[" and value[-1] == "]":
        value = unquote(value[1:-1].strip())
    return value.lower()


def unquote(value):
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
        return value[1:-1].strip()
    return value


def darvis_tag(lines):
    """(normalised value or None when there is no tag, problem). The one parse of `darvis:` for visibility and hot."""
    for line in lines:
        if ODD_BREAKS.intersection(line) and any(DARVIS_KEY.match(piece) for piece in line.splitlines()):
            return None, "unparseable darvis tag"
    hits = [(index, m) for index, m in enumerate(map(DARVIS_KEY.match, lines)) if m]
    if not hits:
        return None, ""
    if len(hits) > 1:
        return None, "duplicate darvis tag"
    index, m = hits[0]
    if m.group(1):
        return None, "unparseable darvis tag"
    value = normalise_tag(m.group(2))
    if value:
        return value, ""
    items = []
    for line in lines[index + 1:]:
        if BLANK_OR_COMMENT.match(line):
            continue
        item = BLOCK_ITEM.match(line)
        if not item:
            break
        items.append(item.group(1))
    if not items:
        return None, "empty darvis tag"
    if len(items) > 1:
        return None, "unparseable darvis tag"
    return normalise_tag(items[0]), ""


def read_frontmatter(lines):
    meta = {}
    for line in lines or []:
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*):\s*(.*)$", line)
        if m:
            meta[m.group(1)] = m.group(2).strip()
    return meta


def load(path):
    """One distilled record: (meta, body, tag value, visible, reason). Anything unreadable is hidden, never a crash."""
    try:
        with open(path, "rb") as handle:
            text = handle.read().decode("utf-8")
    except (OSError, UnicodeDecodeError):
        return {}, "", None, False, "unreadable file"
    if text.startswith("\ufeff"):
        text = text[1:]
    lines, body, problem = split_frontmatter(text)
    if problem:
        return {}, "", None, False, problem
    if lines is None and any(DARVIS_KEY.match(line) for line in text.splitlines()):
        return {}, "", None, False, "darvis tag outside frontmatter"
    flag, problem = darvis_tag(lines or [])
    visible, reason = visibility(flag, problem)
    return read_frontmatter(lines), body, flag, visible, reason


def cites(meta):
    raw = meta.get("cites", "")
    return [c.strip().strip('"').strip("'") for c in raw.strip("[]").split(",") if c.strip()]


def inbox_agents(wiki):
    agents = {}
    for path in glob.glob(os.path.join(wiki, "_inbox", "*-claims.jsonl")):
        try:
            with open(path, encoding="utf-8", errors="replace") as handle:
                for line in handle:
                    try:
                        rec = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(rec, dict) and rec.get("claim_id"):
                        agents[rec["claim_id"]] = (rec.get("source") or {}).get("agent", "")
        except OSError:
            continue
    return agents


def hot_reason(meta, flag, agents):
    if flag == "hot":
        return "darvis: hot"
    darvis_cites = [c for c in cites(meta) if agents.get(c) == "darvis"]
    if darvis_cites:
        return "cites darvis claim " + darvis_cites[0]
    return ""


def hot_facts(wiki):
    agents = inbox_agents(wiki)
    out = []
    for path in sorted(glob.glob(os.path.join(wiki, STORES_GLOB))):
        meta, body, flag, visible, _ = load(path)
        if not visible:
            continue
        reason = hot_reason(meta, flag, agents)
        if not reason:
            continue
        text = body_text(body) or meta.get("title", "").strip('"')
        if not text:
            continue
        store = os.path.basename(os.path.dirname(path))
        out.append({"id": store + "/" + os.path.basename(path)[:-3], "text": text[:HOT_TEXT_LIMIT],
                    "since": (meta.get("promoted_at", "") or "")[:10], "rule": reason})
    out.sort(key=lambda r: r["since"], reverse=True)
    return out[:HOT_LIMIT]


def visibility(flag, problem=""):
    """Fail closed: only no tag, `visible` and `hot` are visible; a problem or any other value hides the record."""
    if problem:
        return False, problem
    if flag is None or flag in ("visible", "hot"):
        return True, VISIBLE_REASON
    if flag == "hidden":
        return False, "darvis: hidden"
    return False, "unparseable darvis tag: " + flag[:40]


def body_text(body):
    lines = [l.strip() for l in body.splitlines() if l.strip() and not l.strip().startswith("<!--")]
    return " ".join(lines)


PARTICLES = ("에서는", "으로는", "에게는", "에서", "으로", "에게", "부터", "까지", "처럼", "보다", "한테", "이나", "이든",
             "은", "는", "이", "가", "을", "를", "의", "에", "도", "로", "와", "과", "만", "나", "께", "요", "야")
STOPWORDS = {"estate", "기록", "기억", "관련", "대해", "대한", "찾아", "찾아봐", "알려", "말해", "있는", "있어", "있으면", "있나",
             "지금", "어때", "어떻게", "무엇", "뭐야", "그거", "이거", "저거", "그것", "이것", "우리", "사용자", "내용", "정보",
             "the", "a", "an", "of", "for", "to", "in", "on", "and", "or", "is", "are", "what", "about", "my", "me", "does", "do"}


def stem(token):
    """Strip one trailing Korean particle so 부산은/부산에서 match 부산. Keeps the token when stripping would leave < 2 chars."""
    for particle in PARTICLES:
        if token.endswith(particle) and len(token) - len(particle) >= 2:
            return token[: -len(particle)]
    return token


def terms(query):
    out = []
    for raw in re.split(r"[\s,.;:!?\"'()\[\]{}<>/|]+", query.lower()):
        if len(raw) < 2:
            continue
        token = stem(raw)
        if token in STOPWORDS or raw in STOPWORDS or len(token) < 2:
            continue
        if token not in out:
            out.append(token)
    return out


def rank(visible, query):
    """Weighted term matching: rarer terms count more (idf), title hits count triple, a term must cover at least half of
    the query, and the best term must be specific (found in at most 30 % of records). A whole-phrase hit adds a bonus."""
    words = terms(query)
    if not words:
        return [], words
    total = len(visible)
    haystacks = [((r["title"] or "").lower(), (r["title"] + " " + r["text"]).lower()) for r in visible]
    df = {w: sum(1 for _, full in haystacks if w in full) for w in words}
    idf = {w: (math.log((total + 1) / (df[w] + 1)) + 1.0) for w in words}
    specific = {w for w in words if df[w] <= max(1, total * 0.3)}
    phrase = " ".join(stem(t) for t in query.lower().split() if len(t) >= 2)
    scored = []
    for rec, (title, full) in zip(visible, haystacks):
        matched = [w for w in words if w in full]
        if not matched or not any(w in specific for w in matched):
            continue
        coverage = len(matched) / len(words)
        if len(words) >= 2 and coverage < 0.5:
            continue
        score = sum(idf[w] * (3.0 if w in title else 1.0) for w in matched)
        if len(words) >= 2 and phrase and phrase in full:
            score += 5.0
        scored.append((coverage, score, rec, matched))
    scored.sort(key=lambda item: (item[0], item[1], item[2]["since"]), reverse=True)
    return scored, words


def records(wiki):
    out = []
    for path in sorted(glob.glob(os.path.join(wiki, STORES_GLOB))):
        meta, body, _, visible, reason = load(path)
        store = os.path.basename(os.path.dirname(path))
        out.append({
            "id": store + "/" + os.path.basename(path)[:-3],
            "store": store,
            "title": meta.get("title", "").strip('"'),
            "text": body_text(body),
            "since": (meta.get("promoted_at", "") or "")[:10],
            "visible": visible,
            "reason": reason,
        })
    return out


def main():
    started = time.time()
    wiki = WIKI
    if "--wiki" in sys.argv:
        wiki = sys.argv[sys.argv.index("--wiki") + 1]
    if "--hot" in sys.argv:
        facts = hot_facts(wiki)
        print(json.dumps({"schema": HOT_SCHEMA, "status": "success", "count": len(facts), "facts": facts,
                          "elapsed_ms": int((time.time() - started) * 1000)}, ensure_ascii=False))
        return 0
    if "--explain" in sys.argv:
        for rec in records(wiki):
            print(("VISIBLE " if rec["visible"] else "hidden  ") + rec["id"] + "  — " + rec["reason"])
        return 0
    query = sys.stdin.read().strip()
    if not query or len(query) > 300:
        print(json.dumps({"schema": SCHEMA, "status": "refused", "reason": "query must be 1-300 characters on stdin"}, ensure_ascii=False))
        return 2
    visible = [r for r in records(wiki) if r["visible"]]
    scored, words = rank(visible, query)
    results = [{"id": r["id"], "store": r["store"], "title": r["title"], "text": r["text"][:TEXT_LIMIT], "since": r["since"],
                "rule": r["reason"], "score": round(score, 2), "matched": matched}
               for _, score, r, matched in scored[:MAX_RESULTS]]
    print(json.dumps({"schema": SCHEMA, "status": "success", "stores": "distilled/*", "query_terms": words,
                      "visible_total": len(visible), "results": results,
                      "elapsed_ms": int((time.time() - started) * 1000)}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
