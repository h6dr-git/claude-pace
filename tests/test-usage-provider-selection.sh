#!/bin/bash
set -euo pipefail

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
scratch_dir="$(mktemp -d "${TMPDIR:-/tmp}/ai-usage-provider-test.XXXXXX")"
trap 'rm -rf "$scratch_dir"' EXIT

# The pure files only (Foundation, no AppKit): the menu composition has to
# build without the app around it.
swiftc \
  "$repo_dir/Sources/Cadence/CodexUsageSnapshot.swift" \
  "$repo_dir/Sources/Cadence/ClaudeUsageSnapshot.swift" \
  "$repo_dir/Sources/Cadence/GeminiUsageSnapshot.swift" \
  "$repo_dir/Sources/Cadence/UsageProviderSelection.swift" \
  "$repo_dir/Sources/Cadence/Usage.swift" \
  "$repo_dir/Sources/Cadence/GeminiUsage.swift" \
  "$repo_dir/Sources/Cadence/MenuBarRing.swift" \
  "$repo_dir/Sources/Cadence/MenuComposition.swift" \
  "$repo_dir/tests/UsageProviderSelectionTestMain.swift" \
  -o "$scratch_dir/usage-provider-selection-tests"

"$scratch_dir/usage-provider-selection-tests"
