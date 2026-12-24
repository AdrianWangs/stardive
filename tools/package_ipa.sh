#!/usr/bin/env zsh
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "==> 1/5 Running Core Swift Package tests..."
for pkg in StardiveProtocol RunnerClient ActionModels AgentLoop SonioxSpeech; do
  echo "--- Testing Core/$pkg ---"
  swift test --package-path "Core/$pkg"
done

echo "==> 2/5 Regenerating Xcode project..."
xcodegen generate --quiet

echo "==> 3/5 Building Debug test bundle (app + widget + unit tests)..."
xcodebuild \
  -project Stardive.xcodeproj \
  -scheme Stardive \
  -configuration Debug \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/DebugDerivedData \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  build-for-testing -quiet

echo "==> 4/5 Building Release app and packaging SiriAuto.ipa..."
xcodebuild \
  -project Stardive.xcodeproj \
  -scheme Stardive \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/ReleaseDerivedData \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  build -quiet

rm -rf build/Payload && mkdir -p build/Payload
cp -R build/ReleaseDerivedData/Build/Products/Release-iphoneos/Stardive.app build/Payload/Stardive.app
find build/Payload/Stardive.app -name "*.dSYM" -exec rm -rf {} +
find build/Payload/Stardive.app -name "embedded.mobileprovision" -delete
if find build/Payload/Stardive.app -name "*.xctest" | grep -q .; then
  echo "ERROR: .xctest leaked into Release app bundle!" >&2
  exit 1
fi

for f in build/Payload/Stardive.app/Frameworks/*(N); do codesign --force --sign - "$f"; done
for f in build/Payload/Stardive.app/PlugIns/*.appex(N); do codesign --force --sign - "$f"; done
codesign --force --sign - build/Payload/Stardive.app
codesign --verify --deep --strict build/Payload/Stardive.app

DISPLAY_NAME="$(plutil -extract CFBundleDisplayName raw -o - build/Payload/Stardive.app/Info.plist)"
echo "Verified CFBundleDisplayName: $DISPLAY_NAME"

mkdir -p release
rm -f release/SiriAuto.ipa
(cd build && zip -qr ../release/SiriAuto.ipa Payload)

echo "==> 5/5 Updating SHA256SUMS and cleaning build directory..."
(
  cd release
  if [[ -f iCTRLUITests-Runner.ipa ]]; then
    shasum -a 256 SiriAuto.ipa iCTRLUITests-Runner.ipa > SHA256SUMS
  else
    shasum -a 256 SiriAuto.ipa > SHA256SUMS
  fi
  shasum -a 256 -c SHA256SUMS
)

rm -rf build
ls -lh release/SiriAuto.ipa release/SHA256SUMS
echo "Done! Packaged release/SiriAuto.ipa"
