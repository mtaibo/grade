import Foundation

extension Calendar {
    /// The moment a day's clock shows `minutes` from midnight ("9:00" is 540): what a class at 9:00
    /// or an alert "el día antes a las 20:00" means. Adding minutes to midnight instead would be an
    /// hour off on the days the clocks change. A time the change skips (2:30 when 2:00 jumps to
    /// 3:00) lands on the next one that exists; 24:00 and later go on into the next day.
    func date(minutes: Int, on day: Date) -> Date? {
        let minutes = max(minutes, 0)
        let start = startOfDay(for: day)
        guard let base = self.date(byAdding: .day, value: minutes / (24 * 60), to: start) else { return nil }
        let rest = minutes % (24 * 60)
        return self.date(
            bySettingHour: rest / 60, minute: rest % 60, second: 0, of: base,
            matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward
        )
    }

    /// The other way round: minutes from midnight on a date's own clock.
    func minutesOfDay(_ date: Date) -> Int {
        let parts = dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}
