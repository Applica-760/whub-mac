import Foundation
import SwiftData
import Testing
import WhubCore
@testable import whub

// DL-F-009：選択したディレクトリをその配下の階層ごと保存する。
// DL-F-011：選択項目やディレクトリ配下にシンボリックリンクが混在しても、リンクを辿らず他の項目を保存する。
// DL-F-013：保存したファイルのバイト列がリモートの元ファイルと一致する。
// DL-F-014：取得や保存に失敗しても、既存ファイルの内容を保ち、不完全なファイルを残さない。
// 未作成：DL-F-009、DL-F-011、DL-F-013〜DL-F-014
@Suite @MainActor
struct FileOperationTests {
    // DL-F-006：1回のDownloadで選んだ項目を、ローカルの<BasePath>/downloads/<Project名>/<日付時刻>/にまとめて保存する。
    // - 日時フォルダは実行ごとに1つ作り、名前は yyyy-MM-dd_HH-mm-ss 形式とする。
    // DL-F-007：worktreeから取得した場合も、元のProject名のディレクトリに保存する。
    // DL-F-008：Projectに属さないリモートのBasePath直下の項目は、ローカルの<BasePath>/downloads/BasePath/<日付時刻>/に保存する。
    @Test func resolvesDownloadDirectoryForProjectWorktreeAndBasePath() throws {
        let container = try ModelContainer(
            for: Host.self, LocalHost.self, RemoteHost.self, Project.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let host = try HostStore(context: container.mainContext).addRemote(
            name: "remote", basePath: "/remote/base", hostname: "example", user: "dev", identityFile: ""
        )
        let project = try ProjectStore(context: container.mainContext).add(name: "whub-mac", gitURL: nil, host: host)
        let date = try #require(Calendar(identifier: .gregorian).date(
            from: DateComponents(timeZone: .current, year: 2026, month: 12, day: 16, hour: 14, minute: 30, second: 5)
        ))
        let localBase = "/local/base"
        let hostID = host.persistentModelID

        // DL-F-006 基準：Project は <BasePath>/downloads/<Project名>/yyyy-MM-dd_HH-mm-ss になる。
        let projectDir = DownloadOperation.downloadDirectory(
            localBasePath: localBase,
            remoteRoot: .remote(hostID: hostID, path: project.path),
            projects: [project],
            date: date
        )
        #expect(projectDir == URL(fileURLWithPath: "/local/base/downloads/whub-mac/2026-12-16_14-30-05"))

        // DL-F-007 基準：worktree も元の Project 名のディレクトリに保存する。
        let worktreeDir = DownloadOperation.downloadDirectory(
            localBasePath: localBase,
            remoteRoot: .remote(hostID: hostID, path: project.worktreePath(issueNumber: 176)),
            projects: [project],
            date: date
        )
        #expect(worktreeDir == URL(fileURLWithPath: "/local/base/downloads/whub-mac/2026-12-16_14-30-05"))

        // DL-F-008 基準：Project に属さない BasePath 直下は BasePath ディレクトリに保存する。
        let baseDir = DownloadOperation.downloadDirectory(
            localBasePath: localBase,
            remoteRoot: .remote(hostID: hostID, path: host.basePath),
            projects: [project],
            date: date
        )
        #expect(baseDir == URL(fileURLWithPath: "/local/base/downloads/BasePath/2026-12-16_14-30-05"))
    }

    // DL-F-010：親ディレクトリと配下の項目を同時に選んでも、子は親の配下に一度だけ保存する。
    @Test func excludesDescendantsWhenAncestorIsAlsoSelected() throws {
        let container = try ModelContainer(
            for: Host.self, LocalHost.self, RemoteHost.self, Project.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let host = try HostStore(context: container.mainContext).addRemote(
            name: "remote", basePath: "/remote/base", hostname: "example", user: "dev", identityFile: ""
        )
        let root = FileLocation.remote(hostID: host.persistentModelID, path: "/remote/base/projects/app")
        let parent = root.appending("dir")
        let child = parent.appending("a.txt")
        let grandchild = parent.appending("sub").appending("b.txt")
        let similarPrefix = root.appending("dir2").appending("c.txt")
        let other = root.appending("other.txt")

        let normalized = DownloadOperation.normalizedTargets([
            child, parent, grandchild, parent, similarPrefix, other,
        ])
        // DL-F-010 基準：親配下の子孫と重複を除き、同名接頭辞の別ディレクトリや独立項目は残す。
        #expect(normalized == [parent, similarPrefix, other])
    }

    // DL-F-012：同名のファイルを上書きせず、file.txt、file (1).txt があれば file (2).txt として保存する。
    @Test func appendsSequentialNumberWhenDestinationNameCollides() throws {
        let directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("DerivedData/FileOperationTests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // DL-F-012 基準：衝突がなければそのままの名前を使う。
        #expect(DownloadOperation.uniqueDestinationURL(in: directory, name: "file.txt")
            == directory.appendingPathComponent("file.txt"))

        try Data("0".utf8).write(to: directory.appendingPathComponent("file.txt"))
        try Data("1".utf8).write(to: directory.appendingPathComponent("file (1).txt"))
        try Data("r".utf8).write(to: directory.appendingPathComponent("README"))

        // DL-F-012 基準：file.txt と file (1).txt があれば file (2).txt、拡張子なしは README (1) になる。
        #expect(DownloadOperation.uniqueDestinationURL(in: directory, name: "file.txt")
            == directory.appendingPathComponent("file (2).txt"))
        #expect(DownloadOperation.uniqueDestinationURL(in: directory, name: "README")
            == directory.appendingPathComponent("README (1)"))
    }
}
