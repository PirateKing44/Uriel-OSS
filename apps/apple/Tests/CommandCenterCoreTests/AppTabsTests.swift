import Testing
@testable import CommandCenterCore

@Test func hermesTabFollowsTheHostModeOnceKnown() {
    #expect(AppTabs.hermesVisible(mode: .full, lastKnown: false))
    #expect(AppTabs.hermesVisible(mode: .readOnly, lastKnown: false))
    #expect(!AppTabs.hermesVisible(mode: .off, lastKnown: true))
}

@Test func hermesTabUsesTheLastKnownModeUntilStatusLoads() {
    #expect(AppTabs.hermesVisible(mode: nil, lastKnown: true))
    #expect(!AppTabs.hermesVisible(mode: nil, lastKnown: false))
}

@Test func hermesTabIsAbsentWhenOff() {
    #expect(AppTabs.visible(hermesVisible: true) == [.projects, .activity, .grokBots, .hermes])
    #expect(AppTabs.visible(hermesVisible: false) == [.projects, .activity, .grokBots])
    #expect(!AppTabs.visible(hermesVisible: false).contains(.hermes))
}

@Test func selectedHermesTabFallsBackToProjectsWhenHermesTurnsOff() {
    #expect(AppTabs.resolve(.hermes, hermesVisible: true) == .hermes)
    #expect(AppTabs.resolve(.hermes, hermesVisible: false) == .projects)
    #expect(AppTabs.resolve(.grokBots, hermesVisible: false) == .grokBots)
    #expect(AppTabs.resolve(.projects, hermesVisible: false) == .projects)
}

@Test func appTabRoundTripsForSceneStorage() throws {
    for tab in AppTab.allCases {
        #expect(AppTab(rawValue: tab.rawValue) == tab)
    }
}

@Test func hermesTabBadgeCountsWaitingAndFinishedThreads() {
    let activity = HermesActivity(threads: [
        HermesThreadActivity(profile: "a", sessionId: "1", state: HermesThreadActivity.waiting),
        HermesThreadActivity(profile: "a", sessionId: "2", state: HermesThreadActivity.completed),
        HermesThreadActivity(profile: "b", sessionId: "3", state: HermesThreadActivity.working),
    ])
    #expect(activity.entryCount == 2)
    #expect(HermesActivity.empty.entryCount == 0)
    let runningOnly = HermesActivity(threads: [HermesThreadActivity(profile: "a", sessionId: "1", state: HermesThreadActivity.working)])
    #expect(runningOnly.entryCount == 0)
    #expect(runningOnly.entryMark == nil)
}

@Test func grokBotsTabFollowsItsSwitch() {
    #expect(AppTabs.grokBotsVisible(switchOn: true, lastKnown: false))
    #expect(!AppTabs.grokBotsVisible(switchOn: false, lastKnown: true))
    #expect(AppTabs.grokBotsVisible(switchOn: nil, lastKnown: true))
    #expect(!AppTabs.grokBotsVisible(switchOn: nil, lastKnown: false))
}

@Test func hermesTabNeedsItsSwitchAndAHostModeThatIsNotOff() {
    #expect(AppTabs.hermesTabVisible(switchOn: true, mode: .full, lastKnown: false))
    #expect(!AppTabs.hermesTabVisible(switchOn: false, mode: .full, lastKnown: true))
    #expect(!AppTabs.hermesTabVisible(switchOn: true, mode: .off, lastKnown: true))
    #expect(AppTabs.hermesTabVisible(switchOn: nil, mode: .full, lastKnown: true))
    #expect(!AppTabs.hermesTabVisible(switchOn: nil, mode: nil, lastKnown: false))
}

@Test func barShowsOnlyTheTabsWhoseSwitchIsOn() {
    #expect(AppTabs.visible(grokBotsVisible: false, hermesVisible: false) == [.projects, .activity])
    #expect(AppTabs.visible(grokBotsVisible: true, hermesVisible: false) == [.projects, .activity, .grokBots])
    #expect(AppTabs.visible(grokBotsVisible: false, hermesVisible: true) == [.projects, .activity, .hermes])
    #expect(AppTabs.visible(grokBotsVisible: true, hermesVisible: true) == [.projects, .activity, .grokBots, .hermes])
}

@Test func selectedTabFallsBackToProjectsWhenItsSwitchTurnsOff() {
    #expect(AppTabs.resolve(.grokBots, grokBotsVisible: false, hermesVisible: true) == .projects)
    #expect(AppTabs.resolve(.hermes, grokBotsVisible: true, hermesVisible: false) == .projects)
    #expect(AppTabs.resolve(.grokBots, grokBotsVisible: true, hermesVisible: false) == .grokBots)
    #expect(AppTabs.resolve(.projects, grokBotsVisible: false, hermesVisible: false) == .projects)
}
