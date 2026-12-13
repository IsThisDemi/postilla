"""
Postilla — anchoring engine spike (direction B).

Annotations (highlights/notes) do NOT live on static page coordinates,
but as normalized text "fingerprints" from the source, with surrounding context.
On every recompile the resolver re-anchors them in the new layout:
  exact → (prefix/suffix context + fuzzy) → scan fallback.
This way highlights follow the text even after edits made in VS Code.

Pipeline: compile_pdf → extract_pages → resolve_all → render_previews
"""

from __future__ import annotations

import datetime
import difflib
import json
import subprocess
import time
import uuid
from dataclasses import asdict, dataclass, field
from pathlib import Path

import pymupdf

# ------------------------------------------------------------------ constants
TYPST = "typst"

COLORS = {  # (r,g,b) 0..1 + preview overlay opacity
    "yellow": ((0.988, 0.878, 0.290), 0.45),
    "green": ((0.525, 0.937, 0.652), 0.45),
    "blue": ((0.576, 0.820, 0.988), 0.45),
    "pink": ((0.976, 0.651, 0.718), 0.45),
}

WS = set(" \t\n\r\u00a0\u202f\u200b")  # whitespace + NBSP/narrow NBSP + ZWSP


def normalize(s: str) -> str:
    """Strips whitespace (and invisible hyphens) for matching."""
    return "".join(ch for ch in s if ch not in WS and ch != "\u00ad")


# ------------------------------------------------------------------ compile
@dataclass
class CompileResult:
    ok: bool
    pdf_path: Path
    stderr: str = ""
    elapsed_s: float = 0.0


def compile_pdf(typ_path: Path, out_pdf: Path) -> CompileResult:
    t0 = time.perf_counter()
    proc = subprocess.run(
        [TYPST, "compile", str(typ_path), str(out_pdf)],
        capture_output=True, text=True, timeout=120,
    )
    return CompileResult(proc.returncode == 0, out_pdf, proc.stderr, time.perf_counter() - t0)


# ------------------------------------------------------------------ extraction
@dataclass
class CharPos:
    ch: str
    bbox: tuple          # (x0,y0,x1,y1) PDF points
    line_key: tuple      # groups the characters of the same rendered line


@dataclass
class PageData:
    index: int
    chars: list = field(default_factory=list)   # non-whitespace characters only, in order
    norm: str = ""                               # normalized text (for matching)

    @staticmethod
    def build(pno: int, page: "pymupdf.Page") -> "PageData":
        pd = PageData(index=pno)
        d = page.get_text("rawdict")  # char-level bbox (slower, but we need it)
        for bi, block in enumerate(d["blocks"]):
            if block.get("type") != 0:  # text only (no images)
                continue
            for li, line in enumerate(block.get("lines", [])):
                for sp in line.get("spans", []):
                    for ci in sp.get("chars", []):
                        c = ci.get("c")
                        if not c or c in WS or c == "\u00ad":
                            continue
                        pd.chars.append(CharPos(c, tuple(ci["bbox"]), (pno, bi, li)))
        pd.norm = "".join(c.ch for c in pd.chars)
        return pd


def extract_pages(pdf_path: Path) -> list[PageData]:
    doc = pymupdf.open(str(pdf_path))
    pages = [PageData.build(i, doc[i]) for i in range(doc.page_count)]
    doc.close()
    return pages


# ------------------------------------------------------------------ anchor store
@dataclass
class Anchor:
    text: str        # normalized segment at creation time
    page_hint: int   # page it was created on (a hint for the resolver)
    prefix: str      # ~90 chars of context before
    suffix: str      # ~90 chars of context after


@dataclass
class Annotation:
    id: str
    kind: str            # "highlight" | "note"
    color: str
    created_at: str
    anchor: Anchor
    body: str = ""       # note content
    resolved_page: int | None = None  # informational cache


@dataclass
class Store:
    path: Path
    version: int = 1
    annotations: list = field(default_factory=list)

    @classmethod
    def load(cls, path: Path) -> "Store":
        store = cls(path=path)
        if path.exists():
            data = json.loads(path.read_text())
            for a in data.get("annotations", []):
                store.annotations.append(Annotation(
                    id=a["id"], kind=a["kind"], color=a["color"], created_at=a["created_at"],
                    anchor=Anchor(**a["anchor"]), body=a.get("body", ""),
                    resolved_page=a.get("resolved_page"),
                ))
        return store

    def save(self):
        self.path.write_text(json.dumps(
            {"version": self.version, "annotations": [asdict(a) for a in self.annotations]},
            ensure_ascii=False, indent=2,
        ))

    # --- spike helpers: we create anchors from already-extracted text (as the UI will) ---
    def add_highlight(self, page_norm: str, page_hint: int, seed: str, span: int, color="yellow") -> Annotation:
        return self._add("highlight", color, page_norm, page_hint, seed[:span])

    def add_note(self, page_norm: str, page_hint: int, seed: str, body: str, color="blue") -> Annotation:
        return self._add("note", color, page_norm, page_hint, normalize(seed), body=body)

    def _add(self, kind, color, page_norm, page_hint, seg) -> Annotation:
        i = page_norm.find(seg)
        if i < 0:
            raise ValueError(f"seed not found in the text of page {page_hint}: {seg[:40]!r}")
        ctx = 90
        ann = Annotation(
            id=uuid.uuid4().hex[:8], kind=kind, color=color,
            created_at=datetime.datetime.now().isoformat(timespec="seconds"),
            anchor=Anchor(text=seg, page_hint=page_hint,
                          prefix=page_norm[max(0, i - ctx):i],
                          suffix=page_norm[i + len(seg): i + len(seg) + ctx]),
            body=body if kind == "note" else "",
        )
        self.annotations.append(ann)
        return ann


# ------------------------------------------------------------------ resolver
@dataclass
class Resolution:
    annotation_id: str
    status: str              # "exact" | "fuzzy" | "not-found"
    score: float = 0.0
    page: int = -1           # -1 if not found
    rects: list = field(default_factory=list)   # [x0,y0,x1,y1,...] grouped by line
    matched_text: str = ""


def _rects_for_page(page: PageData, norm_start: int, n_chars: int) -> list:
    """Rectangles merged per rendered line for the first n_chars positions."""
    by_line: dict[tuple, list] = {}
    for k in range(n_chars):
        j = norm_start + k
        if j >= len(page.chars):
            break
        c = page.chars[j]
        x0, y0, x1, y1 = c.bbox
        key = c.line_key
        if key not in by_line:
            by_line[key] = [x0, y0, x1, y1]
        else:
            r = by_line[key]
            by_line[key] = [min(r[0], x0), min(r[1], y0), max(r[2], x1), max(r[3], y1)]
    rects = []
    for _, (x0, y0, x1, y1) in sorted(by_line.items(), key=lambda kv: (kv[1][1], kv[0])):
        pad = 1.0
        rects.append([x0 - pad, y0 - pad, x1 + pad, y1 + pad])
    return rects


def _score_window(needle: str, hay: str, center: int) -> float:
    """Similarity between needle and the window of hay centered on `center`.

    Combines SequenceMatcher's ratio with the coverage of the longest block
    (robustness to edits inside the highlighted segment)."""
    half = len(needle) // 2 + 8
    lo, hi = max(0, center - half), min(len(hay), center + half + len(needle))
    if hi <= lo:
        return 0.0
    window = hay[lo:hi]
    sm = difflib.SequenceMatcher(None, needle, window, autojunk=False)
    blocks = sum(b.size for b in sm.get_matching_blocks() if b.a > 0)
    coverage = blocks / max(1, len(needle))
    return 0.5 * sm.ratio() + 0.5 * coverage


def _order_pages(hint: int, n: int) -> list[int]:
    """Page indices sorted by distance from the origin page."""
    return sorted(range(n), key=lambda p: (abs(p - hint), p))


def resolve_annotation(ann: Annotation, pages: list[PageData]) -> Resolution:
    needle, hint = ann.anchor.text, ann.anchor.page_hint
    order = _order_pages(hint, len(pages))

    # 1) exact match — hint page first, then all the others
    for p in [hint] + [x for x in order if x != hint]:
        i = pages[p].norm.find(needle)
        if i >= 0:
            return Resolution(ann.id, "exact", 1.0, p, _rects_for_page(pages[p], i, len(needle)),
                              pages[p].norm[i:i + 80])

    best: tuple[int, int, float] | None = None

    def consider(p: int, center: int, score: float):
        nonlocal best
        penalty = min(abs(p - hint), 6) * 0.015  # prefer the origin page
        total = score - penalty
        if best is None or total > best[2]:
            best = (p, center, total)

    # 2) exact context: look for known prefix/suffix → nearby candidates
    for ctx in (ann.anchor.prefix, ann.anchor.suffix):
        if len(ctx) < 25:
            continue
        for p in order:
            hay = pages[p].norm
            pos = 0
            while True:
                i = hay.find(ctx, pos)
                if i < 0:
                    break
                center = i + (len(needle) if ctx == ann.anchor.suffix else 0)
                consider(p, center, _score_window(needle, hay, center))
                pos = i + 1

    # 3) fallback: stepped scan over all pages
    step = max(6, len(needle) // 4)
    for p in order:
        hay = pages[p].norm
        if len(hay) < len(needle):
            continue
        for start in range(0, len(hay) - len(needle), step):
            consider(p, start + len(needle) // 2, _score_window(needle, hay, start + len(needle) // 2))

    if best is None or best[2] < 0.6:
        return Resolution(ann.id, "not-found", 0.0, -1)
    p, center, score = best
    start = max(0, min(center - len(needle) // 2, len(pages[p].norm) - len(needle)))
    matched = pages[p].norm[start:start + len(needle)]
    return Resolution(ann.id, "fuzzy", round(score, 3), p, _rects_for_page(pages[p], start, len(needle)), matched[:80])


def resolve_all(store: Store, pages: list[PageData]) -> dict[str, Resolution]:
    out = {}
    for ann in store.annotations:
        res = resolve_annotation(ann, pages)
        if res.status != "not-found":
            ann.resolved_page = res.page
        out[ann.id] = res
    store.save()  # also persists the resolved_page cache
    return out


# ------------------------------------------------------------------ previews
def render_previews(pdf_path: Path, resolutions: dict[str, Resolution], store: Store,
                    out_dir: Path, pages_to_render: list[int]):
    """PNGs of the requested pages with a colored overlay of the highlights.

    Note: we draw the fill directly on the PDF page (over the text,
    semi-transparent) — in the real app the overlays will be separate SwiftUI
    layers, but for the spike this is enough to verify the alignment."""
    doc = pymupdf.open(str(pdf_path))
    by_id = {a.id: a for a in store.annotations}
    out_dir.mkdir(parents=True, exist_ok=True)
    pages_with_hits = {}
    for res in resolutions.values():
        if res.status != "not-found" and res.page >= 0:
            pages_with_hits.setdefault(res.page, []).append((res.annotation_id, res.rects))
    for pno in pages_to_render:
        page = doc[pno]
        for aid, rects in pages_with_hits.get(pno, []):
            ann = by_id.get(aid)
            if not ann:
                continue
            rgb, alpha = COLORS.get(ann.color, COLORS["yellow"])
            for r in rects:
                page.draw_rect(pymupdf.Rect(*r), color=None, fill=rgb, fill_opacity=alpha)
    tmp = out_dir / "_annotated.pdf"
    doc.save(str(tmp))
    doc.close()
    d2 = pymupdf.open(str(tmp))
    for pno in pages_to_render:
        d2[pno].get_pixmap(dpi=150).save(str(out_dir / f"preview_p{pno + 1}.png"))
    d2.close()
    tmp.unlink(missing_ok=True)