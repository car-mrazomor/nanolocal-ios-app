import Foundation
import SwiftUI

/// The nanocode servers this iPhone can use, besides itself: `nanocode serve` on the Mac, the home network, or
/// anywhere through a tunnel. The list and the keys are nanocode's iOS client's (ServerStore, the Keychain); a
/// password or an invite link gives a device token, kept the same way. Local chats never go to a server: a server
/// is used only for the chats started on it.
@MainActor
final class Connections: ObservableObject {
    static let shared = Connections()

    /// Who the server says we are (`GET /v1/me`): what to show and what to hide.
    struct Me: Codable, Equatable {
        var role = "owner"
        var name = ""
        var device: String?
        var isOwner: Bool { role == "owner" }
        var canSend: Bool { role != "viewer" }
    }

    /// A server to add from a link (nanocode://add, nanocode://join, an invite link): the form opens filled in.
    struct Draft: Identifiable, Equatable {
        enum Kind { case key, password, invite }
        let id = UUID()
        var kind: Kind
        var address: String
        var secret: String
    }

    private let store = ServerStore()
    @Published private(set) var servers: [Server] = []
    @Published private(set) var me: [UUID: Me] = [:]
    /// Servers that didn't answer the last time: their chats wait ("Waiting for the connection").
    @Published private(set) var down: Set<UUID> = []
    @Published var draft: Draft?
    private var clients: [UUID: Client] = [:]
    private let meKey = "nanolocal.servers.me"

    private init() {
        servers = store.servers
        if let data = UserDefaults.standard.data(forKey: meKey), let saved = try? JSONDecoder().decode([String: Me].self, from: data) {
            me = Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
        }
    }

    func server(_ id: UUID?) -> Server? { id.flatMap { id in servers.first { $0.id == id } } }
    func role(_ id: UUID) -> Me { me[id] ?? Me() }

    /// The API client for a server (its key from the Keychain); nil when it has no key any more.
    func client(_ id: UUID) -> Client? {
        if let c = clients[id] { return c }
        guard let s = server(id), let key = store.key(for: s) else { return nil }
        let c = Client(server: s, key: key)
        c.onReachability = { [weak self] up in Task { @MainActor in self?.mark(id, up: up) } }
        clients[id] = c
        return c
    }

    /// A request with the server's key, for a stream the shared client doesn't follow (a terminal's bytes).
    func authorized(_ id: UUID, _ path: String) -> (URLSession, URLRequest)? {
        guard let s = server(id), let key = store.key(for: s), let c = client(id) else { return nil }
        var req = URLRequest(url: c.url(path), timeoutInterval: 3600)
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 3600
        return (s.trustSelfSigned ? URLSession(configuration: config, delegate: TrustAll(), delegateQueue: nil) : URLSession(configuration: config), req)
    }

    private func mark(_ id: UUID, up: Bool) {
        if up { down.remove(id) } else { down.insert(id) }
    }

    // MARK: Adding one

    enum Failure: LocalizedError {
        case address, message(String)
        var errorDescription: String? {
            switch self {
            case .address: return "That isn't an address: like 192.168.1.20:8765, mac.local or https://nano.example.com."
            case .message(let m): return m
            }
        }
    }

    /// An address and the API key `nanocode serve` printed.
    func add(address: String, key rawKey: String, trustSelfSigned: Bool = false) async throws -> Server {
        guard let parsed = Address.parse(address) else { throw Failure.address }
        let key = (parsed.key ?? rawKey).trimmingCharacters(in: .whitespacesAndNewlines)
        var s = existing(parsed.url) ?? Server(name: Address.suggestedName(for: parsed.url), address: parsed.url.absoluteString)
        s.trustSelfSigned = trustSelfSigned
        try await NanocodeAPI.check(s, key: key)
        return try await save(s, token: key)
    }

    /// Does the server let devices sign in with a password (`/health` says `"login": true`)?
    func passwordOffered(_ address: String, trustSelfSigned: Bool = false) async -> Bool {
        guard let parsed = Address.parse(address) else { return false }
        let s = Server(name: "", address: parsed.url.absoluteString, trustSelfSigned: trustSelfSigned)
        guard let (json, _) = try? await Self.post(s, path: "health", body: nil) else { return false }
        return (json["login"] as? Bool) == true
    }

    /// Settings → Remote's password: the server gives this iPhone a device token of its own.
    func signIn(address: String, password: String, trustSelfSigned: Bool = false) async throws -> Server {
        guard let parsed = Address.parse(address) else { throw Failure.address }
        var s = existing(parsed.url) ?? Server(name: Address.suggestedName(for: parsed.url), address: parsed.url.absoluteString)
        s.trustSelfSigned = trustSelfSigned
        let (json, status) = try await Self.post(s, path: "v1/login", body: ["password": password])
        guard status == 200, let token = json["token"] as? String else {
            throw Failure.message(Self.message(json) ?? (status == 401 ? "That password isn't right." : status == 404
                ? "This server has no sign-in password: set one in Settings → Remote on the computer, or use the API key."
                : status == 429 ? "Too many wrong tries: wait a few minutes." : "Can't sign in (\(status))."))
        }
        return try await save(s, token: token)
    }

    /// An invite link (`https://host/#invite=nci_…` or `nanocode://join?url=…&code=…`) and the name to join with.
    func join(link: String, name: String) async throws -> Server {
        guard let (address, code) = Self.invite(link) else {
            throw Failure.message("That isn't an invite link: it looks like https://…/#invite=nci_…")
        }
        guard let parsed = Address.parse(address) else { throw Failure.address }
        let s = existing(parsed.url) ?? Server(name: Address.suggestedName(for: parsed.url), address: parsed.url.absoluteString)
        let (json, status) = try await Self.post(s, path: "v1/join", body: ["code": code, "name": name])
        guard status == 200, let token = json["token"] as? String else {
            throw Failure.message(Self.message(json) ?? (status == 401 ? "This invite was used already, has expired, or isn't right: ask for a new one."
                : "Can't join (\(status))."))
        }
        return try await save(s, token: token)
    }

    /// (server address, code) from an invite link.
    nonisolated static func invite(_ text: String) -> (String, String)? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: t) else { return nil }
        if comps.scheme == "nanocode" || comps.scheme == "nanolocal" {
            let q = Dictionary((comps.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            guard let url = q["url"], let code = q["code"], !code.isEmpty else { return nil }
            return (url, code)
        }
        guard let fragment = comps.fragment,
              let code = URLComponents(string: "x:?" + fragment)?.queryItems?.first(where: { $0.name == "invite" })?.value,
              !code.isEmpty else { return nil }
        var base = comps
        base.fragment = nil
        base.query = nil
        guard let address = base.url?.absoluteString else { return nil }
        return (address, code)
    }

    private func existing(_ url: URL) -> Server? { servers.first { $0.address == url.absoluteString } }

    private func save(_ server: Server, token: String) async throws -> Server {
        store.save(server, key: token)
        // the key lives only in the Keychain: one it wouldn't keep is no connection at all
        guard store.key(for: server) != nil else {
            store.delete(server)
            servers = store.servers
            throw Failure.message("This iPhone's Keychain wouldn't keep the key, so nothing was added.")
        }
        servers = store.servers
        clients[server.id] = nil
        down.remove(server.id)
        await refreshMe(server.id)
        return server
    }

    /// `GET /v1/me`: the role, to hide what it can't do (the server refuses it too).
    func refreshMe(_ id: UUID) async {
        guard let c = client(id) else { return }
        guard let json = try? await c.get("/v1/me") else { return }
        var m = Me()
        m.role = json.str("role") ?? "owner"
        m.name = json.str("name") ?? ""
        m.device = json.str("device")
        me[id] = m
        persistMe()
    }

    func rename(_ server: Server, to name: String) {
        guard let key = store.key(for: server) else { return }
        var s = server
        s.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.name.isEmpty else { return }
        store.save(s, key: key)
        servers = store.servers
        clients[s.id] = nil
    }

    /// Forgets the server here (its key or token leaves the Keychain). A device token is signed out first.
    func remove(_ server: Server) async {
        if let c = client(server.id), let device = me[server.id]?.device, store.key(for: server)?.hasPrefix("ncd_") == true {
            _ = try? await c.post("/v1/remote/devices/" + device + "/sign-out")
        }
        store.delete(server)
        servers = store.servers
        clients[server.id] = nil
        me[server.id] = nil
        down.remove(server.id)
        persistMe()
    }

    private func persistMe() {
        let saved = Dictionary(uniqueKeysWithValues: me.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: meKey) }
    }

    // MARK: Links

    /// nanocode://add?url=…&key=…, nanocode://join?url=…&code=…, or an https invite link: the form opens filled in.
    func handle(_ url: URL) {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let q = Dictionary((comps.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        if comps.scheme == "nanocode" || comps.scheme == "nanolocal" {
            switch comps.host {
            case "join": draft = Draft(kind: .invite, address: url.absoluteString, secret: "")
            case "add", "connect": draft = Draft(kind: .key, address: q["url"] ?? q["address"] ?? "", secret: q["key"] ?? "")
            default: break
            }
        } else if Self.invite(url.absoluteString) != nil {
            draft = Draft(kind: .invite, address: url.absoluteString, secret: "")
        }
    }

    // MARK: Without a key (sign in, join, health)

    private nonisolated static func post(_ server: Server, path: String, body: JSON?) async throws -> (JSON, Int) {
        guard let base = server.url else { throw Failure.address }
        var r = URLRequest(url: base.appending(path: path), timeoutInterval: 15)
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let session = server.trustSelfSigned ? URLSession(configuration: .ephemeral, delegate: TrustAll(), delegateQueue: nil)
                                             : URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: r) } catch {
            throw Failure.message("Can't reach nanocode: " + NanocodeAPI.reason(error))
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON ?? [:]
        return (json, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private nonisolated static func message(_ json: JSON) -> String? {
        (json["error"] as? JSON)?["message"] as? String ?? json["error"] as? String
    }
}
