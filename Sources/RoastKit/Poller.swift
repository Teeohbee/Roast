// ~/Projects/Roast/Sources/RoastKit/Poller.swift
import Foundation
import os

@MainActor
public final class Poller {
    private let preferences: PreferencesStore
    private let statusBar: StatusBarController
    private let notifications: NotificationManager
    private var prStore: PRStore?
    private var gitHubClient: GitHubClient?
    private var cachedTeammates: [String] = []
    private var lastMemberFetch: Date = .distantPast
    private var timer: Timer?
    private var retry: Task<Void, Never>?
    private let retryDelay: Duration = .seconds(30)

    public init(
        preferences: PreferencesStore,
        statusBar: StatusBarController,
        notifications: NotificationManager
    ) {
        self.preferences = preferences
        self.statusBar = statusBar
        self.notifications = notifications
    }

    public func start() {
        scheduleTimer()
        poll()
    }

    public func poll() {
        poll(isRetry: false)
    }

    private func poll(isRetry: Bool) {
        retry?.cancel()
        retry = nil

        guard let token = KeychainStore.loadToken(), !token.isEmpty else {
            statusBar.showError("No GitHub token - open Settings")
            return
        }

        let hasTeam = preferences.hasTeam
        let org = preferences.org
        let teamName = preferences.teamName
        guard !hasTeam || (!org.isEmpty && !teamName.isEmpty) else {
            statusBar.showError("Team should be org/team-name - open Settings")
            return
        }

        if gitHubClient == nil {
            gitHubClient = GitHubClient(token: token)
        }

        Task {
            do {
                let client = gitHubClient!

                if prStore == nil {
                    let viewer = try await client.fetchViewer()
                    prStore = PRStore(preferences: preferences, currentUser: viewer)
                }

                if hasTeam && Date().timeIntervalSince(lastMemberFetch) > 3600 {
                    cachedTeammates = try await client.fetchTeamMembers(org: org, team: teamName)
                    lastMemberFetch = Date()
                }

                async let merged = client.fetchMergedPRs(org: org)
                let prs = hasTeam
                    ? try await client.fetchPRs(org: org, team: teamName, teammates: cachedTeammates)
                    : try await client.fetchPersonalPRs()
                let store = prStore!
                let categorised = store.categorise(prs, teammates: cachedTeammates)
                let events = store.detectChanges()

                statusBar.update(categorised: categorised, merged: try? await merged, attentionCount: store.attentionCount, prStore: store)
                notifications.deliver(events)
            } catch {
                let failure = PollFailure(error)
                if failure.isRetryable && !isRetry {
                    Logger.poller.notice("Poll failed, retrying: \(failure.logDetail, privacy: .public)")
                    LogFile.roast.append("Poll failed, retrying: \(failure.logDetail)")
                    retry = Task { [retryDelay] in
                        try? await Task.sleep(for: retryDelay)
                        guard !Task.isCancelled else { return }
                        poll(isRetry: true)
                    }
                    return
                }
                Logger.poller.error("Poll failed: \(failure.logDetail, privacy: .public)")
                LogFile.roast.append("Poll failed: \(failure.logDetail)")
                statusBar.showError(failure.menuMessage)
            }
        }
    }

    public func scheduleTimer() {
        timer?.invalidate()
        let interval = TimeInterval(preferences.pollIntervalMinutes * 60)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.poll()
            }
        }
    }

    public func resetClient() {
        gitHubClient = nil
        prStore = nil
        cachedTeammates = []
        lastMemberFetch = .distantPast
    }

    public func markSeen(_ pr: PullRequest) {
        guard let store = prStore else { return }
        store.markSeen(pr)
        statusBar.refresh(attentionCount: store.attentionCount)
    }

    public func markSeen(prID: String) {
        let all = (prStore?.categorised.needsMyReview ?? []) + (prStore?.categorised.myPRs ?? [])
        guard let pr = all.first(where: { $0.id == prID }) else { return }
        markSeen(pr)
    }
}
