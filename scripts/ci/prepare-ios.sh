#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/../.."
swiftvlc="${GITHUB_WORKSPACE:?}/SwiftVLC"
[[ "$PWD" -ef "$GITHUB_WORKSPACE/SwiftPili" && -f "$swiftvlc/Package.swift" ]] || {
	echo "::error::Expected sibling SwiftPili and SwiftVLC checkouts in GITHUB_WORKSPACE."
	exit 1
}

sw_vers
xcodebuild -version
swift --version
./patches/apply.sh "$swiftvlc"
./scripts/fetch-prebuilt-deps.sh --swiftvlc "$swiftvlc"
if ! command -v xcodegen >/dev/null 2>&1; then
	HOMEBREW_NO_AUTO_UPDATE=1 brew install xcodegen
fi
xcodegen generate -q
