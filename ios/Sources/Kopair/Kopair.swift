import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum KopairError: Error, Equatable {
    case invalidMobileKey, invalidInput, staleDecision, invalidResponse
    case http(status: Int, code: String)
}

public struct VisitorContext: Sendable, Equatable, Encodable {
    public let visitorID: String
    public let sessionID: String

    enum CodingKeys: String, CodingKey {
        case visitorID = "visitorId"
        case sessionID = "sessionId"
    }
}

public struct Decision: Sendable {
    public let variant: String
    public let decisionID: String
    fileprivate let visitor: String
    fileprivate let owner: UUID
}

public struct Receipt: Decodable, Sendable {
    public let accepted: Int
    public let rejected: Int
    public let conversions: Int?
}

private struct Identity: Codable {
    var visitor = UUID().uuidString.lowercased()
    var session = UUID().uuidString.lowercased()
    var identified = false
    var manual = false
    var last: TimeInterval = 0
}

private func matches(_ value: String, _ pattern: String) -> Bool {
    value.range(of: pattern, options: .regularExpression) == value.startIndex..<value.endIndex
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Create one client per site after analytics is allowed. Assignment rules load automatically unless autoRefresh is disabled.
public actor Kopair {
    private let key: String
    private let owner = UUID()
    private let defaults: UserDefaults
    private let now: @Sendable () -> TimeInterval
    private let transport: @Sendable (URLRequest) async throws -> (Data, Int)
    private var identity: Identity
    private var snapshot: (TimeInterval, Snapshot)?
    private var polling: Task<Void, Never>?
    private var revision: UInt64 = 0
    private var enabled: Bool
    private let refreshInterval: Int
    private var firstLoad: Task<Void, Error>?

    deinit { polling?.cancel(); firstLoad?.cancel() }
    private let idPattern = "[a-zA-Z0-9_.:-]{1,128}"
    private let experimentPattern = "[a-z][a-z0-9_-]{0,63}"

    /// Use the public UUID in your site's kopair script URL.
    public init(publishableKey: String, autoRefresh: Bool = true, refreshInterval: Int = 60) throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        let session = URLSession(configuration: configuration)
        try self.init(publishableKey: publishableKey, defaults: .standard, now: { Date().timeIntervalSince1970 }, autoRefresh: autoRefresh, refreshInterval: refreshInterval) { request in
            let (data, response) = try await session.data(for: request, delegate: NoRedirect())
            guard let http = response as? HTTPURLResponse else { throw KopairError.invalidResponse }
            return (data, http.statusCode)
        }
    }

    internal init(publishableKey: String, defaults: UserDefaults, now: @escaping @Sendable () -> TimeInterval,
                  autoRefresh: Bool = true, refreshInterval: Int = 60, transport: @escaping @Sendable (URLRequest) async throws -> (Data, Int)) throws {
        guard matches(publishableKey, "(kp_test_)?[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}") ||
              matches(publishableKey, "kp_mobile_[0-9a-f]{64}") else { throw KopairError.invalidMobileKey }
        guard (0...2_147_483).contains(refreshInterval) else { throw KopairError.invalidInput }
        self.refreshInterval = refreshInterval
        enabled = autoRefresh
        key = publishableKey
        self.defaults = defaults
        self.now = now
        self.transport = transport
        let storageKey = "kopair." + publishableKey
        if let data = defaults.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode(Identity.self, from: data) {
            identity = saved
        } else {
            identity = Identity()
            defaults.set(try JSONEncoder().encode(identity), forKey: storageKey)
        }
        if autoRefresh {
            Task { [weak self] in await self?.beginPolling() }
        }
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(identity), forKey: "kopair." + key)
    }

    public var visitorID: String { identity.visitor }
    public var sessionID: String {
        let timestamp = now()
        if !identity.manual && !(0..<1800).contains(timestamp - identity.last) {
            identity.session = UUID().uuidString.lowercased()
        }
        identity.last = timestamp
        save()
        return identity.session
    }

    /// Snapshot for forwarding an exact visit to your backend, if needed.
    public func getContext() -> VisitorContext {
        VisitorContext(visitorID: visitorID, sessionID: sessionID)
    }

    public func setSession(_ id: String?) throws {
        if let id, !matches(id, idPattern) { throw KopairError.invalidInput }
        identity.session = id ?? UUID().uuidString.lowercased()
        identity.last = now()
        identity.manual = id != nil
        save()
    }

    public func reset() {
        identity = Identity()
        save()
    }

    /// Set a known visitor without linking the previous account.
    public func setVisitor(_ id: String) throws {
        guard matches(id, idPattern) else { throw KopairError.invalidInput }
        if visitorID != id { identity = Identity() }
        identity.visitor = id
        identity.identified = true
        save()
    }

    /// Link an anonymous visit at sign-in. Switching accounts starts a fresh session.
    public func identify(_ id: String) async throws {
        guard matches(id, idPattern) else { throw KopairError.invalidInput }
        if identity.identified || id == visitorID { try setVisitor(id); return }
        let before = getContext()
        _ = try await receipt("identify", ["visitor_id": id, "anonymous_id": before.visitorID, "session_id": before.sessionID])
        guard before.visitorID == visitorID else { throw KopairError.staleDecision }
        identity.visitor = id
        identity.identified = true
        save()
    }

    private func beginPolling() {
        if enabled && firstLoad == nil {
            firstLoad = Task { [weak self] in
                guard let self else { return }
                try await self.refreshLocal()
            }
            guard refreshInterval > 0 else { return }
            let delay = UInt64(refreshInterval) * 1_000_000_000
            polling = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: delay) } catch { return }
                    guard !Task.isCancelled, let self else { return }
                    try? await self.refreshLocal()
                }
            }
        }
    }

    /// Wait for the automatically started load only if the first screen needs it.
    public func ready() async -> Bool {
        beginPolling()
        if snapshot == nil { try? await firstLoad?.value }
        guard let (loaded, _) = snapshot else { return false }
        return (0..<900).contains(now() - loaded)
    }

    public func startLocal() async throws {
        enabled = true
        beginPolling()
        try await firstLoad?.value
    }

    public func refreshLocal() async throws {
        try Task.checkCancellation()
        revision &+= 1
        let request = revision, loaded = now()
        do {
            let data = try await send("config", [:])
            let config = try JSONDecoder().decode(Snapshot.self, from: data)
            guard config.valid else { throw KopairError.invalidResponse }
            if revision == request { snapshot = (loaded, config) }
        } catch {
            if revision == request, case KopairError.http(let status, _) = error, [401,403,404].contains(status) {
                snapshot = nil
            }
            throw error
        }
    }

    public func stopLocal() {
        revision &+= 1
        enabled = false
        firstLoad?.cancel()
        firstLoad = nil
        polling?.cancel()
        polling = nil
        snapshot = nil
    }

    public func getVariant(_ experiment: String, path: String = "/", variant: String? = nil,
                            context: [String: String] = [:]) throws -> Decision? {
        guard let (loaded, config) = snapshot,
              let (letter, token) = try config.decide(experiment, visitor: visitorID, age: now() - loaded,
                                                    path: path, variant: variant, context: context) else { return nil }
        return Decision(variant: letter, decisionID: token, visitor: visitorID, owner: owner)
    }

    public func getVariantRemote(_ experiment: String, path: String = "/", variant: String? = nil,
                       context: [String: String] = [:]) async throws -> Decision? {
        guard matches(experiment, experimentPattern) else { throw KopairError.invalidInput }
        let visitor = visitorID
        var body: [String: Any] = ["experiment": experiment, "visitor_id": visitor, "path": path, "context": context]
        if let variant {
            guard matches(variant, "[A-H]") else { throw KopairError.invalidInput }
            body["variant"] = variant
        }
        let data = try await send("decide", body)
        guard visitorID == visitor else { return nil }
        guard let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw KopairError.invalidResponse
        }
        if result["variant"] is NSNull && result["decision_id"] is NSNull { return nil }
        guard let letter = result["variant"] as? String, matches(letter, "[A-H]"),
              let token = result["decision_id"] as? String, !token.isEmpty else { throw KopairError.invalidResponse }
        return Decision(variant: letter, decisionID: token, visitor: visitor, owner: owner)
    }

    /// Confirm exactly when this visitor sees the selected variant, including control A.
    @discardableResult
    public func exposure(_ decision: Decision) async throws -> Receipt {
        guard decision.owner == owner, decision.visitor == visitorID else { throw KopairError.staleDecision }
        return try await receipt("exposure", ["decision_id": decision.decisionID])
    }

    @discardableResult
    public func track(_ event: String, eventID: String = UUID().uuidString.lowercased(),
                      experiment: String? = nil) async throws -> Receipt {
        guard matches(event, "[a-zA-Z][a-zA-Z0-9_.:-]{0,79}"), matches(eventID, idPattern) else {
            throw KopairError.invalidInput
        }
        var body = ["event": event, "visitor_id": visitorID, "session_id": sessionID, "event_id": eventID]
        if let experiment {
            guard matches(experiment, experimentPattern) else { throw KopairError.invalidInput }
            body["experiment"] = experiment
        }
        return try await receipt("track", body)
    }

    private func receipt(_ action: String, _ body: [String: String]) async throws -> Receipt {
        let data = try await send(action, body)
        guard let result = try? JSONDecoder().decode(Receipt.self, from: data),
              result.accepted >= 0, result.rejected == 0, (result.conversions ?? 0) >= 0 else {
            throw KopairError.invalidResponse
        }
        return result
    }

    private func send(_ action: String, _ body: [String: Any]) async throws -> Data {
        let url = URL(string: "https://kopair.com/api/v1/mobile/ios/" + action)!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let (data, status) = try await transport(req)
        guard (200..<300).contains(status) else {
            let error = try? JSONDecoder().decode([String: String].self, from: data)
            throw KopairError.http(status: status, code: error?["error"] ?? "http_error")
        }
        return data
    }
}
