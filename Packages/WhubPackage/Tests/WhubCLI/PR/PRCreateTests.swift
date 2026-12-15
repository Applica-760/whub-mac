import Foundation
import Testing
@testable import WhubCLI

// エラー時は理由を標準エラーに出して `exit 1`（CLI入口の結合テストは WhubCLIIntegrationTests）。
// PR-F-008：同じブランチのオープン中の PR があり、形式が期待どおりなら更新し、異なれば push 前にエラー停止する（updatesMatchingOpenPRWithoutCreatingNewOne・rejectsMismatchedOpenPRBeforePush）。
@Suite @MainActor struct PRCreateTests {
    private let projectName = "fixture-project"
    private let repository = "fixture-owner/fixture-repository"
    private let issueNumber = "173"
    private let issueTitle = "CLI：whub pr create を実装する"

    @Test func pushesBranchAndCreatesPRWithIssueTitleAndClosesBody() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        try fixture.addCommit("change.txt", content: "updated", message: "feat:change", in: worktree.url)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)
        let expectedURL = "https://github.com/\(repository)/pull/200"

        var ghCalls: [[String]] = []
        var remoteHeadAtCreate: String?
        let result = try PRCreate.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: stubPRCreateGH(prURL: expectedURL) { arguments in
                ghCalls.append(arguments)
                if arguments.starts(with: ["pr", "create"]) {
                    remoteHeadAtCreate = try? fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL)
                }
            }
        )

        // PR-F-006 基準：対象の worktree から origin へ issue/ISSUE の最新コミットが push される。
        #expect(try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL) == worktreeHead)

        // PR-F-007 基準：push 成功後に、対象リポジトリで issue/ISSUE から main への PR を作成する。
        let createCall = try #require(ghCalls.first { $0.starts(with: ["pr", "create"]) })
        #expect(remoteHeadAtCreate == worktreeHead)
        #expect(optionValue("--repo", in: createCall) == "github.com/\(repository)")
        #expect(optionValue("--base", in: createCall) == "main")
        #expect(optionValue("--head", in: createCall) == worktree.branch)

        // PR-F-026 基準：PR のタイトルは Issue のタイトル、本文は `Closes #ISSUE` を指定する。
        #expect(optionValue("--title", in: createCall) == issueTitle)
        #expect(optionValue("--body", in: createCall) == "Closes #\(issueNumber)")

        // PR-F-001 基準：作成した PR の URL を返し、コンフリクト警告はない。
        #expect(result == PRCreateResult(url: expectedURL, warning: nil))
    }

    @Test func updatesMatchingOpenPRWithoutCreatingNewOne() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        try fixture.addCommit("update.txt", content: "updated", message: "feat:update", in: worktree.url)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)
        let expectedURL = "https://github.com/\(repository)/pull/205"

        var ghCalls: [[String]] = []
        var remoteHeadAtView: String?
        let existingListJSON = #"[{"number":205,"url":"\#(expectedURL)","title":"\#(issueTitle)","body":"Closes #\#(issueNumber)\n","baseRefName":"main","headRefName":"\#(worktree.branch)"}]"#
        let result = try PRCreate.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: stubPRCreateGH(prURL: expectedURL, prListOutput: existingListJSON) { arguments in
                ghCalls.append(arguments)
                if arguments.starts(with: ["pr", "view"]) {
                    remoteHeadAtView = try? fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL)
                }
            }
        )

        // PR-F-008 基準：対象リポジトリ・ブランチのオープン PR を --base で絞らず取得し、形式判定に必要な項目を要求する。
        let listCall = try #require(ghCalls.first { $0.starts(with: ["pr", "list"]) })
        #expect(optionValue("--repo", in: listCall) == "github.com/\(repository)")
        #expect(optionValue("--state", in: listCall) == "open")
        #expect(optionValue("--head", in: listCall) == worktree.branch)
        #expect(optionValue("--base", in: listCall) == nil)
        let listFields = Set((optionValue("--json", in: listCall) ?? "").split(separator: ",").map(String.init))
        #expect(["url", "title", "body", "baseRefName"].allSatisfy(listFields.contains))

        // PR-F-008 基準：期待形式と一致すれば最新コミットを push して更新し、新規 PR は作成しない。
        #expect(try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL) == worktreeHead)
        #expect(!ghCalls.contains { $0.starts(with: ["pr", "create"]) })

        // PR-F-008 基準：push 後に既存 PR の状態（mergeable を含む）を gh pr view で確認し、既存 URL を返す。
        let viewCall = try #require(ghCalls.first { $0.starts(with: ["pr", "view"]) })
        #expect(remoteHeadAtView == worktreeHead)
        #expect(viewCall.contains(expectedURL))
        #expect(optionValue("--repo", in: viewCall) == "github.com/\(repository)")
        #expect((optionValue("--json", in: viewCall) ?? "").split(separator: ",").contains("mergeable"))
        #expect(result == PRCreateResult(url: expectedURL, warning: nil))
    }

    @Test(arguments: [
        (title: "別のタイトル", body: "Closes #173", base: "main"),
        (title: "CLI：whub pr create を実装する", body: "Refs #173", base: "main"),
        (title: "CLI：whub pr create を実装する", body: #"Closes #173\n補足説明"#, base: "main"),
        (title: "CLI：whub pr create を実装する", body: "Closes #173", base: "develop"),
    ])
    func rejectsMismatchedOpenPRBeforePush(_ mismatch: (title: String, body: String, base: String)) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        let remoteHeadBefore = try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL)
        try fixture.addCommit("update.txt", content: "updated", message: "feat:update", in: worktree.url)
        let existingURL = "https://github.com/\(repository)/pull/206"
        let existingListJSON = #"[{"number":206,"url":"\#(existingURL)","title":"\#(mismatch.title)","body":"\#(mismatch.body)","baseRefName":"\#(mismatch.base)","headRefName":"\#(worktree.branch)"}]"#

        var ghCalls: [[String]] = []
        // PR-F-008 基準：base・タイトル・本文が期待形式と異なるオープン PR があれば、既存 URL を示してエラー停止する。
        let error = #expect(throws: PRCreateError.self) {
            _ = try PRCreate.run(
                projectName: projectName,
                issueNumber: issueNumber,
                makeContainer: { fixture.container },
                runGH: stubPRCreateGH(prURL: existingURL, prListOutput: existingListJSON) { arguments in
                    ghCalls.append(arguments)
                }
            )
        }
        #expect(error == .unexpectedOpenPullRequest(url: existingURL))
        #expect(error?.errorDescription?.contains(existingURL) == true)

        // PR-F-008 基準：エラー時は origin へ push せず、PR 作成も状態確認も行わない。
        #expect(try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL) == remoteHeadBefore)
        #expect(!ghCalls.contains { $0.starts(with: ["pr", "create"]) })
        #expect(!ghCalls.contains { $0.starts(with: ["pr", "view"]) })
    }

    // PR-F-009：公開済みの `main` が Issue ブランチより先に進んでいても、PR を作成できる。
    @Test func createsPRWhenOriginMainIsAheadOfIssueBranch() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        try fixture.addCommit("main-advance.txt", content: "ahead", message: "chore:advance main", in: fixture.seedURL)
        try GitCommand.run(["push", "-q", "origin", "main"], at: fixture.seedURL.path)
        let localMainBefore = try fixture.revParse("main", at: fixture.projectURL)

        try fixture.addCommit("feature.txt", content: "feature", message: "feat:feature", in: worktree.url)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)
        let expectedURL = "https://github.com/\(repository)/pull/201"

        let result = try PRCreate.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: stubPRCreateGH(prURL: expectedURL)
        )

        // PR-F-009 基準：親リポジトリのローカル main を変更せず、Issue ブランチの push と PR 作成が完了する。
        #expect(try fixture.revParse("main", at: fixture.projectURL) == localMainBefore)
        #expect(try fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL) == worktreeHead)
        #expect(result == PRCreateResult(url: expectedURL, warning: nil))
    }

    // PR-F-010：マージコンフリクトの警告（`warning:`）を標準エラーに、PR の URL を標準出力に出して `exit 0`。
    // - 前提：PR 作成・更新直後に取得した GitHub の `mergeable` が `CONFLICTING` である。
    // 未検証：標準エラー・標準出力への振り分けと `exit 0`（WhubCLIIntegrationTests で検証）。
    @Test(arguments: [false, true])
    func returnsConflictWarningAndURLWhenPRIsConflicting(_ updatingExistingPR: Bool) throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        try fixture.addCommit("conflict.txt", content: "conflict", message: "feat:conflict", in: worktree.url)
        let worktreeHead = try fixture.revParse("HEAD", at: worktree.url)
        let expectedURL = "https://github.com/\(repository)/pull/207"
        let prListOutput = updatingExistingPR
            ? #"[{"number":207,"url":"\#(expectedURL)","title":"\#(issueTitle)","body":"Closes #\#(issueNumber)\n","baseRefName":"main","headRefName":"\#(worktree.branch)"}]"#
            : "[]"

        var ghCalls: [[String]] = []
        var remoteHeadAtView: String?
        let result = try PRCreate.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: stubPRCreateGH(
                prURL: expectedURL,
                prListOutput: prListOutput,
                viewOutput: #"{"url":"\#(expectedURL)","mergeable":"CONFLICTING","statusCheckRollup":[]}"#,
                onCall: { arguments in
                    ghCalls.append(arguments)
                    if arguments.starts(with: ["pr", "view"]) {
                        remoteHeadAtView = try? fixture.revParse("refs/heads/\(worktree.branch)", at: fixture.originURL)
                    }
                }
            )
        )

        // PR-F-010 基準：新規作成・既存 PR 更新のどちらも、push 後に gh pr view で対象 PR の mergeable を取得する。
        #expect(ghCalls.contains { $0.starts(with: ["pr", "create"]) } == !updatingExistingPR)
        let viewCall = try #require(ghCalls.first { $0.starts(with: ["pr", "view"]) })
        #expect(remoteHeadAtView == worktreeHead)
        #expect(viewCall.contains(expectedURL))
        #expect(optionValue("--repo", in: viewCall) == "github.com/\(repository)")
        #expect((optionValue("--json", in: viewCall) ?? "").split(separator: ",").contains("mergeable"))

        // PR-F-010 基準：mergeable が CONFLICTING のときエラーにせず、PR の URL と `warning:` 始まりのコンフリクト警告を返す。
        #expect(result.url == expectedURL)
        let warning = try #require(result.warning)
        #expect(warning.hasPrefix("warning:"))
        #expect(warning.localizedCaseInsensitiveContains("conflict"))
    }

    // PR-F-011：CI が実行中でも、PR の URL を返して終了する。
    @Test func returnsPRURLWithoutWaitingWhileCIIsInProgress() throws {
        let fixture = try ProjectRepositoryFixture.make(projectName: projectName, repository: repository)
        defer { fixture.cleanup() }

        let worktree = try fixture.addWorktree(issueNumber: 173, pushInitialBranch: true)
        try fixture.addCommit("ci.txt", content: "ci", message: "feat:ci", in: worktree.url)
        let expectedURL = "https://github.com/\(repository)/pull/202"
        var prViewCount = 0

        let result = try PRCreate.run(
            projectName: projectName,
            issueNumber: issueNumber,
            makeContainer: { fixture.container },
            runGH: stubPRCreateGH(
                prURL: expectedURL,
                viewOutput: #"{"url":"\#(expectedURL)","mergeable":"UNKNOWN","statusCheckRollup":[{"name":"CI","status":"IN_PROGRESS","conclusion":""}]}"#,
                onCall: { if $0.starts(with: ["pr", "view"]) { prViewCount += 1 } }
            )
        )

        // PR-F-011 基準：CI が進行中でも待機や再問い合わせをせず、PR の URL を返して終了する。
        #expect(prViewCount == 1)
        #expect(result == PRCreateResult(url: expectedURL, warning: nil))
    }

    private func stubPRCreateGH(
        prURL: String,
        prListOutput: String = "[]",
        viewOutput: String? = nil,
        onCall: (([String]) -> Void)? = nil
    ) -> GHCommand.Runner {
        let issueTitle = issueTitle
        let prViewJSON = viewOutput ?? #"{"url":"\#(prURL)","mergeable":"MERGEABLE","statusCheckRollup":[]}"#
        return { arguments in
            onCall?(arguments)
            if arguments.starts(with: ["issue", "view"]) {
                return GHCommandResult(status: 0, standardOutput: #"{"number":173,"title":"\#(issueTitle)"}"#)
            }
            if arguments.starts(with: ["pr", "list"]) {
                return GHCommandResult(status: 0, standardOutput: prListOutput)
            }
            if arguments.starts(with: ["pr", "create"]) {
                return GHCommandResult(status: 0, standardOutput: "\(prURL)\n")
            }
            if arguments.starts(with: ["pr", "view"]) {
                return GHCommandResult(status: 0, standardOutput: prViewJSON)
            }
            return GHCommandResult(status: 1, standardError: "Unexpected gh call: \(arguments)")
        }
    }

    private func optionValue(_ flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
            return nil
        }
        return arguments[index + 1]
    }
}
