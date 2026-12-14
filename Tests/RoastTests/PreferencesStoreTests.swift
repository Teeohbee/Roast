import Foundation
@testable import RoastKit

enum PreferencesStoreTests {
    static func run() {
        suite("PreferencesStore defaults") {
            test("default teamSlug is empty") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                try expect(store.teamSlug, "")
            }

            test("default pollIntervalMinutes is 2") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                try expect(store.pollIntervalMinutes, 2)
            }

            test("notifications enabled by default") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                try expect(store.notificationsEnabled, true)
            }
        }

        suite("PreferencesStore set and get") {
            test("set and get teamSlug") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                store.teamSlug = "myorg/myteam"
                try expect(store.teamSlug, "myorg/myteam")
            }

            test("set and get pollIntervalMinutes") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                store.pollIntervalMinutes = 5
                try expect(store.pollIntervalMinutes, 5)
            }

            test("set and get notificationsEnabled") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                store.notificationsEnabled = false
                try expect(store.notificationsEnabled, false)
            }
        }

        suite("PreferencesStore hasTeam") {
            test("no Team when the slug is blank") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                store.teamSlug = "  "
                try expect(store.hasTeam, false)
            }

            test("has a Team when the slug is set") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                store.teamSlug = "acme/engineers"
                try expect(store.hasTeam, true)
            }
        }

        suite("PreferencesStore teamSlug splitting") {
            test("teamSlug splits into org and team") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                store.teamSlug = "acme/engineers"
                try expect(store.org, "acme")
                try expect(store.teamName, "engineers")
            }

            test("empty teamSlug gives empty org and team") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                store.teamSlug = ""
                try expect(store.org, "")
                try expect(store.teamName, "")
            }
        }

        suite("PreferencesStore lastSeenCommentCount") {
            test("defaults to nil for unknown PR") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                let result = store.lastSeenCommentCount(forPR: "PR_999")
                try expect(result == nil, "expected nil for unknown PR")
            }

            test("set and get lastSeenCommentCount") {
                let store = PreferencesStore(defaults: makeTestDefaults())
                store.setLastSeenCommentCount(7, forPR: "PR_1")
                try expect(store.lastSeenCommentCount(forPR: "PR_1"), 7)
            }
        }

        suite("PreferencesStore persistence") {
            test("values persist across instances sharing same defaults") {
                let defaults = makeTestDefaults()
                let store1 = PreferencesStore(defaults: defaults)
                store1.teamSlug = "persist/team"
                store1.pollIntervalMinutes = 10
                store1.setLastSeenCommentCount(3, forPR: "PR_42")

                let store2 = PreferencesStore(defaults: defaults)
                try expect(store2.teamSlug, "persist/team")
                try expect(store2.pollIntervalMinutes, 10)
                try expect(store2.lastSeenCommentCount(forPR: "PR_42"), 3)
            }
        }
    }
}
