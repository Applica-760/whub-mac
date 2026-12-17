import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
import struct WhubClient.WhubClient
import enum WhubClient.WhubClientError
@testable import WhubServer

@Suite struct FilesDownloadAPITests {
    // DL-F-015：空ファイル、テキスト、バイナリのいずれも、元のバイト列のまま受信できる。
    @Test func downloadsEmptyTextAndBinaryFilesWithExactBytes() async throws {
        let fixture = try await FilesFixture()
        let cases: [(name: String, bytes: Data)] = [
            ("empty.bin", Data()),
            ("text.txt", Data("こんにちは\nline 2\r\n".utf8)),
            ("binary.bin", Data([0x00, 0x01, 0x7F, 0x80, 0xFE, 0xFF])),
        ]
        for item in cases {
            try item.bytes.write(to: fixture.first.appendingPathComponent(item.name))
        }
        try await fixture.app.test(.live) { transport in
            let client = try Self.makeClient(port: transport.port)
            for item in cases {
                let destination = fixture.directory.appendingPathComponent("out-\(item.name)")
                try await client.files.download(root: fixture.first.path, path: item.name, to: destination)
                // DL-F-015 基準：空・テキスト・バイナリが元のバイト列のまま保存される。
                #expect(try Data(contentsOf: destination) == item.bytes)
            }
        }
    }

    // DL-F-016：異なるルートやディレクトリに同名ファイルがあっても、指定したファイルの内容を受信する。
    // - 検証するパスには日本語、空白、+ を含める。
    @Test func downloadsTargetedFileAcrossRootsDirectoriesAndSpecialCharacters() async throws {
        let fixture = try await FilesFixture()
        let subdir = "dir + 日本語"
        let fileName = "file + 日本語 テスト.txt"
        let targets: [(root: URL, path: String, expected: Data)] = [
            (fixture.first, fileName, Data("first-root".utf8)),
            (fixture.first, "\(subdir)/\(fileName)", Data("first-subdir".utf8)),
            (fixture.second, fileName, Data("second-root".utf8)),
            (fixture.second, "\(subdir)/\(fileName)", Data("second-subdir".utf8)),
        ]
        for root in [fixture.first, fixture.second] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(subdir), withIntermediateDirectories: true)
        }
        for target in targets {
            try target.expected.write(to: target.root.appendingPathComponent(target.path))
        }
        try await fixture.app.test(.live) { transport in
            let client = try Self.makeClient(port: transport.port)
            for (index, target) in targets.enumerated() {
                let destination = fixture.directory.appendingPathComponent("targeted-\(index).txt")
                try await client.files.download(root: target.root.path, path: target.path, to: destination)
                // DL-F-016 基準：異なるルート・ディレクトリ・特殊文字パスでも指定ファイルの内容を受信する。
                #expect(try Data(contentsOf: destination) == target.expected)
            }
        }
    }

    // DL-D-001：ルート外を指す相対パスを指定しても、ルート外のファイルの内容を返さない。
    @Test func rejectsRelativePathsOutsideRoot() async throws {
        let fixture = try await FilesFixture()
        let secret = "outside-secret-payload"
        try Data(secret.utf8).write(to: fixture.directory.appendingPathComponent("secret.txt"))
        try await fixture.app.test(.router) { client in
            let response = try await client.execute(uri: fixture.uri("download", root: fixture.first, path: "../secret.txt"), method: .get)
            // DL-D-001 基準：Server がルート外パスを400で拒否し、内容を含めない。
            #expect(response.status == .badRequest)
            #expect(!String(buffer: response.body).contains(secret))
        }
        try await fixture.app.test(.live) { transport in
            let client = try Self.makeClient(port: transport.port)
            let destination = fixture.directory.appendingPathComponent("rejected.txt")
            // DL-D-001 基準：Client でも拒否され、保存先ファイルを作成しない。
            await #expect(throws: WhubClientError.invalidPath) {
                try await client.files.download(root: fixture.first.path, path: "../secret.txt", to: destination)
            }
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    // DL-D-002：パスにシンボリックリンクが含まれる場合はリンク先の内容を返さない。
    @Test func rejectsPathsContainingSymlinks() async throws {
        let fixture = try await FilesFixture()
        let realDir = fixture.first.appendingPathComponent("real-dir")
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: fixture.first.appendingPathComponent("target.txt"))
        try Data("secret".utf8).write(to: realDir.appendingPathComponent("inside.txt"))
        try FileManager.default.createSymbolicLink(atPath: fixture.first.appendingPathComponent("link-file").path, withDestinationPath: "target.txt")
        try FileManager.default.createSymbolicLink(atPath: fixture.first.appendingPathComponent("link-dir").path, withDestinationPath: "real-dir")
        try await fixture.app.test(.live) { transport in
            let client = try Self.makeClient(port: transport.port)
            let expected = WhubClientError.api(status: 403, code: "symlink_forbidden", message: "シンボリックリンクは辿れません。")
            for path in ["link-file", "link-dir/inside.txt"] {
                let destination = fixture.directory.appendingPathComponent("symlink-\(path.replacingOccurrences(of: "/", with: "-"))")
                // DL-D-002 基準：ファイル／途中ディレクトリのリンクを403で拒否し、保存先を作成しない。
                await #expect(throws: expected) {
                    try await client.files.download(root: fixture.first.path, path: path, to: destination)
                }
                #expect(!FileManager.default.fileExists(atPath: destination.path))
            }
        }
    }

    // DL-N-001：ダウンロードには固定のサイズ上限を設けず、画像取得の上限である8 MiBを超えても全バイトを受信できる。
    @Test func downloadsFileLargerThanEightMiBWithoutLoss() async throws {
        let fixture = try await FilesFixture()
        let size = 9 * 1_048_576 + 123
        let pattern = Data(0..<251)
        let expected: Data = {
            var data = Data()
            data.reserveCapacity(size)
            while data.count < size {
                data.append(pattern.prefix(size - data.count))
            }
            return data
        }()
        try expected.write(to: fixture.first.appendingPathComponent("large.bin"))
        try await fixture.app.test(.live) { transport in
            let client = try Self.makeClient(port: transport.port)
            let destination = fixture.directory.appendingPathComponent("large-out.bin")
            try await client.files.download(root: fixture.first.path, path: "large.bin", to: destination)
            // DL-N-001 基準：8 MiB を超えるファイルでも全バイト一致で受信できる。
            #expect(try Data(contentsOf: destination) == expected)
        }
    }

    // DL-F-017：通信が途中で切れたとき、受信した一部のデータを取得成功として扱わない。
    @Test func failsAndLeavesNoFileWhenTransferDisconnectsMidStream() async throws {
        let fixture = try await FilesFixture()
        let router = Router()
        router.get("files/download") { _, _ -> Response in
            let body = ResponseBody(contentLength: 1_048_576) { writer in
                try await writer.write(ByteBuffer(bytes: Data(repeating: 0xAB, count: 65_536)))
                throw URLError(.networkConnectionLost)
            }
            return Response(status: .ok, headers: [.contentType: "application/octet-stream"], body: body)
        }
        try await Application(router: router).test(.live) { transport in
            let client = try Self.makeClient(port: transport.port)
            let destination = fixture.directory.appendingPathComponent("partial.bin")
            // DL-F-017 基準：途中切断時はエラーとなり、部分受信データを保存先に残さない。
            await #expect(throws: (any Error).self) {
                try await client.files.download(root: fixture.first.path, path: "partial.bin", to: destination)
            }
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    private static func makeClient(port: Int?) throws -> WhubClient {
        let port = try #require(port)
        return try WhubClient(baseURL: #require(URL(string: "http://localhost:\(port)")))
    }
}
