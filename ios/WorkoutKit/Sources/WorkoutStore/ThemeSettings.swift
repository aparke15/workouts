import Foundation
import WorkoutDomain

public enum ThemeSettingsError: Error, Equatable {
    /// The theme changed after it was read, for example from a restore.
    case stale
    /// An unknown theme, custom colors that fail the contrast check, or
    /// "custom" with no saved colors.
    case invalid
}

/// The account's theme as it was read, to check before writing.
public struct ThemeSettingsReview: Sendable {
    fileprivate let space: ShownSpace
    fileprivate let connection: UUID
    fileprivate let live: Bool
    // Only the theme fields are compared. Other settings may change meanwhile.
    fileprivate let theme: RecordValue
    fileprivate let customTheme: RecordValue

    public let setting: ThemeSetting

    fileprivate init(space: ShownSpace, connection: UUID, row: RecordValue?) {
        let live = row.map { $0.fields != nil && !$0.has("deletedAt") } ?? false
        self.space = space
        self.connection = connection
        self.live = live
        theme = live ? row?["theme"] ?? .null : .null
        customTheme = live ? row?["customTheme"] ?? .null : .null
        setting = ThemeSetting(row: row)
    }
}

public enum ThemeChange: Sendable, Hashable {
    /// System, a built-in theme, or the saved custom colors.
    case choose(ThemeName)
    /// Save these colors and use them.
    case custom(CustomTheme)
    /// Back to the default, Midnight. Saved custom colors stay.
    case reset
}

extension StoreCommand {
    public func themeSettings() throws -> ThemeSettingsReview {
        try ThemeSettingsReview(space: space, connection: db.connectionID, row: settingsRow())
    }

    /// updateAccountSettings({ theme, customTheme }): other settings stay.
    /// Returns the settings as written.
    @discardableResult
    public func changeTheme(_ change: ThemeChange, reviewing review: ThemeSettingsReview,
                            _ stamp: TrainingWrite) throws -> ThemeSettingsReview {
        guard review.space == space, review.connection == db.connectionID else { throw StoreError.wrongSpace }
        let current = try themeSettings()
        guard current.theme == review.theme, current.customTheme == review.customTheme else {
            throw ThemeSettingsError.stale
        }
        let name: ThemeName
        var colors: CustomTheme?
        switch change {
        case .reset: name = .default
        case .choose(let chosen):
            guard ThemeName(rawValue: chosen.rawValue) == chosen else { throw ThemeSettingsError.invalid }
            if chosen == .custom && current.setting.custom == nil { throw ThemeSettingsError.invalid }
            name = chosen
        case .custom(let theme):
            guard theme.check.ok else { throw ThemeSettingsError.invalid }
            name = .custom
            colors = theme
        }
        // Nothing to write: keep the version, as a repeated tap would.
        if current.live, current.theme.text == name.rawValue, colors.map({ $0.record == current.customTheme }) ?? true {
            return current
        }
        let old = try settingsRow()
        var fields: RecordValue.Fields = current.live ? old?.fields ?? [:] : [:]
        fields["id"] = "settings"
        fields["createdAt"] = old?.fields?["createdAt"] ?? stamp.time
        fields["updatedAt"] = stamp.time
        fields["theme"] = .string(name.rawValue)
        if let colors { fields["customTheme"] = colors.record }
        try write(.accountSettings, .object(fields))
        return try themeSettings()
    }
}
