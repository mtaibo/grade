import Foundation
import Observation
import Security

/// «Conectar con IA»: keeps a copy of the library (`AISnapshot`) on Grade's MCP server
/// (mcp.grade.migueltaibo.com), so an AI the user links can read subjects, grades, what's needed
/// to pass, dates and the record, and ask for changes if it's allowed to. Off until the user turns
/// it on; turning it off deletes the copy and every link at once.
///
/// The channel (its id and the token that writes to it) lives in the iCloud Keychain, so every
/// device signed in to the same Apple ID publishes to the same channel and shows it as on.
@MainActor @Observable
final class AIConnection {
    /// What the user pastes into the AI as the connector's address.
    static let mcpURL = GradeServer.base.appending(path: "mcp")

    struct Token: Identifiable, Decodable, Equatable {
        let id: String
        let name: String
        /// "oauth" (an AI linked with a code) or "personal" (a token created here).
        let kind: String
        /// "read" or "read write" (nil on older server responses).
        var scope: String?
        let createdAt: Double
        let lastUsedAt: Double?

        var created: Date { Date(timeIntervalSince1970: createdAt / 1000) }
        var lastUsed: Date? { lastUsedAt.map { Date(timeIntervalSince1970: $0 / 1000) } }
        var allowsWrite: Bool { scope?.split(separator: " ").contains("write") ?? true }
        var isPersonal: Bool { kind == "personal" }
    }

    /// An AI waiting on its web page for the user's answer, opened here by a `grade://link` link.
    struct IncomingLink: Identifiable, Equatable {
        let id: String
    }

    struct LinkDetails: Decodable, Equatable {
        let clientName: String
        /// Where its page goes once approved: "claude.ai".
        let destination: String
        /// The number on that page, among others.
        let choices: [Int]
        let expiresAt: Double

        var expires: Date { Date(timeIntervalSince1970: expiresAt / 1000) }
    }

    enum LinkAnswer: Equatable {
        case connected, wrongNumber, gone, failed(String)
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
    private(set) var hasLoadedTokens = false
    /// An AI asking to be linked, for the sheet over the app.
    var incomingLink: IncomingLink?
    /// Applies what AIs asked to change.
    let changes: AIChanges

    private let library: Library
    private var publishTask: Task<Void, Never>?
    private var lastPublishedData: Data?
    /// Where it went: turned off and on again from another device, the new channel has nothing.
    private var lastPublishedChannel: String?
    /// `error` came from `loadTokens`, which clears it once it gets through.
    private var isTokensError = false

    init(library: Library) {
        self.library = library
        changes = AIChanges(library: library)
        isEnabled = ChannelKeychain.load()?.hasAI ?? false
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
                    ChannelKeychain.forget(channel)
                }
            }
            self.turnOff()
        }
    }

    private func turnOff() {
        isEnabled = false
        tokens = []
        hasLoadedTokens = false
        lastPublished = nil
        lastPublishedData = nil
        UserDefaults.standard.removeObject(forKey: "aiLastPublished")
    }

    /// The server doesn't know the channel used: it was turned off elsewhere. If it's been turned on
    /// again since, the keychain already has the new one and this device follows it.
    private func forgetChannel(_ used: ChannelKeychain.Channel?) {
        if let used { ChannelKeychain.forget(used) }
        if ChannelKeychain.load()?.hasAI != true { turnOff() }
    }

    /// «Borrar todos los datos»: the copy on the server and the log of changes go too. Without a
    /// connection it's tried again each time the app opens.
    func erase() async {
        changes.forgetAll()
        guard isEnabled else { return }
        UserDefaults.standard.set(true, forKey: Self.pendingEraseKey)
        await finishErasing()
    }

    private static let pendingEraseKey = "aiPendingErase"

    /// What was left halfway: erasing without a connection, or the first builds' switch.
    func finishPending() async {
        await finishErasing()
        if isEnabled, ChannelKeychain.load()?.allowsAIChanges == false { await loadTokens() }
    }

    private func finishErasing() async {
        guard UserDefaults.standard.bool(forKey: Self.pendingEraseKey) else { return }
        await disable()
        if !isEnabled { UserDefaults.standard.removeObject(forKey: Self.pendingEraseKey) }
    }

    /// Picks up a channel turned on or off from another device (the iCloud Keychain syncs it).
    func refreshState() {
        let enabled = ChannelKeychain.load()?.hasAI ?? false
        if enabled != isEnabled {
            if enabled { isEnabled = true } else { turnOff() }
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
        let channel = ChannelKeychain.load()
        do {
            try await publish(force: false)
            error = nil
        } catch AIConnectError.unauthorized {
            forgetChannel(channel)
        } catch {
            self.error = Self.describe(error)
        }
    }

    private func publish(force: Bool) async throws {
        // Not read yet (the iPhone locked since it was turned on): an empty copy would replace the good one.
        guard !library.isWaitingForFile else { return }
        let channel = ChannelKeychain.load()
        var snapshot = library.aiSnapshot()
        // Until `moveOldSwitch` has turned each connection's permission off.
        if channel?.allowsAIChanges == false { snapshot.allowsChanges = false }
        let data = try AISnapshot.encoder.encode(snapshot)
        // `generatedAt` changes every time: compare without it so an unchanged library isn't resent.
        var still = snapshot
        still.generatedAt = .distantPast
        let comparable = try AISnapshot.encoder.encode(still)
        if !force, comparable == lastPublishedData, channel?.channelID == lastPublishedChannel, let lastPublished,
           Date.now.timeIntervalSince(lastPublished) < 3600 { return }
        struct Ok: Decodable { let ok: Bool? }
        let _: Ok = try await request("PUT", "/api/snapshot", body: data)
        lastPublishedData = comparable
        lastPublishedChannel = channel?.channelID
        lastPublished = .now
        UserDefaults.standard.set(lastPublished, forKey: "aiLastPublished")
    }

    // MARK: Changes from AIs

    /// Applies what AIs asked to change since the last look.
    @discardableResult
    func checkForChanges() async -> Int {
        guard isEnabled else { return 0 }
        return await changes.check()
    }

    // MARK: Links and tokens

    /// A code to type on the AI's sign-in page, valid for five minutes.
    func newPairingCode(canWrite: Bool) async -> PairingCode? {
        var result: PairingCode?
        await run {
            struct Code: Decodable { let code: String; let expiresAt: Double }
            let code: Code = try await self.request(
                "POST", "/api/pair", body: try JSONEncoder().encode(Permission(canWrite: canWrite))
            )
            result = PairingCode(code: code.code, expiresAt: Date(timeIntervalSince1970: code.expiresAt / 1000))
        }
        return result
    }

    private struct Permission: Encodable { let canWrite: Bool }

    /// Asked for often while its screen is open, so it never shows as work going on.
    func loadTokens() async {
        guard isEnabled else { return }
        struct List: Decodable { let tokens: [Token] }
        let channel = ChannelKeychain.load()
        do {
            let list: List = try await request("GET", "/api/tokens")
            if tokens != list.tokens { tokens = list.tokens }
            hasLoadedTokens = true
            if isTokensError {
                error = nil
                isTokensError = false
            }
            try await moveOldSwitch()
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch AIConnectError.unauthorized {
            forgetChannel(channel)
            if !isEnabled { error = Self.describe(AIConnectError.unauthorized) }
        } catch {
            self.error = Self.describe(error)
            isTokensError = true
        }
    }

    /// The first builds had one «Permitir cambios» for every AI: turned off, each one only reads.
    private func moveOldSwitch() async throws {
        guard ChannelKeychain.load()?.allowsAIChanges == false else { return }
        for token in tokens where token.allowsWrite { try await sendPermission(false, for: token) }
        try ChannelKeychain.update { $0.allowsAIChanges = nil }
        try await publish(force: true)
    }

    func setAllowsWrite(_ allows: Bool, for token: Token) async {
        await run { try await self.sendPermission(allows, for: token) }
    }

    private func sendPermission(_ allows: Bool, for token: Token) async throws {
        try await GradeServer.send("PATCH", "/api/tokens/\(token.id)", body: try JSONEncoder().encode(Permission(canWrite: allows)))
        if let index = tokens.firstIndex(where: { $0.id == token.id }) {
            tokens[index].scope = allows ? "read write" : "read"
        }
    }

    // MARK: Linking from the AI's page

    /// `grade://link?id=…`, from the page's button or its QR code.
    func open(_ url: URL) {
        guard url.scheme == "grade", url.host() == "link",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value,
              id.wholeMatch(of: /[A-Za-z0-9_-]{16,64}/) != nil else { return }
        incomingLink = IncomingLink(id: id)
    }

    /// `nil`: it's been answered or has expired.
    func details(of link: IncomingLink) async throws -> LinkDetails? {
        do {
            return try await GradeServer.request("GET", "/api/links/\(link.id)", authorized: false)
        } catch AIConnectError.server(404) {
            return nil
        }
    }

    /// Links the AI, turning «Conectar con IA» on first if it was off.
    func approve(_ link: IncomingLink, number: Int, canWrite: Bool) async -> LinkAnswer {
        if !isEnabled {
            await enable()
            guard isEnabled, error == nil else { return .failed(error ?? "No se pudo activar.") }
        }
        struct Answer: Encodable { let approve = true; let number: Int; let canWrite: Bool }
        do {
            try await GradeServer.send("POST", "/api/links/\(link.id)", body: try JSONEncoder().encode(Answer(number: number, canWrite: canWrite)))
            return .connected
        } catch AIConnectError.server(409) {
            return .wrongNumber
        } catch AIConnectError.server(404) {
            return .gone
        } catch {
            return .failed(Self.describe(error))
        }
    }

    /// Tells the page not to wait. Saying no needs no channel.
    func refuse(_ link: IncomingLink) async {
        struct Answer: Encodable { let approve = false }
        try? await GradeServer.send("POST", "/api/links/\(link.id)", body: try? JSONEncoder().encode(Answer()), authorized: ChannelKeychain.load() != nil)
    }

    func createToken(name: String, canWrite: Bool = false) async -> NewToken? {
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
        isTokensError = false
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
        case AIConnectError.server(409): "Has llegado al máximo de claves. Borra alguna que ya no uses."
        case AIConnectError.server(429): "Demasiados intentos seguidos. Prueba en un rato."
        case AIConnectError.server(let status): "El servidor de Grade ha dado un error (\(status)). Prueba en un rato."
        case AIConnectError.unauthorized: "Se ha desactivado desde otro dispositivo. Vuelve a activarlo."
        case let error as URLError where error.code == .notConnectedToInternet: "Sin conexión a internet."
        default: "No se ha podido conectar con el servidor de Grade."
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
        /// The first builds' switch for every AI; now each has its own permission.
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
        // Changed in place: deleting it first could leave no channel, and the deletion reaches every device.
        let updated = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw AIConnectError.server(Int(updated)) }
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw AIConnectError.server(Int(status)) }
    }

    static func delete() {
        SecItemDelete(base as CFDictionary)
    }

    /// Deletes it unless another device has already put a new one in its place.
    static func forget(_ channel: Channel) {
        if load()?.writeToken == channel.writeToken { delete() }
    }
}


/// Grade's server (mcp.grade.migueltaibo.com): one channel per user, shared by «Conectar con IA»
/// and the subscribable calendar, with the token that writes to it in the iCloud Keychain.
enum GradeServer {
    static let base: URL = {
        #if DEBUG
        // A local one (`make mcp`): GRADE_SERVER=http://localhost:8787 in the scheme's environment.
        if let local = ProcessInfo.processInfo.environment["GRADE_SERVER"].flatMap(URL.init(string:)) { return local }
        #endif
        return URL(string: "https://mcp.grade.migueltaibo.com")!
    }()

    /// A random number for this device, so the server gives waiting changes to one device at a time.
    private static let device: String = {
        let key = "aiDevice"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let new = UUID().uuidString
        UserDefaults.standard.set(new, forKey: key)
        return new
    }()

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
            request.setValue(device, forHTTPHeaderField: "X-Grade-Device")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw AIConnectError.unauthorized }
        guard (200..<300).contains(status) else { throw AIConnectError.server(status) }
        return try JSONDecoder().decode(Response.self, from: data)
    }

    /// For calls whose answer is just «ok».
    static func send(_ method: String, _ path: String, body: Data? = nil, contentType: String = "application/json", authorized: Bool = true) async throws {
        struct Ok: Decodable { let ok: Bool? }
        let _: Ok = try await request(method, path, body: body, contentType: contentType, authorized: authorized)
    }
}
