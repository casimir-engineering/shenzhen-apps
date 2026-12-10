# Shenzhen PDF Reader

A fast, free, open-source document reader for the Mac. Keep your documents in colourful tab groups, find anything in them, and ask the assistant about them. Collection, your own document library on your Mac, keeps every version.

Reads PDF, EPUB, Markdown, plain text, code, images and camera RAW photos. Fill in and sign forms, and draw, paint and write on any document with **Annotate**.

<a href="https://github.com/casimir-engineering/shenzhen-pdf/releases/latest/download/ShenzhenPDF-mac-arm64.dmg"><img src="https://img.shields.io/badge/Download%20for%20macOS-Apple%20Silicon-2ea44f?style=for-the-badge&logo=apple&logoColor=white" alt="Download for macOS (Apple Silicon)" height="46"></a>

Apple Silicon · macOS 12+ · Signed and notarized

<sub>Latest <b>26.12.10-1</b></sub> · [Release notes](https://github.com/casimir-engineering/shenzhen-pdf/releases/latest) · [Website](https://casimir-engineering.github.io/shenzhen-pdf/) · [中文](https://casimir-engineering.github.io/shenzhen-pdf/zh/)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/portable/readme-reader-dark.png">
  <img src="docs/images/portable/readme-reader-light.png" alt="ShenzhenPDF with a desk lamp guide open, its chapters on the left and colourful tab groups across the top">
</picture>

<sub>All screenshots use made-up sample documents.</sub>

## Tabs and groups

- **Tab groups.** Put documents into named, coloured groups. Collapse a group to its name, open it again with a click, and drag tabs between groups and windows.
- **Page previews.** Hover a tab to see its current page under its full name, for every kind of document.
- **Your colours.** Pick the group colours in **Settings › Appearance**: Pastel but vibrant, Neon, Pastel, Cyberpunk, Apple system and more. Keep ShenzhenPDF light or dark, or follow your Mac.
- **Picks up where you left off.** Tabs, groups, windows, pages and zoom come back when you open the app again. It opens quickly, quits at once, and never asks you to save.

![Hovering a tab shows its page under its full name](docs/images/portable/readme-hover-dark.png)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/portable/readme-settings-dark.png">
  <img src="docs/images/portable/readme-settings-light.png" alt="Settings, Appearance: Light or dark, and the tab group colours" width="600">
</picture>

## Ask about your documents

- **Answers with sources.** Ask about the documents you have open or in Collection. Source links open the right document at the right page and highlight the passage.
- **Long tasks.** Ask it to sort dozens of documents into groups, rename them or close the ones you haven't looked at for a week. If a task is long, **Continue** picks up where it stopped. Undo puts things back.
- **Measures and makes files.** The assistant can work on your documents' pages and pictures to measure and calculate, and save tables, charts and reports to your Downloads folder and to Collection.
- **Drop files or folders into a chat** to ask about them. Only that chat can read them.
- **Speak your question.** On macOS 26 the microphone beside Send types what you say, turned into text on your Mac. It never sends by itself.
- **Summaries, tags and chapters** in your language, and chats you can save in folders, search and pick up again.

![The assistant answering a question about a desk lamp guide, beside a search for “hinge”](docs/images/portable/readme-assistant.png)

The assistant needs an [OpenRouter](https://openrouter.ai) account with credits. What it reads from your documents is sent to the model you choose. You can turn off the chat and the automatic analysis separately. Models can misread documents: check the sources it links. [Assistant guide](portable/docs/document-assistant.md)

## Annotate

**Annotate** (⌥⌘F) opens a palette of tools over the document: on PDFs, pictures and blank canvases. A Markdown or text document is first saved as a PDF, beside the original.

- **Fill & Sign.** A PDF with a form opens ready to fill: click a field, tick a box, and Tab to the next one. Typed text snaps to lines and boxes on any PDF. Draw or type your signature and initials, or take them from a picture; they stay on this Mac. **File › Save Final Copy…** makes a copy to send, with what you filled in as part of the pages.
- **Every Paint tool.** Pencil, brushes, airbrush, eraser, fill and colour picker; shapes, lines, arrows, double arrows and text; selections you can move, resize, turn, crop, flip and skew.
- **PDF pages stay as they are.** What you draw goes on top of the page and is saved into the PDF as annotations, so other PDF readers show it too.
- **Pictures** stay as they are under what you draw; crop, resize, rotate and flip change the whole picture. A picture is saved with your drawing in its own format, and Collection keeps the version from before your first change.
- **Layers.** The page or picture is the base layer; add layers, hide, lock or fade them, and move objects between them with a right-click. Keep them in a Shenzhen Paint project (.szpaint).
- **New Canvas.** **File › New Canvas…** starts a transparent picture from a searchable list of paper, screen, social and icon sizes, at the resolution you choose. It is saved as a PNG. **New Canvas from Clipboard** starts one from a copied picture.
- Paste or drop a picture onto a page, picture or canvas. Scripts, the assistant and MCP can use every tool (`szpdf annotate`).

## Markdown and code

Markdown opens as pages, with diagrams, maths, tables and highlighted code. Choose the paper size, margins and page breaks. When the file changes on disk, the pages and chapter list follow. Text and code files open with adjustable font size.

![A Markdown file with a table, a checklist and a diagram](docs/images/portable/readme-markdown.png)

## Translate

**Translate** asks only for the language. English is highlighted, so Return translates at once; type a few letters to pick another, and your recent languages come first. Translate **On this Mac**, offline, or with **AI**, in any language you type. The translation opens next to the original, named after the language (“Datasheet (French).pdf”), keeps its chapters and shows only the translated text.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/portable/readme-translate-dark.png">
  <img src="docs/images/portable/readme-translate-light.png" alt="Translate's language list: On this Mac or AI, French and Japanese as recent languages, English highlighted" width="280">
</picture>

## Search

Start typing in a document to search it. Results are grouped by chapter, highlighted on the page and marked along the scroll bar, and even documents of thousands of pages show matches as they are found. **⌘K** searches every open document and Collection; with nothing typed, it lists what you read last.

## Collection

- Your document library on your Mac, with a saved copy of every version.
- Compare versions, reconnect a document whose file moved, and choose how much space Collection may use.
- Saved copies stay readable and editable when the original file is gone.
- **Move to Trash** from a tab, the page or Collection: the file goes to the Trash, where you can still put it back.

## Friends (Beta)

Message people nearby or by their Friends ID, and send them documents. Friends also works in Shenzhen Files and Shenzhen 3D.

- Type **#** in a message to attach a document: the one on screen comes first, marked **Current**.
- Paste (⌘V) to attach files copied in Finder, or a screenshot.
- Drop files on the Friends button to send them.
- Each friend's row shows the latest message in your conversation.
- Files go over every connection you share at once, such as your network and Bluetooth, and pick up where they stopped.
- See how each file travels: an icon for each way it's using, and a bar showing how much each one carried, with the size, percentage, speed and time left.
- Friends always tries a direct connection first, also while your Mac uses a VPN, and stops using the relay as soon as one works.
- Direct Wi-Fi to a nearby Mac or phone is used only when neither of you is on a Wi-Fi network, so your Wi-Fi keeps its full speed.
- Files on one of your computers show on your others at once. Choose **Download here** on the ones you want there.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/portable/readme-friends-list-dark.png">
  <img src="docs/images/portable/readme-friends-list-light.png" alt="The Friends list: each friend with the latest message, such as “Mei: Can you check pages 3–5 before Friday?”" width="400">
</picture>

![A Friends chat with the # list open, the document on screen marked Current](docs/images/portable/readme-friends-hash.png)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/portable/readme-friends-transfer-dark.png">
  <img src="docs/images/portable/readme-friends-transfer-light.png" alt="A file arriving over the same Wi-Fi after it started through the relay: the Wi-Fi icon in use, the relay's cloud as an outline, and the bar in two colours for what each carried, with the size, percentage, speed and time left" width="400">
</picture>

## Tools that run on your Mac

- **OCR** makes scans and photos searchable, with open source tools (OCRmyPDF and Tesseract) or macOS. Text in pictures is found by itself, so you can select, copy and search it.
- **Translation** of a selection or a whole document (Argos Translate).
- **Images:** paste, rotate, save as an image or PDF, copy as PDF.
- **Reading:** a dark reading theme, printing and PDF export.

OCR and translation run on your Mac once their tools and languages are downloaded. [Full feature list](docs/features.md)

## Links from websites

A website can link straight to a document in ShenzhenPDF, at a page, section or heading. The page shows while the rest downloads, and the document stays available offline. [How to make such links](docs/szpdf-links.md)

## Automation and other systems

[Command line, MCP and Markdown authoring guide](portable/docs/agent-interface.md): open and inspect documents, organize groups while the app is closed, go to and highlight passages, and control Markdown layout.

### szpdf, the command-line tool

`szpdf` lets scripts and AI agents open documents, see what is open, take pictures of pages, comment and answer comments, keep versions, and check how a Markdown file will look, without taking over your screen. Nothing it does brings ShenzhenPDF forward unless you add `--front`, and it starts the app, behind your other windows, when it isn't running. `szpdf help` lists the commands; `szpdf help <command>` shows each one's options, an example and its JSON fields.

```sh
szpdf open report.md --heading "Results" --wait   # or --page 12; prints the window and where it landed
szpdf state                                      # open windows and documents, page, heading, when each was last read from disk
szpdf screenshot <windowId> window.png           # a picture of that window, even behind others
szpdf comments report.md --json                  # id, line or page, quoted text, heading, author, date, open/resolved, replies
szpdf comment reply report.md <id> "Fixed in v2." --author Claude
szpdf comment resolve report.md <id>             # --reopen to open it again
szpdf version new report.md                      # keep this text as v1 with its comments; --carry open|all|none
szpdf version list report.md                     # number, name, path, comments file, date, current
szpdf version compare report.md 1 2 --wait       # the two side by side with their changes, behind your windows
szpdf comments report.md --version 1 --json      # the comments made on v1
szpdf comment add report.md --quote "4.7 kΩ" "Is this right at 1 MHz?"   # or --line N, --heading H, --page N (PDF)
szpdf comments report.md --wait-new              # returns when someone comments, answers or resolves
szpdf reload report.md                           # after rewriting it: read again, answers once it is drawn
szpdf headings report.md                         # the heading tree, with pages and source lines
szpdf screenshot report.md p3.png --page 3       # one page as a picture, drawn from the document
szpdf check report.md                            # missing or oversized images, ignored HTML, broken links...
szpdf features --format md                       # what the Markdown reader renders
szpdf close report.md                            # close the tabs you opened
```

**Rewriting a reviewed document:** run `szpdf version new report.md` first, then write the new text to the same path. The reviewed text and its comments stay as `report v1.md` (open comments come along to the new text unless `--carry none`), and `version compare` shows what changed. If you skip it, ShenzhenPDF keeps the earlier text for you, but only while the document is open in it.

Every command prints JSON with `"ok"`, and exits 1 with `"error": {"code", "message"}` when something went wrong; a document that could not be shown says so. Install it from **Settings › General › Install Command-Line Tool**, which puts a link in `~/.local/bin` without asking for an administrator password, or run it from the app: `/Applications/ShenzhenPDF.app/Contents/MacOS/szpdf`. It only talks to ShenzhenPDF on this Mac, as you. `open -g` also leaves ShenzhenPDF in the background, for files and for links. Details: [the szpdf reference](portable/docs/agent-interface.md#szpdf).

Links that open ShenzhenPDF: `szpdf://open?url=<address>` or `szpdf://https/<host>/<path>`, with `page=`, `section=` (or `chapter=`), `heading=` or a `#heading-slug` ([details](docs/szpdf-links.md)); `shenzhenpdf://friends/link#…` for a Friends link and `shenzhenpdf://friends/conversation/<id>` for a conversation.

- **macOS:** the download above.
- **Linux:** a GTK 4 version; some features differ.
- **Windows:** a native version you can build from source; there is no download yet.

[Building and architecture](portable/README.md) · [Report an issue](https://github.com/casimir-engineering/shenzhen-pdf/issues)

## License

See [COPYING](COPYING), [COPYING.BSD](COPYING.BSD) and [NOTICE.md](NOTICE.md). Dependencies keep their own licenses. ShenzhenPDF is a separate project inspired by SumatraPDF, with no affiliation.
