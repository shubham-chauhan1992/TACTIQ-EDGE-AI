# Build and install

## What builds where
* `TactiQCore` (engine, database, decoder): any machine with Swift 5.10+, including Linux/Docker:
  `docker run --rm -v "$PWD":/src -w /src swift:6.1-noble bash -c "apt-get update && apt-get install -y libsqlite3-dev && swift test"`
* The iOS app: needs macOS with Xcode 16+. Without a Mac, the GitHub Actions workflow
  `.github/workflows/ios.yml` builds it and runs the simulator tests on every push.

## On a Mac
1. `brew install xcodegen && xcodegen generate`
2. Open `TactiQEdgeAI.xcodeproj`, set your Team in Signing & Capabilities, choose your iPhone, Run.

## On an iPhone without a Mac
Requires a paid Apple Developer Program membership; CI can then sign and upload to TestFlight
(not set up yet: needs your App Store Connect API key stored as GitHub secrets).
