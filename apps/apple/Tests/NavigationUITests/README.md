# Navigation regression tests

This isolated simulator target runs the production signed-in root,
`MainTabView` (Projects, Grok Bots and Hermes tabs), with the iPhone
`ChatsScreen` (the chat/project/Team list that pushes screens), the team board,
the conversation views, the file explorer, the Grok Bots roster and threads,
and the Hermes home. An in-process `URLProtocol` supplies synthetic
parent/subteam, agent, project, folder, chat-list, team-list and Grok Bot
responses; Hermes comes from the Debug `HermesFixtureHost`. It
intercepts every request, uses a separate bundle/keychain, and never restores
the user's host or contacts the real backend.

The fixture includes a New Chat receipt that is pending on the first create
POST and completes only when the identical idempotency key is replayed. It
also adds a 60-row Project transcript with delayed message loading when the
app launches with `-FixtureProjectTranscript delayed`.

The tests drive the iPhone UI: they expand the Teams group in the chat list,
open Teams by their `chats.team.<id>` rows, open a subteam from the board's
`team.subteam.<id>` button, and go back with the navigation bar back button.

- `testOpenSubteamFromBoardThenBackToList`: open a Team, open its subteam from
  the Board, then back out through both screens to the list.
- `testRepeatedTeamSwitchingFromList`: open and back out of Teams repeatedly
  (parent, child, parent, child).
- `testSwitchToSubteamAfterBrowsingWorkspaceFolder`: browse a folder in the
  Workspace explorer, close it (the Team stays open), then open the subteam.
- `testRootHasProjectsGrokBotsAndHermesTabs`: the three tabs, and no Grok Bots
  or Hermes rows left in the chat list.
- `testPushInEachTabSurvivesSwitchingTabs`: a Team pushed in Projects and a bot
  pushed in Grok Bots each stay put while the other tab is used.
- `testHermesTabKeepsItsChromeAndOpenThreadAcrossTabSwitches`: the Hermes
  header, V3 overview, drawer and agent switcher in the tab. The test opens
  the bookings thread from the overview, then checks the latest reply in a
  different thread opened from the drawer before and after visiting Projects.
- `testJumpToLatestWorksOnEveryTapWhileTheTranscriptStillMoves`: opens the
  long `longbot` fixture thread (80 turns), flicks it up hard and taps
  `grokbot.scrollToBottom` while it is still decelerating, four times. Each
  tap must hide the button and leave the last row fully above the composer.
  The test skips XCUITest's wait-for-idle around the flick and tap
  (`QuiescenceSkip`), which would otherwise let the momentum finish first,
  and checks that at least one tap came while the screen was still moving.
- `testSendDuringAFlickLandsAtTheEnd`: the same flick on `longbot`, then
  Send (the fixture send takes 1.5 s, like a real one waiting for Grok Bot),
  three times. Send runs the same scroll to the end as the jump button
  (`ChatScrollPin.requestEnd`): the last row must be above the composer
  before the send returns, and the list must stay pinned.
- `testNewChatRecoversAPendingCreateAndSendsTheOriginalPrompt`: creates a
  chat through the production RootView sheet, replays the pending receipt,
  and checks the original prompt is visible in the recovered chat.
- `testLongProjectTranscriptOpensWithLatestReplyAboveComposer`: opens the
  delayed long Project fixture and verifies the final reply is visible above
  the composer without needing the jump control.
- `testHermesTabIsAbsentWhenHermesIsOff` (`-NavHermesMode off`): no Hermes tab.
- `testHermesTurningOffWhileSelectedFallsBackToProjects`
  (`-NavHermesOffAfter 8`): the tab goes away and Projects shows.

Each test also checks the app stays in the foreground. They were added while
investigating the two build-5 TestFlight navigation crashes of September 6,
2026. The iPad split-view "Open sidebar" flow is not covered here.

Run from `apps/apple`:

```sh
mkdir -p /private/tmp/uriel-navigation-ui
URIEL_APPLE_ROOT="$PWD" xcodegen generate \
  --spec Tests/NavigationUITests/project.yml \
  --project /private/tmp/uriel-navigation-ui \
  --project-root /private/tmp/uriel-navigation-ui
xcodebuild \
  -project /private/tmp/uriel-navigation-ui/NavigationRegression.xcodeproj \
  -scheme NavigationRegression \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -derivedDataPath /private/tmp/uriel-navigation-ui-build \
  -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=NO test
```

The simulator runtime used during investigation is iOS 26.5. The reported
device crashes occurred on iOS 26.6.1, so passing these tests does not replace
verification on that device/runtime.
