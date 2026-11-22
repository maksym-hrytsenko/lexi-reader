#!/usr/bin/env python3
"""Lexi Reader book preparation tool (standard library only).

Turns a book (EPUB, FB2, TXT, MD, HTML, PDF via PDFKit) into a .lexibook: adapted English
text for a CEFR level, aligned Ukrainian and Russian translations, word glosses and a lexicon.
The language work is done by Claude through the subscription (chat or Claude Code); this
script cuts the book into chunks, builds the prompts, checks every answer and assembles
the result. See docs/TRANSLATION_WORKFLOW.md.

    python3 tools/lexi.py split book.epub                  # → work/<slug>/
    python3 tools/lexi.py system --level B1 --copy         # instructions for the chat
    python3 tools/lexi.py prompt work/<slug> --level B1 --next --copy
    python3 tools/lexi.py save work/<slug> --level B1      # answer from the clipboard
    python3 tools/lexi.py status work/<slug> --level B1
    python3 tools/lexi.py assemble work/<slug> --level B1  # → work/<slug>/<slug>.b1.lexibook
    python3 tools/lexi.py validate book.lexibook
    python3 tools/lexi.py estimate --words 100000
"""
from __future__ import annotations

import argparse
import datetime as _dt
import html
import html.parser
import json
import re
import subprocess
import sys
import unicodedata
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROMPTS = ROOT / "Sources/LexiReaderCore/Resources/Prompts"
CORE_LEXICON = ROOT / "Sources/LexiReaderCore/Resources/core-lexicon.json"
WORK = ROOT / "work"

FORMAT = "lexi-book"
VERSION = 1
LEVELS = ["A2", "B1", "B2", "C1", "original"]
DEFAULT_CHUNK_WORDS = 450
MAX_CHAPTER_WORDS = 6000

# Keep in sync with LexiBookValidator.functionWords (Swift).
FUNCTION_WORDS = set("""
a an the and or but if of to in on at by for with from as is are was were be been am i you he she it we they me
him her us them my your his its our their this that these those not no do does did have has had will would can
could so than then there here what who which when where how all s t d ll m re ve
""".split())
PROMPT_FUNCTION_WORDS = sorted(FUNCTION_WORDS - {"s", "t", "d", "ll", "m", "re", "ve"})
POS = {"noun", "verb", "adjective", "adverb", "pronoun", "preposition", "conjunction", "determiner", "numeral",
       "interjection", "phrasal verb", "idiom", "phrase"}

WORD_RE = re.compile(r"[^\W_]+(?:['’\-][^\W_]+)*", re.UNICODE)


class LexiError(SystemExit):
    def __init__(self, message: str):
        super().__init__(f"✗ {message}")


def info(message: str) -> None:
    print(f"▸ {message}")


def count_words(text: str) -> int:
    return len(WORD_RE.findall(text))


def slugify(text: str) -> str:
    table = {"а": "a", "б": "b", "в": "v", "г": "h", "ґ": "g", "д": "d", "е": "e", "є": "ie", "ж": "zh", "з": "z",
             "и": "y", "і": "i", "ї": "i", "й": "i", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p",
             "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f", "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh",
             "щ": "shch", "ь": "", "ю": "iu", "я": "ia", "ё": "e", "ы": "y", "э": "e", "ъ": ""}
    text = "".join(table.get(c, c) for c in text.lower())
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode()
    slug = re.sub(r"[^a-z0-9]+", "-", text).strip("-")
    return slug[:60].strip("-") or "book"


def detect_language(text: str) -> str:
    """Rough uk/ru/en detection by characteristic letters."""
    sample = text[:20000].lower()
    cyrillic = sum(1 for c in sample if "а" <= c <= "я" or c in "іїєґёыэъ")
    latin = sum(1 for c in sample if "a" <= c <= "z")
    if cyrillic < latin:
        return "en"
    uk = sum(sample.count(c) for c in "іїєґ")
    ru = sum(sample.count(c) for c in "ыэъё")
    return "uk" if uk >= ru else "ru"


# --------------------------------------------------------------------------- readers

class _Blocks(html.parser.HTMLParser):
    BLOCK = {"p", "div", "li", "blockquote", "br", "tr", "section", "article", "dd", "dt", "pre", "table", "hr"}
    SKIP = {"head", "script", "style", "svg", "nav", "title"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.blocks: list[tuple[str, str]] = []
        self.buffer: list[str] = []
        self.heading = False
        self.skip = 0

    def flush(self):
        text = " ".join("".join(self.buffer).split())
        if text:
            self.blocks.append(("heading" if self.heading else "text", text))
        self.buffer = []

    def handle_starttag(self, tag, attrs):
        tag = tag.split(":")[-1]
        if tag in self.SKIP:
            self.skip += 1
        elif re.fullmatch(r"h[1-6]", tag):
            self.flush()
            self.heading = True
        elif tag in self.BLOCK:
            self.flush()

    def handle_endtag(self, tag):
        tag = tag.split(":")[-1]
        if tag in self.SKIP:
            self.skip = max(0, self.skip - 1)
        elif re.fullmatch(r"h[1-6]", tag):
            self.flush()
            self.heading = False
        elif tag in self.BLOCK:
            self.flush()

    def handle_data(self, data):
        if not self.skip:
            self.buffer.append(data)

    def close(self):
        super().close()
        self.flush()


def html_blocks(markup: str) -> list[tuple[str, str]]:
    parser = _Blocks()
    parser.feed(markup)
    parser.close()
    return parser.blocks


def decode_text(data: bytes) -> str:
    for bom, enc in ((b"\xef\xbb\xbf", "utf-8-sig"), (b"\xff\xfe", "utf-16"), (b"\xfe\xff", "utf-16")):
        if data.startswith(bom):
            return data.decode(enc)
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return data.decode("cp1251", errors="replace")


def local(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def read_epub(path: Path) -> dict:
    with zipfile.ZipFile(path) as z:
        container = ET.fromstring(z.read("META-INF/container.xml"))
        opf_path = next(e.get("full-path") for e in container.iter() if local(e.tag) == "rootfile")
        opf = ET.fromstring(z.read(opf_path))
        base = str(Path(opf_path).parent) if "/" in opf_path else ""

        def first(name):
            return next((e.text or "" for e in opf.iter() if local(e.tag) == name), "").strip()

        title, language = first("title"), first("language")[:2].lower()
        author = ", ".join((e.text or "").strip() for e in opf.iter() if local(e.tag) == "creator" and e.text)
        manifest = {e.get("id"): e for e in opf.iter() if local(e.tag) == "item"}
        spine = [manifest[e.get("idref")].get("href") for e in opf.iter()
                 if local(e.tag) == "itemref" and e.get("idref") in manifest]

        def join(href):
            parts = []
            for part in ((base + "/" if base else "") + href).split("/"):
                if part == "..":
                    parts and parts.pop()
                elif part not in ("", "."):
                    parts.append(part)
            return "/".join(parts)

        names = {n.lower(): n for n in z.namelist()}
        toc: dict[str, str] = {}
        nav = next((e for e in manifest.values() if "nav" in (e.get("properties") or "")), None)
        if nav is not None:
            nav_html = decode_text(z.read(names[join(nav.get("href")).lower()]))
            nav_dir = str(Path(nav.get("href")).parent) if "/" in nav.get("href") else ""
            for href, label in re.findall(r'<a[^>]*href="([^"#]+)[^"]*"[^>]*>(.*?)</a>', nav_html, re.S | re.I):
                label = " ".join(html.unescape(re.sub(r"<[^>]+>", "", label)).split())
                toc.setdefault(str(Path(nav_dir, href)) if nav_dir else href, label)

        chapters = []
        for href in spine:
            key = join(href).lower()
            if key not in names:
                continue
            blocks = html_blocks(decode_text(z.read(names[key])))
            if not any(kind == "text" for kind, _ in blocks):
                continue
            chapter_title = toc.get(href)
            if blocks and blocks[0][0] == "heading":
                chapter_title = chapter_title or blocks[0][1]
                if blocks[0][1] == chapter_title:
                    blocks = blocks[1:]
            chapters.append({"title": chapter_title, "blocks": blocks})
    return {"title": title, "author": author or None, "language": language or None, "chapters": chapters}


def read_fb2(data: bytes) -> dict:
    root = ET.fromstring(data)

    def text_of(element) -> str:
        return " ".join("".join(element.itertext()).split())

    info_el = next((e for e in root.iter() if local(e.tag) == "title-info"), None)
    title = author = language = None
    if info_el is not None:
        for e in info_el:
            name = local(e.tag)
            if name == "book-title":
                title = text_of(e)
            elif name == "lang":
                language = text_of(e)
            elif name == "author" and author is None:
                parts = [text_of(x) for x in e if local(x.tag) in ("first-name", "last-name")]
                author = " ".join(p for p in parts if p) or None

    chapters: list[dict] = []

    def blocks_of(element, nested=True):
        out = []
        for child in element:
            name = local(child.tag)
            if name in ("p", "v", "text-author") and text_of(child):
                out.append(("text", text_of(child)))
            elif name == "subtitle" and text_of(child):
                out.append(("heading", text_of(child)))
            elif name in ("title", "image", "binary"):
                continue
            elif name == "section":
                if nested:
                    out += blocks_of(child)
            else:
                out += blocks_of(child, nested)
        return out

    def collect(section):
        title_el = next((c for c in section if local(c.tag) == "title"), None)
        section_title = ". ".join(text_of(p) for p in title_el if text_of(p)) if title_el is not None else None
        nested = [c for c in section if local(c.tag) == "section"]
        if not nested:
            chapters.append({"title": section_title, "blocks": blocks_of(section)})
        else:
            own = blocks_of(section, nested=False)
            if own:
                chapters.append({"title": section_title, "blocks": own})
            for child in nested:
                collect(child)

    for body in (e for e in root if local(e.tag) == "body" and e.get("name") is None):
        sections = [c for c in body if local(c.tag) == "section"]
        if not sections:
            chapters.append({"title": None, "blocks": blocks_of(body)})
        for section in sections:
            collect(section)
    return {"title": title, "author": author, "language": language, "chapters": chapters}


CHAPTER_RE = re.compile(
    r"^\s*((chapter|part|book|prologue|epilogue|глава|розділ|частина|часть|пролог|епілог|эпилог)\b.{0,80}"
    r"|[IVXLC]{1,7}\.?|\d{1,3}\.?|#{1,3} .{1,80})\s*$", re.I)


def read_text(text: str, title: str) -> dict:
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    lines = text.split("\n")
    has_blank = any(not line.strip() for line in lines)
    chapters, blocks, buffer, current = [], [], [], None

    def flush_paragraph():
        nonlocal buffer
        joined = " ".join(" ".join(buffer).split())
        if joined:
            blocks.append(("text", joined))
        buffer = []

    def flush_chapter():
        nonlocal blocks
        flush_paragraph()
        if blocks or current:
            chapters.append({"title": current, "blocks": blocks})
        blocks = []

    for raw in lines:
        line = raw.strip()
        if not line:
            flush_paragraph()
            continue
        if len(line) <= 80 and CHAPTER_RE.match(line):
            flush_chapter()
            current = line.lstrip("# ").strip()
            continue
        buffer.append(line)
        if not has_blank:
            flush_paragraph()
    flush_chapter()
    return {"title": title, "author": None, "language": None, "chapters": chapters}


def read_pdf(path: Path) -> dict:
    """PDF text via PDFKit (macOS): tools/pdf2txt.swift."""
    script = ROOT / "tools/pdf2txt.swift"
    result = subprocess.run(["swift", str(script), str(path)], capture_output=True, text=True)
    if result.returncode != 0:
        raise LexiError(f"PDF extraction failed: {result.stderr.strip()[:300]}")
    return read_text(result.stdout, path.stem)


def read_book(path: Path) -> dict:
    suffix = path.suffix.lower()
    if suffix == ".epub":
        return read_epub(path)
    if suffix == ".fb2":
        return read_fb2(path.read_bytes())
    if suffix == ".zip":
        with zipfile.ZipFile(path) as z:
            fb2 = next((n for n in z.namelist() if n.lower().endswith(".fb2")), None)
            if fb2:
                return read_fb2(z.read(fb2))
        return read_epub(path)
    if suffix in (".txt", ".md", ".text"):
        return read_text(decode_text(path.read_bytes()), path.stem)
    if suffix in (".html", ".htm", ".xhtml"):
        markup = decode_text(path.read_bytes())
        chapters, current = [], {"title": None, "blocks": []}
        for kind, text in html_blocks(markup):
            if kind == "heading":
                if current["blocks"]:
                    chapters.append(current)
                current = {"title": text, "blocks": []}
            else:
                current["blocks"].append((kind, text))
        if current["blocks"]:
            chapters.append(current)
        return {"title": path.stem, "author": None, "language": None, "chapters": chapters}
    if suffix == ".pdf":
        return read_pdf(path)
    raise LexiError(f"unsupported format {suffix}")


def split_long(chapters: list[dict]) -> list[dict]:
    result = []
    for chapter in chapters:
        words = sum(count_words(t) for _, t in chapter["blocks"])
        if words <= MAX_CHAPTER_WORDS:
            result.append(chapter)
            continue
        part, part_words, index = [], 0, 1
        for block in chapter["blocks"]:
            part.append(block)
            part_words += count_words(block[1])
            if part_words >= max(MAX_CHAPTER_WORDS // 2, 2500):
                base = chapter["title"]
                result.append({"title": (base if index == 1 else f"{base} ({index})") if base else None, "blocks": part})
                part, part_words, index = [], 0, index + 1
        if part:
            base = chapter["title"]
            result.append({"title": (base if index == 1 else f"{base} ({index})") if base else None, "blocks": part})
    return result


# --------------------------------------------------------------------------- work directory

def load_json(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


def write_json(path: Path, value, compact=False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    if compact:
        text = json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)
    else:
        text = json.dumps(value, ensure_ascii=False, indent=1, sort_keys=False)
    path.write_text(text + "\n", encoding="utf-8")


def plan_chunks(source: dict, words_per_chunk: int) -> list[dict]:
    chunks, lines, ids, starts, words = [], [], [], [], 0

    def emit():
        nonlocal lines, ids, starts, words
        if ids:
            chunks.append({"id": f"{len(chunks) + 1:03d}", "paragraphs": ids, "chapters": starts,
                           "words": words, "source": "\n\n".join(lines)})
        lines, ids, starts, words = [], [], [], 0

    for chapter in source["chapters"]:
        title_pending = True
        for p in chapter["paragraphs"]:
            n = count_words(p["text"])
            if words and words + n > words_per_chunk:
                emit()
            if title_pending:
                lines.append(f"## {chapter['id']}: {chapter['title']}")
                starts.append(chapter["id"])
                title_pending = False
            tag = p["id"] if p["kind"] == "text" else f"{p['id']}|{p['kind']}"
            lines.append(f"[{tag}] {p['text']}")
            ids.append(p["id"])
            words += n
    emit()
    return chunks


def cmd_split(args) -> None:
    path = Path(args.book).expanduser()
    if not path.exists():
        raise LexiError(f"no such file: {path}")
    raw = read_book(path)
    chapters = split_long([c for c in raw["chapters"] if c["blocks"]])
    if not chapters:
        raise LexiError("no text found")
    title = (args.title or raw.get("title") or path.stem).strip()
    sample = " ".join(t for c in chapters[:5] for _, t in c["blocks"][:40])
    language = args.lang or detect_language(sample)
    work_id = args.id or slugify(title + (" " + raw["author"] if raw.get("author") else ""))
    source = {"workID": work_id, "title": title, "author": raw.get("author"), "language": language, "chapters": []}
    for ci, chapter in enumerate(chapters, 1):
        cid = f"c{ci}"
        source["chapters"].append({
            "id": cid,
            "title": (chapter["title"] or str(ci)).strip(),
            "paragraphs": [{"id": f"{cid}.p{pi}", "kind": kind, "text": text}
                           for pi, (kind, text) in enumerate(chapter["blocks"], 1)],
        })
    out = Path(args.out).expanduser() if args.out else WORK / work_id
    out.mkdir(parents=True, exist_ok=True)
    write_json(out / "source.json", source)
    chunks = plan_chunks(source, args.words)
    write_json(out / "plan.json", {"wordsPerChunk": args.words,
                                   "chunks": [{k: v for k, v in c.items() if k != "source"} for c in chunks]})
    chunk_dir = out / "chunks"
    chunk_dir.mkdir(exist_ok=True)
    for old in chunk_dir.glob("*.md"):
        old.unlink()
    for chunk in chunks:
        (chunk_dir / f"{chunk['id']}.md").write_text(chunk["source"] + "\n", encoding="utf-8")
    total = sum(c["words"] for c in chunks)
    info(f"{title} — {language}, {len(source['chapters'])} chapters, {total:,} words → {len(chunks)} chunks")
    info(f"work directory: {out}")


def work_dir(path: str) -> Path:
    directory = Path(path).expanduser()
    if not (directory / "source.json").exists():
        candidate = WORK / path
        if (candidate / "source.json").exists():
            return candidate
        raise LexiError(f"{directory} has no source.json (run split first)")
    return directory


def load_plan(directory: Path) -> tuple[dict, list[dict]]:
    source = load_json(directory / "source.json")
    plan = load_json(directory / "plan.json")
    sources = {}
    for f in (directory / "chunks").glob("*.md"):
        sources[f.stem] = f.read_text(encoding="utf-8").strip()
    chunks = [dict(c, source=sources.get(c["id"], "")) for c in plan["chunks"]]
    return source, chunks


def results_dir(directory: Path, level: str) -> Path:
    return directory / "results" / level.lower()


def done_ids(directory: Path, level: str) -> set[str]:
    return {f.stem for f in results_dir(directory, level).glob("*.json")}


def known_keys(directory: Path, before: str | None = None) -> list[str]:
    """Lexicon keys already produced (all levels), in order of appearance."""
    keys: dict[str, None] = {}
    for level_dir in sorted((directory / "results").glob("*")):
        for f in sorted(level_dir.glob("*.json")):
            for key in load_json(f).get("lexicon", {}):
                keys.setdefault(key.lower(), None)
    return list(keys)


# --------------------------------------------------------------------------- prompts

def template(name: str) -> str:
    return (PROMPTS / f"{name}.md").read_text(encoding="utf-8")


def fill(text: str, values: dict) -> str:
    for key, value in values.items():
        text = text.replace("{{" + key + "}}", value)
    return text


def level_guide(level: str) -> str:
    sections, current = {}, None
    for line in template("levels").splitlines():
        if line.startswith("## "):
            current = line[3:].strip()
            sections[current] = []
        elif current:
            sections[current].append(line)
    return "\n".join(sections.get(level, sections["B1"])).strip()


LANG_NAMES = {"en": "English", "uk": "Ukrainian", "ru": "Russian"}


def system_prompt(level: str, source_language: str) -> str:
    if source_language == "en":
        task = ("Take the English text as it is, split it into sentences, and add Ukrainian and Russian translations, "
                "word glosses and lexicon entries.") if level == "original" else (
            "Rewrite the English text for the target level, then add Ukrainian and Russian translations, word glosses "
            "and lexicon entries.")
    else:
        task = (f"Translate the {LANG_NAMES[source_language]} text into English adapted to the target level, then add "
                "Ukrainian and Russian translations of your English sentences, word glosses and lexicon entries.")
    return fill(template("adapt-system"), {
        "TASK": task, "LEVEL": level, "LEVEL_GUIDE": level_guide(level),
        "FUNCTION_WORDS": ", ".join(PROMPT_FUNCTION_WORDS),
    })


def chunk_prompt(source: dict, chunk: dict, level: str, keys: list[str]) -> str:
    return fill(template("adapt-chunk"), {
        "CHUNK_ID": chunk["id"], "TITLE": source["title"], "SOURCE_LANGUAGE_NAME": LANG_NAMES[source["language"]],
        "LEVEL": level, "KNOWN_KEYS": "\n".join(keys) if keys else "(none yet)", "SOURCE": chunk["source"],
    })


def output(text: str, copy: bool, out: str | None) -> None:
    if out:
        Path(out).write_text(text, encoding="utf-8")
        info(f"written to {out}")
    if copy:
        subprocess.run(["pbcopy"], input=text.encode("utf-8"), check=True)
        info(f"copied to the clipboard ({len(text):,} characters)")
    if not copy and not out:
        print(text)


def check_level(level: str) -> str:
    normalized = "original" if level.lower() == "original" else level.upper()
    if normalized not in LEVELS:
        raise LexiError(f"level must be one of {', '.join(LEVELS)}")
    return normalized


def cmd_system(args) -> None:
    level = check_level(args.level)
    language = args.source_lang
    if args.dir:
        language = load_json(work_dir(args.dir) / "source.json")["language"]
    output(system_prompt(level, language), args.copy, args.out)


def pick_chunk(chunks: list[dict], directory: Path, level: str, chunk_id: str | None, next_: bool) -> dict:
    if chunk_id:
        chunk = next((c for c in chunks if c["id"] == chunk_id.zfill(3)), None)
        if not chunk:
            raise LexiError(f"no chunk {chunk_id}")
        return chunk
    done = done_ids(directory, level)
    chunk = next((c for c in chunks if c["id"] not in done), None)
    if chunk is None:
        raise LexiError("all chunks are done — run assemble")
    return chunk


def cmd_prompt(args) -> None:
    level = check_level(args.level)
    directory = work_dir(args.dir)
    source, chunks = load_plan(directory)
    chunk = pick_chunk(chunks, directory, level, args.chunk, args.next)
    text = chunk_prompt(source, chunk, level, known_keys(directory))
    if args.with_system:
        text = system_prompt(level, source["language"]) + "\n\n---\n\n" + text
    info(f"chunk {chunk['id']} of {len(chunks)} ({chunk['words']} words)")
    output(text, args.copy, args.out)


# --------------------------------------------------------------------------- checking answers

def extract_json(text: str) -> dict:
    start, end = text.find("{"), text.rfind("}")
    if start < 0 or end <= start:
        raise LexiError("no JSON object in the answer")
    try:
        return json.loads(text[start:end + 1])
    except json.JSONDecodeError as error:
        raise LexiError(f"invalid JSON: {error}")


def find_word(needle: str, text: str, start: int) -> tuple[int, int] | None:
    pattern = re.compile(r"(?<![^\W_])" + re.escape(needle) + r"(?![^\W_])", re.I)
    match = pattern.search(text, start) or pattern.search(text)
    return (match.start(), match.end()) if match else None


def match_glosses(glosses: list, sentence: str) -> list[tuple[list, tuple[int, int]]]:
    cursor, matches = 0, []
    for gloss in glosses:
        surface = gloss[0] if gloss else ""
        for candidate in (surface, surface.split(" ")[0] if surface else ""):
            if not candidate:
                continue
            found = find_word(candidate, sentence, cursor)
            if found:
                matches.append((gloss, found))
                cursor = max(cursor, found[1])
                break
    return matches


def check_sentence(where: str, sentence: dict, translations: list[str], glossed: bool, lexicon_keys,
                   errors: list, stats: dict) -> None:
    en = (sentence.get("en") or "").strip()
    if not en:
        errors.append(f"{where}: empty English text")
    for lang in translations:
        if not (sentence.get(lang) or "").strip():
            errors.append(f"{where}: missing '{lang}' translation")
    if not glossed:
        return
    glosses = sentence.get("g") or []
    matches = match_glosses(glosses, en)
    matched = [m[0] for m in matches]
    for gloss in glosses:
        if not isinstance(gloss, list) or len(gloss) != 4:
            errors.append(f"{where}: gloss must be [surface, key, uk, ru]: {gloss!r}")
            continue
        surface, key, uk, ru = gloss
        if not uk or not ru:
            errors.append(f"{where}: gloss '{surface}' needs uk and ru")
        if key:
            if "|" not in key:
                errors.append(f"{where}: gloss key '{key}' must be 'lemma|pos'")
            elif key.split("|", 1)[1] not in POS:
                errors.append(f"{where}: unknown part of speech in '{key}'")
            elif lexicon_keys is not None and key.lower() not in lexicon_keys:
                errors.append(f"{where}: '{key}' has no lexicon entry")
        if gloss not in matched:
            errors.append(f"{where}: gloss '{surface}' not found in the sentence")
    covered = [span for _, span in matches]
    for word in WORD_RE.finditer(en):
        lower = word.group().lower()
        if lower in FUNCTION_WORDS or word.group().isdigit():
            continue
        stats["content"] += 1
        if any(s < word.end() and word.start() < e for s, e in covered):
            stats["glossed"] += 1
        else:
            stats.setdefault("unglossed", []).append(word.group())


def check_lexicon(lexicon: dict, errors: list, where="lexicon") -> None:
    for key, entry in lexicon.items():
        if not isinstance(entry, dict):
            errors.append(f"{where} '{key}': not an object")
            continue
        expected = f"{(entry.get('lemma') or '').lower()}|{(entry.get('pos') or '').lower()}"
        if key.lower() != expected:
            errors.append(f"{where} '{key}': key must be '{expected}'")
        if not entry.get("uk") or not entry.get("ru"):
            errors.append(f"{where} '{key}': needs uk and ru")


def check_chunk(result: dict, chunk: dict, previous_keys: set[str]) -> tuple[list[str], list[str], dict]:
    errors, warnings = [], []
    stats = {"content": 0, "glossed": 0}
    ids = [p.get("id") for p in result.get("paragraphs", [])]
    missing = [i for i in chunk["paragraphs"] if i not in ids]
    extra = [i for i in ids if i not in chunk["paragraphs"]]
    if missing:
        errors.append(f"missing paragraphs: {', '.join(missing)}")
    if extra:
        errors.append(f"unexpected paragraphs: {', '.join(map(str, extra))}")
    if not missing and not extra and ids != chunk["paragraphs"]:
        errors.append("paragraph order differs from the source")
    titles = {c.get("id"): c.get("title", {}) for c in result.get("chapters") or []}
    for cid in chunk["chapters"]:
        title = titles.get(cid) or {}
        if not all(title.get(lang) for lang in ("en", "uk", "ru")):
            errors.append(f"chapter {cid}: title needs en, uk and ru")
    lexicon = {k.lower(): v for k, v in (result.get("lexicon") or {}).items()}
    check_lexicon(lexicon, errors)
    keys = previous_keys | set(lexicon)
    for paragraph in result.get("paragraphs", []):
        sentences = paragraph.get("sentences") or []
        if not sentences:
            errors.append(f"{paragraph.get('id')}: no sentences")
        for index, sentence in enumerate(sentences, 1):
            check_sentence(f"{paragraph.get('id')}.s{index}", sentence, ["uk", "ru"], True, keys, errors, stats)
    if stats["content"]:
        coverage = stats["glossed"] / stats["content"]
        if coverage < 0.9:
            sample = ", ".join(sorted(set(stats.get("unglossed", [])))[:15])
            errors.append(f"only {coverage:.0%} of content words have glosses; missing e.g.: {sample}")
        elif coverage < 0.97:
            warnings.append(f"{coverage:.0%} of content words glossed")
    return errors, warnings, stats


def read_answer(args) -> str:
    if args.file:
        return Path(args.file).read_text(encoding="utf-8")
    if args.stdin:
        return sys.stdin.read()
    return subprocess.run(["pbpaste"], capture_output=True, check=True).stdout.decode("utf-8")


def cmd_save(args) -> None:
    level = check_level(args.level)
    directory = work_dir(args.dir)
    source, chunks = load_plan(directory)
    result = extract_json(read_answer(args))
    chunk_id = (args.chunk or result.get("chunk") or "").zfill(3)
    chunk = next((c for c in chunks if c["id"] == chunk_id), None)
    if chunk is None:
        raise LexiError(f"unknown chunk '{chunk_id}' (pass --chunk)")
    previous = set(known_keys(directory)) - {k.lower() for k in (result.get("lexicon") or {})}
    errors, warnings, stats = check_chunk(result, chunk, previous)
    for warning in warnings:
        print(f"  ! {warning}")
    if errors and not args.force:
        for error in errors[:40]:
            print(f"  ✗ {error}")
        if len(errors) > 40:
            print(f"  … and {len(errors) - 40} more")
        raise LexiError(f"chunk {chunk_id}: {len(errors)} problems — ask for a corrected answer (or --force)")
    result["chunk"] = chunk_id
    result["lexicon"] = {k.lower(): v for k, v in (result.get("lexicon") or {}).items()}
    write_json(results_dir(directory, level) / f"{chunk_id}.json", result)
    done = len(done_ids(directory, level))
    info(f"saved chunk {chunk_id} ({stats['glossed']}/{stats['content']} words glossed) — {done}/{len(chunks)} done")


def cmd_status(args) -> None:
    level = check_level(args.level)
    directory = work_dir(args.dir)
    source, chunks = load_plan(directory)
    done = done_ids(directory, level)
    words_done = sum(c["words"] for c in chunks if c["id"] in done)
    total = sum(c["words"] for c in chunks)
    pending = [c["id"] for c in chunks if c["id"] not in done]
    info(f"{source['title']} [{level}]: {len(done)}/{len(chunks)} chunks, {words_done:,}/{total:,} words")
    if pending:
        info(f"next: {pending[0]}" + (f" (pending: {', '.join(pending[:10])}{'…' if len(pending) > 10 else ''})"))
    else:
        info("all chunks done — run assemble")


# --------------------------------------------------------------------------- assembling and validating

def assemble(directory: Path, level: str, model: str, method: str) -> dict:
    source, chunks = load_plan(directory)
    paragraphs, titles, lexicon, book_titles = {}, {}, {}, {}
    rdir = results_dir(directory, level)
    for chunk in chunks:
        path = rdir / f"{chunk['id']}.json"
        if not path.exists():
            raise LexiError(f"chunk {chunk['id']} has no result yet (status shows what is left)")
        result = load_json(path)
        for p in result.get("paragraphs", []):
            paragraphs.setdefault(p["id"], p)
        for c in result.get("chapters") or []:
            titles.setdefault(c["id"], c.get("title") or {})
        for key, entry in (result.get("lexicon") or {}).items():
            lexicon.setdefault(key.lower(), entry)
        if result.get("book"):
            book_titles = result["book"]
    # Lexicon entries produced at other levels of the same work are valid too.
    for other in (directory / "results").glob("*"):
        for f in other.glob("*.json"):
            for key, entry in (load_json(f).get("lexicon") or {}).items():
                lexicon.setdefault(key.lower(), entry)

    chapters = []
    for chapter in source["chapters"]:
        title = dict(titles.get(chapter["id"]) or {})
        title.setdefault("en", chapter["title"])
        chapter_paragraphs = []
        for p in chapter["paragraphs"]:
            if p["id"] not in paragraphs:
                raise LexiError(f"paragraph {p['id']} is missing")
            item = paragraphs[p["id"]]
            out = {"id": item["id"], "sentences": item["sentences"]}
            if item.get("kind", "text") != "text":
                out["kind"] = item["kind"]
            chapter_paragraphs.append(out)
        chapters.append({"id": chapter["id"], "title": title, "paragraphs": chapter_paragraphs})

    used = {g[1].lower() for c in chapters for p in c["paragraphs"] for s in p["sentences"] for g in s.get("g") or []
            if len(g) > 1 and g[1]}
    title = dict(book_titles.get("title") or {})
    title.setdefault(source["language"], source["title"])
    title.setdefault("en", source["title"])
    author = book_titles.get("author") or ({source["language"]: source["author"]} if source.get("author") else None)
    work = {"id": source["workID"], "title": title, "originalLanguage": source["language"]}
    if author:
        work["author"] = author
    return {
        "format": FORMAT, "version": VERSION,
        "work": work,
        "edition": {"level": level, "language": "en", "translations": ["uk", "ru"], "glossed": True,
                    "producedBy": {"method": method, "model": model, "date": _dt.date.today().isoformat(),
                                   "source": source["title"]}},
        "chapters": chapters,
        "lexicon": {k: v for k, v in sorted(lexicon.items()) if k in used},
    }


def validate_book(book: dict) -> tuple[list[str], list[str], dict]:
    errors, warnings = [], []
    stats = {"content": 0, "glossed": 0}
    if book.get("format") != FORMAT:
        errors.append(f"format must be '{FORMAT}'")
    if book.get("version", 0) > VERSION:
        errors.append(f"version {book.get('version')} is newer than {VERSION}")
    work, edition = book.get("work") or {}, book.get("edition") or {}
    if not work.get("id") or work["id"] != slugify(work["id"]):
        errors.append("work.id must be a lowercase slug")
    if not (work.get("title") or {}).get("en"):
        errors.append("work.title.en is required")
    level = edition.get("level")
    if level not in LEVELS and level not in ("A1", "C2"):
        errors.append(f"edition.level '{level}' is not valid")
    translations = edition.get("translations") or []
    glossed = bool(edition.get("glossed"))
    lexicon = {k.lower(): v for k, v in (book.get("lexicon") or {}).items()}
    check_lexicon(lexicon, errors)
    seen = set()
    for chapter in book.get("chapters") or []:
        for lang in translations:
            if not (chapter.get("title") or {}).get(lang):
                warnings.append(f"chapter {chapter.get('id')}: no '{lang}' title")
        for p in chapter.get("paragraphs") or []:
            if p.get("id") in seen:
                errors.append(f"duplicate paragraph id {p.get('id')}")
            seen.add(p.get("id"))
            if not p.get("sentences"):
                errors.append(f"{p.get('id')}: no sentences")
            for i, s in enumerate(p.get("sentences") or [], 1):
                check_sentence(f"{p.get('id')}.s{i}", s, translations, glossed, set(lexicon), errors, stats)
    if not book.get("chapters"):
        errors.append("no chapters")
    if glossed and stats["content"]:
        coverage = stats["glossed"] / stats["content"]
        stats["coverage"] = coverage
        if coverage < 0.9:
            warnings.append(f"only {coverage:.0%} of content words have glosses")
    return errors, warnings, stats


def report(errors: list[str], warnings: list[str], stats: dict) -> None:
    for warning in warnings[:20]:
        print(f"  ! {warning}")
    for error in errors[:60]:
        print(f"  ✗ {error}")
    if len(errors) > 60:
        print(f"  … and {len(errors) - 60} more")
    if "coverage" in stats:
        info(f"gloss coverage: {stats['coverage']:.1%} of {stats['content']:,} content words")


def cmd_assemble(args) -> None:
    level = check_level(args.level)
    directory = work_dir(args.dir)
    book = assemble(directory, level, args.model, args.method)
    errors, warnings, stats = validate_book(book)
    report(errors, warnings, stats)
    if errors and not args.force:
        raise LexiError(f"{len(errors)} problems — fix the chunk results (or --force)")
    out = Path(args.out) if args.out else directory / f"{book['work']['id']}.{level.lower()}.lexibook"
    write_json(out, book, compact=True)
    words = sum(count_words(s["en"]) for c in book["chapters"] for p in c["paragraphs"] for s in p["sentences"])
    info(f"{out} — {len(book['chapters'])} chapters, {words:,} English words, {len(book['lexicon']):,} lexicon entries, "
         f"{out.stat().st_size / 1_048_576:.1f} MB")
    info("import it: AirDrop / Files → Lexi Reader, or the + button in the library")


def cmd_validate(args) -> None:
    path = Path(args.path)
    book = load_json(path)
    errors, warnings, stats = validate_book(book)
    report(errors, warnings, stats)
    if errors:
        raise LexiError(f"{len(errors)} problems")
    info("valid")


# --------------------------------------------------------------------------- cost estimate

# USD per 1M tokens: input, cache read, output, batch discount available (November 2026 list prices).
PRICES = {
    "Claude Fable 5.2": (8, 0.20, 40, True),
    "Claude Opus 5.5": (4, 0.20, 20, True),
    "Claude Sonnet 5.5": (2, 0.10, 10, True),
    "Claude Haiku 5.5": (0.10, 0.01, 0.50, True),
    "GPT-6.1 Sol": (2, 0.10, 10, True),
    "Gemini 3.8 Flash": (0.75, 0.075, 3.75, True),
    "DeepSeek Flash": (0.15, 0.003, 0.60, False),
}
LEVEL_LENGTH = {"A2": 0.8, "B1": 0.95, "B2": 1.05, "C1": 1.15, "original": 1.1}


def estimate(words: int, level: str, prices: tuple, batch: bool) -> float:
    """Tokens per source word: input ≈ 2.8 (Cyrillic) + prompt/known keys; output ≈ English text 1.7,
    uk+ru translations 5.0, glosses 11, lexicon ≈ 4.8 (falls with book length), thinking +15%."""
    price_in, price_cache, price_out, has_batch = prices
    chunks = words // DEFAULT_CHUNK_WORDS + 1
    english_words = words * LEVEL_LENGTH[level]
    lexicon_tokens = min(words * 4.8, 9000 * 80)
    output_tokens = (english_words * (1.7 + 5.0 + 11.0) + lexicon_tokens) * 1.15
    system_tokens = 1800
    keys_tokens = lexicon_tokens / 80 * 4 / 2  # the known-key list grows; on average half of it, mostly cached
    input_tokens = words * 2.8 + chunks * 300
    cost = (input_tokens * price_in + system_tokens * 1.25 * price_in + (chunks - 1) * system_tokens * price_cache
            + chunks * keys_tokens * price_cache + output_tokens * price_out) / 1_000_000
    return cost * (0.5 if batch and has_batch else 1)


def cmd_estimate(args) -> None:
    sizes = [args.words] if args.words else [50_000, 100_000, 300_000]
    level = check_level(args.level)
    print(f"Level {level}; USD per book; tokens per source word ≈ {2.8:.1f} in / "
          f"{(LEVEL_LENGTH[level] * 17.7 + 4.8) * 1.15:.0f} out")
    print(f"{'model':<20}" + "".join(f"{w // 1000:>8}k" for w in sizes) + f"{'batch':>10}")
    for name, prices in PRICES.items():
        row = "".join(f"{estimate(w, level, prices, False):>9.2f}" for w in sizes)
        batch = f"{estimate(sizes[-1], level, prices, True):>10.2f}" if prices[3] else f"{'—':>10}"
        print(f"{name:<20}{row}{batch}")


# --------------------------------------------------------------------------- core lexicon

def cmd_core_lexicon(args) -> None:
    import sqlite3
    bot = Path(args.bot).expanduser()
    db = bot / "data/lexi.db"
    ru = load_json(bot / "content/translations/ru/words.json")
    levels = load_json(bot / "content/word_levels.json")
    with sqlite3.connect(db) as conn:
        rows = conn.execute("SELECT english, translation FROM words ORDER BY id").fetchall()
    entries = {}
    for english, uk in rows:
        key = " ".join(english.split()).lower()
        if not key or key in entries or not uk:
            continue
        ru_value = ru.get(english) or ru.get(key)
        if not ru_value:
            continue
        value = [uk.strip(), ru_value.strip()]
        level = levels.get(english) or levels.get(key)
        if level:
            value.append(level)
        entries[key] = value
    write_json(CORE_LEXICON, {"version": 1, "source": "english-telegram-bot-v2 base words", "entries": entries},
               compact=True)
    info(f"{len(entries):,} entries → {CORE_LEXICON.relative_to(ROOT)}")


# --------------------------------------------------------------------------- CLI

def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("split", help="cut a book into chunks (work/<slug>/)")
    p.add_argument("book")
    p.add_argument("--out", help="work directory (default work/<slug>)")
    p.add_argument("--id", help="work id (slug) instead of one made from the title")
    p.add_argument("--title", help="book title (default: from the file metadata or name)")
    p.add_argument("--lang", choices=["en", "uk", "ru"], help="source language (default: detected)")
    p.add_argument("--words", type=int, default=DEFAULT_CHUNK_WORDS, help="source words per chunk")
    p.set_defaults(func=cmd_split)

    p = sub.add_parser("system", help="print the instructions (system prompt) for a level")
    p.add_argument("--level", required=True)
    p.add_argument("--dir", help="work directory (to take the source language from)")
    p.add_argument("--source-lang", default="uk", choices=["en", "uk", "ru"])
    p.add_argument("--copy", action="store_true", help="copy to the clipboard")
    p.add_argument("--out")
    p.set_defaults(func=cmd_system)

    p = sub.add_parser("prompt", help="print the message for a chunk")
    p.add_argument("dir")
    p.add_argument("--level", required=True)
    p.add_argument("--chunk", help="chunk id (default: the next one without a result)")
    p.add_argument("--next", action="store_true", help="the next chunk without a result (default)")
    p.add_argument("--with-system", action="store_true", help="prepend the instructions (one self-contained message)")
    p.add_argument("--copy", action="store_true")
    p.add_argument("--out")
    p.set_defaults(func=cmd_prompt)

    p = sub.add_parser("save", help="check and store the answer for a chunk (clipboard by default)")
    p.add_argument("dir")
    p.add_argument("--level", required=True)
    p.add_argument("--chunk", help="chunk id (default: the 'chunk' field of the answer)")
    p.add_argument("--file", help="read the answer from a file")
    p.add_argument("--stdin", action="store_true", help="read the answer from stdin")
    p.add_argument("--force", action="store_true", help="store even with problems")
    p.set_defaults(func=cmd_save)

    p = sub.add_parser("status", help="which chunks are done")
    p.add_argument("dir")
    p.add_argument("--level", required=True)
    p.set_defaults(func=cmd_status)

    p = sub.add_parser("assemble", help="build and validate the .lexibook")
    p.add_argument("dir")
    p.add_argument("--level", required=True)
    p.add_argument("--model", default="claude-opus-5-5", help="model that did the work (metadata)")
    p.add_argument("--method", default="subscription", choices=["subscription", "api", "manual"])
    p.add_argument("--out")
    p.add_argument("--force", action="store_true")
    p.set_defaults(func=cmd_assemble)

    p = sub.add_parser("validate", help="validate a .lexibook file")
    p.add_argument("path")
    p.set_defaults(func=cmd_validate)

    p = sub.add_parser("estimate", help="API cost reference for preparing a book")
    p.add_argument("--words", type=int)
    p.add_argument("--level", default="B1")
    p.set_defaults(func=cmd_estimate)

    p = sub.add_parser("core-lexicon", help="rebuild the built-in dictionary from the English bot")
    p.add_argument("--bot", default=str(ROOT.parent / "english-telegram-bot-v2"))
    p.set_defaults(func=cmd_core_lexicon)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
