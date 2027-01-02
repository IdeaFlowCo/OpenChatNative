#!/bin/sh
# Runs the voice rules as plain Swift tests on this Mac. No simulator. Leaves out what needs iOS.
set -eu
cd "$(dirname "$0")/.."
root="$PWD"; work="$root/.build/core-tests"
mkdir -p "$work/Sources/OpenChatNative" "$work/Tests/CoreTests"
for file in HandsFree Outbox PeopleList PrivateFile Results VoiceMemory VoiceMessenger VoiceModels VoiceWire; do
  ln -sf "$root/OpenChatVoice/$file.swift" "$work/Sources/OpenChatNative/"
done
ln -sf "$root/OpenChatNative/Voice/ApprovalDesk.swift" "$work/Sources/OpenChatNative/"
for file in VoiceTests HandsFreeTests OneCopyTests PeopleListTests OutboxTests TruthTests AfterwardsTests; do
  ln -sf "$root/OpenChatNativeTests/$file.swift" "$work/Tests/CoreTests/"
done
cat > "$work/Package.swift" <<'P'
// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "Core", platforms: [.macOS(.v13)], targets: [
    .target(name: "OpenChatNative"), .testTarget(name: "CoreTests", dependencies: ["OpenChatNative"]),
])
P
swift test --package-path "$work" "$@"
