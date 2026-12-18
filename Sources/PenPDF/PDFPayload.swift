import Foundation

/// The editable state of a document, carried inside the uploaded PDF so that the notes can be
/// edited again after the file was imported anew (new installation, other device).
///
/// It is appended behind the finished PDF as comment lines, followed by a repeated pointer to the
/// cross-reference table. A PDF reader starts at that pointer at the very end, lands in the
/// original table and never looks at the appended lines, so the file stays an ordinary PDF.
struct PDFPayload: Codable, Equatable {
    var version = 1
    /// The untouched PDF the notes were written on.
    var originalFileID: String
    var originalName: String
    /// Contents of the reader's layout and ink files.
    var layout: Data
    var ink: Data?
    /// Claude's marks on the sheets and its feedback texts, when there are any.
    var review: Data?
    var feedback: Data?
    /// The wishes that go to Claude with every review of this document.
    var reviewPresets: [String]?
    var reviewPrompt: String?
    /// The sticker pictures the layout names (file name → PNG); absent in older copies and without stickers.
    var stickers: [String: Data]?
    /// outline.json, the table of contents (OutlineModel.swift); absent in older copies and without one. Older versions
    /// ignore the key.
    var outline: Data?

    private static let beginMarker = "%PenPDF-Data-v1"
    private static let endMarker = "%PenPDF-End"

    enum PayloadError: Error { case notAPDF }

    /// Appends the payload to the PDF at `url`. A payload already there is replaced.
    func append(to url: URL) throws {
        var pdf = try Data(contentsOf: url)
        if let old = Self.locate(in: pdf) { pdf = pdf.prefix(old.pdfLength) }
        guard let xref = Self.startXref(in: pdf) else { throw PayloadError.notAPDF }

        let body = try JSONEncoder().encode(self).base64EncodedString()
        var text = "\n\(Self.beginMarker)\n"
        // Comment lines of moderate length; PDF tools cope badly with very long lines.
        var index = body.startIndex
        while index < body.endIndex {
            let end = body.index(index, offsetBy: 200, limitedBy: body.endIndex) ?? body.endIndex
            text += "%" + body[index..<end] + "\n"
            index = end
        }
        text += "\(Self.endMarker) \(pdf.count) \(body.count)\nstartxref\n\(xref)\n%%EOF\n"
        pdf.append(Data(text.utf8))
        try pdf.write(to: url, options: .atomic)
    }

    /// The payload of the PDF at `url`, if it carries one.
    static func read(from url: URL) -> PDFPayload? {
        guard let pdf = try? Data(contentsOf: url, options: .mappedIfSafe),
              let found = locate(in: pdf) else { return nil }
        let region = pdf[found.pdfLength...]
        guard let text = String(data: region, encoding: .utf8) else { return nil }
        var base64 = ""
        base64.reserveCapacity(found.base64Length)
        var inside = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line == beginMarker { inside = true; continue }
            if line.hasPrefix(endMarker) { break }
            if inside, line.hasPrefix("%") { base64 += line.dropFirst() }
        }
        guard base64.count == found.base64Length, let json = Data(base64Encoded: base64) else { return nil }
        return try? JSONDecoder().decode(PDFPayload.self, from: json)
    }

    /// Where the PDF proper ends and how long the encoded payload is, read from the end marker.
    private static func locate(in pdf: Data) -> (pdfLength: Int, base64Length: Int)? {
        let tail = String(decoding: pdf.suffix(200), as: UTF8.self)
        guard let range = tail.range(of: endMarker, options: .backwards) else { return nil }
        let numbers = tail[range.upperBound...].split(whereSeparator: { $0 == " " || $0 == "\n" }).prefix(2).compactMap { Int($0) }
        // From the file itself (a PDF from anywhere): the payload must fit behind the PDF proper.
        guard numbers.count == 2, numbers[0] > 0, numbers[0] < pdf.count, numbers[1] >= 0, numbers[1] <= pdf.count - numbers[0] else { return nil }
        return (numbers[0], numbers[1])
    }

    /// The number after the last `startxref`.
    private static func startXref(in pdf: Data) -> Int? {
        let tail = String(decoding: pdf.suffix(2048), as: UTF8.self)
        guard let range = tail.range(of: "startxref", options: .backwards) else { return nil }
        let digits = tail[range.upperBound...].drop(while: { $0.isWhitespace }).prefix(while: { $0.isNumber })
        return Int(digits)
    }
}
