/// "Hide My Email" gives an app a random address that forwards to the person's
/// own (web src/domain/hiddenEmail.ts). It works for mail and names nobody.
public enum HiddenEmail {
    static let domain = "@privaterelay.appleid.com"

    public static func matches(_ address: String?) -> Bool {
        address?.lowercased().hasSuffix(domain) == true
    }

    /// An address worth showing as someone's name, or nil.
    public static func shown(_ address: String?) -> String? {
        matches(address) ? nil : address
    }

    /// Tells two hidden trainers apart in a list, where nothing else would.
    public static func detail(_ address: String?) -> String? {
        guard let address, matches(address) else { return nil }
        return "Hidden email \(address.prefix { $0 != "@" })"
    }
}
