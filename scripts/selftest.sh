#!/bin/zsh
# Unit tests plus the app's off-screen self-test. The self-test uses a private pasteboard, a scratch settings domain
# and temporary folders: it never reads or changes your clipboard, captures nothing and shows nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
JOBS="${BUILD_JOBS:-2}"
nice -n 15 swift test -j "$JOBS" 2>&1 | grep -E "Executed .* tests|error|failed" | tail -3
nice -n 15 swift build -j "$JOBS" 2>&1 | grep -E "error" || true
"$(swift build --show-bin-path)/MacApp" --selftest 2>&1 | grep -v sandbox_extension
