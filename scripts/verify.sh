#!/bin/sh
set -eu

cd "$(dirname "$0")/.."

swift build

verify_dir="$(mktemp -d)"
trap 'rm -rf "$verify_dir"' EXIT
swiftc \
  OpenChatNative/Models/ChatModels.swift \
  ContractChecks/main.swift \
  -o "$verify_dir/openchat-contract-checks"
"$verify_dir/openchat-contract-checks"

xcodegen generate >/dev/null
plutil -lint \
  OpenChatNative/Resources/Info.plist \
  OpenChatNative/Resources/OpenChatNative.entitlements
