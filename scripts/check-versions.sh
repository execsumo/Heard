#!/bin/bash
set -euo pipefail

# Fail unless Info.plist CFBundleShortVersionString equals Seen.version.
# Parses both with awk/sed so it runs on Linux and macOS (no PlistBuddy).

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

PLIST_VERSION=$(awk '
    index($0, "<key>CFBundleShortVersionString</key>") {
        getline
        start = index($0, "<string>") + length("<string>")
        rest = substr($0, start)
        end = index(rest, "</string>")
        print substr(rest, 1, end - 1)
        exit
    }
' "$REPO_ROOT/Info.plist")

SEEN_VERSION=$(sed -n 's/.*public static let version = "\([^"]*\)".*/\1/p' "$REPO_ROOT/Sources/SeenKit/Domain/Seen.swift")

if [[ -z "$PLIST_VERSION" ]]; then
    echo "ERROR: Could not read CFBundleShortVersionString from Info.plist."
    exit 1
fi

if [[ -z "$SEEN_VERSION" ]]; then
    echo "ERROR: Could not read Seen.version from Sources/SeenKit/Domain/Seen.swift."
    exit 1
fi

if [[ "$PLIST_VERSION" != "$SEEN_VERSION" ]]; then
    echo "ERROR: Info.plist CFBundleShortVersionString (${PLIST_VERSION}) does not match Seen.version (${SEEN_VERSION})."
    exit 1
fi

echo "Version check passed: Info.plist and Seen.version are both ${PLIST_VERSION}."
