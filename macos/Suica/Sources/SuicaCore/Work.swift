import Foundation

/// A checkout with work that is only on this Mac.
public struct UnfinishedCheckout: Codable, Equatable, Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    /// Nil while no branch is checked out.
    public let branch: String?
    /// Files with changes that are not committed.
    public let changed: Int
    /// Commits that are on no remote branch; nil for a repository without a remote.
    public let unpushed: Int?
    /// `tracked`, `none`, or `gone`: pushed before, and the remote branch is deleted.
    public let upstream: String
    /// Epoch milliseconds; nil before the first commit.
    public let lastCommitAt: Int?

    public init(path: String, branch: String?, changed: Int, unpushed: Int?, upstream: String, lastCommitAt: Int?) {
        self.path = path
        self.branch = branch
        self.changed = changed
        self.unpushed = unpushed
        self.upstream = upstream
        self.lastCommitAt = lastCommitAt
    }

    public var name: String { URL(fileURLWithPath: path).lastPathComponent }
    /// Its commits were pushed once, and the branch was deleted since: most likely by a merge.
    public var probablyMerged: Bool { upstream == "gone" && changed == 0 }
    public var lastCommitDate: Date? { lastCommitAt.map { Date(timeIntervalSince1970: Double($0) / 1000) } }

    /// "3 files not committed · 2 commits not pushed"
    public var summary: String {
        let commits = unpushed ?? 0
        return [
            changed > 0 ? "\(changed) file\(changed == 1 ? "" : "s") not committed" : nil,
            commits > 0 ? "\(commits) commit\(commits == 1 ? "" : "s") not pushed" : nil,
            probablyMerged ? "remote branch deleted, probably merged" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }
}

/// `suica work list <repo>... --json`; see contracts/work.v1.json.
public struct WorkDocument: Codable, Equatable, Sendable {
    public let version: Int
    public let checkouts: [UnfinishedCheckout]
    public let scanned: Int
    /// The folders Git could not read.
    public let failed: [String]
}

/// `suica work standup <repo>... --json`; see contracts/standup.v1.json.
public struct StandupDocument: Codable, Equatable, Sendable {
    public let version: Int
    /// Epoch milliseconds: the start of the last working day.
    public let since: Int
    public let text: String
}
