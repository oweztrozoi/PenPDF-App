#!/usr/bin/env bash
# Runs the app's code for the screenshots, the configuration file, the timers, the Claude API and the library's
# storage (start-up checks, trash, folders, the Files app, imports) against a stand-in Drive and a stand-in Claude
# API. Linux, no device: ./Tests/DriveSync/run.sh [phase …]
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
src="$here/../../Sources/PenPDF"
work="$(mktemp -d)"
trap 'kill ${server:-} 2>/dev/null || true; rm -rf "$work"' EXIT
source ~/.local/share/swiftly/env.sh

# The real sources, minus the imports that only exist on the device.
for f in Language LanguageAI EnglishPrompts; do cp "$src/$f.swift" "$work/"; done
export PENPDF_ENGLISH="$here/../../Sprachen/en.json"
# Every text of the app translated, every translation fitting.
python3 "$here/../../Sprachen/pruefen.py" || { echo "Sprachen/en.json passt nicht zum Code."; exit 1; }
for f in GoogleAuth DriveClient Config SyncLogic ScreenshotUpload ConfigStore Transcription ClaudeAPI ExamTimer NotesBackup ToolBarState PalmLogic PaperTint ReaderBackgroundLogic ScribbleErase \
         LibraryStore LibraryTree LibraryImport DriveFolders FilesMirror PDFPayload LibraryGrid SettingsSummary LibraryFolders \
         DriveTree LibrarySorting LibraryRecover SortingBlocks AppleIntelligence LibraryHome LibraryCreateActions; do cp "$src/$f.swift" "$work/"; done
sed '/^import SwiftUI$/d' "$src/Library.swift" > "$work/Library.swift"
for f in ClaudeReview ClaudeModels CorrectionMapping CorrectionModel CorrectionPrompt CorrectionLayout CorrectionMath ClipboardAnswer; do cp "$src/$f.swift" "$work/"; done
cp "$src/CorrectionWalk.swift" "$work/"
for f in ReaderPaging ReaderLayoutModel ReaderNavigation ReaderReorder ReaderLayoutFile TemplateSpec TemplateGeometry TemplateLibrary TemplateAI \
         StickerZip StickerSVG StickerModel StickerStore StickerAI ClipboardAnswer StickerAnimation StickerPicks StickerCloud; do cp "$src/$f.swift" "$work/"; done
# The AI's sketches for the correction mode (CorrectionSketch.swift).
cp "$src/CorrectionSketch.swift" "$work/"
for f in NotesSync LaunchJournal; do cp "$src/$f.swift" "$work/"; done
# The self test's runner and its steps that need Foundation only (SelfTest*.swift, the device's steps aside).
for f in SelfTestCore SelfTestSample SelfTestLogic AppIconLogic; do cp "$src/$f.swift" "$work/"; done
# The reader's bars and the ways to the AI as data (ReaderBarLogic.swift).
cp "$src/ReaderBarLogic.swift" "$work/"
# Shapes held still at the end of a stroke, the ruler and the set square (InkShape.swift, RulerGeometry.swift).
for f in InkShape RulerGeometry; do cp "$src/$f.swift" "$work/"; done
# Scanning and "Sauber neu setzen" (ScanLogic.swift, RewriteFormat.swift).
for f in ScanLogic RewriteFormat; do cp "$src/$f.swift" "$work/"; done
# The dark sheet, the book view and the rules for large documents (ReaderInvertLogic, ReaderBookLogic, ReaderPerformanceLogic).
for f in ReaderInvertLogic ReaderBookLogic ReaderPerformanceLogic; do cp "$src/$f.swift" "$work/"; done
# The table of contents and the export sheet as data (OutlineModel.swift, ExportSheetLogic.swift).
for f in OutlineModel ExportSheetLogic; do cp "$src/$f.swift" "$work/"; done
cp "$here"/*.swift "$work/"
# Under a memory cap where systemd allows one (a user scope): a compiler gone wild dies alone, not the machine.
# The compile takes about 0.6 GB since the phases are functions of their own (Phases*.swift).
capped() {
  if command -v systemd-run >/dev/null && systemd-run --user --scope -q true 2>/dev/null; then
    systemd-run --user --scope -q -p MemoryMax=3G -p MemorySwapMax=0 "$@"
  else
    "$@"
  fi
}
capped swiftc -O -o "$work/tests" "$work"/*.swift 2>&1 | grep -E "error:" || true
[ -x "$work/tests" ] || { echo "Die Tests lassen sich nicht übersetzen (oder der Übersetzer brauchte mehr als 3 GB)."; exit 1; }

port=$((20000 + RANDOM % 20000))
python3 "$here/mock_drive.py" "$port" &
server=$!
sleep 0.5

# Every phase is an installation of its own: its own home, so its own settings and files, and a Drive and a
# Claude log of its own at the stand-in. Any of them can run alone: ./Tests/DriveSync/run.sh claude
phases="timer pomodoro examtimer widths backups stream transcription screenshots config-first config-reinstall config-clobber config-corrupt config-update timer-config claude palm paper background
        store-migrate store-crash store-rebuild trash trash-config paths tree mirror import storage library scribble
        zoomout freemove reorder pagenames templates template-ai
        drive-tree drive-tree-crash drive-tree-two drive-copies sorting sorting-claude
        config-keys drive-user drive-quota library-save stickers sticker-ai tool-alpha recover recover-union recover-dups
        correction correction-flow correction-math
        clipboard sticker-picks sticker-animation sticker-cloud"
phases="$phases correction-mode"
phases="$phases correction-sketch"
phases="$phases notes-conflict launch-journal library-safety sticker-vanish"
phases="$phases correction-chat correction-paste"
phases="$phases tombstones tile-status"
phases="$phases theme"
phases="$phases selftest"
phases="$phases sorting-blocks apple-model"
phases="$phases library-home"
phases="$phases reader-bar ai-routes"
phases="$phases ink-shapes ruler sticker-sizes"
phases="$phases scan-filter scan-pages rewrite-format rewrite-pages"
phases="$phases dark-paper book-view large-docs"
phases="$phases outline export-logic"
phases="$phases chat-history"
phases="$phases language language-ai prompts"
[ $# -gt 0 ] && phases="$*"
status=0
for phase in $phases; do
  home="$work/home-$phase"; mkdir -p "$home"
  HOME="$home" XDG_DATA_HOME="$home/data" XDG_CONFIG_HOME="$home/config" "$work/tests" "$phase" "$port" || status=1
done
exit $status
