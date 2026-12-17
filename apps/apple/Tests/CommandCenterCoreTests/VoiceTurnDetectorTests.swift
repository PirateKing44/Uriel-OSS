import Foundation
import Testing
@testable import CommandCenterCore

@Suite("Voice turn detector")
struct VoiceTurnDetectorTests {
    private let start = Date(timeIntervalSince1970: 1000)

    @Test func nothingBeforeAnyoneSpeaks() {
        let detector = VoiceTurnDetector()
        #expect(!detector.isSpeaking)
        #expect(!detector.shouldCommit(now: start))
    }

    @Test func aTurnSendsAfterTheQuietBit() {
        var detector = VoiceTurnDetector(silenceToEnd: 1.0, minimumTurn: 0.3)
        detector.heard(at: start)
        let whileTalking = detector.shouldCommit(now: start.addingTimeInterval(0.5))
        #expect(!whileTalking)

        detector.heard(at: start.addingTimeInterval(0.6))
        let tooSoon = detector.shouldCommit(now: start.addingTimeInterval(1.4))
        #expect(!tooSoon)

        let quietLongEnough = detector.shouldCommit(now: start.addingTimeInterval(1.61))
        #expect(quietLongEnough)
    }

    @Test func aBlipBelowTheMinimumWaits() {
        var detector = VoiceTurnDetector(silenceToEnd: 0.5, minimumTurn: 0.75)
        detector.heard(at: start)
        let tooEarly = detector.shouldCommit(now: start.addingTimeInterval(0.6))
        #expect(!tooEarly)
        let allowed = detector.shouldCommit(now: start.addingTimeInterval(0.8))
        #expect(allowed)
    }

    @Test func aLongRamblesSendsAtTheCeiling() {
        var detector = VoiceTurnDetector(silenceToEnd: 5, minimumTurn: 0.3, maximumTurn: 10)
        detector.heard(at: start)
        for step in stride(from: 0.5, through: 9.5, by: 0.5) {
            detector.heard(at: start.addingTimeInterval(step))
            let ready = detector.shouldCommit(now: start.addingTimeInterval(step))
            #expect(!ready)
        }
        let ceiling = detector.shouldCommit(now: start.addingTimeInterval(10))
        #expect(ceiling)
    }

    @Test func resetForgetsTheTurn() {
        var detector = VoiceTurnDetector()
        detector.heard(at: start)
        detector.reset()
        #expect(!detector.isSpeaking)
        #expect(!detector.shouldCommit(now: start.addingTimeInterval(99)))
    }
}

@Test func voicePrivacyKeepsSpeechOnDeviceAndAsksBeforeSendingItToApple() {
    #expect(VoicePrivacy.decision(supportsOnDevice: true, consented: false) == .onDevice)
    #expect(VoicePrivacy.decision(supportsOnDevice: true, consented: true) == .onDevice)
    #expect(VoicePrivacy.decision(supportsOnDevice: false, consented: false) == .needsConsent)
    #expect(VoicePrivacy.decision(supportsOnDevice: false, consented: true) == .serverWithConsent)
}
