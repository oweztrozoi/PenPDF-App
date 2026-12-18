import CoreGraphics
import Foundation
import PDFKit

//  The table of contents and a PDF's outline (bookmarks): reading the outline of a PDF (PDFKit's outlineRoot, every
//  level, the target page from the destination or a go-to action) and the dictionary CGPDFContextSetOutline writes into
//  an exported PDF (PDFExport.swift). The data itself: OutlineModel.swift.

enum OutlinePDF {
    /// Deepest nesting read, and most entries: a broken outline (a loop) cannot hang the reading.
    static let maxDepth = 24
    static let maxNodes = 5000

    /// The outline of `document` (empty when it has none).
    static func nodes(of document: PDFDocument) -> [OutlineModel.PDFNode] {
        guard let root = document.outlineRoot else { return [] }
        var count = 0
        func children(of item: PDFOutline, depth: Int) -> [OutlineModel.PDFNode] {
            guard depth < maxDepth else { return [] }
            var result: [OutlineModel.PDFNode] = []
            for index in 0..<item.numberOfChildren {
                guard count < maxNodes, let child = item.child(at: index) else { break }
                count += 1
                var page: Int?
                if let target = (child.destination ?? (child.action as? PDFActionGoTo)?.destination)?.page {
                    let found = document.index(for: target)
                    if found != NSNotFound, found >= 0, found < document.pageCount { page = found }
                }
                result.append(OutlineModel.PDFNode(title: child.label ?? "", page: page, children: children(of: child, depth: depth + 1)))
            }
            return result
        }
        return children(of: root, depth: 0)
    }

    /// The outline of the PDF at `url` (empty when it has none or cannot be read). Any thread.
    static func nodes(at url: URL) -> [OutlineModel.PDFNode] {
        guard let document = PDFDocument(url: url) else { return [] }
        if document.isLocked, !document.unlock(withPassword: "") { return [] }
        return nodes(of: document)
    }

    /// The dictionary for CGPDFContextSetOutline; nil when there is nothing to write.
    static func dictionary(_ nodes: [OutlineModel.ExportNode]) -> CFDictionary? {
        guard !nodes.isEmpty else { return nil }
        func convert(_ node: OutlineModel.ExportNode) -> [String: Any] {
            var entry: [String: Any] = [kCGPDFOutlineTitle as String: node.title as NSString,
                                        kCGPDFOutlineDestination as String: NSNumber(value: max(node.page, 1))]
            if !node.children.isEmpty { entry[kCGPDFOutlineChildren as String] = node.children.map(convert) as NSArray }
            return entry
        }
        let root: [String: Any] = [kCGPDFOutlineChildren as String: nodes.map(convert) as NSArray]
        return root as CFDictionary
    }
}
