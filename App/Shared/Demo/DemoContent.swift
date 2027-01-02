import Foundation

/// The demo's sample projects and chats. None of it is real.
enum DemoContent {
    static let providers = [
        WireProvider(
            info: .known(.claude), isAvailable: true,
            models: [
                model("claude-opus-5-5", "Opus 5.5", "Most capable for complex work"),
                model("claude-sonnet-5-5", "Sonnet 5.5", "Best for everyday tasks"),
                model("claude-haiku-5-5", "Haiku 5.5", "Fastest for quick answers"),
            ],
            defaultSettings: TaskStartSettings(model: "claude-opus-5-5", reasoningEffort: "high", permissionMode: .acceptEdits),
            deletionMessage: "This removes the sample chat from the demo."),
        WireProvider(
            info: .known(.codex), isAvailable: true,
            models: [
                model("gpt-6.3-astra", "GPT-6.3-Astra", "Frontier model for complex work"),
                model("gpt-6-luna", "GPT-6-Luna", "Fast and affordable"),
            ],
            defaultSettings: TaskStartSettings(model: "gpt-6.3-astra", reasoningEffort: "medium", permissionMode: .auto),
            deletionMessage: "This removes the sample chat from the demo."),
        WireProvider(
            info: .known(.antigravity), isAvailable: true,
            models: [
                model("gemini-4-neon", "Gemini 4 Neon", "Most capable for complex work"),
                model("gemini-3.8-flash", "Gemini 3.8 Flash", "Fast for everyday tasks"),
            ],
            defaultSettings: TaskStartSettings(model: "gemini-4-neon", reasoningEffort: "high", permissionMode: .acceptEdits),
            deletionMessage: "This removes the sample chat from the demo."),
    ]

    private static func model(_ id: String, _ name: String, _ summary: String) -> AgentModel {
        AgentModel(id: id, resolvedID: id, name: name, summary: summary, reasoningEfforts: ["low", "medium", "high", "xhigh"],
                   supportsFastMode: false, permissionModes: PermissionMode.allCases)
    }

    static let skills = [
        AgentSkill(name: "code-review", description: "Review the current changes for bugs and clarity."),
        AgentSkill(name: "release-notes", description: "Write release notes from the commits since the last version."),
    ]

    static func usage(of provider: AgentProvider) -> AgentUsageSnapshot {
        AgentUsageSnapshot(status: "Demo", plan: "Sample", windows: [
            AgentUsageWindow(id: "five-hour", limit: .fiveHour, usedPercent: provider == .claude ? 34 : 12, resetsAt: .now.addingTimeInterval(9_000)),
            AgentUsageWindow(id: "weekly", limit: .weekly, usedPercent: provider == .claude ? 58 : 27, resetsAt: .now.addingTimeInterval(260_000)),
        ], usageMessage: nil)
    }

    static func title(for prompt: String?) -> String {
        let line = prompt?.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.isEmpty ? "New Chat" : line.count > 40 ? line.prefix(40) + "…" : line
    }

    // MARK: - Turns

    static let reply: [DemoStep] = [
        .think(1.2), .use(.read, 1.6), .use(.search, 1.6),
        .say("""
            This is a demo, so no agent is running and nothing was changed.

            With your own Mac connected, I’d read the project, make the change there and show you the diff to review. \
            You could follow along, answer my questions and approve commands from here.
            """),
    ]

    /// How the turn under way as the demo starts goes on.
    static let reminderTurn: [DemoStep] = [
        .use(.edit, 25), .use(.command, 10),
        .say("The reminders build. I’m adding tests for the schedule before I wrap up."),
        .use(.edit, 20), .use(.command, 10),
        .say("""
            Plants can now remind you when they need water.

            - **Schedule:** each reminder repeats as often as the plant needs water.
            - **Switch:** it’s off at first, on the plant’s page.
            - **Permission:** Sprout asks to send notifications the first time you turn one on.

            All 48 tests pass. The changes are ready to review.
            """),
    ]

    static func turn(after decision: AgentDecision, on interaction: AgentInteraction) -> [DemoStep] {
        if let answer = decision.answers["chart"]?.first {
            return [.think(0.8), .use(.edit, 3), .use(.command, 3),
                    .say("I went with **\(answer)**. It’s on the plant’s page now, under the watering schedule, and works in light and dark mode.")]
        }
        guard decision.allowed else {
            return [.think(0.8), .say(interaction.questions.isEmpty
                ? "OK, I won’t run it. You can publish the page yourself with `npm run deploy`."
                : "OK, I’ll leave the plant’s page as it is.")]
        }
        return [.use(.command, 4), .say("The new pricing page is live. I checked it on the site, and the old links redirect to it.")]
    }

    // MARK: - Chats

    /// The chat whose turn is under way as the demo starts.
    static let reminderChatID = "claude:demo-reminders"

    static func chats(in projects: [DemoProject]) -> [DemoChat] {
        let sprout = projects[0], web = projects[1], api = projects[2]

        var reminder = DemoChat("Add watering reminders", .claude, in: sprout, id: "reminders", status: .processing)
        reminder.add("Where does Sprout keep how often a plant needs water?", seconds: 21, reply: """
            Each plant has its own schedule in `Plant.swift`:

            - `wateringInterval` is the number of days between waterings.
            - `waterings` holds the date of every watering so far.
            - The next one is due `wateringInterval` days after the last date.
            """)
        reminder.ask("Remind people when a plant is due. Make it a switch on the plant’s page.")
        reminder.messages[reminder.messages.count - 1].turnStartedAt = .now.addingTimeInterval(-74)
        reminder.say("A repeating notification for each plant fits well, because the interval is already saved with it.")
        reminder.use(.read)
        reminder.say("I’m putting the schedule in `WateringReminder.swift`, so the plant’s page only has to turn it on or off.")

        var species = DemoChat("Cache species photos", .codex, in: api, id: "species", minutesAgo: 1, status: .processing)
        species.add("Species photos load slowly. Can the API cache them?", seconds: 0, reply: "The API fetches every photo again for each request. I’m adding a cache that keeps them for a day.")
        species.messages[1].turnEndedAt = nil
        species.messages[0].turnStartedAt = .now.addingTimeInterval(-190)
        species.messages[1].lastToolKind = .command

        var chart = DemoChat("Chart plant growth", .codex, in: sprout, id: "chart", minutesAgo: 4, status: .waiting)
        chart.add("Show how a plant has grown over time on its page.", seconds: 0,
                  notes: ["Heights are already saved with each watering, so no new data is needed."],
                  reply: "Two designs would fit the plant’s page. Which one do you want?")
        chart.messages[1].turnEndedAt = nil
        chart.task.interactions = [AgentInteraction(
            id: "demo-question", taskID: chart.id, title: "Codex needs your input", detail: "",
            questions: [AgentQuestion(
                id: "chart", title: "How should growth be shown?", options: ["Line chart", "Photo timeline", "Both"],
                optionDescriptions: ["Line chart": "Height in centimeters since the plant was added",
                                     "Photo timeline": "A photo from each month, side by side",
                                     "Both": "The chart first, with the photos below it"]),
                AgentQuestion(id: "period", title: "Which period should it open on?", options: ["Last month", "Last year", "All time"])])]

        var deploy = DemoChat("Publish pricing page", .claude, in: web, id: "deploy", minutesAgo: 7, status: .waiting)
        deploy.add("Put the new pricing page on the site.", seconds: 0,
                   notes: ["The page builds, and the old pricing links redirect to it."],
                   reply: "It’s ready to go live. I need your approval to run the deploy script.")
        deploy.messages[1].turnEndedAt = nil
        deploy.task.interactions = [AgentInteraction(
            id: "demo-approval", taskID: deploy.id, title: "Allow Bash?",
            detail: #"{"command": "npm run deploy", "description": "Deploy the site to production"}"#)]

        var streak = DemoChat("Fix streak at midnight", .claude, in: sprout, id: "streak", minutesAgo: 26, status: .done)
        streak.add("Watering a plant just after midnight resets its streak. What’s going on?", seconds: 48,
                   reply: """
                       `Streak.swift` counts 24-hour periods instead of calendar days. Watering at 12:10 AM one day and 9 AM the \
                       next is almost 33 hours apart, so it looks like a missed day.
                       """)
        streak.add("Fix it and open a pull request.", seconds: 252,
                   notes: ["I’m switching the streak to calendar days and adding a test for midnight."],
                   reply: """
                       Streaks now count calendar days in the user’s own time zone.

                       - `Streak.swift` compares days, not hours.
                       - Watering twice in one day counts once.
                       - `StreakTests.swift` covers midnight, a missed day and repeated waterings.

                       ```swift
                       let days = Set(waterings.map(calendar.startOfDay))
                       ```

                       All 48 tests pass, and the pull request is open: [Count streaks in calendar days](\(pullRequestURL.absoluteString))
                       """)
        streak.task.pullRequests = [pullRequest(in: sprout)]

        var contrast = DemoChat("Improve text contrast", .antigravity, in: web, id: "contrast", minutesAgo: 41, status: .done)
        contrast.add("Check the site’s text contrast and fix anything that’s hard to read.", seconds: 121,
                     reply: "Three gray captions were too light. They now pass the WCAG AA contrast level in light and dark mode.")
        contrast.task.hasUnreadResult = true

        var export = DemoChat("Export plants as CSV", .codex, in: sprout, id: "export", minutesAgo: 95, status: .done)
        export.add("Let people export their plants as a CSV file.", seconds: 176,
                   reply: "Settings has an **Export Plants** button now. The file has one row for each plant, with its species, schedule and last watering.")
        export.task.hasUnreadResult = true
        export.task.pullRequests = [PullRequest(
            url: URL(string: "https://github.com/example/Sprout/pull/39")!, number: 39, title: "Export plants as CSV", repository: "example/Sprout",
            branch: "csv-export", base: "main", state: .merged, checks: .passing, review: .approved)]

        var search = DemoChat("Speed up plant search", .claude, in: sprout, id: "search", minutesAgo: 140)
        search.add("Search gets slow with a few hundred plants. Can you make it instant?", seconds: 168,
                   notes: ["Every keystroke loads the photo of every match."],
                   reply: "Search no longer loads a photo until its plant is on screen. With 500 plants, results show in **4 ms** instead of 380 ms.")

        var preview = DemoChat("Preview the new site", .claude, in: web, id: "preview", minutesAgo: 185)
        preview.add("Start the site so I can look at it.", seconds: 12, reply: "It’s running at http://localhost:5173.")
        preview.task.backgroundSessions = [WireBackgroundSession(
            id: "demo-server", provider: .claude, taskID: preview.id, title: "Website preview", command: "npm run dev",
            directory: web.path, startedAt: .now.addingTimeInterval(-11_000))]

        var tests = DemoChat("Write API tests", .antigravity, in: api, id: "tests", minutesAgo: 320)
        tests.add("Add tests for the species endpoints.", seconds: 203, reply: "I added 12 tests. They found one bug: an unknown species returned an empty page instead of a 404. That’s fixed too.")

        var icon = DemoChat("Add a tinted app icon", .claude, in: sprout, id: "icon", minutesAgo: 1_500)
        icon.add("Add a tinted version of the app icon.", seconds: 64, reply: "Added. It follows the Home Screen’s tint color.")
        icon.task.isSettled = true

        var limits = DemoChat("Limit API requests", .codex, in: api, id: "limits", minutesAgo: 2_900)
        limits.add("Limit how many requests one device can make.", seconds: 95, reply: "Each device can now make 60 requests a minute. After that, the API answers with 429.")
        limits.task.isSettled = true

        var languages = DemoChat("Translate to Spanish", .codex, in: sprout, id: "languages", minutesAgo: 1_700)
        languages.add("Translate the app to Spanish.", seconds: 310, reply: "All 212 strings are translated. Two are too long for the watering button on small iPhones.")
        languages.task.snoozedUntil = .now.addingTimeInterval(50_000)

        return [reminder, species, chart, deploy, streak, contrast, export, search, preview, tests, icon, limits, languages]
    }

    // MARK: - Pull request

    private static let pullRequestURL = URL(string: "https://github.com/example/Sprout/pull/42")!

    private static func pullRequest(in project: DemoProject) -> PullRequest {
        PullRequest(url: pullRequestURL, number: 42, title: "Count streaks in calendar days", repository: "example/Sprout",
                    branch: "streak-days", base: "main", state: .open, checks: .passing, review: .approved,
                    local: .init(repository: project.root, remote: "origin"))
    }

    static func pullRequestDetails(in project: DemoProject) -> PullRequestDetails {
        let files = project.pullRequestFiles, lines = DemoProject.lines(of: files)
        return PullRequestDetails(
            body: """
                Watering a plant just after midnight could reset its streak, because it counted 24-hour periods.

                - Count calendar days in the user’s time zone
                - Count two waterings on one day once
                - Test midnight, missed days and repeated waterings
                """,
            additions: lines.added, deletions: lines.removed, changedFiles: files.count,
            checks: ["Build", "Unit tests", "UI tests", "Lint"].map { .init(name: $0, workflow: "CI", state: .passed) },
            reviews: [.init(author: "mira", state: .approved)],
            mergeability: .clean,
            commits: [
                .init(hash: "9f2c1ab04d7e", subject: "Count streaks in calendar days", author: "You", date: .now.addingTimeInterval(-1_900)),
                .init(hash: "e81d37c5b0f2", subject: "Test streaks around midnight", author: "You", date: .now.addingTimeInterval(-1_700)),
            ],
            comments: [
                .init(id: "comment", author: "theo", body: "Does this keep the streaks people already have?", date: .now.addingTimeInterval(-1_300)),
                .init(id: "review", author: "mira", body: "Yes, they only get longer. This also fixes it for people who travel.",
                      date: .now.addingTimeInterval(-900), review: .approved),
            ],
            mergeMethods: [.squash, .merge], deletesBranchOnMerge: true)
    }

    // MARK: - Projects

    static let serverCommand = "Start server"

    static func output(of command: WireCommand) -> [String] {
        switch command.title {
        case serverCommand:
            ["$ npm run dev", "", "  VITE ready in 412 ms", "", "  ➜  Local:   http://localhost:5173/", "",
             "GET / 200 in 9 ms", "GET /pricing 200 in 12 ms"]
        case "Run tests":
            ["$ swift test", "Building for debugging…", "[41/41] Linking SproutTests", "Build complete! (3.18s)", "", "◇ Test run started",
             "◇ Suite PlantTests started", "✓ isDueAfterItsInterval() passed", "✓ isDueWhenNeverWatered() passed", "✓ keepsItsWaterings() passed",
             "✓ Suite PlantTests passed", "◇ Suite SearchTests started", "✓ findsByName() passed", "✓ findsBySpecies() passed",
             "✓ ignoresAccents() passed", "✓ keepsTheOrder() passed", "✓ Suite SearchTests passed",
             "◇ Suite PlantStoreTests started", "✓ Suite PlantStoreTests passed (41 tests)", "", "✓ Test run with 48 tests passed", "  after 1.92 seconds"]
        default: ["$ \(command.script ?? "")", "", "No problems found."]
        }
    }

    private static func command(_ title: String, _ script: String, isDefault: Bool = false, isRunning: Bool = false, exitCode: Int32? = nil) -> WireCommand {
        WireCommand(id: UUID(), title: title, script: script, isRunning: isRunning, isDefault: isDefault, exitCode: exitCode)
    }

    static func projects() -> [DemoProject] {
        [
            DemoProject(
                name: "Sprout", type: .swiftPackage, branch: "watering-reminders",
                files: [
                    "README.md": "# Sprout\n\nKeeps your plants alive: when to water them, how they grow and what they need.\n",
                    "Sources/Sprout/Models/Streak.swift": oldStreak,
                    "Sources/Sprout/Views/PlantPhoto.swift": photo,
                ],
                changes: [
                    .init(path: "Sources/Sprout/Views/PlantPage.swift", old: oldPlantPage, new: plantPage),
                    .init(path: "Sources/Sprout/Models/Plant.swift", old: oldPlant, new: plant),
                    .init(path: "Sources/Sprout/Reminders/WateringReminder.swift", old: nil, new: reminder),
                    .init(path: "Tests/SproutTests/ReminderTests.swift", old: nil, new: reminderTests),
                ],
                commits: [
                    .init("Load photos only on screen", by: "You", hoursAgo: 2.4,
                          changes: [.init(path: "Sources/Sprout/Views/PlantPhoto.swift", old: oldPhoto, new: photo)]),
                    .init("Say what Sprout does", by: "mira", hoursAgo: 25, changes: [
                        .init(path: "README.md", old: "# Sprout\n",
                              new: "# Sprout\n\nKeeps your plants alive: when to water them, how they grow and what they need.\n")]),
                ],
                pullRequestChanges: [
                    .init(path: "Sources/Sprout/Models/Streak.swift", old: oldStreak, new: streak),
                    .init(path: "Tests/SproutTests/StreakTests.swift", old: nil, new: streakTests),
                ],
                commands: [
                    command("Run tests", "swift test", isDefault: true, exitCode: 0),
                    command("Check formatting", "swift format lint --recursive Sources"),
                ]),
            DemoProject(
                name: "sprout-web", type: .nextjs,
                files: [
                    "README.md": "# sprout-web\n\nThe website for Sprout.\n",
                    "package.json": "{\n  \"name\": \"sprout-web\",\n  \"scripts\": {\n    \"dev\": \"vite\",\n    \"deploy\": \"node deploy.mjs\"\n  }\n}\n",
                    "src/captions.css": captions,
                ],
                changes: [.init(path: "src/pricing.tsx", old: oldPricing, new: pricing)],
                commits: [.init("Darken captions", by: "You", hoursAgo: 0.7,
                                changes: [.init(path: "src/captions.css", old: oldCaptions, new: captions)])],
                commands: [command(serverCommand, "npm run dev", isDefault: true, isRunning: true)]),
            DemoProject(
                name: "sprout-api", type: .go,
                files: ["README.md": "# sprout-api\n\nSpecies, photos and care guides for Sprout.\n", "species.go": species],
                commits: [.init("Answer 404 for an unknown species", by: "You", hoursAgo: 5.3,
                                changes: [.init(path: "species.go", old: oldSpecies, new: species)])],
                commands: [command("Vet", "go vet ./...", isDefault: true)]),
        ]
    }

    private static let oldPlant = """
        import Foundation

        struct Plant: Identifiable, Codable {
            let id: UUID
            var name: String
            /// Days between waterings.
            var wateringInterval: Int
            var waterings: [Date] = []
        }
        """

    private static let plant = """
        import Foundation

        struct Plant: Identifiable, Codable {
            let id: UUID
            var name: String
            /// Days between waterings.
            var wateringInterval: Int
            var waterings: [Date] = []
            /// Off until someone turns it on.
            var remindsMe = false
        }
        """

    private static let oldPhoto = """
        import SwiftUI

        struct PlantPhoto: View {
            let image: Image

            var body: some View {
                image.resizable().scaledToFill()
            }
        }
        """

    private static let photo = """
        import SwiftUI

        struct PlantPhoto: View {
            let load: () async -> Image?
            @State private var image: Image?

            var body: some View {
                (image ?? Image(systemName: "leaf"))
                    .resizable().scaledToFill()
                    .task { image = await load() }
            }
        }
        """

    private static let oldStreak = """
        import Foundation

        /// How many days in a row a plant was cared for.
        struct Streak {
            let waterings: [Date]

            var days: Int {
                var count = 0
                var previous: Date?
                for date in waterings.sorted(by: >) {
                    if let previous, previous.timeIntervalSince(date) > 86_400 { break }
                    count += 1
                    previous = date
                }
                return count
            }
        }
        """

    private static let streak = """
        import Foundation

        /// How many days in a row a plant was cared for.
        struct Streak {
            let waterings: [Date]
            var calendar = Calendar.current

            var days: Int {
                // Watering twice in one day counts once.
                let days = Set(waterings.map(calendar.startOfDay)).sorted(by: >)
                var count = 0
                for day in days {
                    if count > 0, !follows(days[count - 1], day) { break }
                    count += 1
                }
                return count
            }

            private func follows(_ later: Date, _ earlier: Date) -> Bool {
                calendar.dateComponents([.day], from: earlier, to: later).day == 1
            }
        }
        """

    private static let streakTests = """
        import Testing
        @testable import Sprout

        struct StreakTests {
            @Test func countsBothSidesOfMidnight() {
                #expect(Streak(waterings: [.at("Mar 3, 23:58"), .at("Mar 4, 00:05")]).days == 2)
            }

            @Test func endsAtAMissedDay() {
                #expect(Streak(waterings: [.at("Mar 1, 09:00"), .at("Mar 3, 09:00")]).days == 1)
            }

            @Test func countsADayOnce() {
                #expect(Streak(waterings: [.at("Mar 3, 09:00"), .at("Mar 3, 18:00")]).days == 1)
            }
        }
        """

    private static let reminder = """
        import UserNotifications

        /// Says when a plant is due, as often as it needs water.
        struct WateringReminder {
            let plant: Plant
            private let center = UNUserNotificationCenter.current()

            func schedule() async throws {
                guard try await center.requestAuthorization(
                    options: [.alert, .sound]
                ) else { return }

                let content = UNMutableNotificationContent()
                content.title = "\\(plant.name) is thirsty"
                let days = Double(plant.wateringInterval)
                try await center.add(UNNotificationRequest(
                    identifier: plant.id.uuidString,
                    content: content,
                    trigger: UNTimeIntervalNotificationTrigger(
                        timeInterval: days * 86_400, repeats: true)
                ))
            }

            func cancel() {
                center.removePendingNotificationRequests(
                    withIdentifiers: [plant.id.uuidString])
            }
        }
        """

    private static let reminderTests = """
        import Testing
        @testable import Sprout

        struct ReminderTests {
            @Test func staysOffUntilTurnedOn() {
                #expect(!Plant.fern.remindsMe)
            }
        }
        """

    private static let oldPlantPage = """
        import SwiftUI

        struct PlantPage: View {
            let plant: Plant

            var body: some View {
                List {
                    WateringSchedule(plant: plant)
                    WateringHistory(plant: plant)
                }
                .navigationTitle(plant.name)
            }
        }

        #Preview {
            PlantPage(plant: .fern)
        }
        """

    private static let plantPage = """
        import SwiftUI

        struct PlantPage: View {
            @Binding var plant: Plant

            var body: some View {
                Form {
                    Section("Watering") {
                        WateringSchedule(plant: plant)
                        WateringHistory(plant: plant)
                        Toggle(
                            "Remind me",
                            isOn: $plant.remindsMe
                        )
                    }
                }
                .navigationTitle(plant.name)
                .onChange(of: plant.remindsMe) {
                    updateReminder()
                }
            }

            private func updateReminder() {
                let reminder = WateringReminder(
                    plant: plant
                )
                guard plant.remindsMe else {
                    return reminder.cancel()
                }
                Task { try? await reminder.schedule() }
            }
        }

        #Preview {
            @Previewable @State var plant = Plant.fern
            PlantPage(plant: $plant)
        }
        """

    private static let oldCaptions = """
        .caption {
          color: #a8a8a8;
          font-size: 13px;
        }
        """

    private static let captions = """
        .caption {
          color: #5f6368;
          font-size: 13px;
        }
        """

    private static let oldSpecies = """
        package main

        import "net/http"

        func species(w http.ResponseWriter, r *http.Request) {
        \tfound := lookup(r.PathValue("name"))
        \twriteJSON(w, found)
        }
        """

    private static let species = """
        package main

        import "net/http"

        func species(w http.ResponseWriter, r *http.Request) {
        \tfound := lookup(r.PathValue("name"))
        \tif found == nil {
        \t\thttp.NotFound(w, r)
        \t\treturn
        \t}
        \twriteJSON(w, found)
        }
        """

    private static let oldPricing = """
        export function Pricing() {
          return <p>Sprout is free for up to five plants.</p>
        }
        """

    private static let pricing = """
        const plans = [
          { name: "Seedling", price: "Free", plants: "Up to 5 plants" },
          { name: "Garden", price: "$2 a month", plants: "Unlimited plants" },
        ]

        export function Pricing() {
          return (
            <section className="plans">
              {plans.map((plan) => (
                <article key={plan.name}>
                  <h2>{plan.name}</h2>
                  <p>{plan.price}</p>
                  <p>{plan.plants}</p>
                </article>
              ))}
            </section>
          )
        }
        """
}
