#!/usr/bin/env bash
# Fails unless ResponseSigningRoots embeds both response-signing roots (active and standby).
#
# A release without them can't verify any signed response: report-only apps would report every
# one, and apps that enforce signatures would reject them all. It compiles the SDK's own
# response-signing sources with a small main, so the roots are checked exactly as the SDK decodes
# them (a commented-out line, an off-curve key or non-canonical base64 all fail). macOS only.
set -euo pipefail

cd "$(dirname "$0")/.."
signing="Sources/SuperwallKit/Network/Response Signing"
binary="$(mktemp -d)/check-response-signing-roots"
xcrun swiftc -o "$binary" \
  "$signing/ResponseSigningRoots.swift" \
  "$signing/ResponseVerifier.swift" \
  "$signing/SignatureEnvelope.swift" \
  scripts/check-response-signing-roots/main.swift
"$binary"
