import Testing
@testable import WhubCLI

// CLI 共通の Issue 番号パースと gh issue view 確認の境界値検証。
@Suite struct GHCommandTests {
    private let repository = "github.com/fixture-owner/fixture-repository"

    @Test func parsesPositiveIssueNumber() throws {
        #expect(try GHCommand.parseIssueNumber("182") == 182)
    }

    @Test(arguments: ["abc", "0", "-1"])
    func rejectsInvalidIssueNumber(_ rawIssueNumber: String) {
        // PR-F-029 基準：不正な Issue 番号はエラーになる。
        let error = #expect(throws: GHCommandError.self) {
            _ = try GHCommand.parseIssueNumber(rawIssueNumber)
        }
        #expect(error == .invalidIssueNumber(rawIssueNumber))
        #expect(error?.errorDescription?.contains(rawIssueNumber) == true)
    }

    @Test func verifiesAndFetchesIssueTitleAndRejectsMissingIssue() throws {
        var verifyArgs: [String] = []
        try GHCommand.verifyIssue(182, repository: repository) { arguments in
            verifyArgs = arguments
            return GHCommandResult(status: 0)
        }
        #expect(verifyArgs.starts(with: ["issue", "view", "182"]))
        #expect(optionValue("--repo", in: verifyArgs) == repository)

        var titleArgs: [String] = []
        let title = try GHCommand.fetchIssueTitle(182, repository: repository) { arguments in
            titleArgs = arguments
            return GHCommandResult(status: 0, standardOutput: #"{"number":182,"title":"CLI：whub pr merge を実装する"}"#)
        }
        #expect(title == "CLI：whub pr merge を実装する")
        #expect(optionValue("--repo", in: titleArgs) == repository)

        // PR-F-014 基準：対象リポジトリで Issue を確認できない場合は issueNotFound になる。
        var missingArgs: [String] = []
        let error = #expect(throws: GHCommandError.self) {
            _ = try GHCommand.fetchIssueTitle(
                182,
                repository: repository,
                runGH: missingIssueGH(issueNumber: "182") { missingArgs = $0 }
            )
        }
        #expect(error == .issueNotFound(182))
        #expect(error?.errorDescription?.contains("Issue was not found: 182") == true)
        #expect(optionValue("--repo", in: missingArgs) == repository)
    }

    @Test(arguments: [
        (Int32(4), "You are not logged into any GitHub hosts."),
        (Int32(1), "error connecting to api.github.com"),
    ])
    func reportsIssueLookupFailureFromGH(_ status: Int32, reason: String) {
        // PR-F-014 基準：認証・通信エラーを Issue 不在として扱わず、gh が返した理由を示す。
        let error = #expect(throws: GHCommandError.self) {
            _ = try GHCommand.fetchIssueTitle(182, repository: repository) { _ in
                GHCommandResult(status: status, standardError: reason)
            }
        }
        #expect(error == .issueLookupFailed(reason))
        #expect(error?.errorDescription == reason)
    }
}
