import Foundation

/// The account's role in one space (src/sync/status.ts SpaceRole). A
/// personal space is the trainer role in a space nobody else can join.
public enum CoachingRole: String, Sendable, Equatable {
    case trainer, client
}

/// Chosen once per account. Only a trainer account can add clients.
/// Everybody can join a trainer.
public enum AccountType: String, Sendable, Equatable, CaseIterable {
    case individual, trainer
}

/// A space as the server's `my_spaces` row describes it (SpaceInfo). Values
/// come from a validated server reply. Never construct one from a file.
public struct CoachingSpace: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// Only the trainer sees it.
    public let inviteCode: String?
    /// Epoch milliseconds. The code stops working after this.
    public let inviteExpiresAt: Int64?
    public let role: CoachingRole
    public let personal: Bool
    public let trainerEmail: String?
    public let members: Int
    /// This account's current stay. Leaving or deleting names it, so a
    /// repeat can't end a later one. Nil when the server doesn't give one.
    public let membership: UUID?

    public init(id: String, name: String, inviteCode: String? = nil, inviteExpiresAt: Int64? = nil,
                role: CoachingRole, personal: Bool, trainerEmail: String? = nil, members: Int,
                membership: UUID? = nil) {
        self.id = id
        self.name = name
        self.inviteCode = inviteCode
        self.inviteExpiresAt = inviteExpiresAt
        self.role = role
        self.personal = personal
        self.trainerEmail = trainerEmail
        self.members = members
        self.membership = membership
    }

    /// A trainer's client space where the client has not joined yet.
    public var awaitingClient: Bool { role == .trainer && !personal && members < 2 }
    /// The trainer's side of a client space.
    public var isClientSpace: Bool { role == .trainer && !personal }
    /// The client's side of a trainer's space.
    public var isTrainerSpace: Bool { role == .client }

    /// What the space is called from this account's side (spaceLabel).
    public var label: String {
        if personal { return "my programs" }
        if role == .client { return "training with \(HiddenEmail.shown(trainerEmail) ?? "your trainer")" }
        return "\(name) (client)"
    }

    /// The other person, as the confirmations name them.
    public var counterpart: String {
        role == .client ? (HiddenEmail.shown(trainerEmail) ?? "your trainer") : name
    }
}

public enum CoachingSpaces {
    /// Spaces this account trains (clients), sorted by name like the web sheet.
    public static func clients(_ spaces: [CoachingSpace]) -> [CoachingSpace] {
        spaces.filter(\.isClientSpace).sorted { byName($0.name, $1.name) }
    }

    public static func trainers(_ spaces: [CoachingSpace]) -> [CoachingSpace] {
        spaces.filter(\.isTrainerSpace)
    }

    public static func personal(_ spaces: [CoachingSpace]) -> CoachingSpace? {
        spaces.first(where: \.personal)
    }

    /// assignableSpaces: every client a trainer account trains except the shown one.
    public static func assignable(_ spaces: [CoachingSpace], shown: String?, accountType: AccountType?) -> [CoachingSpace] {
        guard accountType == .trainer else { return [] }
        return spaces.filter { $0.isClientSpace && !$0.id.utf8.elementsEqual((shown ?? "").utf8) }
    }

    /// localeCompare stand-in. Case-insensitive with a stable UTF-16 tiebreak.
    static func byName(_ a: String, _ b: String) -> Bool {
        let order = a.localizedStandardCompare(b)
        if order != .orderedSame { return order == .orderedAscending }
        return Array(a.utf16).lexicographicallyPrecedes(Array(b.utf16))
    }
}

/// Invite codes: 16 letters or digits. Dashes and spaces are ignored when typed
/// (join_space normalizes the same way) and shown 4-4-4-4 for reading out.
public enum InviteCode {
    public static let length = 16

    /// The server's normalization: drop everything but ASCII letters and digits, lowercase.
    public static func normalized(_ input: String) -> String {
        var out = ""
        out.unicodeScalars.append(contentsOf: input.unicodeScalars.filter {
            (48...57).contains($0.value) || (65...90).contains($0.value) || (97...122).contains($0.value)
        })
        return out.lowercased()
    }

    public static func isComplete(_ input: String) -> Bool { normalized(input).utf8.count == length }

    public static func grouped(_ code: String) -> String {
        var out = ""
        for (i, c) in code.enumerated() {
            if i > 0 && i % 4 == 0 { out.append("-") }
            out.append(c)
        }
        return out
    }

    /// Whole days left, rounded up like the web card. Nil without an expiry.
    public static func daysLeft(_ expiresAt: Int64?, now: Int64) -> Int? {
        guard let expiresAt else { return nil }
        return Int((Double(expiresAt - now) / 86_400_000).rounded(.up))
    }

    public static func expired(_ expiresAt: Int64?, now: Int64) -> Bool {
        (daysLeft(expiresAt, now: now) ?? 1) <= 0
    }

    /// "send Sam this invite code. it works once and expires in 3 days."
    public static func instructions(name: String, expiresAt: Int64?, now: Int64) -> String {
        let days = daysLeft(expiresAt, now: now)
        let expiry: String
        if let days, days > 0 {
            expiry = " and expires in \(days) day\(days == 1 ? "" : "s")"
        } else {
            expiry = ""
        }
        return "send \(name) this invite code. it works once\(expiry)."
    }
}
