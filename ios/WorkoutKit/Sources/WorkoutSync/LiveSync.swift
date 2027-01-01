import CoreFoundation
import Foundation
import WorkoutDomain
import WorkoutStore

/// Accounts and sync (ios/docs/auth-sync.md). On, but a build also needs its
/// account settings. Only Release and AppStore builds can have them, so Debug
/// and the tests never reach production. `false` turns accounts off in every
/// build. Never make it a launch argument.
public enum LiveSync {
    public static let isEnabled = true
}

/// From the Info.plist. Without the settings in ios/docs/account-settings.md
/// this is nil, and the app works without accounts.
public struct LiveSyncConfiguration: Sendable, Equatable {
    public let url: URL
    public let anonKey: String
    public let callbackScheme: String
    public let captchaRequired: Bool
    public let google: Bool
    /// True only in a build signed with the Sign in with Apple entitlement
    /// (the AppStore configuration). See ios/docs/apple-sign-in.md.
    public let apple: Bool

    public init?(info: [String: Any]) {
        guard let text = info["WorkoutSyncURL"] as? String, let url = URL(string: text),
              url.scheme == "https", url.host?.isEmpty == false,
              let key = info["WorkoutSyncAnonKey"] as? String, !key.isEmpty,
              let captcha = Self.flag(info["WorkoutSyncCaptcha"]),
              let scheme = info["WorkoutSyncCallbackScheme"] as? String,
              scheme.range(of: #"^[a-z][a-z0-9+.-]*$"#, options: .regularExpression) != nil
        else { return nil }
        let googleEnabled = Self.flag(info["WorkoutSyncGoogle"]) ?? false
        if googleEnabled {
            guard scheme != "http", scheme != "https",
                  let types = info["CFBundleURLTypes"] as? [[String: Any]],
                  types.contains(where: { ($0["CFBundleURLSchemes"] as? [String])?.contains(scheme) == true })
            else { return nil }
        }
        self.url = url
        anonKey = key
        callbackScheme = scheme
        captchaRequired = captcha
        google = googleEnabled
        apple = Self.flag(info["WorkoutSyncApple"]) ?? false
    }

    /// A build setting reaches the plist as the text YES or NO. Anything else
    /// but a real Boolean is no answer: 0 and 1 would also bridge to Bool.
    private static func flag(_ value: Any?) -> Bool? {
        if let text = value as? String { return text == "YES" ? true : text == "NO" ? false : nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

extension AccountEnvironment {
    /// Throws notConfigured while LiveSync is off, whatever the plist says.
    public static func live(_ configuration: LiveSyncConfiguration, namespace: UUID,
                            now: @escaping @Sendable () -> Int64) throws -> AccountEnvironment {
        guard LiveSync.isEnabled else { throw AccountError.notConfigured }
        let transport = SupabaseSessionTransport(base: configuration.url, key: configuration.anonKey,
                                                 http: URLSessionExchange(), now: now)
        let scheme = configuration.callbackScheme
        var google: (callbackScheme: String, authorize: @Sendable (String) -> URL?)?
        if configuration.google {
            let authorize: @Sendable (String) -> URL? = { transport.authorizeURL(challenge: $0, scheme: scheme) }
            google = (scheme, authorize)
        }
        return AccountEnvironment(remote: transport, vault: KeychainSessionVault(namespace: namespace),
                                  captchaRequired: configuration.captchaRequired, google: google,
                                  apple: configuration.apple, now: now)
    }
}

package protocol HTTPExchange: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// No cache, cookies or shared credential storage.
package struct URLSessionExchange: HTTPExchange {
    private let session: URLSession

    package init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        // The whole answer, as web's ANSWER_LIMIT_MS. The request's own limit
        // only counts silence, so a trickling network could hold a sync open.
        configuration.timeoutIntervalForResource = 30
        session = URLSession(configuration: configuration)
    }

    package func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// GoTrue and PostgREST calls the web client already makes through
/// supabase-js (src/sync/supabase.ts), plus account_deleted.
/// Leaving and deleting a space have no exact-replay contract yet and stay
/// unavailable. Deleting the account needs none: a repeat does nothing.
package struct SupabaseSessionTransport: SessionTransport {
    let base: URL
    let key: String
    let http: any HTTPExchange
    let now: @Sendable () -> Int64

    package init(base: URL, key: String, http: any HTTPExchange, now: @escaping @Sendable () -> Int64) {
        self.base = base
        self.key = key
        self.http = http
        self.now = now
    }

    // MARK: requests

    private static let allowed: Set<UInt8> = Set(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~(),".utf8))

    static func encode(_ value: String) -> String {
        var out = ""
        for byte in value.utf8 {
            if allowed.contains(byte) { out.unicodeScalars.append(Unicode.Scalar(byte)) }
            else { out += String(format: "%%%02X", byte) }
        }
        return out
    }

    func url(_ path: String, _ query: [(String, String)] = []) throws -> URL {
        guard var parts = URLComponents(url: base.appending(path: path), resolvingAgainstBaseURL: false)
        else { throw SessionError.unavailable }
        if !query.isEmpty {
            parts.percentEncodedQuery = query.map { Self.encode($0.0) + "=" + Self.encode($0.1) }.joined(separator: "&")
        }
        guard let url = parts.url else { throw SessionError.unavailable }
        return url
    }

    func request(_ method: String, _ url: URL, body: RecordValue? = nil, bearer: String? = nil) throws -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue(key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer " + (bearer ?? key), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try body.jsonData()
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    enum Surface { case auth, rest }

    private func exchange(_ request: URLRequest, _ surface: Surface) async throws -> RecordValue {
        try await fetch(request, surface).value
    }

    /// For a saved session, a block is a refusal like any other: it locks the
    /// training and keeps unsent changes.
    private func exchangeSaved(_ request: URLRequest) async throws -> RecordValue {
        do { return try await exchange(request, .auth) }
        catch SessionError.blocked { throw SessionError.unauthorized }
    }

    /// `refusal` may turn an expected refusal into a reply of its own.
    func fetch(_ request: URLRequest, _ surface: Surface,
               refusal: (RecordValue) -> RecordValue? = { _ in nil }) async throws -> (value: RecordValue, data: Data) {
        let result: (Data, HTTPURLResponse)
        do { result = try await http.send(request) }
        catch is CancellationError { throw CancellationError() }
        catch let error as URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
                 .cannotConnectToHost, .dataNotAllowed, .internationalRoamingOff, .dnsLookupFailed,
                 // Wi-Fi with a login page answers in the server's place.
                 .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                 .serverCertificateHasBadDate, .serverCertificateNotYetValid:
                throw SessionError.offline
            case .cancelled: throw CancellationError()
            default: throw SessionError.unavailable
            }
        } catch { throw SessionError.unavailable }
        try Task.checkCancellation()
        let (data, response) = result
        var value: RecordValue? = RecordValue.null
        if !data.isEmpty { value = try? RecordValue(json: data) }
        guard (200..<300).contains(response.statusCode) else {
            if let known = refusal(value ?? .null) { return (known, Data()) }
            // Only the service may end a session, and it always says why in
            // JSON. A login page or proxy between here and there does not.
            if response.statusCode == 401 || response.statusCode == 403, value?.fields == nil {
                throw SessionError.unavailable
            }
            throw Self.failure(status: response.statusCode, body: value ?? .null, surface == .auth)
        }
        guard let value else { throw SessionError.unavailable }
        return (value, data)
    }

    /// Never forwards the provider's message. Codes from GoTrue's error_code.
    static func failure(status: Int, body: RecordValue, _ auth: Bool) -> SessionError {
        let code = body["error_code"].text ?? body["code"].text ?? body["error"].text ?? ""
        if status == 429 || code.hasPrefix("over_") { return .refused }
        if auth {
            switch code {
            case "captcha_failed": return .captchaRequired
            case "otp_expired", "otp_disabled", "validation_failed": return .invalidCode
            // One answer for every refusal, so it never says whether an address has an account.
            case "invalid_credentials", "email_not_confirmed": return .invalidPassword
            case "email_address_invalid", "email_address_not_authorized": return .invalidEmail
            case "bad_code_verifier", "flow_state_not_found", "flow_state_expired": return .staleAttempt
            case "user_banned": return .blocked
            case "refresh_token_not_found", "refresh_token_already_used", "session_not_found",
                 "session_expired", "user_not_found", "invalid_grant": return .unauthorized
            default: break
            }
            if status == 401 || status == 403 { return .unauthorized }
            return status >= 500 ? .unavailable : .refused
        }
        if code == "PGRST301" || code == "PGRST303" { return .expired }
        // PostgREST answers a permission error (42501) with 403 for a signed-in
        // user. Their session is fine, so it must never sign them out.
        if status == 403 { return .denied }
        if status == 401 { return .unauthorized }
        return .unavailable
    }

    func credentials(_ value: RecordValue) throws -> SessionCredentials {
        guard let access = value["access_token"].text, !access.isEmpty,
              let refresh = value["refresh_token"].text, !refresh.isEmpty,
              let account = value["user"]["id"].text, !account.isEmpty
        else { throw SessionError.unavailable }
        var expiresAt: Int64
        if case .integer(let seconds) = value["expires_at"], seconds > 0, seconds < Int64.max / 1000 {
            expiresAt = seconds * 1000
        } else if case .integer(let seconds) = value["expires_in"], seconds > 0, seconds < Int64.max / 2000 {
            expiresAt = now() + seconds * 1000
        } else { throw SessionError.unavailable }
        // Refresh a minute ahead, as supabase-js does, without going below now.
        if expiresAt - 60_000 > now() { expiresAt -= 60_000 }
        return SessionCredentials(account: account, access: access, refresh: refresh, expiresAt: expiresAt,
                                  identity: Self.identity(value["user"]))
    }

    static func identity(_ user: RecordValue) -> SignInIdentity? {
        guard let providers = user["app_metadata"]["providers"].elements?.compactMap(\.text), !providers.isEmpty
        else { return nil }
        let apple = user["identities"].elements?.first { $0["provider"].text == "apple" }
        // `id` is Apple's own identifier. `identity_id` is the auth server's row.
        return SignInIdentity(appleOnly: providers.allSatisfy { $0 == "apple" },
                              appleUser: apple?["identity_data"]["sub"].text ?? apple?["id"].text)
    }

    private static func security(_ captcha: String?) -> RecordValue? {
        captcha.map { ["captcha_token": .string($0)] }
    }

    // MARK: SessionTransport

    package func sendCode(email: String, captcha: String?) async throws {
        var body: RecordValue.Fields = ["email": .string(email), "create_user": true]
        if let security = Self.security(captcha) { body["gotrue_meta_security"] = security }
        _ = try await exchange(request("POST", url("auth/v1/otp"), body: .object(body)), .auth)
    }

    package func verify(email: String, code: String, captcha: String?) async throws -> SessionCredentials {
        var body: RecordValue.Fields = ["email": .string(email), "token": .string(code), "type": "email"]
        if let security = Self.security(captcha) { body["gotrue_meta_security"] = security }
        return try await credentials(exchange(request("POST", url("auth/v1/verify"), body: .object(body)), .auth))
    }

    package func signIn(email: String, password: String, captcha: String?) async throws -> SessionCredentials {
        var body: RecordValue.Fields = ["email": .string(email), "password": .string(password)]
        if let security = Self.security(captcha) { body["gotrue_meta_security"] = security }
        return try await credentials(exchange(
            request("POST", url("auth/v1/token", [("grant_type", "password")]), body: .object(body)), .auth))
    }

    func authorizeURL(challenge: String, scheme: String) -> URL? {
        try? url("auth/v1/authorize", [
            ("provider", "google"), ("redirect_to", scheme + "://auth-callback"),
            ("code_challenge", challenge), ("code_challenge_method", "s256"),
        ])
    }

    package func exchangeGoogle(code: String, verifier: String) async throws -> SessionCredentials {
        let body: RecordValue = ["auth_code": .string(code), "code_verifier": .string(verifier)]
        return try await credentials(exchange(
            request("POST", url("auth/v1/token", [("grant_type", "pkce")]), body: body), .auth))
    }

    package func exchangeApple(token: String, nonce: String) async throws -> SessionCredentials {
        let body: RecordValue = ["provider": "apple", "id_token": .string(token), "nonce": .string(nonce)]
        do {
            return try await credentials(exchange(
                request("POST", url("auth/v1/token", [("grant_type", "id_token")]), body: body), .auth))
        } catch let error as SessionError where [.invalidCode, .unauthorized, .staleAttempt].contains(error) {
            // These say something about a code or a session. Here there is neither.
            throw SessionError.unavailable
        }
    }

    /// supabase/functions/apple-revoke, the only call that isn't GoTrue or PostgREST.
    package func revokeApple(code: String, access: String) async throws -> Bool {
        let reply = try await fetch(request("POST", url("functions/v1/apple-revoke"), body: ["code": .string(code)],
                                            bearer: access), .rest).value
        guard case .bool(let revoked) = reply["revoked"] else { throw SessionError.unavailable }
        return revoked
    }

    package func resume(_ saved: SessionCredentials) async throws -> SessionCredentials {
        let body: RecordValue = ["refresh_token": .string(saved.refresh)]
        return try await credentials(exchangeSaved(
            request("POST", url("auth/v1/token", [("grant_type", "refresh_token")]), body: body)))
    }

    /// Global scope, as supabase-js signOut(). A session the server already
    /// refuses after a refresh attempt counts as signed out: nothing it
    /// issued can be used again. Needs isolated-service evidence (#120).
    package func signOut(_ saved: SessionCredentials, instance: UUID) async throws {
        let logout = { (access: String) async throws in
            _ = try await self.exchangeSaved(self.request("POST", self.url("auth/v1/logout", [("scope", "global")]),
                                                          bearer: access))
        }
        do { try await logout(saved.access) } catch SessionError.unauthorized {
            let fresh: SessionCredentials
            do { fresh = try await resume(saved) } catch SessionError.unauthorized { return }
            try await logout(fresh.access)
        }
    }

    package func prepare(_ binding: SyncBinding, access: String) async throws -> PreparedTransport {
        guard case .account = binding.space.owner, !access.isEmpty else { throw SessionError.unauthorized }
        let transport = self
        return PreparedTransport(binding: binding) { request in
            // Dispatch now. Cancelling the waiting task cannot retract it,
            // except a download, which changes nothing on the server.
            let task = Task { try await transport.lifecycle(request, space: binding.space, access: access) }
            guard case .records(_, let data) = request, try RecordValue(json: data)["rpc"].text == nil else {
                return { try await task.value }
            }
            return { try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() } }
        }
    }

    func lifecycle(_ request: LifecycleRequest, space: ShownSpace, access: String) async throws -> LifecycleResponse {
        switch request {
        case .membership:
            let reply = try await exchange(self.request("POST", url("rest/v1/rpc/my_spaces"), body: [:], bearer: access), .rest)
            return .membership(try Self.memberships(reply))
        case .records(let set, let data):
            return .records(try await records(set, data, space: space, access: access))
        case .depart(let decision):
            guard decision.action == .deleteAccount else {
                return .decision(decision, accepted: try await depart(decision, space: space, access: access))
            }
            let refused = RecordValue.string("refused")
            let reply = try await fetch(self.request("POST", url("rest/v1/rpc/delete_account"), body: [:], bearer: access),
                                        .rest) { Self.rolledBack($0) ? refused : nil }
            return .decision(decision, accepted: reply.value != refused)
        }
    }

    /// The GET that sync sends, with another space's id. Row-level security
    /// already decides which spaces this account can read.
    package func backupPage(_ page: BackupPage, for binding: SyncBinding, access: String) async throws -> Data {
        guard case .account = binding.space.owner, !access.isEmpty else { throw SessionError.unauthorized }
        let call: RecordValue = [
            "table": page.space == nil ? "account_records" : "records", "after": .integer(page.after),
            "limit": .integer(BackupPage.limit), "kinds": .array(page.kinds.map { .string($0.rawValue) }),
        ]
        let space = ShownSpace(owner: binding.space.owner, id: page.space ?? binding.space.id,
                               generation: binding.space.generation)
        return try await records(page.space == nil ? .account : .space, call.jsonData(), space: space, access: access)
    }

    /// PostgREST answers a failed call with a `code`, and its transaction was
    /// rolled back, so nothing was deleted. Not a definite answer: a token it
    /// won't accept (PGRST3), a database connection lost part way (class 08
    /// and 57P), or a gateway's error, which has no code.
    static func rolledBack(_ error: RecordValue) -> Bool {
        guard let code = error["code"].text, !code.isEmpty else { return false }
        return !["PGRST3", "08", "57P"].contains { code.hasPrefix($0) }
    }

    package func accountDeleted(_ account: String) async throws -> Bool {
        let reply = try await exchange(request("POST", url("rest/v1/rpc/account_deleted"),
                                               body: ["p_account": .string(account)]), .rest)
        guard reply == true || reply == false else { throw SessionError.unavailable }
        return reply == true
    }

    /// The space comes from the binding. Only an answer that names this exact
    /// operation counts: anything else leaves the departure waiting.
    private func depart(_ departure: PendingDeparture, space: ShownSpace, access: String) async throws -> Bool {
        guard departure.action != .deleteAccount, let membership = departure.membership,
              space.id != ShownSpace.local.id else { throw SessionError.unavailable }
        let reply = try await exchange(self.request("POST", url("rest/v1/rpc/depart_space"), body: [
            "p_operation": .string(departure.request.uuidString.lowercased()), "p_action": .string(departure.action.rawValue),
            "p_space": .string(space.id), "p_membership": .string(membership.uuidString.lowercased()),
        ], bearer: access), .rest)
        guard let rows = reply.elements, rows.count == 1, rows[0]["operation"].text.flatMap(UUID.init) == departure.request,
              case .bool(let accepted) = rows[0]["accepted"] else { throw SessionError.unavailable }
        return accepted
    }

    /// Absent from a server without depart_space. Anything unreadable is malformed.
    static func membership(_ row: RecordValue) throws -> UUID? {
        if row["membership"] == .null { return nil }
        guard let id = row["membership"].text.flatMap(UUID.init) else { throw SessionError.unavailable }
        return id
    }

    static func memberships(_ reply: RecordValue) throws -> [Membership] {
        guard let rows = reply.elements else { throw SessionError.unavailable }
        return try rows.map { row -> Membership in
            guard let id = row["id"].text, !id.isEmpty else { throw SessionError.unavailable }
            let role: SpaceRole
            switch row["role"].text {
            case _ where row["personal"] == true: role = .personal
            case "trainer"?: role = .trainer
            case "client"?: role = .client
            default: throw SessionError.unavailable
            }
            return Membership(id, role, name: row["name"].text ?? "", trainerEmail: row["trainer_email"].text,
                              members: row["members"].int ?? 1, membership: try membership(row))
        }
    }

    /// The logical request from Replicator, bound to the pinned space. A
    /// space call never takes its destination from the payload.
    func records(_ set: RecordSet, _ data: Data, space: ShownSpace, access: String) async throws -> Data {
        let call = try RecordValue(json: data)
        let reply: (value: RecordValue, data: Data)
        if let rpc = call["rpc"].text {
            guard let rows = call["rows"].elements else { throw SessionError.unavailable }
            switch (rpc, set) {
            case ("push_records", .space):
                guard space.id != ShownSpace.local.id else { throw SessionError.unavailable }
                reply = try await fetch(request("POST", url("rest/v1/rpc/push_records"),
                                                   body: ["p_space": .string(space.id), "p_rows": .array(rows)],
                                                   bearer: access), .rest)
            case ("push_account_records", .account):
                reply = try await fetch(request("POST", url("rest/v1/rpc/push_account_records"),
                                                   body: ["p_rows": .array(rows)], bearer: access), .rest)
            default: throw SessionError.unavailable
            }
        } else if let table = call["table"].text {
            guard case .integer(let after) = call["after"], after >= 0, case .integer(let limit) = call["limit"],
                  (1...1_000).contains(limit), let kinds = call["kinds"].elements?.compactMap(\.text), !kinds.isEmpty,
                  kinds.allSatisfy({ RecordKind(rawValue: $0)?.set == set })
            else { throw SessionError.unavailable }
            var query = [("select", "kind,id,data,updated_at,rev")]
            switch (table, set) {
            case ("records", .space):
                guard space.id != ShownSpace.local.id else { throw SessionError.unavailable }
                query.append(("space_id", "eq." + space.id))
            case ("account_records", .account): break
            default: throw SessionError.unavailable
            }
            query += [("kind", "in.(" + kinds.joined(separator: ",") + ")"), ("rev", "gt.\(after)"),
                      ("order", "rev.asc"), ("limit", "\(limit)")]
            reply = try await fetch(request("GET", url("rest/v1/" + table, query), bearer: access), .rest)
        } else { throw SessionError.unavailable }
        guard Self.plainRevisions(reply.data) else { throw SessionError.unavailable }
        return try Self.normalize(reply.value)
    }

    /// The parser may hand a token like 1.0000000000000001 back as the
    /// integer 1. Check each row's rev token in the raw reply: digits only,
    /// a string or null. Keys inside a record's data are not rows' keys.
    static func plainRevisions(_ data: Data) -> Bool {
        let bytes = Array(data)
        var depth = 0, index = 0
        var inString = false, escaped = false, start = 0
        var lastKey: ArraySlice<UInt8> = []
        var afterKey = false
        while index < bytes.count {
            let byte = bytes[index]
            if inString {
                if escaped { escaped = false }
                else if byte == 0x5C { escaped = true }
                else if byte == 0x22 { inString = false; lastKey = bytes[start..<index] }
                index += 1
                continue
            }
            switch byte {
            case 0x22: inString = true; start = index + 1; afterKey = false
            case 0x7B, 0x5B: depth += 1; afterKey = false
            case 0x7D, 0x5D: depth -= 1; afterKey = false
            case 0x3A: afterKey = depth == 2 && Array(lastKey) == Array("rev".utf8)
            case 0x20, 0x09, 0x0A, 0x0D, 0x2C: if byte == 0x2C { afterKey = false }
            default:
                if afterKey {
                    var end = index
                    while end < bytes.count, !Set<UInt8>([0x2C, 0x7D, 0x5D, 0x20, 0x09, 0x0A, 0x0D]).contains(bytes[end]) { end += 1 }
                    let token = bytes[index..<end]
                    let digits = !token.isEmpty && token.allSatisfy { (0x30...0x39).contains($0) }
                    guard digits || Array(token) == Array("null".utf8) else { return false }
                    afterKey = false
                    index = end
                    continue
                }
            }
            index += 1
        }
        return true
    }

    /// Exact integer revisions only. A token that is not a plain integer,
    /// such as 1.0000000000000001, is malformed rather than rounded.
    static func revision(_ value: RecordValue, refused: Bool) -> Int64? {
        switch value {
        case .integer(let n) where n >= 0: return n
        case .null where refused: return 0
        case .stringUnits(let s):
            guard let text = s.string, !text.isEmpty, text.utf8.count <= 19,
                  text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int64(text)
        default: return nil
        }
    }

    static func timestamp(_ value: RecordValue) -> RecordValue? {
        switch value {
        case .integer: return value
        case .fraction(let n) where n.isFinite: return value
        case .stringUnits(let s):
            guard let text = s.string, !text.isEmpty, text.utf8.count <= 19,
                  text.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int64(text) else { return nil }
            return .integer(n)
        default: return nil
        }
    }

    static func normalize(_ reply: RecordValue) throws -> Data {
        guard let rows = reply.elements else { throw SessionError.unavailable }
        let normalized = try rows.map { row -> RecordValue in
            guard let kind = row["kind"].text, row["id"].key != nil, row.has("data") else { throw SessionError.unavailable }
            let reason = row["refused"].text.flatMap { $0.isEmpty ? nil : $0 }
            guard row["refused"] == .null || reason != nil,
                  let rev = revision(row["rev"], refused: reason != nil),
                  let updated = timestamp(row["updated_at"]) else { throw SessionError.unavailable }
            var fields: RecordValue.Fields = [
                "kind": .string(kind), "id": row["id"], "data": row["data"],
                "updated_at": updated, "rev": .integer(rev),
            ]
            if let reason { fields["refused"] = .string(reason) }
            return .object(fields)
        }
        return try RecordValue.array(normalized).jsonData()
    }

    package func account(_ request: AccountRequest, for binding: SyncBinding, access: String) async throws -> AccountReply {
        guard case .account = binding.space.owner else { throw SessionError.unauthorized }
        switch request {
        case .accountType:
            let reply = try await exchange(self.request("POST", url("rest/v1/rpc/my_account_type"), body: [:],
                                                        bearer: access), .rest)
            return .accountType(reply.text.flatMap(AccountType.init(rawValue:)))
        case .chooseAccountType(let type):
            let reply = try await exchange(self.request("POST", url("rest/v1/rpc/set_account_type"),
                                                        body: ["p_type": .string(type.rawValue)], bearer: access), .rest)
            return .accountType(reply.text.flatMap(AccountType.init(rawValue:)))
        case .createPersonalSpace:
            let reply = try await exchange(self.request("POST", url("rest/v1/rpc/create_space"),
                                                        body: ["p_name": "my programs", "p_personal": true],
                                                        bearer: access), .rest)
            let row = reply.elements?.first ?? reply
            guard row["personal"] == true, let id = row["id"].text, !id.isEmpty else { throw SessionError.unavailable }
            return .space(Membership(id, .personal, membership: try Self.membership(row)))
        }
    }
}
