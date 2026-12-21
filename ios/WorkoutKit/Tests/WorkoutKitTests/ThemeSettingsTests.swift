import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private let navy = CustomTheme(base: 0x0b1220, ink: 0xe8eefc, accent: 0x5eead4)
private let unreadable = CustomTheme(base: 0x777777, ink: 0x888888, accent: 0x7a7a7a)

private extension WorkoutStore {
    func theme() async throws -> ThemeSetting {
        try await command(in: .local) { try $0.themeSettings().setting }
    }

    @discardableResult
    func theme(_ change: ThemeChange, _ at: Int64) async throws -> ThemeSetting {
        try await command(in: .local) { tx in
            try tx.changeTheme(change, reviewing: tx.themeSettings(), stamp("t", at)).setting
        }
    }

    func settings() async throws -> RecordValue {
        try await command(in: .local) { tx in
            try RecordValue(json: Data(XCTUnwrap(tx.record(.accountSettings, id: "settings")).payload.utf8))
        }
    }

    func settingsRecord() async throws -> StoredRecord? {
        try await command(in: .local) { try $0.record(.accountSettings, id: "settings") }
    }
}

extension WorkoutStoreTests {
    func testThemeSettingsKeepOtherSettingsAndCustomColorsAcrossReopen() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        var setting = try await store.theme()
        XCTAssertEqual(setting, .default)
        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "kg", "countdown": 3, "workoutView": "combined",
                "createdAt": 5, "updatedAt": 10, "future": ["x": true]])
        }
        setting = try await store.theme()
        XCTAssertEqual(setting, .default)

        try await store.theme(.choose(.builtIn("plum")), 20)
        var row = try await store.settings()
        XCTAssertEqual(row["theme"], "plum")
        XCTAssertEqual([row["unit"], row["countdown"], row["workoutView"], row["future"]["x"]], ["kg", 3, "combined", true])
        XCTAssertEqual([row["createdAt"], row["updatedAt"]], [5, 20])
        XCTAssertFalse(row.has("customTheme"))

        setting = try await store.theme(.custom(navy), 30)
        XCTAssertEqual(setting, ThemeSetting(name: .custom, custom: navy))
        row = try await store.settings()
        XCTAssertEqual(row["customTheme"], ["base": "#0b1220", "ink": "#e8eefc", "accent": "#5eead4"])

        // The web keeps the custom colors when another theme is picked.
        setting = try await store.theme(.choose(.builtIn("sand")), 40)
        XCTAssertEqual(setting, ThemeSetting(name: .builtIn("sand"), custom: navy))
        setting = try await store.theme(.choose(.system), 50)
        XCTAssertEqual(setting.name, .system)
        setting = try await store.theme(.choose(.custom), 60)
        XCTAssertEqual(setting.name, .custom)
        setting = try await store.theme(.reset, 70)
        XCTAssertEqual(setting, ThemeSetting(name: .default, custom: navy))
        row = try await store.settings()
        XCTAssertEqual([row["theme"], row["updatedAt"], row["unit"]], ["midnight", 70, "kg"])

        // Repeating a pick writes nothing and keeps the version.
        let before = try await store.settingsRecord()
        try await store.theme(.reset, 80)
        try await store.theme(.choose(.builtIn("midnight")), 90)
        let unchanged = try await store.settingsRecord()
        XCTAssertEqual(unchanged?.payload, before?.payload)
        XCTAssertEqual(unchanged?.pending, before?.pending)
        XCTAssertNotNil(unchanged?.pending)
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.pendingKeys(.accountSettings), ["settings"])
        }

        try await store.theme(.custom(navy), 95)
        let reopened = try WorkoutStore(url: url)
        setting = try await reopened.theme()
        XCTAssertEqual(setting, ThemeSetting(name: .custom, custom: navy))
        row = try await reopened.settings()
        XCTAssertEqual([row["unit"], row["countdown"], row["updatedAt"]], ["kg", 3, 95])
    }

    func testThemeSettingsRefuseUnreadableUnknownAndMissingCustom() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        for change: ThemeChange in [.custom(unreadable), .choose(.builtIn("nope")), .choose(.custom),
                                    .custom(CustomTheme(base: 0xffffff, ink: 0x18181b, accent: 0xffff00))] {
            do {
                try await store.theme(change, 10)
                XCTFail("\(change)")
            } catch let error as ThemeSettingsError {
                XCTAssertEqual(error, .invalid)
            }
        }
        let none = try await store.settingsRecord()
        XCTAssertNil(none)
        // A first choice creates the row.
        try await store.theme(.choose(.builtIn("paper")), 20)
        let row = try await store.settings()
        XCTAssertEqual([row["id"], row["theme"], row["createdAt"], row["updatedAt"]], ["settings", "paper", 20, 20])
    }

    func testThemeSettingsStaleReviewRollbackAndDeletedRow() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let peer = try WorkoutStore(url: url)
        let review = try await store.command(in: .local) { try $0.themeSettings() }
        // Another setting does not conflict with the theme.
        try await peer.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "kg", "createdAt": 1, "updatedAt": 5])
        }
        try await store.command(in: .local) { tx in
            try tx.changeTheme(.choose(.builtIn("navy")), reviewing: review, stamp("a", 10))
        }
        var row = try await store.settings()
        XCTAssertEqual([row["unit"], row["theme"]], ["kg", "navy"])

        // A peer's theme change makes the earlier read stale.
        let earlier = try await store.command(in: .local) { try $0.themeSettings() }
        try await peer.theme(.choose(.builtIn("ember")), 20)
        do {
            try await store.command(in: .local) { tx in
                try tx.changeTheme(.choose(.builtIn("forest")), reviewing: earlier, stamp("b", 30))
            }
            XCTFail()
        } catch let error as ThemeSettingsError {
            XCTAssertEqual(error, .stale)
        }
        var setting = try await store.theme()
        XCTAssertEqual(setting.name, .builtIn("ember"))

        // Nothing stays from an interrupted write.
        do {
            try await store.command(in: .local) { tx in
                try tx.changeTheme(.custom(navy), reviewing: tx.themeSettings(), stamp("c", 40))
                XCTAssertEqual(try tx.themeSettings().setting.name, .custom)
                throw Interrupted.offline
            }
            XCTFail()
        } catch Interrupted.offline {}
        setting = try await store.theme()
        XCTAssertEqual(setting, ThemeSetting(name: .builtIn("ember"), custom: nil))

        // A deleted row reads as the default and starts again.
        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "theme": "plum", "unit": "kg", "createdAt": 1,
                                            "updatedAt": 50, "deletedAt": 50])
        }
        let deleted = try await store.command(in: .local) { try $0.themeSettings() }
        XCTAssertEqual(deleted.setting, .default)
        try await store.command(in: .local) { tx in
            try tx.changeTheme(.choose(.system), reviewing: deleted, stamp("d", 60))
        }
        row = try await store.settings()
        XCTAssertEqual(row["theme"], "system")
        XCTAssertFalse(row.has("deletedAt"))
        XCTAssertFalse(row.has("unit"))
    }

    func testThemeSettingsBackupRoundTripAndWebRows() async throws {
        let t: Int64 = 1_800_000_000_000
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.theme(.custom(navy), t + 10)
        try await store.theme(.choose(.builtIn("sage")), t + 20)
        let native = try await store.exportPhoneBackup(in: .local, at: t + 100)
        let restored = try WorkoutStore(url: temporaryStoreURL())
        try await restored.theme(.choose(.builtIn("cherry")), t + 30)
        // Without account records the destination keeps its own theme.
        let skipped = try await restored.previewPhoneRestore(native, in: .local, includeAccount: false, now: t + 110)
        _ = try await restored.confirmPhoneRestore(skipped, stamp("skip", t + 115))
        var setting = try await restored.theme()
        XCTAssertEqual(setting.name, .builtIn("cherry"))
        let preview = try await restored.previewPhoneRestore(native, in: .local, includeAccount: true, now: t + 120)
        _ = try await restored.confirmPhoneRestore(preview, stamp("restore", t + 125))
        setting = try await restored.theme()
        XCTAssertEqual(setting, ThemeSetting(name: .builtIn("sage"), custom: navy))
        let returned = try await restored.exportPhoneBackup(in: .local, at: t + 130)
        XCTAssertEqual(try RecordValue(json: returned)["account"], try RecordValue(json: native)["account"])

        // A web row with uppercase colors reads and stays as written until replaced.
        try await restored.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "theme": "custom", "createdAt": 1, "updatedAt": .integer(t + 140),
                "customTheme": ["base": "#0B1220", "ink": "#E8EEFC", "accent": "#5EEAD4"]])
        }
        setting = try await restored.theme()
        XCTAssertEqual(setting, ThemeSetting(name: .custom, custom: navy))
        try await restored.theme(.choose(.builtIn("mist")), t + 150)
        var row = try await restored.settings()
        XCTAssertEqual(row["customTheme"]["base"], "#0B1220")
        try await restored.theme(.custom(navy), t + 160)
        row = try await restored.settings()
        XCTAssertEqual(row["customTheme"]["base"], "#0b1220")
    }
}
