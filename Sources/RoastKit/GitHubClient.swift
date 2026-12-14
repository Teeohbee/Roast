// ~/Projects/Roast/Sources/RoastKit/GitHubClient.swift
import Foundation

public enum GitHubError: Error {
    case invalidResponse
    case httpError(Int, String)
    case graphQLErrors([String])
}

/// One GitHub search, sent as its own request under a GraphQL alias.
struct SearchAlias {
    let name: String
    let searchQuery: String
    var isBodyMention = false
}

public final class GitHubClient: @unchecked Sendable {
    private let token: String
    private let session: URLSession

    public init(token: String, session: URLSession = .shared) {
        self.token = token
        self.session = session
    }

    // MARK: - Viewer

    public func fetchViewer() async throws -> String {
        let data = try await graphQL(query: "{ viewer { login } }")
        guard let login = (data["viewer"] as? [String: Any])?["login"] as? String else {
            throw GitHubError.invalidResponse
        }
        return login
    }

    // MARK: - Team Members

    public func fetchTeamMembers(org: String, team: String) async throws -> [String] {
        let data = try await graphQL(
            query: #"{ organization(login: "\#(org)") { team(slug: "\#(team)") { members(first: 100) { nodes { login } } } } }"#
        )
        guard let orgDict = data["organization"] as? [String: Any],
              let teamDict = orgDict["team"] as? [String: Any],
              let members = teamDict["members"] as? [String: Any],
              let nodes = members["nodes"] as? [[String: Any]] else {
            throw GitHubError.invalidResponse
        }
        return nodes.compactMap { $0["login"] as? String }
    }

    // MARK: - PR Search

    public func fetchPRs(org: String, team: String, teammates: [String]) async throws -> [PullRequest] {
        var aliases: [SearchAlias] = []

        for (i, teammate) in teammates.enumerated() {
            aliases.append(SearchAlias(name: "author\(i)", searchQuery: "type:pr state:open author:\(teammate) org:\(org)"))
        }

        aliases.append(SearchAlias(name: "teamReview", searchQuery: "type:pr state:open review-requested:\(org)/\(team)"))

        aliases.append(SearchAlias(
            name: "bodyMention",
            searchQuery: "type:pr state:open \\\"@\(org)/\(team)\\\" in:body org:\(org)",
            isBodyMention: true
        ))

        return try await fetchPRs(aliases: aliases, includeTeamReviewers: true)
    }

    /// Your own open PRs and Review Requests made to you, in any org or personal repo.
    /// Leaves out team reviewers, so a token without the read:org scope works.
    public func fetchPersonalPRs() async throws -> [PullRequest] {
        try await fetchPRs(aliases: [
            SearchAlias(name: "mine", searchQuery: "type:pr state:open author:@me"),
            SearchAlias(name: "reviewRequested", searchQuery: "type:pr state:open review-requested:@me"),
        ], includeTeamReviewers: false)
    }

    private func fetchPRs(
        aliases: [SearchAlias],
        includeTeamReviewers: Bool
    ) async throws -> [PullRequest] {
        // A team's slug needs the read:org scope
        let teamReviewer = includeTeamReviewers ? "... on Team { slug }" : ""
        let fragment = """
        ... on PullRequest {
          id
          number
          title
          url
          createdAt
          isDraft
          reviewDecision
          mergeStateStatus
          author { login }
          repository { name isArchived }
          reviewRequests(first: 20) {
            nodes {
              requestedReviewer {
                ... on User { login }
                \(teamReviewer)
              }
            }
          }
          reviews(last: 50) {
            nodes {
              author { login __typename }
              state
              submittedAt
              comments { totalCount }
            }
          }
          comments(last: 100) { nodes { author { login __typename } } }
          commits(last: 1) {
            nodes {
              commit {
                committedDate
                statusCheckRollup {
                  state
                }
              }
            }
          }
        }
        """

        let responses = try await withThrowingTaskGroup(of: Data.self) { group in
            for alias in aliases {
                let query = "{ \(alias.name): search(query: \"\(alias.searchQuery)\", type: ISSUE, first: 50) { nodes { \(fragment) } } }"
                group.addTask { try await self.send(query: query) }
            }
            return try await group.reduce(into: [Data]()) { $0.append($1) }
        }
        let searchResults = try responses.reduce(into: [String: Any]()) { $0.merge(try Self.parseResponse($1)) { $1 } }
        return parsePRs(searchResults: searchResults, aliases: aliases)
    }

    // MARK: - Recently Merged

    public func fetchMergedPRs(org: String, limit: Int = 10) async throws -> [MergedPullRequest] {
        try parseMergedPRs(data: try await graphQL(query: Self.mergedPRsQuery(org: org)), limit: limit)
    }

    /// An empty org searches all of your merged PRs, for when there is no Team.
    static func mergedPRsQuery(org: String) -> String {
        let orgFilter = org.isEmpty ? "" : " org:\(org)"
        // Search can't sort by merge time, so over-fetch by update time and sort locally
        return """
        { merged: search(query: "type:pr is:merged author:@me\(orgFilter) sort:updated-desc", type: ISSUE, first: 30) {
            nodes { ... on PullRequest { number title url mergedAt repository { name } } } } }
        """
    }

    func parseMergedPRs(data: [String: Any], limit: Int) throws -> [MergedPullRequest] {
        guard let nodes = (data["merged"] as? [String: Any])?["nodes"] as? [[String: Any]] else {
            throw GitHubError.invalidResponse
        }
        let prs = nodes.compactMap { node -> MergedPullRequest? in
            guard let number = node["number"] as? Int,
                  let title = node["title"] as? String,
                  let url = (node["url"] as? String).flatMap(URL.init(string:)),
                  let mergedAt = (node["mergedAt"] as? String).flatMap(parseISO8601),
                  let repoName = (node["repository"] as? [String: Any])?["name"] as? String else {
                return nil
            }
            return MergedPullRequest(number: number, title: title, repoName: repoName, url: url, mergedAt: mergedAt)
        }
        return Array(prs.sorted { $0.mergedAt > $1.mergedAt }.prefix(limit))
    }

    // MARK: - Response Parsing

    private func parsePRs(searchResults dataDict: [String: Any], aliases: [SearchAlias]) -> [PullRequest] {
        var prsById: [String: PullRequest] = [:]

        for alias in aliases {
            guard let searchResult = dataDict[alias.name] as? [String: Any],
                  let nodes = searchResult["nodes"] as? [[String: Any]] else { continue }

            for node in nodes {
                guard let pr = parsePRNode(node, bodyMentionsTeam: alias.isBodyMention) else { continue }
                if prsById[pr.id] == nil {
                    prsById[pr.id] = pr
                } else if alias.isBodyMention {
                    prsById[pr.id]?.bodyMentionsTeam = true
                }
            }
        }

        return Array(prsById.values)
    }

    func parsePRNode(_ node: [String: Any], bodyMentionsTeam: Bool) -> PullRequest? {
        guard let id = node["id"] as? String,
              let number = node["number"] as? Int,
              let title = node["title"] as? String,
              let urlString = node["url"] as? String,
              let url = URL(string: urlString),
              let createdAtString = node["createdAt"] as? String,
              let authorDict = node["author"] as? [String: Any],
              let author = authorDict["login"] as? String,
              let repoDict = node["repository"] as? [String: Any],
              let repoName = repoDict["name"] as? String else {
            return nil
        }

        if repoDict["isArchived"] as? Bool == true { return nil }

        let createdAt = parseISO8601(createdAtString) ?? Date()

        var reviewRequestedLogins: [String] = []
        var reviewRequestedTeams: [String] = []
        if let reviewRequests = node["reviewRequests"] as? [String: Any],
           let rrNodes = reviewRequests["nodes"] as? [[String: Any]] {
            for rrNode in rrNodes {
                if let reviewer = rrNode["requestedReviewer"] as? [String: Any] {
                    if let login = reviewer["login"] as? String {
                        reviewRequestedLogins.append(login)
                    } else if let slug = reviewer["slug"] as? String {
                        reviewRequestedTeams.append(slug)
                    }
                }
            }
        }

        var reviews: [Review] = []
        var commentCountsByAuthor: [String: Int] = [:]
        if let reviewsDict = node["reviews"] as? [String: Any],
           let reviewNodes = reviewsDict["nodes"] as? [[String: Any]] {
            for reviewNode in reviewNodes {
                if let reviewAuthor = humanLogin(reviewNode["author"]),
                   let inlineCount = (reviewNode["comments"] as? [String: Any])?["totalCount"] as? Int {
                    commentCountsByAuthor[reviewAuthor, default: 0] += inlineCount
                }
                if let reviewAuthor = (reviewNode["author"] as? [String: Any])?["login"] as? String,
                   let stateString = reviewNode["state"] as? String,
                   let verdict = ReviewVerdict(rawValue: stateString) {
                    let submittedAt = (reviewNode["submittedAt"] as? String).flatMap(parseISO8601)
                    reviews.append(Review(author: reviewAuthor, verdict: verdict, submittedAt: submittedAt))
                }
            }
        }

        let commentNodes = (node["comments"] as? [String: Any])?["nodes"] as? [[String: Any]] ?? []
        for commentNode in commentNodes {
            if let commentAuthor = humanLogin(commentNode["author"]) {
                commentCountsByAuthor[commentAuthor, default: 0] += 1
            }
        }
        let isDraft = node["isDraft"] as? Bool ?? false
        let reviewDecision = (node["reviewDecision"] as? String).flatMap(ReviewDecision.init(rawValue:))
        let isMergeable = ["CLEAN", "HAS_HOOKS", "UNSTABLE"].contains(node["mergeStateStatus"] as? String ?? "")

        var ciStatus: CIStatus = .unknown
        var lastCommitDate: Date?
        if let commits = node["commits"] as? [String: Any],
           let commitNodes = commits["nodes"] as? [[String: Any]],
           let lastCommit = commitNodes.last,
           let commit = lastCommit["commit"] as? [String: Any] {
            if let rollup = commit["statusCheckRollup"] as? [String: Any],
               let state = rollup["state"] as? String {
                ciStatus = CIStatus(rawValue: state) ?? .unknown
            }
            if let dateString = commit["committedDate"] as? String {
                lastCommitDate = parseISO8601(dateString)
            }
        }

        return PullRequest(
            id: id,
            number: number,
            title: title,
            author: author,
            repoName: repoName,
            url: url,
            createdAt: createdAt,
            reviewRequestedLogins: reviewRequestedLogins,
            reviewRequestedTeams: reviewRequestedTeams,
            bodyMentionsTeam: bodyMentionsTeam,
            latestReviews: reviews,
            commentCountsByAuthor: commentCountsByAuthor,
            isDraft: isDraft,
            ciStatus: ciStatus,
            lastCommitDate: lastCommitDate,
            reviewDecision: reviewDecision,
            isMergeable: isMergeable
        )
    }

    private func humanLogin(_ author: Any?) -> String? {
        guard let author = author as? [String: Any], author["__typename"] as? String != "Bot" else { return nil }
        return author["login"] as? String
    }

    // MARK: - HTTP

    private func graphQL(query: String) async throws -> [String: Any] {
        try Self.parseResponse(try await send(query: query))
    }

    private func send(query: String) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://api.github.com/graphql")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query])
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw GitHubError.httpError(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        return data
    }

    private static func parseResponse(_ data: Data) throws -> [String: Any] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GitHubError.invalidResponse
        }
        if let errors = json["errors"] as? [[String: Any]] {
            throw GitHubError.graphQLErrors(errors.compactMap { $0["message"] as? String })
        }
        guard let dataDict = json["data"] as? [String: Any] else {
            throw GitHubError.invalidResponse
        }
        return dataDict
    }
}
