"""
Postilla — spike demo (direction B).

Simulates the real study workflow: highlights are created on a real Typst
document, then "the user" edits the source as they would in VS Code, and on
every save the resolver has to re-anchor the annotations in the new layout.

Usage:  python spike/demo.py [document.typ]   (defaults to spike/sample.typ)
"""

import datetime
import shutil
import sys
import uuid
from pathlib import Path

HERE = Path(__file__).parent
sys.path.insert(0, str(HERE))

import engine as E  # noqa: E402

WORK = HERE / "work"
OUT = HERE / "out"
CTX = 90


def make_annotation(kind, color, page_norm, hint_idx, seg_start_i, seg_len, body=""):
    seg = page_norm[seg_start_i: seg_start_i + seg_len]
    if len(seg) < 20:
        raise ValueError(f"segment too short/empty at {hint_idx}+{seg_start_i}: {seg[:40]!r}")
    return E.Annotation(
        id=uuid.uuid4().hex[:8], kind=kind, color=color,
        created_at=datetime.datetime.now().isoformat(timespec="seconds"),
        anchor=E.Anchor(
            text=seg, page_hint=hint_idx,
            prefix=page_norm[max(0, seg_start_i - CTX): seg_start_i],
            suffix=page_norm[seg_start_i + seg_len: seg_start_i + seg_len + CTX]),
        body=body)


def stage(label, store, pages):
    res = E.resolve_all(store, pages)
    counts = {"exact": 0, "fuzzy": 0, "not-found": 0}
    for r in res.values():
        counts[r.status] += 1
    print(f"\n--- {label} ---")
    for ann in store.annotations:
        r = res[ann.id]
        icon = {"exact": "OK", "fuzzy": "~ ", "not-found": "NO"}[r.status]
        extra = f" p.{r.page + 1} score={r.score}" if r.status != "not-found" else ""
        print(f"  [{icon}] {ann.kind}/{ann.color} id={ann.id}{extra} match: «{r.matched_text[:48]}»")
    print(f"  summary: {counts}")
    return res


def main():
    WORK.mkdir(exist_ok=True)
    OUT.mkdir(exist_ok=True)
    doc_typ = WORK / "doc.typ"
    source = Path(sys.argv[1]) if len(sys.argv) > 1 else HERE / "sample.typ"
    shutil.copy(source, doc_typ)
    src = doc_typ.read_text()

    def locate(pages, text):
        """Page index and normalized offset of the first page containing `text`."""
        needle = E.normalize(text)
        for page in pages:
            pos = page.norm.find(needle)
            if pos >= 0:
                return page, pos
        raise ValueError(f"text not found in the PDF: {text!r}")

    # ------------------------------------------------ baseline: compile + anchors
    cr = E.compile_pdf(doc_typ, OUT / "base.pdf")
    assert cr.ok, cr.stderr
    pages = E.extract_pages(OUT / "base.pdf")
    print(f"Baseline: {len(pages)} pages, compile {cr.elapsed_s:.2f}s")

    store = E.Store.load(WORK / "doc.postilla.json")
    store.annotations.clear()

    # A1 — long yellow highlight from "The key idea…" to the end of the next sentence.
    #     Edit A rewrites a sentence inside it.
    page, i = locate(pages, "The key idea is that the iteration converges")
    end_i = page.norm.find(E.normalize("by at least a factor"), i)
    a1 = make_annotation("highlight", "yellow", page.norm, page.index, i, end_i - i + 40)
    store.annotations.append(a1)

    # A2 — green highlight on "Near a simple root…"; Edit C rewrites its ending.
    page, j = locate(pages, "Near a simple root the method converges")
    a2 = make_annotation("highlight", "green", page.norm, page.index, j, 100)
    store.annotations.append(a2)

    # A3 — blue note on "The method needs a good starting point."
    page, k = locate(pages, "The method needs a good starting point")
    a3 = make_annotation("note", "blue", page.norm, page.index, k, 34,
                         body="Start with a few bisection steps, then switch to Newton.")
    store.annotations.append(a3)
    store.save()

    preview_pages = list(range(len(pages)))
    res = stage("S0 — baseline (no changes)", store, pages)
    E.render_previews(OUT / "base.pdf", res, store, OUT / "preview_s0", preview_pages)

    # ------------------------------------------------ Edit A: rewrite inside the yellow highlight
    old_a = "every step shrinks the\nerror by at least a factor $L$"
    new_a = "each step reduces the error by a factor of at least $L$"
    assert src.count(old_a) == 1, "Edit A: text not found in the source"
    src = src.replace(old_a, new_a)

    # ------------------------------------------------ Edit B: paragraph inserted above every annotation
    anchor_b = "and hope that the sequence settles on a fixed point $x^*$ with $g(x^*) = x^*$."
    insert_b = ("\n\nThis paragraph was added after the annotations were made. It pushes everything "
                "below it further down the page, so every anchor has to be found again.")
    assert src.count(anchor_b) == 1, "Edit B: anchor not found in the source"
    src = src.replace(anchor_b, anchor_b + insert_b)
    doc_typ.write_text(src)

    cr = E.compile_pdf(doc_typ, OUT / "stage2.pdf")
    assert cr.ok, cr.stderr
    pages = E.extract_pages(OUT / "stage2.pdf")
    print(f"\nStage 2: {len(pages)} pages, compile {cr.elapsed_s:.2f}s")
    res = stage("S1+S2 — after inner rewrite (A) + paragraph insertion (B)", store, pages)
    E.render_previews(OUT / "stage2.pdf", res, store, OUT / "preview_s1s2", list(range(len(pages))))

    # ------------------------------------------------ Edit C: rewrite inside the green highlight
    old_c = "roughly doubles\nat every step"
    new_c = "about doubles with each new step"
    assert src.count(old_c) == 1, "Edit C: text not found in the source"
    src = src.replace(old_c, new_c)
    doc_typ.write_text(src)

    cr = E.compile_pdf(doc_typ, OUT / "stage3.pdf")
    assert cr.ok, cr.stderr
    pages = E.extract_pages(OUT / "stage3.pdf")
    res = stage("S3 — after rewrite inside the green highlight (C)", store, pages)
    E.render_previews(OUT / "stage3.pdf", res, store, OUT / "preview_s3", list(range(len(pages))))

    print("\nAnchor sidecar (first 600 chars):")
    print((WORK / "doc.postilla.json").read_text()[:600], "…")


if __name__ == "__main__":
    main()