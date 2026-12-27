import SwiftUI

/// Every flight on record, newest first.
///
/// Exists because the zone timeline is derived entirely from these rows: if a
/// day is filed under the wrong date or jet lag looks wrong, the cause is always
/// a wrong flight, and there needs to be somewhere to see and delete it. Editing
/// is deliberately delete-and-re-add — a flight has six fields and a partial edit
/// that leaves the arrival zone stale would silently rewrite which zone every
/// later day was logged in.
struct FlightListView: View {
    @Environment(\.logStore) private var store

    let legs: [TravelLeg]

    private var sorted: [TravelLeg] { legs.sorted { $0.departAt > $1.departAt } }

    var body: some View {
        List {
            ForEach(sorted) { leg in
                VStack(alignment: .leading, spacing: 3) {
                    Text(leg.routeLabel.isEmpty ? "Flight" : leg.routeLabel)
                        .font(.body)
                    Text(timeLine(leg))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(shiftLine(leg))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .onDelete(perform: delete)
        }
        .navigationTitle("Flights")
        .toolbar { EditButton() }
    }

    /// Both ends in **their own** local time, which is the only rendering that
    /// matches a boarding pass — and the only one where a westbound flight does
    /// not appear to land before it left.
    private func timeLine(_ leg: TravelLeg) -> String {
        "\(format(leg.departAt, in: leg.fromZone)) → \(format(leg.arriveAt, in: leg.toZone))"
    }

    private func shiftLine(_ leg: TravelLeg) -> String {
        var parts = [String(format: "%.1fh in the air", leg.durationHours)]
        let shift = leg.zoneShiftHours
        if abs(shift) >= 0.5 {
            parts.append(String(format: "clock %+.0fh", shift))
        }
        return parts.joined(separator: " · ")
    }

    private func format(_ date: Date, in zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = .current
        f.timeZone = zone
        f.dateFormat = "MMM d, h:mm a"
        return f.string(from: date)
    }

    private func delete(_ offsets: IndexSet) {
        guard let store else { return }
        let ids = offsets.map { sorted[$0].id }
        for event in store.allEvents() where event.kind == .travel && ids.contains(event.id) {
            store.delete(event)
        }
    }
}
