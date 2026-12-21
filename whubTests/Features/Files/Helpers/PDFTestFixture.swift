import CoreGraphics
import Foundation

nonisolated struct PDFTestFixture {
    static var corrupt: Data { Data("%PDF-1.4\ntruncated".utf8) }

    static func passwordLocked(at url: URL) throws {
        var page = CGRect(x: 0, y: 0, width: 200, height: 200)
        let options = [
            kCGPDFContextOwnerPassword as String: "fixture-owner",
            kCGPDFContextUserPassword as String: "fixture-reader"
        ]
        guard let context = CGContext(url as CFURL, mediaBox: &page, options as CFDictionary) else {
            throw CocoaError(.fileWriteUnknown)
        }
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
    }

    static var utf8CompatibleSinglePage: Data {
        let pdf = """
            %PDF-1.4
            1 0 obj
            << /Type /Catalog /Pages 2 0 R >>
            endobj
            2 0 obj
            << /Type /Pages /Kids [3 0 R] /Count 1 >>
            endobj
            3 0 obj
            << /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] >>
            endobj
            xref
            0 4
            0000000000 65535 f\u{20}
            0000000009 00000 n\u{20}
            0000000058 00000 n\u{20}
            0000000115 00000 n\u{20}
            trailer
            << /Size 4 /Root 1 0 R >>
            startxref
            186
            %%EOF
            """
        return Data((pdf + "\n").utf8)
    }
}
