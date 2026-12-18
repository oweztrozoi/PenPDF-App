#!/bin/bash
# Builds xtool/PenPDF.ipa, unsigned, to be signed and installed with SideStore.
set -e
cd "$(dirname "$0")"
[ -f "$HOME/.local/share/swiftly/env.sh" ] && . "$HOME/.local/share/swiftly/env.sh"
PATH="$HOME/.local/bin:$PATH"
xtool dev build -c "${1:-release}" --ipa
ls -l xtool/PenPDF.ipa
