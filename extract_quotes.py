#!/usr/bin/env python3
"""Extract quotations from Bartlett's Familiar Quotations (PG 27889) EPUB into JSON."""

import json
import os
import re
import sys
import zipfile
from html.parser import HTMLParser

# Paths are relative to this script; the EPUB is Project Gutenberg #27889
# (https://www.gutenberg.org/ebooks/27889), downloaded as "EPUB3 (with images)".
HERE = os.path.dirname(os.path.abspath(__file__))
EPUB = os.path.join(HERE, "pg27889-images-3.epub")
PREFIX = "OEBPS/6893218782499020783_27889-h-{}.htm.xhtml"
BODY_FILES = range(1, 25)  # 1..24 hold the quotation body
OUT = os.path.join(HERE, "quotes.json")

MIN_LEN = 20
MAX_LEN = 400


def classes(attrs):
    d = dict(attrs)
    return set((d.get("class") or "").split())


class QuoteParser(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.stack = []          # list of (tag, classes)
        self.author = None
        self.records = []

        self.in_h3 = False
        self.h3_buf = []

        self.container = None    # dict for the quote currently being built
        self.p_class = None
        self.p_buf = []
        self.suppress = 0        # depth counter for footnote refs / page markers

    # --- helpers -------------------------------------------------------
    def _inside(self, cls):
        return any(cls in c for (_t, c) in self.stack)

    def handle_starttag(self, tag, attrs):
        cls = classes(attrs)
        self.stack.append((tag, cls))

        # footnote reference links and page-number markers contribute no text
        if (tag == "a" and "fna" in cls) or (tag == "span" and "pg" in cls):
            self.suppress += 1
            return

        if tag == "h3":
            self.in_h3 = True
            self.h3_buf = []
            return

        # start of a quotation block (skip anything inside a footnote block)
        if tag == "div" and ("stanza" in cls or "blockquot" in cls) and not self._inside("fn"):
            if self.container is None:
                self.container = {"lines": [], "source": None, "depth": len(self.stack)}
            return

        if tag == "p" and self.container is not None:
            self.p_class = cls
            self.p_buf = []

    def handle_endtag(self, tag):
        # unwind stack to the matching tag
        for i in range(len(self.stack) - 1, -1, -1):
            if self.stack[i][0] == tag:
                popped = self.stack[i]
                del self.stack[i:]
                break
        else:
            return

        cls = popped[1]

        if (tag == "a" and "fna" in cls) or (tag == "span" and "pg" in cls):
            self.suppress = max(0, self.suppress - 1)
            return

        if tag == "h3":
            self.in_h3 = False
            self.author = clean_author("".join(self.h3_buf))
            return

        if tag == "p" and self.container is not None:
            text = norm(" ".join(self.p_buf))
            if text:
                if self.p_class and "tr" in self.p_class:
                    self.container["source"] = text
                else:
                    self.container["lines"].append(text)
            self.p_class = None
            self.p_buf = []
            return

        if tag == "div" and self.container is not None and len(self.stack) < self.container["depth"]:
            self.flush()

    def handle_data(self, data):
        if self.suppress:
            return
        if self.in_h3:
            self.h3_buf.append(data)
        elif self.container is not None and self.p_class is not None:
            self.p_buf.append(data)

    def flush(self):
        c = self.container
        self.container = None
        if not c or not c["lines"]:
            return
        content = norm(" ".join(c["lines"]))
        if not (MIN_LEN <= len(content) <= MAX_LEN):
            return
        if not self.author:
            return
        self.records.append({
            "content": content,
            "author": self.author,
            "source": strip_trailing_period(c["source"]) if c["source"] else None,
        })


def norm(s):
    s = s.replace(" ", " ")
    s = re.sub(r"\[\d+[:\-]\d+\]", "", s)      # leftover footnote markers
    s = re.sub(r"\s+", " ", s)
    s = re.sub(r"(?:\.\s+){2,}\.?", "… ", s)   # book's spaced-dot elisions -> ellipsis
    return s.strip()


def strip_trailing_period(s):
    return re.sub(r"\.\s*$", "", s).strip()


def clean_author(raw):
    name = norm(raw)
    name = re.sub(r"\bCirca\b", "", name, flags=re.I)
    name = re.sub(r"\d.*$", "", name)          # drop life dates (Arabic digits only)
    name = re.sub(r"[\s.,;:\-–—]+$", "", name)
    if not name:
        return None
    parts = [smart_cap(w, i == 0) for i, w in enumerate(name.split())]
    out = " ".join(parts)
    out = re.sub(r"\.\)$", ")", out)
    return out if out else None


SMALL_WORDS = {"of", "the", "and", "or", "now", "de", "von", "van", "du", "da", "di", "le", "la"}


def smart_cap(w, is_first):
    """Title-case one word, preserving initials/Roman numerals and leading punctuation."""
    if re.fullmatch(r"[IVXLC]+\.?", w) or re.fullmatch(r"[A-Z]\.", w):
        return w
    if not w.isupper():
        return w
    lower = w.lower()
    core = re.sub(r"[^a-z]", "", lower)
    if not is_first and core in SMALL_WORDS:
        return lower
    # capitalize the first alphabetic character, so "(lord" becomes "(Lord"
    return re.sub(r"[a-z]", lambda m: m.group(0).upper(), lower, count=1)


def main():
    # One parser across all files: an author's section can span a file boundary,
    # so the current author has to carry over.
    p = QuoteParser()
    with zipfile.ZipFile(EPUB) as z:
        for i in BODY_FILES:
            name = PREFIX.format(i)
            html = z.read(name).decode("utf-8", errors="replace")
            p.stack = []
            p.container = None
            p.p_class = None
            p.p_buf = []
            p.suppress = 0
            p.in_h3 = False
            p.feed(html)
    p.close()
    parser_records = p.records

    # de-duplicate on content
    seen = set()
    out = []
    for r in parser_records:
        key = r["content"].lower()
        if key in seen:
            continue
        seen.add(key)
        out.append(r)

    with open(OUT, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, indent=0, separators=(",", ":"))

    print(f"extracted {len(parser_records)} quotes, {len(out)} after dedupe -> {OUT}")
    authors = {}
    for r in out:
        authors[r["author"]] = authors.get(r["author"], 0) + 1
    print(f"distinct authors: {len(authors)}")
    print("top authors:", sorted(authors.items(), key=lambda kv: -kv[1])[:6])
    lens = sorted(len(r["content"]) for r in out)
    if lens:
        print(f"length min/median/max: {lens[0]}/{lens[len(lens)//2]}/{lens[-1]}")


if __name__ == "__main__":
    sys.exit(main())
