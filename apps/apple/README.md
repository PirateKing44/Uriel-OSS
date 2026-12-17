# Uriel for iPhone and iPad

This is the native Uriel client for a Uriel host that you operate. It connects only to the HTTPS host address you enter and stores its bearer token in the device-only Keychain, bound to that host.

## Requirements

- Xcode 26 and the iOS 26 SDK
- XcodeGen
- A Uriel host that you control

## Build for Simulator

```sh
swift test
xcodegen generate
./scripts/build-native-beta.sh
```

The script strips debug symbols and applies an ad hoc signature for Simulator use only. It does not upload the app.

## Build for a device

1. Open `CCCommandCenter.xcodeproj` in Xcode after running `xcodegen generate`.
2. Select your Apple development team in Signing & Capabilities.
3. Change the bundle identifier from `org.urieloss.uriel` to one registered to your team when needed.
4. Select a physical device and build from Xcode.

No Apple team ID, certificate, provisioning profile, APNs key, or TestFlight account is included in this repository. Push notifications remain unavailable until you enable the Push Notifications capability for your identifier and implement a sender on your own host.

For an App Store Connect upload, copy `TestFlight/ExportOptions.example.plist` to an untracked file and replace `YOUR_APPLE_TEAM_ID` with your own team ID. Keep that copy outside source control.

## Security boundary

- Provider credentials remain on your Uriel host. This app never accepts or stores them.
- The app uses HTTPS hosts, except for loopback development.
- Changing hosts never sends a saved bearer token to the new host.
- Remote files are downloaded only from the paired host and shared as temporary copies.

## Project layout

- `Sources/CommandCenterCore` contains the API client, websocket client, and transcript logic.
- `App` contains the SwiftUI application.
- `Tests` contains unit and UI-test fixtures with fictional names and paths.
- `project.yml` is the XcodeGen source of truth. The committed project is regenerated from it.
