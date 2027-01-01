<p align="center"><img src="Icon/AppIcon.png" width="128" alt="PenPDF icon"></p>

<h1 align="center">PenPDF</h1>

<p align="center">Write on PDFs with the Apple Pencil, have an AI check your work, and fix mistakes right on the sheet.</p>

<p align="center">
<a href="https://github.com/oweztrozoi/PenPDF-App/releases/latest"><b>Download the IPA</b></a> ·
<a href="https://oweztrozoi.github.io/PenPDF-App/">Website</a> ·
<a href="#installation">Installation</a> ·
<a href="#features">Features</a> ·
<a href="#build-it-yourself">Build it yourself</a> ·
<a href="README.de.md">Deutsch</a>
</p>

<p align="center"><img src="docs/bilder/korrektur.gif" width="800" alt="Correction mode: a card explains the missing factor, it is added on the sheet, and then everything is correct"></p>

> [!IMPORTANT]
> **This project was made entirely with AI.** The code, the tests, the app icon and this README were all written by Claude. I designed the app and tried it on my iPad, but nobody with professional knowledge has reviewed the code. Use it at your own risk and keep copies of important documents.

> [!TIP]
> **New, as a beta: [PenPDF Live](https://github.com/oweztrozoi/PenPDF-Live-App).** A separate iPad app that Claude controls from your computer through an MCP server for Linux, Windows and macOS. Claude puts exercises on the iPad, reads your handwriting and corrects it. Try it if you like; some things may not work yet.

For iPad with Apple Pencil, iPadOS 17 or later. The interface comes in English and German, and an AI can translate it into any other language.

## Features

### Correction right on the sheet

You work on your exercise sheet and have the visible area or the whole document checked. Correction mode takes you from mistake to mistake: the current exercise stays sharp, the rest is blurred, and a card explains the mistake with typeset formulas and, where it helps, a sketch. You fix it on the spot and have it checked again.

The AI is optional, and you choose how to reach it:

| Way | What you need |
|---|---|
| Through a chat | Nothing else. PenPDF copies the picture and the request, you paste them into Claude, Gemini or another chat, and copy the answer back. |
| Claude API | Your own API key. Anthropic bills the requests to you directly. |
| Apple Intelligence | A supported iPad with iPadOS 26 or later. Only for sorting, templates and stickers, not for corrections. |

### Writing and drawing

- Pens with your own colors, widths and opacity, a marker, and an eraser of adjustable size
- A ruler and a set square with a millimeter scale that matches the page format
- Hold the pen still at the end of a stroke: it becomes a line, a circle, a rectangle, a triangle or an arrow
- Scribble over something to erase it
- Make room in the middle of a sheet, split pages, insert blank ones
- Squared, lined, dotted, or templates of your own

### Reading

- A book view for turning pages, with two pages side by side in landscape
- Zoom and scroll freely, with several documents in tabs
- Light and dark mode, with a dark sheet if you like
- A table of contents from the PDF or one you make yourself
- Arrange bars and buttons the way you want

### Library and scanning

- Folders, search, quick filters and the documents you opened last
- If you want, the AI suggests folders; nothing moves until you say yes
- Scan many pages at once, add photos as pages or place them on the sheet
- Export with notes, without notes, the notes alone, or as pictures
- A trash that keeps documents for 30 days, plus the last ten versions of your notes

### Stickers, timers, colors

- Stickers from pictures, ZIP files and WhatsApp packs, animated ones too
- An exam timer with reminders before the end, and a Pomodoro timer
- An app icon in ten colors

<p align="center"><img src="docs/bilder/timer.gif" width="420" alt="The ring of the exam timer fills up and turns from green through yellow to red"></p>

![The app icon in ten colors](Icon/vorschau-alle.png)

### In your language

<p align="center"><img src="docs/bilder/sprache.gif" width="380" alt="An AI translates the interface into Spanish, then the app speaks Spanish"></p>

- English and German are built in, and you can switch at any time
- Claude translates the app into any other language through your API key, or any chat does it by copy and paste
- A finished translation can be passed on as a file
- The AI gives its corrections and feedback in the language you chose

Some things stay German in every language: the self-test, the diagnostics, and file names such as “Name (Notizen).pdf” (the copy with your notes).

## Installation

PenPDF isn't in the App Store. The IPA is unsigned; you install it with [SideStore](https://sidestore.io/) and your own Apple Account, without a jailbreak.

1. Set up SideStore with the **[official guide](https://docs.sidestore.io/docs/installation/prerequisites)**. This is the only step that needs a computer.
2. On the iPad, download the IPA from the [latest release](https://github.com/oweztrozoi/PenPDF-App/releases/latest).
3. Turn on LocalDevVPN, open “My Apps” in SideStore, tap the plus and choose the file.

With a free Apple Account you have to refresh the app in SideStore every seven days, and at most three apps are allowed at the same time, SideStore included.

## Data and Google Drive

Documents and notes are stored on your iPad and visible in the Files app. Neither the code nor the IPA contains credentials or a client ID.

The backup to Google Drive is optional and needs Google access of your own:

1. Create a project in the [Google Cloud Console](https://console.cloud.google.com/) and enable the “Google Drive API”.
2. Set up the consent screen and add your own Google account as a test user.
3. Create an OAuth client ID of type “iOS” with the bundle ID `at.penpdf.app`.
4. Paste the ID in PenPDF under Settings › Account & Sync › “OAuth client ID”, tap “Apply” and sign in.

PenPDF may read your Drive files in order to import PDFs. It can change and delete only files it created itself.

## Known limitations

- In the two-page view, a stroke can't cross the fold.
- Animated stickers from an older backup may stand still. Importing the pack again helps.
- The app is designed for the iPad. Nobody has tried it on an iPhone.

## Build it yourself

PenPDF is built without a Mac using [xtool](https://github.com/xtool-org/xtool); it is developed on Linux with Swift 6.4.2 and the iOS 27.1 SDK. Once xtool and the SDK are set up:

```bash
./build.sh
```

The finished file is then at `xtool/PenPDF.ipa`. You can put a client ID of your own into `Sources/PenPDF/Config.swift`.

The tests run on Linux without a device, against a stand-in for Drive and one for the Claude API:

```bash
./Tests/DriveSync/run.sh
```

## Reporting bugs and contributing

- **Issues are welcome.** Maybe I'll fix the bug, maybe not. This is a private project without promises.
- **I don't accept pull requests.** I lack the knowledge to check other people's code for security, so I don't merge any.

## License

What was made for this project (code, texts, app icon) is under the [MIT License](LICENSE): you may use, change and pass it on, also in projects of your own, as long as the license text stays with it.

The license covers only that. Software and services by others, such as Apple's frameworks, Google Drive or the Claude API, have their own terms, and so do names and trademarks that belong to others.

PenPDF is not affiliated with Apple, Google, Anthropic or SideStore.
