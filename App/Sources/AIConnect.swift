import Foundation
import Observation
import Security

/// «Conectar con IA»: keeps a read-only copy of the library (`AISnapshot`) on Grade's MCP server
/// (mcp.grade.migueltaibo.com), so an AI the user links can read subjects, grades, what's needed
/// to pass, dates and the record. Off until the user turns it on; turning it off deletes the copy
/// and every link at once.
///
/// The channel (its id and the token that writes to it) lives in the iCloud Keychain, so every
/// device signed in to the same Apple ID publishes to the same channel and shows it as on.
@MainActor @Observable
final class AIConnection {
    static let server = URL(string: "https://mcp.grade.migueltaibo.com")!
    /// What the user pastes into the AI as the connector's address.
    static let mcpURL = server.appending(path: "mcp")

    struct Token: Identifiable, Decodable, Equatable {
        let id: String
        let name: String
        /// "oauth" (an AI linked with a code) or "personal" (a token created here).
        let kind: String
        /// "read" or "read write" (nil on older server responses).
        let scope: String?
        let createdAt: Double
        let lastUsedAt: Double?

        var created: Date { Date(timeIntervalSince1970: createdAt / 1000) }
        var lastUsed: Date? { lastUsedAt.map { Date(timeIntervalSince1970: $0 / 1000) } }
        var allowsWrite: Bool { scope?.split(separator: " ").contains("write") ?? true }
    }

    struct PairingCode: Equatable {
        let code: String
        let expiresAt: Date
    }

    /// A personal token, shown once right after it's created.
    struct NewToken: Identifiable, Equatable {
        let id: String
        let name: String
        let token: String
    }

    private(set) var isEnabled: Bool
    private(set) var isWorking = false
    private(set) var lastPublished: Date?
    private(set) var error: String?
    private(set) var tokens: [Token] = []
    /// AIs may change Grade, not just read it (shared by every device).
    private(set) var allowsChanges = true
    /// Applies what AIs asked to change.
    let changes: AIChanges

    private let library: Library
    private var publishTask: Task<Void, Never>?
    private var lastPublishedData: Data?

    init(library: Library) {
        self.library = library
        changes = AIChanges(library: library)
        isEnabled = ChannelKeychain.load()?.hasAI ?? false
        allowsChanges = ChannelKeychain.load()?.allowsAIChanges ?? true
        lastPublished = UserDefaults.standard.object(forKey: "aiLastPublished") as? Date
        changes.onApplied = { [weak self] in
            await self?.publishImmediately()
        }
    }

    // MARK: Turning it on and off

    func enable() async {
        await run {
            try await GradeServer.ensureChannel()
            try ChannelKeychain.update { $0.ai = true }
            self.isEnabled = true
            try await self.publish(force: true)
        }
    }

    /// Deletes the copy on the server and every link and token with it. The channel itself goes
    /// too, unless the subscribable calendar still uses it.
    func disable() async {
        await run {
            if let channel = ChannelKeychain.load() {
                do {
                    if channel.hasCalendars {
                        try await GradeServer.send("DELETE", "/api/snapshot")
                        try ChannelKeychain.update { $0.ai = false }
                    } else {
                        try await GradeServer.send("DELETE", "/api/channel")
                        ChannelKeychain.delete()
                    }
                } catch AIConnectError.unauthorized {
                    // Already gone on the server (turned off from another device): just forget it.
                    ChannelKeychain.delete()
                }
            }
            self.isEnabled = false
            self.tokens = []
            self.lastPublished = nil
            self.lastPublishedData = nil
            UserDefaults.standard.removeObject(forKey: "aiLastPublished")
        }
    }

    /// Picks up a channel turned on or off from another device (the iCloud Keychain syncs it).
    func refreshState() {
        let enabled = ChannelKeychain.load()?.hasAI ?? false
        allowsChanges = ChannelKeychain.load()?.allowsAIChanges ?? true
        if enabled != isEnabled {
            isEnabled = enabled
            if !enabled { tokens = [] }
        }
    }

    // MARK: Publishing

    /// The library changed: publish soon, once the edits settle.
    func noteChange() {
        guard isEnabled else { return }
        publishTask?.cancel()
        publishTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await publishNow()
        }
    }

    /// On opening: dates and "days left" are relative to today, so a day-old copy gets refreshed.
    func publishIfStale() {
        refreshState()
        guard isEnabled else { return }
        if let lastPublished, Date.now.timeIntervalSince(lastPublished) < 3600 { return }
        Task { await publishNow() }
    }

    func publishImmediately() async {
        publishTask?.cancel()
        publishTask = nil
        await publishNow()
    }

    func publishNow() async {
        guard isEnabled else { return }
        do {
            try await publish(force: false)
            error = nil
        } catch AIConnectError.unauthorized {
            // The channel was deleted elsewhere: this device stops publishing to it.
            ChannelKeychain.delete()
            isEnabled = false
        } catch {
            self.error = Self.describe(error)
        }
    }

    private func publish(force: Bool) async throws {
        var snapshot = library.aiSnapshot()
        snapshot.allowsChanges = allowsChanges
        let data = try AISnapshot.encoder.encode(snapshot)
        // `generatedAt` changes every time: compare without it so an unchanged library isn't resent.
        var still = snapshot
        still.generatedAt = .distantPast
        let comparable = try AISnapshot.encoder.encode(still)
        if !force, comparable == lastPublishedData, let lastPublished,
           Date.now.timeIntervalSince(lastPublished) < 3600 { return }
        struct Ok: Decodable { let ok: Bool? }
        let _: Ok = try await request("PUT", "/api/snapshot", body: data)
        lastPublishedData = comparable
        lastPublished = .now
        UserDefaults.standard.set(lastPublished, forKey: "aiLastPublished")
    }

    // MARK: Changes from AIs

    func setAllowsChanges(_ allows: Bool) async {
        allowsChanges = allows
        try? ChannelKeychain.update { $0.allowsAIChanges = allows }
        // The server reads it from the copy: it turns down changes as soon as this arrives.
        await run { try await self.publish(force: true) }
    }

    /// Applies what AIs asked to change since the last look.
    func checkForChanges() async {
        guard isEnabled else { return }
        await changes.check()
    }

    // MARK: Links and tokens

    /// A six-digit code the AI's sign-in page asks for, valid for five minutes.
    func newPairingCode() async -> PairingCode? {
        var result: PairingCode?
        await run {
            struct Code: Decodable { let code: String; let expiresAt: Double }
            let code: Code = try await self.request("POST", "/api/pair")
            result = PairingCode(code: code.code, expiresAt: Date(timeIntervalSince1970: code.expiresAt / 1000))
        }
        return result
    }

    func loadTokens() async {
        guard isEnabled else { return }
        await run {
            struct List: Decodable { let tokens: [Token] }
            let list: List = try await self.request("GET", "/api/tokens")
            self.tokens = list.tokens
        }
    }

    func createToken(name: String, canWrite: Bool = true) async -> NewToken? {
        var result: NewToken?
        await run {
            struct Body: Encodable { let name: String; let canWrite: Bool }
            struct Created: Decodable { let id: String; let name: String; let token: String }
            let created: Created = try await self.request(
                "POST", "/api/tokens", body: try JSONEncoder().encode(Body(name: name, canWrite: canWrite))
            )
            result = NewToken(id: created.id, name: created.name, token: created.token)
        }
        if result != nil { await loadTokens() }
        return result
    }

    func revoke(_ token: Token) async {
        await run {
            struct Ok: Decodable { let ok: Bool? }
            let _: Ok = try await self.request("DELETE", "/api/tokens/\(token.id)")
            self.tokens.removeAll { $0.id == token.id }
        }
    }

    // MARK: Plumbing

    private func run(_ work: () async throws -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await work()
            error = nil
        } catch {
            self.error = Self.describe(error)
        }
    }

    private func request<Response: Decodable>(_ method: String, _ path: String, body: Data? = nil) async throws -> Response {
        try await GradeServer.request(method, path, body: body)
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case AIConnectError.server(let status): "El servidor respondió con un error (\(status)). Prueba en un rato."
        case AIConnectError.unauthorized: "La conexión ya no existe. Vuelve a activarla."
        case let error as URLError where error.code == .notConnectedToInternet: "Sin conexión a internet."
        default: "No se pudo conectar con el servidor."
        }
    }
}

enum AIConnectError: Error {
    case unauthorized
    case server(Int)
}

/// The channel's id and write token, in the iCloud Keychain (synchronizable) so all the user's
/// devices share it.
enum ChannelKeychain {
    struct Channel: Codable {
        let channelID: String
        let writeToken: String
        /// «Conectar con IA» is on. `nil` in channels from before the calendar: those were the AI's.
        var ai: Bool?
        /// The subscribable calendars, the same on every device.
        var calendars: [SubscribedCalendar]?
        /// AIs may change Grade (absent: yes).
        var allowsAIChanges: Bool?
        /// The single calendar of the first TestFlight builds, moved into `calendars` on load.
        var calendarToken: String?
        var calendarFilter: CalendarFilter?

        var hasAI: Bool { ai ?? true }
        var hasCalendars: Bool { !(calendars ?? []).isEmpty }
    }

    /// Changes the stored channel (there must be one).
    static func update(_ change: (inout Channel) -> Void) throws {
        guard var channel = load() else { throw AIConnectError.unauthorized }
        change(&channel)
        try save(channel)
    }

    private static let service = "com.migueltaibo.grade.ai"
    private static let account = "channel"

    private static var base: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: true,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    static func load() -> Channel? {
        guard var channel = loadStored() else { return nil }
        // The one calendar of the first builds is the first of the list now (the server moved it
        // to id "legacy-<channel>", same address).
        if let token = channel.calendarToken, channel.calendars == nil {
            channel.calendars = [SubscribedCalendar(
                id: "legacy-\(channel.channelID)", name: "Grade", token: token,
                filter: channel.calendarFilter ?? CalendarFilter(), colorHex: nil
            )]
            channel.calendarToken = nil
            channel.calendarFilter = nil
            try? save(channel)
        }
        return channel
    }

    private static func loadStored() -> Channel? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Channel.self, from: data)
    }

    static func save(_ channel: Channel) throws {
        let data = try JSONEncoder().encode(channel)
        SecItemDelete(base as CFDictionary)
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw AIConnectError.server(Int(status)) }
    }

    static func delete() {
        SecItemDelete(base as CFDictionary)
    }
}


/// Grade's server (mcp.grade.migueltaibo.com): one channel per user, shared by «Conectar con IA»
/// and the subscribable calendar, with the token that writes to it in the iCloud Keychain.
enum GradeServer {
    static let base = URL(string: "https://mcp.grade.migueltaibo.com")!

    /// A channel to write to: the one in the keychain, or a new one.
    @discardableResult
    static func ensureChannel() async throws -> ChannelKeychain.Channel {
        if let channel = ChannelKeychain.load() { return channel }
        struct Created: Decodable { let channelId: String; let writeToken: String }
        let created: Created = try await request("POST", "/api/channels", authorized: false)
        // A new channel starts with nothing on: each feature turns itself on.
        let channel = ChannelKeychain.Channel(channelID: created.channelId, writeToken: created.writeToken, ai: false)
        try ChannelKeychain.save(channel)
        return channel
    }

    static func request<Response: Decodable>(
        _ method: String, _ path: String, body: Data? = nil, contentType: String = "application/json",
        authorized: Bool = true
    ) async throws -> Response {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = 30
        if let body {
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if authorized {
            guard let channel = ChannelKeychain.load() else { throw AIConnectError.unauthorized }
            request.setValue("Bearer \(channel.writeToken)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw AIConnectError.unauthorized }
        guard (200..<300).contains(status) else { throw AIConnectError.server(status) }
        return try JSONDecoder().decode(Response.self, from: data)
    }

    /// For calls whose answer is just «ok».
    static func send(_ method: String, _ path: String, body: Data? = nil, contentType: String = "application/json") async throws {
        struct Ok: Decodable { let ok: Bool? }
        let _: Ok = try await request(method, path, body: body, contentType: contentType)
    }
}
