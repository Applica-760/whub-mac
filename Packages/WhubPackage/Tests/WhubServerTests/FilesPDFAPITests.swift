import Foundation
import HummingbirdTesting
import Testing
import struct WhubClient.WhubClient
@testable import WhubServer

@Suite struct FilesPDFAPITests {
    @Test func readsPDFLargerThanEightMiBWithoutLoss() async throws {
        let fixture = try await FilesFixture()
        let name = "large + 日本語.pdf"
        // このテストでは転送を検証するため、サービス側でPDFを解釈しない固定データを使う。
        let bytes = Data("%PDF-1.4\n".utf8) + Data(repeating: 0xAB, count: 9 * 1_048_576)
        try bytes.write(to: fixture.first.appendingPathComponent(name))

        try await fixture.app.test(.live) { transport in
            let port = try #require(transport.port)
            let baseURL = try #require(URL(string: "http://localhost:\(port)"))
            let client = try WhubClient(baseURL: baseURL)
            let destination = fixture.directory.appendingPathComponent("preview.pdf")
            try await client.files.readPDF(root: fixture.first.path, path: name, to: destination)
            // PDF-F-002 基準：8 MiBを超えるファイルでも元のバイト列を最後まで受信できる。
            #expect(try Data(contentsOf: destination) == bytes)
        }
    }
}
