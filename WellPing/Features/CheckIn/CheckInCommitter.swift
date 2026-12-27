import Foundation

/// Turns a `CheckInDraft` into stored events.
///
/// Kept separate from the flow view so the conversion is testable without
/// driving any UI, and so backfill, the notification action, autosave and the
/// normal flow all write data the same way.
///
/// **Re-answering replaces.** A signal being written is cleared first, so
/// editing a day twice cannot leave a stale value beside the new one. That is
/// also what makes autosave safe: committing caffeine ten times as you drag is
/// ten replacements, not ten additions.
struct CheckInCommitter {

    let store: LogStore
    let settings: AppSettings

    init(store: LogStore, settings: AppSettings = .shared) {
        self.store = store
        self.settings = settings
    }

    /// Commit some or all of a draft.
    ///
    /// - Parameters:
    ///   - kinds: which signals to write. `nil` means every signal in the mode —
    ///     what the final commit does. Autosave passes the handful that changed.
    ///   - finalizing: when true, a **visible** card left blank is recorded as
    ///     an affirmative "none" (see `SignalUI.blankMeansNone`). This is what
    ///     makes "I scrolled past the symptoms card" mean "no symptoms" without
    ///     losing the ability to tell an unasked question from an answered one.
    ///   - visibleKinds: the cards actually on screen. Only these can be
    ///     converted to "none"; a card that was never shown stays skipped.
    func commit(
        _ draft: CheckInDraft,
        kinds: [EventKind]? = nil,
        finalizing: Bool = true,
        visibleKinds: Set<EventKind> = []
    ) {
        let context = makeContext(for: draft, finalizing: finalizing)
        // Mode kinds cover every card. Automatic signals that ride on another
        // card (steps on exercise) are not in that list, so also commit any
        // persistence-table kind the draft actually holds or touched.
        let targets = kinds ?? {
            var result = CheckInDraft.kinds(for: draft.mode)
            for signal in SignalPersistenceTable.all where !result.contains(signal.kind) {
                if signal.hasContent(draft)
                    || draft.touchedKinds.contains(signal.kind)
                    || draft.explicitlyNone.contains(signal.kind) {
                    result.append(signal.kind)
                }
            }
            return result
        }()

        for kind in targets {
            guard let signal = SignalPersistenceTable.of(kind) else { continue }
            var state = draft.answerState(for: kind)

            if finalizing,
               state == .skipped,
               visibleKinds.contains(kind),
               SignalRegistry.ui(for: kind).blankMeansNone {
                state = .explicitlyNone
            }

            switch state {
            case .skipped:
                // Emptying a card *is* an instruction to delete; scrolling past
                // one is not. `touchedKinds` is the only thing that can tell
                // them apart, since both look identical in the draft.
                if draft.touchedKinds.contains(kind), !signal.isAdditive {
                    store.clear(kind: kind, on: draft.dayKey)
                }
                continue

            case .explicitlyNone:
                // An additive signal is never "none" and must never be cleared —
                // `recordNone` starts with a blanket clear that would wipe
                // quick-logged moods.
                guard !signal.isAdditive else { continue }
                store.recordNone(kind: kind, on: draft.dayKey)

            case .answered:
                if !signal.isAdditive {
                    if signal.preservesImported {
                        store.clearManual(kind: kind, on: draft.dayKey)
                    } else {
                        store.clear(kind: kind, on: draft.dayKey)
                    }
                }
                signal.write(draft, context)
            }
        }

        // Preserve a typed end-of-day note even when no emotion was picked —
        // otherwise the "anything worth remembering?" text is silently dropped.
        // (When mood *was* picked, the note rides along on that event instead.)
        if finalizing,
           !draft.moodNote.isEmpty,
           draft.moodEmotion == nil,
           targets.contains(.mood) {
            let when = context.isToday ? Date() : context.at(hours: 21)
            store.add(kind: .mood, startAt: when, dayKey: draft.dayKey,
                      dayPart: context.dayPart(of: when), note: draft.moodNote)
        }
    }

    func makeContext(for draft: CheckInDraft, finalizing: Bool = true) -> CommitContext {
        let zone = settings.zoneForDay(draft.dayKey)
        return CommitContext(
            store: store,
            settings: settings,
            dayKey: draft.dayKey,
            dayStart: DayKey.date(from: draft.dayKey, zone: zone) ?? .now,
            zone: zone,
            extraLegs: draft.flights.map(\.asLeg),
            isToday: draft.dayKey == settings.todayKey,
            finalizing: finalizing
        )
    }
}

/// Loads an existing day back into a draft, so backfilling or re-editing a day
/// starts from what is already there rather than from blank.
///
/// This is also what makes partial same-day entry work: whatever autosave wrote
/// at lunch is read back when the evening check-in opens.
enum DraftLoader {

    static func load(
        dayKey: String,
        mode: CheckInDraft.Mode,
        store: LogStore,
        focusKinds: Set<EventKind>? = nil
    ) -> CheckInDraft {
        let draft = CheckInDraft(
            dayKey: dayKey,
            mode: mode,
            zone: store.settings.zoneForDay(dayKey)
        )
        draft.focusKinds = focusKinds
        let byKind = Dictionary(grouping: store.events(on: dayKey), by: \.kind)

        for (kind, events) in byKind {
            guard let signal = SignalPersistenceTable.of(kind) else { continue }

            // A "none" sentinel is the answer; there is no payload to load.
            if events.contains(where: { $0.tags.contains(EventTag.noneReported) }) {
                draft.explicitlyNone.insert(kind)
                continue
            }
            signal.load(events.sorted { $0.startAt < $1.startAt }, draft)
        }

        // Steps ride on the exercise card (no dedicated card). A day with a
        // typed step count and no gym session must still surface that card, or
        // the number becomes uneditable.
        if draft.hasContent(for: .steps) {
            draft.addedKinds.insert(.exercise)
        }

        return draft
    }
}

/// Which supplement an event refers to.
enum SupplementType: String, CaseIterable, Codable, Sendable {
    case iron
    case vitaminD

    var label: String {
        switch self {
        case .iron:      return "Iron"
        case .vitaminD:  return "Vitamin D"
        }
    }
}
