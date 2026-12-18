//
//  ReaderTools.swift
//  PenPDF
//
//  The pen bar's selected tool as a small, versioned JSON value, so the app can keep it (in a settings
//  file on Drive) and set it again. Only the selected tool: PencilKit offers the whole bar (all pens
//  with their colours) only from iOS 18 (PKToolPicker.toolItems) and read-only, so it cannot be set back
//  on iOS 17. The ruler is not part of it.
//
//  Format, version 1 (keys sorted, absent keys omitted):
//    {"v":1,"kind":"ink","ink":"pen","rgba":[0,0,0,1],"width":2.5}
//    {"v":1,"kind":"eraser","eraser":"vector","width":25}       eraser: vector | bitmap | fixedWidthBitmap
//    {"v":1,"kind":"lasso"}
//  `ink` is one of pen, pencil, marker, monoline, fountainPen, watercolor, crayon, reed (iOS 26); reading
//  also accepts PencilKit's identifiers ("com.apple.ink.pen" …), which earlier versions wrote. `rgba` is the
//  colour as shown on a light page, extended sRGB; widths in points as PencilKit reports them.
//

import Foundation
import PencilKit
import UIKit

struct ReaderToolState: Codable, Equatable {
    var v = 1
    var kind: String
    var ink: String?
    var rgba: [Double]?
    var width: Double?
    var eraser: String?

    init?(_ tool: PKTool) {
        if let inking = tool as? PKInkingTool {
            kind = "ink"
            ink = Self.name(of: inking.inkType)
            let color = inking.color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1
            if !color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
                var white: CGFloat = 0
                if color.getWhite(&white, alpha: &alpha) { red = white; green = white; blue = white }
            }
            rgba = [red, green, blue, alpha].map { (Double($0) * 10_000).rounded() / 10_000 }
            width = (Double(inking.width) * 100).rounded() / 100
        } else if let eraser = tool as? PKEraserTool {
            kind = "eraser"
            switch eraser.eraserType {
            case .vector: self.eraser = "vector"
            case .bitmap: self.eraser = "bitmap"
            case .fixedWidthBitmap: self.eraser = "fixedWidthBitmap"
            @unknown default: self.eraser = "vector"
            }
            width = (Double(eraser.width) * 100).rounded() / 100
        } else if tool is PKLassoTool {
            kind = "lasso"
        } else {
            return nil
        }
    }

    var data: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    init?(data: Data) {
        guard let decoded = try? JSONDecoder().decode(ReaderToolState.self, from: data), decoded.v == 1 else { return nil }
        self = decoded
    }

    /// The tool this describes; nil if it does not describe a valid one (or one this system lacks).
    var tool: PKTool? {
        switch kind {
        case "ink":
            guard let raw = ink, let type = Self.inkType(raw),
                  let rgba, rgba.count == 4, rgba.allSatisfy(\.isFinite) else { return nil }
            let color = UIColor(red: rgba[0], green: rgba[1], blue: rgba[2], alpha: min(max(rgba[3], 0), 1))
            let range = type.validWidthRange
            let width = width.map { min(max(CGFloat($0), range.lowerBound), range.upperBound) } ?? type.defaultWidth
            return PKInkingTool(type, color: color, width: width)
        case "eraser":
            let type: PKEraserTool.EraserType
            switch eraser {
            case "bitmap": type = .bitmap
            case "fixedWidthBitmap": type = .fixedWidthBitmap
            case "vector", nil: type = .vector
            default: return nil
            }
            let width = width.flatMap { $0.isFinite && $0 > 0 ? Self.eraserWidth(CGFloat($0), type) : nil } ?? type.defaultWidth
            return PKEraserTool(type, width: width)
        case "lasso":
            return PKLassoTool()
        default:
            return nil
        }
    }

    private static let names: [(name: String, raw: String)] = [
        ("pen", PKInkingTool.InkType.pen.rawValue), ("pencil", PKInkingTool.InkType.pencil.rawValue),
        ("marker", PKInkingTool.InkType.marker.rawValue), ("monoline", PKInkingTool.InkType.monoline.rawValue),
        ("fountainPen", PKInkingTool.InkType.fountainPen.rawValue), ("watercolor", PKInkingTool.InkType.watercolor.rawValue),
        ("crayon", PKInkingTool.InkType.crayon.rawValue),
    ]

    /// The short name of an ink type (PencilKit's identifier for one without a short name here).
    static func name(of type: PKInkingTool.InkType) -> String {
        if let known = names.first(where: { $0.raw == type.rawValue }) { return known.name }
        if #available(iOS 26.0, *), type == .reed { return "reed" }
        return type.rawValue
    }

    /// Ink types this system knows, by short name or PencilKit identifier (one saved on a newer system may
    /// not exist here).
    static func inkType(_ value: String) -> PKInkingTool.InkType? {
        var raw = names.first(where: { $0.name == value })?.raw ?? value
        if value == "reed" {
            guard #available(iOS 26.0, *) else { return nil }
            raw = PKInkingTool.InkType.reed.rawValue
        }
        guard let type = PKInkingTool.InkType(rawValue: raw) else { return nil }
        switch type {
        case .pen, .pencil, .marker, .monoline, .fountainPen, .watercolor, .crayon:
            return type
        default:
            if #available(iOS 26.0, *) { return type }
            return nil
        }
    }

    // MARK: Widths

    /// The widths PencilKit allows for an ink (short name or identifier) or an eraser ("eraser" = vector,
    /// "vector", "bitmap", "fixedWidthBitmap"), and its usual width. Nil for anything unknown.
    static func widths(for kind: String) -> (range: ClosedRange<Double>, standard: Double)? {
        if let type = inkType(kind) {
            let range = type.validWidthRange
            return (Double(range.lowerBound)...Double(range.upperBound), Double(type.defaultWidth))
        }
        let eraser: PKEraserTool.EraserType
        switch kind {
        case "eraser", "vector": eraser = .vector
        case "bitmap": eraser = .bitmap
        case "fixedWidthBitmap": eraser = .fixedWidthBitmap
        default: return nil
        }
        let range = eraser.validWidthRange
        return (Double(range.lowerBound)...Double(range.upperBound), Double(eraser.defaultWidth))
    }

    /// Three widths for a thin / normal / thick choice: half the usual width, the usual one, and two and a half
    /// times it, each kept inside the allowed range (and apart from each other where the range allows).
    static func widthSteps(for kind: String) -> [Double]? {
        guard let widths = widths(for: kind) else { return nil }
        let range = widths.range
        func clamp(_ value: Double) -> Double { min(max(value, range.lowerBound), range.upperBound) }
        let normal = clamp(widths.standard)
        let thin = clamp(min(normal * 0.5, normal - (range.upperBound - range.lowerBound) * 0.02))
        let thick = clamp(max(normal * 2.5, normal + (range.upperBound - range.lowerBound) * 0.1))
        return [thin, normal, thick].map { ($0 * 100).rounded() / 100 }
    }

    // MARK: Building states

    /// A pen, marker … of the given colour (sRGB 0…1 as on a light page) and width (nil: the usual one).
    static func ink(_ name: String, red: Double, green: Double, blue: Double, alpha: Double = 1, width: Double? = nil) -> Data? {
        guard let type = inkType(name) else { return nil }
        let color = UIColor(red: red, green: green, blue: blue, alpha: alpha)
        let range = type.validWidthRange
        let points = width.map { min(max(CGFloat($0), range.lowerBound), range.upperBound) } ?? type.defaultWidth
        return ReaderToolState(PKInkingTool(type, color: color, width: points))?.data
    }

    /// An eraser: "vector" (whole strokes), "bitmap" or "fixedWidthBitmap" (parts of strokes); width nil: usual.
    static func eraser(_ name: String = "vector", width: Double? = nil) -> Data? {
        let type: PKEraserTool.EraserType
        switch name {
        case "vector", "eraser": type = .vector
        case "bitmap": type = .bitmap
        case "fixedWidthBitmap": type = .fixedWidthBitmap
        default: return nil
        }
        let points = width.flatMap { $0.isFinite && $0 > 0 ? eraserWidth(CGFloat($0), type) : nil } ?? type.defaultWidth
        return ReaderToolState(PKEraserTool(type, width: points))?.data
    }

    /// An eraser's size inside what PencilKit says it allows; a range too narrow to mean anything (some systems
    /// report next to none for the pixel eraser, EraserWidthLogic.leastSpan) leaves the size as it is.
    private static func eraserWidth(_ width: CGFloat, _ type: PKEraserTool.EraserType) -> CGFloat {
        let range = type.validWidthRange
        guard range.upperBound - range.lowerBound >= CGFloat(EraserWidthLogic.leastSpan) else { return width }
        return min(max(width, range.lowerBound), range.upperBound)
    }

    static var lasso: Data? { ReaderToolState(PKLassoTool())?.data }
}
