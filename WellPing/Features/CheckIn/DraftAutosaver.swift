import Foundation
import Observation

/// Persists a check-in as it is entered, not when it is submitted.
///
/// **Why observation tracking rather than a hook on every card.** The obvious
/// design is `draft.didEdit(.caffeine)` at each mutation site. There are around
/// thirty such sites across ten cards, every new card adds more, and a forgotten
/// call is a silent data-loss bug that only shows up when someone closes the app
/// mid-check-in. Watching the draft instead means a card cannot forget: any
/// mutation to any observed property re-arms the watcher.
///
/// **Why digests rather than committing everything.** A single keystroke in the
/// food field would otherwise rewrite mood, fatigue, sleep and the rest. Each
/// signal reports a `digest` of its own draft state; only the signals whose
/// digest actually moved are written. So dragging a caffeine span touches
/// caffeine rows and nothing else.
@Observable
final class DraftAutosaver {

    private let draft: CheckInDraft
    private let committer: CheckInCommitter
    private let visibleKinds: () -> Set<EventKind>

    /// Last digest committed, per signal.
    private var committed: [EventKind: Int] = [:]
    private var pending: Task<Void, Never>?
    private var isStopped = false

    /// Long enough that a burst of keystrokes or a drag collapses into one
    /// write, short enough that closing the app right after a tap is safe.
    private let debounce: Duration = .milliseconds(400)

    init(
        draft: CheckInDraft,
        committer: CheckInCommitter,
        visibleKinds: @escaping () -> Set<EventKind>
    ) {
        self.draft = draft
        self.committer = committer
        self.visibleKinds = visibleKinds
        // Everything already in the draft came from the store, so it is by
        // definition already committed. Seeding this prevents the first
        // observed change from rewriting every signal on the day.
        self.committed = Self.digests(of: draft)
        arm()
    }

    /// Stop watching. Called when the flow closes, after the final commit.
    func stop() {
        isStopped = true
        pending?.cancel()
        pending = nil
    }

    /// Write everything outstanding right now, and apply the blank-means-none
    /// rule. Called on Submit, not on Close.
    func finalizeNow() {
        pending?.cancel()
        pending = nil
        committer.commit(
            draft,
            kinds: nil,
            finalizing: true,
            visibleKinds: visibleKinds()
        )
        committed = Self.digests(of: draft)
    }

    /// Persist in-progress answers without treating blank cards as "none".
    /// Close and swipe-away use this so leaving mid-check-in does not invent
    /// "I had no caffeine" for a card you never reached.
    func abandon() {
        pending?.cancel()
        pending = nil
        flush()
        stop()
    }

    // MARK: - Watching

    private func arm() {
        guard !isStopped else { return }
        withObservationTracking {
            // Touch every signal's draft state so the tracker registers a
            // dependency on all of it. The digests are the read.
            _ = Self.digests(of: draft)
            _ = draft.explicitlyNone
        } onChange: { [weak self] in
            // Fires *before* the mutation lands, so the new value is only
            // readable on the next turn of the main actor.
            Task { @MainActor [weak self] in
                self?.scheduleFlush()
                self?.arm()
            }
        }
    }

    @MainActor
    private func scheduleFlush() {
        guard !isStopped else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.debounce)
            guard !Task.isCancelled else { return }
            self.flush()
        }
    }

    /// Commit only the signals whose draft state changed.
    private func flush() {
        guard !isStopped else { return }
        let current = Self.digests(of: draft)
        var changed: [EventKind] = []

        for (kind, digest) in current where committed[kind] != digest {
            changed.append(kind)
        }
        // A newly-marked "none" changes no payload digest, so check it directly.
        for kind in draft.explicitlyNone where committed[kind] != noneDigest {
            changed.append(kind)
        }

        guard !changed.isEmpty else { return }

        // Anything whose digest moved was edited by hand, which is what lets the
        // committer distinguish "emptied this card" from "never opened it".
        // Not observed by `arm`, so writing it here cannot re-trigger a flush.
        draft.touchedKinds.formUnion(changed)

        // `finalizing: false` — an in-progress blank card is a blank card, not
        // an assertion that you had none. That decision waits for Done.
        committer.commit(draft, kinds: Array(Set(changed)), finalizing: false)

        for kind in changed {
            committed[kind] = draft.explicitlyNone.contains(kind) ? noneDigest : current[kind]
        }
    }

    private let noneDigest = Int.min + 1

    private static func digests(of draft: CheckInDraft) -> [EventKind: Int] {
        var result: [EventKind: Int] = [:]
        for signal in SignalPersistenceTable.all {
            result[signal.kind] = signal.digest(draft)
        }
        return result
    }
}
