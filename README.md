<p align="center">
  <img src="Sources/Assets.xcassets/AppIcon.appiconset/icon-mac-256@2x.png" width="148" alt="Postilla icon">
</p>

<h1 align="center">Postilla</h1>

<p align="center">
  <b>Mark up your Typst documents like paper. Edit them like code.</b><br>
  Highlights, notes and Apple Pencil handwriting that stay in place when you edit the text,<br>
  plus handwritten notebooks and a review mode to study from memory.
</p>

<p align="center">
  <a href="../../releases/latest"><img src="https://img.shields.io/github/v/release/IsThisDemi/postilla?label=download&color=1e4e79" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/iOS%20%26%20iPadOS-17%2B-1e4e79" alt="iOS and iPadOS 17+">
  <img src="https://img.shields.io/badge/macOS-14%2B-1e4e79" alt="macOS 14+">
  <img src="https://img.shields.io/badge/watchOS-10%2B-1e4e79" alt="watchOS 10+">
  <img src="https://img.shields.io/badge/Typst-0.15.1-239dad" alt="Typst 0.15.1">
</p>

<p align="center">
  <img src="docs/mac-study.jpg" width="900" alt="Postilla on Mac: a Typst document with highlights, notes, handwriting and the annotations panel">
</p>

---

## Fix a typo without losing your notes

You write your notes in Typst. You study them on an iPad, highlighting and
scribbling in the margins. Then you spot a mistake, fix it in the source and
compile again. In a regular PDF app, every highlight now sits on the wrong
words, or you have to redo them all.

**Postilla attaches your marks to the text, not to the page.** Rewrite a
sentence, add a paragraph, move a whole section: your highlights, notes and
handwriting move with the text they belong to. If a piece of text is deleted,
Postilla tells you, so nothing silently ends up in the wrong place.

*Postilla* is Italian for a note written in the margin of a book.

## Features

- ✍️ **Apple Pencil, for real.** Pen, pencil, highlighter, eraser and lasso,
  right on the page. Circle a formula, underline a definition, draw an arrow in
  the margin: each mark attaches to its line of text and follows it, and
  stays sharp when you zoom in. Hold the pen still at the end of a stroke and
  it becomes a straight line. On Mac,
  write with the mouse or trackpad using a pen, a marker and an eraser.
- 🖍️ **Highlights and notes.** Turn on the highlighter and every selection
  is colored right away; on iPad just sweep the Apple Pencil over the text.
  Six colors, plus any custom color you pick. Highlights never pile up: a new
  color replaces the old one where they overlap. Tap a highlight to recolor it, write a note on it or delete it, or
  rub it out with the Pencil eraser. Undo and redo work for every change. The
  side panel lists your notes in page order, and your highlights too if you
  want.
- 🔍 **Find anything.** Search the whole document, with every match
  highlighted and a quick jump to the next one.
- ↔️ **From the page to the source and back.** With source and preview side by
  side, scroll the PDF and the source follows. ⌘-click a word in the PDF to
  land on it in the editor, or show the line under the cursor in the PDF.
- 📤 **Take your notes with you.** Export an annotated PDF: highlights and
  notes become standard PDF annotations that open in Preview or Acrobat, and
  your handwriting is drawn onto the pages.
- 🔁 **Edits that don't break anything.** Change the source in Postilla or in
  VS Code. The preview updates within a second, and every annotation is found
  again in the new layout.
- ⚡ **Typst built in.** The full Typst compiler runs inside the app, with
  nothing else to install. After an edit, the preview recompiles in a few
  milliseconds.
- 📦 **Typst packages.** `#import "@preview/cetz:0.5.3"` just works: packages
  are downloaded from Typst Universe the first time and work offline after
  that. On Mac, packages already downloaded by the Typst command-line tool are
  used too, `@local` ones included.
- 🎨 **A real editor.** Typst syntax coloring, with errors and warnings
  underlined at the exact spot. Tap an error to jump to it. While you fix it,
  the last good preview stays on screen.
- 📓 **Notebooks.** Free pages for handwritten notes, like a paper notebook:
  blank, lined, grid or dotted paper in four tints, A4 or Letter. Add,
  duplicate, reorder and delete pages from the page overview, bring in the
  pages of a PDF to write on them, and export the whole notebook as a PDF.
- 🧠 **Review from memory.** Write the questions you want to answer without
  looking, with the points a complete answer must cover. Answer by hand or with
  the keyboard on a blank sheet, then tick the points you covered: Postilla
  works out the outcome and when the question comes back (1, 3, 7, 14 and 30
  days). Train on a small group first, see the week ahead and the points you
  keep forgetting. Answers can be written in Typst, formulas included.
  Questions can be imported from a folder of text files or from JSON, and
  edited in the app.
- ⌚️ **On your Apple Watch.** Send a document from the iPhone and read it on
  the watch as real text, not as a shrunken PDF: paragraphs wrap to the
  screen, formulas keep their fractions and indices, boxes and tables stay
  readable. Turn the Digital Crown to read, jump from the contents, and the
  watch opens where you stopped. Edit the source and the watch gets the new
  version.
- 🖥️ **iPad, iPhone and Mac.** One app for all of them, with study, split and
  source views, plus light and dark appearance.
- 🔒 **Your files stay yours.** No account, no cloud, no tracking.
  - Your `.typ` files are never modified.
  - Annotations are saved in a small `<name>.postilla.json` file next to each
    document, which you can sync or back up however you like.
  - Notebooks and review decks are files in the same folder too.

## Screenshots

### Mac

<p align="center">
  <img src="docs/mac-dark.jpg" width="900" alt="Postilla on Mac in dark mode: source editor and preview side by side, with search">
  <br><sub><b>Source and preview side by side.</b> Syntax coloring on the left, the compiled document on the right, every search match highlighted.</sub>
</p>

### Notebooks and review

<p align="center">
  <img src="docs/mac-review.jpg" width="900" alt="Postilla on Mac: a review deck with today's questions, the week ahead and progress">
  <br><sub><b>What to review today.</b> Today's questions, the week ahead, how solid the group is and the points you keep missing.</sub>
</p>

<table>
  <tr>
    <td width="50%"><img src="docs/review.jpg" alt="Answering a question and ticking the points covered"><br><sub><b>Answer, then check.</b> Write on the blank sheet, tick what you covered and see the outcome before moving on.</sub></td>
    <td width="50%"><img src="docs/notebook.jpg" alt="A handwritten notebook with the pages panel"><br><sub><b>Notebooks.</b> Lined, grid or dotted paper, with every page one tap away.</sub></td>
  </tr>
</table>

### Apple Watch

<p align="center">
  <img src="docs/watch.jpg" width="760" alt="A Typst document on Apple Watch: a formula with a fraction, an image with its caption, and the contents">
</p>

<p align="center"><sub>The same document as text on the watch: a displayed formula, a figure with its caption, and the contents with the section you're reading.</sub></p>

### iPad

<table>
  <tr>
    <td width="50%"><img src="docs/hero.jpg" alt="Highlights, notes and handwriting with the annotations panel"><br><sub><b>Everything in one place.</b> Highlights, notes and handwriting, grouped by page in the annotations panel.</sub></td>
    <td width="50%"><img src="docs/menu.jpg" alt="Quick menu above a highlight"><br><sub><b>Change it in place.</b> Tap a highlight to recolor it, open its note, find it in the source or delete it.</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/edited.jpg" alt="Annotations re-attached after the text was edited"><br><sub><b>Edit freely.</b> A sentence was reworded and a paragraph added, and every highlight and pen mark followed its text.</sub></td>
    <td width="50%"><img src="docs/pencil.jpg" alt="Apple Pencil tools on a Typst document"><br><sub><b>Write by hand.</b> The Apple Pencil tools, right on top of the compiled document.</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/dark.jpg" alt="Dark mode editor with an error underlined"><br><sub><b>Errors where they are.</b> Underlined in the source, while the last good preview stays visible.</sub></td>
    <td width="50%"><img src="docs/jump.jpg" alt="Jumping between the PDF and the source"><br><sub><b>Page to source and back.</b> The word you clicked is selected in the editor, and its line flashes in the PDF.</sub></td>
  </tr>
</table>

## Install

Grab the latest build from the [Releases](../../releases/latest) page.

**iPhone and iPad (iOS and iPadOS 17 or later):** `Postilla.ipa`

1. Install [AltStore](https://altstore.io).
2. Open `Postilla.ipa` with AltStore. It signs the app with your free Apple ID.
3. The app uses one of the 3 free app slots and must be refreshed every 7 days.

**Mac (Apple Silicon, macOS 14 or later):** `Postilla.dmg`

1. Open the disk image and drag Postilla to Applications. (`Postilla-mac.zip`
   contains the same app.)
2. The app isn't notarized, so the first time you open it, right-click it and
   choose **Open**. You can also run
   `xattr -dr com.apple.quarantine /Applications/Postilla.app`.

**Apple Watch (watchOS 10 or later):** the watch app is inside `Postilla.ipa`,
but AltStore can't install watch apps. Sign and install the `.ipa` with Xcode
tools instead, or build from source (see [Build from source](#build-from-source))
and run `PostillaIOS` on your iPhone: the watch app is installed with it.

Postilla is available in English and Italian and follows your device language.

## FAQ

### How do I keep my PDF annotations when I recompile a Typst document?
Open the `.typ` file in Postilla instead of annotating the exported PDF.
Every highlight, note and handwritten mark is anchored to the text it
covers, not to a position on the page, so after you edit and recompile it
is found again in the new layout. If the text it belonged to was deleted,
Postilla tells you instead of leaving the mark in the wrong place.

### Can I annotate Typst documents with the Apple Pencil on iPad?
Yes. Pen, pencil, highlighter, eraser and lasso work right on the compiled
pages, and every stroke follows its line of text when the document
changes. On Mac you can write with the mouse or trackpad.

### Is there a Typst editor for iPad?
Yes. Postilla includes the full Typst compiler and an editor with syntax
coloring and errors underlined where they are. Packages from Typst
Universe are downloaded the first time and then work offline. Nothing else
needs to be installed.

### Can I keep editing in VS Code?
Yes. Postilla never modifies your `.typ` files: change the source in
VS Code or any other editor, and the preview and annotations in Postilla
update within a second.

### Can I export my highlights and notes to a normal PDF?
Yes. The annotated PDF export turns highlights and notes into standard PDF
annotations that open in Preview or Acrobat, with your handwriting drawn
onto the pages.

### Where are my annotations stored?
In a small `<name>.postilla.json` file next to each document. Notebooks
and review decks are plain files in the same folder. There's no account
and no cloud, so you can sync or back them up however you like.

### Can I annotate the same document somewhere else?
Yes. [Lectern](https://github.com/IsThisDemi/lectern) reads and edits the
same highlights and notes in the terminal. Postilla picks up changes made
by other apps within a second and merges them with its own, so you can
switch back and forth without losing anything.

### Can I study my notes with spaced repetition?
Yes. In review mode you write questions with the points a complete answer
must cover, answer from memory on a blank sheet, by hand or with the
keyboard, and tick what you covered. Postilla schedules each question
again after 1, 3, 7, 14 or 30 days.

### Can I read my Typst notes on an Apple Watch?
Yes. In Postilla on the iPhone, touch and hold a document and choose
**Show on Apple Watch**. The iPhone compiles it and sends it as text, laid out
for the small screen, with formulas, tables and images; the watch never
shows rasterized pages. Edits are sent again a few seconds after you make
them.

### Does it work with LaTeX?
No, Postilla compiles Typst only. It also opens plain PDFs inside its
handwritten notebooks, to write on their pages.

## How it works

- **Text anchors.** Each annotation remembers the text it covers plus the text
  just before and after it, never a position on the page.
- **Matching after a compile.** Postilla first looks for an exact match of that
  text in the new PDF. If the passage was reworded, it falls back to a fuzzy
  match, using the surrounding text to find where the annotation belongs.
  The code is in [`AnchorEngine.swift`](Sources/Annotations/AnchorEngine.swift).
- **Handwriting.** Strokes are grouped into words and marks. Each group is
  stored relative to its nearest text line, and that line is anchored the same
  way as a highlight.
- **Notebooks and review decks** are plain files in the same folder: a
  notebook is a `.postillanote` folder with a JSON index, one PencilKit drawing
  per page and the PDFs it uses; a review deck is a single `.review.json` file
  with the questions and your progress. The review schedule is in
  [`ReviewScheduler.swift`](Sources/Review/ReviewScheduler.swift).
- **The watch.** The watch can't run the compiler: the iPhone compiles the
  document and turns it into blocks of styled text with the engine of
  [Lectern](https://github.com/IsThisDemi/lectern), a terminal reader for
  Typst. Those blocks go to the watch as a small JSON file through Watch
  Connectivity, see [`WatchSync.swift`](Sources/App/WatchSync.swift) and
  [`Watch/`](Watch).
- **The compiler.** Typst is compiled to a static library
  ([`TypstBridge/`](TypstBridge)) with a small C interface. It keeps an
  incremental cache between compiles, which is why the preview updates so
  quickly. The library never touches the network: it reports the packages it
  can't find, the app downloads them and compiles again.

## Build from source

You need Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and Rust.

```sh
brew install rustup xcodegen
rustup default stable
rustup target add aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-darwin

./TypstBridge/build-xcframework.sh   # builds the Typst library (~3 min the first time)
xcodegen generate                     # creates Postilla.xcodeproj
open Postilla.xcodeproj                # run PostillaIOS (with the watch app) or PostillaMac
```

To build the unsigned `.ipa` for AltStore, run `./make-ipa.sh`. The file is
written to `build/Postilla.ipa`. For the Mac, `./make-mac.sh` writes
`build/Postilla.dmg` and `build/Postilla-mac.zip`.

### Tests

The test suite covers the anchoring engine, the annotation files, handwriting
layout, the bundled compiler, syntax highlighting, jumps and scrolling between PDF and source,
undo, the annotated PDF export, notebooks, review scheduling and question
import. It also includes
end-to-end checks that compile a real document, annotate it, edit the source and
verify that every annotation follows its text. The tests run on the Mac without
opening the app:

```sh
xcodebuild test -project Postilla.xcodeproj -scheme PostillaTests -destination 'platform=macOS'
```

## Roadmap

- Opening files stored only in iCloud Drive

## Project layout

| Path | What's inside |
| --- | --- |
| `Sources/` | The SwiftUI app, shared by iPhone, iPad and Mac |
| `Watch/` | The Apple Watch app, which reads the documents the iPhone sends |
| `Tests/` | Unit and end-to-end tests |
| `TypstBridge/` | The Typst compiler as a Rust library with a C interface |
| `spike/` | A Python prototype of the anchoring engine, with a sample document (`python spike/demo.py`) |
| `make-icon.py` | Draws the app icon |
| `docs/` | Images used in this README |
