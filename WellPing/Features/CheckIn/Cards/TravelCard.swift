import SwiftUI

/// Flights.
///
/// A logged flight does three things no other entry can:
///
/// 1. **It keeps the travel time in the day.** The flight is filed under the
///    departure day, so a fourteen-hour hop is a logged stretch rather than a
///    hole in the record between two half-empty days.
/// 2. **It moves the clock.** Every day key written after the arrival instant is
///    produced in the destination zone (`ZoneTimeline`), so "today" means the day
///    you are actually living rather than the one back home.
/// 3. **It creates jet lag.** The circadian model takes the zone shift as debt on
///    landing and pays it down over the following days, which is what makes
///    "am I tired because of the flight or because of the coffee" answerable.
///
/// The times are entered in **local clock time at each end**, because that is
/// what a boarding pass says. The absolute instants are derived from the two
/// zones — which is also the only interpretation under which a 6-hour flight
/// landing "before" it left makes sense.
struct TravelCard: View {
    @Environment(\.palette) private var palette
    @Bindable var draft: CheckInDraft

    @State private var isAdding = false
    @State private var new = CheckInDraft.FlightDraft()

    private var accent: Color { palette.unknown }

    var body: some View {
        CheckInCardScaffold(
            kind: .travel,
            subtitle: "Flights shift the clock and start the jet-lag count.",
            draft: draft
        ) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(draft.flights) { flight in
                    flightRow(flight)
                }

                if isAdding {
                    entryForm
                } else {
                    PixelButton(title: "+ Add a flight", style: .secondary) {
                        let zone = AppSettings.shared.zoneForDay(draft.dayKey)
                        let depart = WallClock.instant(
                            dayKey: draft.dayKey, hour: 20, minute: 0, zone: zone
                        ) ?? Date()
                        let next = DayKey.offset(draft.dayKey, by: 1) ?? draft.dayKey
                        let arrive = WallClock.instant(
                            dayKey: next, hour: 8, minute: 0, zone: zone
                        ) ?? depart.addingTimeInterval(12 * 3600)
                        new = CheckInDraft.FlightDraft(
                            departAt: depart,
                            arriveAt: arrive,
                            fromZoneID: zone.identifier,
                            toZoneID: zone.identifier
                        )
                        isAdding = true
                    }
                }
            }
        }
    }

    // MARK: Rows

    private func flightRow(_ flight: CheckInDraft.FlightDraft) -> some View {
        let from = TimeZone(identifier: flight.fromZoneID) ?? .current
        let to = TimeZone(identifier: flight.toZoneID) ?? .current
        let shift = (Double(to.secondsFromGMT(for: flight.arriveAt))
                     - Double(from.secondsFromGMT(for: flight.departAt))) / 3600

        return HStack(spacing: 10) {
            Image(systemName: "airplane")
                .foregroundStyle(palette.ink)
            VStack(alignment: .leading, spacing: 1) {
                Text(routeLabel(flight))
                    .font(WPFont.body)
                    .foregroundStyle(palette.ink)
                Text(subtitle(flight, shift: shift))
                    .font(WPFont.caption)
                    .foregroundStyle(palette.inkSoft)
            }
            Spacer(minLength: 0)
            Button {
                draft.flights.removeAll { $0.id == flight.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(palette.inkSoft.opacity(0.6))
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 3)
    }

    private func routeLabel(_ flight: CheckInDraft.FlightDraft) -> String {
        let from = flight.fromLabel.isEmpty ? shortZone(flight.fromZoneID) : flight.fromLabel
        let to = flight.toLabel.isEmpty ? shortZone(flight.toZoneID) : flight.toLabel
        return "\(from) → \(to)"
    }

    private func subtitle(_ flight: CheckInDraft.FlightDraft, shift: Double) -> String {
        let hours = max(0, flight.arriveAt.timeIntervalSince(flight.departAt) / 3600)
        var parts = [String(format: "%.1fh in the air", hours)]
        if abs(shift) >= 0.5 {
            parts.append(shift > 0 ? "+\(Int(shift))h east" : "\(Int(shift))h west")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Entry

    private var entryForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            leg(
                title: "Leaving",
                label: Binding(get: { new.fromLabel }, set: { new.fromLabel = $0 }),
                zoneID: Binding(
                    get: { new.fromZoneID },
                    set: { newID in
                        let old = TimeZone(identifier: new.fromZoneID) ?? .current
                        let neu = TimeZone(identifier: newID) ?? .current
                        new.departAt = WallClock.reinterpret(new.departAt, from: old, to: neu)
                        new.fromZoneID = newID
                    }
                ),
                date: Binding(get: { new.departAt }, set: { new.departAt = $0 })
            )
            leg(
                title: "Landing",
                label: Binding(get: { new.toLabel }, set: { new.toLabel = $0 }),
                zoneID: Binding(
                    get: { new.toZoneID },
                    set: { newID in
                        let old = TimeZone(identifier: new.toZoneID) ?? .current
                        let neu = TimeZone(identifier: newID) ?? .current
                        new.arriveAt = WallClock.reinterpret(new.arriveAt, from: old, to: neu)
                        new.toZoneID = newID
                    }
                ),
                date: Binding(get: { new.arriveAt }, set: { new.arriveAt = $0 })
            )

            Text(flightTimeSummary)
                .font(WPFont.caption)
                .foregroundStyle(palette.inkSoft)

            HStack(spacing: 10) {
                PixelButton(title: "Add", style: .primary, accent: palette.water) {
                    draft.clearNone(.travel)
                    draft.flights.append(new)
                    isAdding = false
                }
                .disabled(new.arriveAt <= new.departAt)
                PixelButton(title: "Cancel", style: .ghost) { isAdding = false }
            }

            if new.arriveAt <= new.departAt {
                PixelButton(title: "Landing is the next day", style: .secondary) {
                    new.arriveAt = new.arriveAt.addingTimeInterval(24 * 3600)
                }
            }
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 8).fill(palette.water.opacity(palette.isDark ? 0.10 : 0.14))
        }
    }

    private func leg(
        title: String,
        label: Binding<String>,
        zoneID: Binding<String>,
        date: Binding<Date>
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(WPFont.bodyBold)
                .foregroundStyle(palette.ink)

            TextField("airport or city", text: label)
                .font(WPFont.body)
                .textInputAutocapitalization(.characters)
                .padding(9)
                .background { RoundedRectangle(cornerRadius: 6).fill(palette.shallow.opacity(0.5)) }

            DatePicker("", selection: date)
                .labelsHidden()
                .font(WPFont.body)
                .environment(\.timeZone, TimeZone(identifier: zoneID.wrappedValue) ?? .current)
                .environment(\.calendar, WallClock.calendar(TimeZone(identifier: zoneID.wrappedValue) ?? .current))

            Picker("Time zone", selection: zoneID) {
                ForEach(TimeZoneCatalog.common) { zone in
                    Text(zone.displayName).tag(zone.identifier)
                }
            }
            .font(WPFont.caption)
        }
    }

    private var flightTimeSummary: String {
        let hours = new.arriveAt.timeIntervalSince(new.departAt) / 3600
        guard hours > 0 else { return "landing has to be after leaving" }
        let from = TimeZone(identifier: new.fromZoneID) ?? .current
        let to = TimeZone(identifier: new.toZoneID) ?? .current
        let shift = (Double(to.secondsFromGMT(for: new.arriveAt))
                     - Double(from.secondsFromGMT(for: new.departAt))) / 3600
        if abs(shift) < 0.5 {
            return String(format: "%.1f hours, same time zone", hours)
        }
        let direction = shift > 0 ? "ahead" : "behind"
        return String(
            format: "%.1f hours · clock jumps %+.0fh, so you land %.0fh %@ your body",
            hours, shift, abs(shift), direction
        )
    }

    private func shortZone(_ id: String) -> String { TimeZoneCatalog.city(id) }
}
