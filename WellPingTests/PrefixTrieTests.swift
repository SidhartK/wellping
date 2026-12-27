import XCTest
import SwiftData
import UserNotifications
@testable import WellPing

final class PrefixTrieTests: XCTestCase {

    private let day: TimeInterval = 24 * 3600

    func testCompletesByPrefixCaseInsensitively() {
        var trie = PrefixTrie()
        trie.insert("Pizza")
        trie.insert("pad thai")
        trie.insert("Pho")
        trie.insert("salad")

        XCTAssertEqual(Set(trie.completions(for: "p", limit: 10)), ["Pizza", "pad thai", "Pho"])
        XCTAssertEqual(trie.completions(for: "PI"), ["Pizza"])
        XCTAssertEqual(trie.completions(for: "  ph "), ["Pho"])
        XCTAssertEqual(trie.completions(for: "x"), [])
    }

    func testEachKeystrokeNarrowsTheCompletions() {
        var trie = PrefixTrie()
        for word in ["chicken curry", "chickpea salad", "chips", "cheese toastie"] {
            trie.insert(word)
        }

        XCTAssertEqual(trie.completions(for: "c", limit: 10).count, 4)
        XCTAssertEqual(trie.completions(for: "ch", limit: 10).count, 4)
        XCTAssertEqual(Set(trie.completions(for: "chi", limit: 10)),
                       ["chicken curry", "chickpea salad", "chips"])
        XCTAssertEqual(Set(trie.completions(for: "chick", limit: 10)),
                       ["chicken curry", "chickpea salad"])
        XCTAssertEqual(trie.completions(for: "chicke", limit: 10), ["chicken curry"])
    }

    func testRanksByFrequencyThenRecency() {
        let base = Date(timeIntervalSinceReferenceDate: 0)
        var trie = PrefixTrie()
        trie.insert("burrito", at: base)
        trie.insert("burrito", at: base.addingTimeInterval(day))
        trie.insert("burger", at: base.addingTimeInterval(5 * day))
        trie.insert("bun cha", at: base.addingTimeInterval(2 * day))

        XCTAssertEqual(trie.completions(for: "bu", limit: 3), ["burrito", "burger", "bun cha"])
        XCTAssertEqual(trie.completions(for: "bu", limit: 1), ["burrito"])
    }

    func testMergesSpellingsAndKeepsMostRecentDisplay() {
        let base = Date(timeIntervalSinceReferenceDate: 0)
        var trie = PrefixTrie()
        trie.insert("chipotle", at: base)
        trie.insert("Chipotle ", at: base.addingTimeInterval(day))
        trie.insert("CHIPOTLE", at: base.addingTimeInterval(-day))

        XCTAssertEqual(trie.entries.count, 1)
        XCTAssertEqual(trie.entries.first?.count, 3)
        XCTAssertEqual(trie.completions(for: "c"), ["Chipotle"])
    }

    func testIgnoresDiacriticsAndBlankInput() {
        var trie = PrefixTrie()
        trie.insert("Café Rouge")
        trie.insert("   ")
        trie.insert("")

        XCTAssertEqual(trie.entries.count, 1)
        XCTAssertEqual(trie.completions(for: "cafe"), ["Café Rouge"])
    }

    func testExactMatchIsNotSuggestedBackUnlessAsked() {
        var trie = PrefixTrie()
        trie.insert("pizza")
        trie.insert("pizza margherita")

        XCTAssertEqual(trie.completions(for: "Pizza"), ["pizza margherita"])
        XCTAssertEqual(Set(trie.completions(for: "pizza", excludingExact: false)),
                       ["pizza", "pizza margherita"])
    }

    func testEmptyPrefixReturnsTopEntries() {
        let base = Date(timeIntervalSinceReferenceDate: 0)
        var trie = PrefixTrie()
        trie.insert("toast", at: base)
        trie.insert("toast", at: base)
        trie.insert("ramen", at: base.addingTimeInterval(day))
        trie.insert("sushi", at: base)

        XCTAssertEqual(trie.completions(for: "", limit: 2), ["toast", "ramen"])
        XCTAssertEqual(PrefixTrie().completions(for: ""), [])
        XCTAssertEqual(trie.completions(for: "t", limit: 0), [])
    }

    // MARK: Built from the store

    func testStoreTriesUseSubmittedFoodsAndPlacesOnly() {
        let container = ModelContainerFactory.make(inMemory: true)
        let defaults = UserDefaults(suiteName: "WellPingTrie-\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        let store = LogStore(context: ModelContext(container), settings: settings)
        let committer = CheckInCommitter(store: store, settings: settings)

        let submitted = CheckInDraft(dayKey: "2026-07-20", mode: .evening)
        submitted.meals = [
            .init(hour: 13, label: "Burrito bowl", placeName: "Chipotle"),
            .init(hour: 19, label: "pasta"),
        ]
        committer.commit(submitted)

        let second = CheckInDraft(dayKey: "2026-07-21", mode: .evening)
        second.meals = [.init(hour: 13, label: "burrito bowl", placeName: "chipotle")]
        committer.commit(second)

        // Autosave of a half-typed restaurant must not become a suggestion.
        let typing = CheckInDraft(dayKey: "2026-07-22", mode: .evening)
        typing.meals = [.init(hour: 12, label: "soup", placeName: "Chi")]
        committer.commit(typing, finalizing: false)

        let foods = store.foodTrie()
        XCTAssertEqual(foods.completions(for: "bur"), ["burrito bowl"])
        XCTAssertEqual(foods.entries.first { $0.text.lowercased() == "burrito bowl" }?.count, 2)
        XCTAssertEqual(foods.completions(for: "pa"), ["pasta"])

        let places = store.placeTrie()
        XCTAssertEqual(places.entries.count, 1)
        XCTAssertEqual(places.entries.first?.count, 2)
        XCTAssertEqual(places.completions(for: "ch"), ["Chipotle"])
    }
}

final class NotificationRouteTests: XCTestCase {

    private typealias Route = NotificationResponseRoute
    private typealias Category = NotificationScheduler.Category

    func testTappingEachPingOpensItsScreen() {
        let tap = UNNotificationDefaultActionIdentifier
        XCTAssertEqual(Route.of(category: Category.middayMood, action: tap), .open(.quickMood))
        XCTAssertEqual(Route.of(category: Category.morning, action: tap), .open(.checkIn(.morning)))
        XCTAssertEqual(Route.of(category: Category.evening, action: tap), .open(.checkIn(.evening)))
    }

    func testBannerActionsLogMoodWithoutOpening() {
        for category in [Category.morning, Category.evening] {
            XCTAssertEqual(Route.of(category: category, action: NotificationScheduler.Action.moodBad),
                           .logMood(.stressed))
            XCTAssertEqual(Route.of(category: category, action: NotificationScheduler.Action.moodOk),
                           .logMood(.calm))
            XCTAssertEqual(Route.of(category: category, action: NotificationScheduler.Action.moodGood),
                           .logMood(.happy))
        }
    }

    func testDismissAndUnknownAreIgnored() {
        XCTAssertEqual(Route.of(category: Category.evening, action: UNNotificationDismissActionIdentifier),
                       .ignore)
        XCTAssertEqual(Route.of(category: "something.else", action: UNNotificationDefaultActionIdentifier),
                       .ignore)
        XCTAssertEqual(Route.of(category: Category.middayMood, action: "unknown.action"), .ignore)
    }

    func testDeepLinkRequestsAreConsumedOnce() {
        let links = DeepLinks()
        links.open(.quickMood)
        links.open(.checkIn(.morning))
        XCTAssertEqual(links.requestID, 2)
        XCTAssertEqual(links.consume(), .checkIn(.morning))
        XCTAssertNil(links.consume())
        XCTAssertEqual(links.requestID, 2)
    }
}
