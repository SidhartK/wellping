import XCTest
@testable import WellPing

final class WhatsNewTests: XCTestCase {

    private func freshSettings() -> AppSettings {
        AppSettings(defaults: UserDefaults(suiteName: "WhatsNew-\(UUID().uuidString)")!)
    }

    func testShowsOnceThenStaysAway() {
        let settings = freshSettings()
        let center = WhatsNewCenter(settings: settings)
        XCTAssertFalse(center.hasSeenCurrent)

        center.presentIfUnseen()
        XCTAssertTrue(center.isPresented)

        center.isPresented = false
        center.markSeen()
        XCTAssertEqual(settings.lastSeenWhatsNew, WhatsNew.currentID)

        // A later launch reads the stored id and stays quiet.
        let relaunched = WhatsNewCenter(settings: settings)
        relaunched.presentIfUnseen()
        XCTAssertFalse(relaunched.isPresented)
    }

    func testMarkingUnseenInSettingsBringsItBack() {
        let settings = freshSettings()
        let center = WhatsNewCenter(settings: settings)
        center.markSeen()

        center.hasSeenCurrent = false          // the Settings toggle
        XCTAssertNil(settings.lastSeenWhatsNew)

        center.presentIfUnseen()
        XCTAssertTrue(center.isPresented)
    }

    /// A new announcement id re-arms the sheet for people who saw the old one.
    func testAnOlderSeenIDCountsAsUnseen() {
        let settings = freshSettings()
        settings.lastSeenWhatsNew = "2025-01-something-else"
        XCTAssertFalse(WhatsNewCenter(settings: settings).hasSeenCurrent)
    }

    func testShowNowIgnoresTheSeenFlag() {
        let center = WhatsNewCenter(settings: freshSettings())
        center.markSeen()
        center.showNow()
        XCTAssertTrue(center.isPresented)
    }
}
