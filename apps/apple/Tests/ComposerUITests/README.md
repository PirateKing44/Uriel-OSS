# Composer UI regression tests

This isolated app runs the production `ConversationView` without restoring a host or credentials. It checks the plus menu with the keyboard open, draft preservation, the unsupported-goal explanation, the simulator's unavailable camera, and presentation/cancellation of the separate Photos and Files pickers. It saves a screenshot of the open menu in the test result bundle.

`testRecentPhotosAskOnlyOnTapThenAttachOnTap` turns the strip on (it is off by default; account menu > Recent Photos) with `-composer.recentPhotos.enabled YES`, resets Photos access, checks that focusing the composer shows one Show Recent Photos chip and no system alert, taps it, allows full access, and attaches the first recent photo. With `TEST_RUNNER_URIEL_SHOT_DIR=<folder>` on the `xcodebuild` line it also writes `projects-composer-recent-photos.png` there. The simulator needs a few photos (`xcrun simctl addmedia booted <files>`); `simctl privacy grant photos` is not enough on iOS 26.5, PhotoKit still reports undecided, so the test answers the real alert.

Photos and videos (build 36): the harness installs the Busy spinner's window as the app does, since the picker was being presented from it on phones. `testPhotosOpensOnFirstTapEveryTimeWithKeyboardUp` opens Photos three times with the keyboard up, swiping the picker away the second time (the old code then ignored every later tap). `testPhotosAttachesALargeVideoAsASmallerMP4` needs a video over 30 MB in the simulator's library and skips without one; make one with `ffmpeg -f lavfi -i "testsrc2=size=1179x2556:rate=60,noise=alls=12:allf=t" -t 30 -c:v hevc_videotoolbox -b:v 12M -tag:v hvc1 ScreenRecording.mov` and add it with `xcrun simctl addmedia <device> ScreenRecording.mov`.

Long chats: `-UrielFixtureTranscript <n>` (Debug only) fills the chat with n long markdown turns. `testPhotosOpensOnFirstTapInALongChatAndKeepsTheKeyboard` uses 60. On a screen that full each XCUITest query takes seconds, so do not time the menu or the picker with XCUITest waits; take timed screenshots (`xcrun simctl io <device> screenshot` in a loop while the test runs) and line them up with the test log's `t =` stamps. On Dec 1 that showed the menu closing at once and the picker up about 1.4 s after the tap.

Long drafts (TestFlight build 31): the harness adds Debug-only controls over the message box (`PasteAwareTextView.debugDictate` and `debugMetrics`). The Simulator has no keyboard dictation, so `testKeyboardDictationGrowsThenScrollsAndKeepsEveryWord` feeds twelve sentences the two ways the keyboard mic delivers them (interim words as marked text then `unmarkText`, and results written straight into the text storage with no delegate call) while the screen re-renders, then checks every word arrived, the box is at its full height with the caret in view, and a drag inside it shows the first line. `testLongDraftScrollsInsideTheComposerAndTheCaretCanBePlacedInTheFirstLine` types 16 lines, drags inside the box back to the first line (the keyboard stays up and the box keeps its height), places the caret in lines 1 and 3 by tapping, and checks that touch and hold opens the edit menu and that a hold-and-slide moves the caret. `testPastedLongTextScrollsInsideTheComposer` pastes 20 lines through the edit menu.

From `apps/apple`, with Xcode and XcodeGen installed:

```sh
mkdir -p /private/tmp/uriel-composer-ui
URIEL_APPLE_ROOT="$PWD" xcodegen generate \
  --spec Tests/ComposerUITests/project.yml \
  --project /private/tmp/uriel-composer-ui \
  --project-root /private/tmp/uriel-composer-ui
xcodebuild \
  -project /private/tmp/uriel-composer-ui/ComposerRegression.xcodeproj \
  -scheme ComposerRegression \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -derivedDataPath /private/tmp/uriel-composer-ui-build \
  CODE_SIGNING_ALLOWED=NO test
```

Use an installed iPhone simulator for the destination. Real camera capture and uploads to an authenticated host still require device/integration testing. Runtime Plan mode selection and multipart attachment/skill requests are covered separately by the core tests.
