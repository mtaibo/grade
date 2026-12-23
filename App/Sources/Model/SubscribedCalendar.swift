import Foundation

/// One subscribable calendar as the iCloud Keychain keeps it. This version has no screen for them:
/// it's here so saving the channel never drops the ones made in a version that does.
struct SubscribedCalendar: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var token: String
    var filter: CalendarFilter
    /// "#RRGGBB"; `nil` = the app's colour.
    var colorHex: String?
}
