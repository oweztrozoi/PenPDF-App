//
//  CorrectionLayout.swift
//  PenPDF
//
//  The correction mode's geometry, pure (Foundation only): where the card goes and which part of the screen shows
//  the example (the stage), and the lock — the zoom and position that put the active example (or, when it is too
//  tall, the part of it around the current spot) into the stage.
//

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum CorrectionLayout {
    struct Insets: Equatable { var top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0 }

    /// The mode's top bar (close, progress) and the gap kept around the stage.
    static let topBar: CGFloat = 64
    static let margin: CGFloat = 16
    /// The pen bar while correcting.
    static let penBar: CGFloat = 96
    static let sideCardWidth: CGFloat = 400

    struct Plan: Equatable {
        /// Where the example is shown (view coordinates).
        var stage: CGRect
        /// Where the card goes; nil while correcting.
        var card: CGRect?
    }

    /// Landscape with room: the card beside the example on the right; otherwise below it, `cardHeight` high (at most
    /// 45 % of the screen). While correcting (`cardHeight` nil) the stage is everything between top bar and pen bar.
    static func plan(view: CGSize, safe: Insets, cardHeight: CGFloat?) -> Plan {
        let top = safe.top + topBar
        let left = safe.left + margin, right = view.width - safe.right - margin
        let bottom = view.height - max(safe.bottom, 8) - margin
        guard let cardHeight else {
            return Plan(stage: CGRect(x: left, y: top, width: max(right - left, 1), height: max(bottom - penBar - top, 1)), card: nil)
        }
        if view.width > view.height * 1.15, view.width >= 900 {
            let width = min(sideCardWidth, (right - left) * 0.4)
            let card = CGRect(x: right - width, y: top, width: width, height: max(bottom - top, 1))
            return Plan(stage: CGRect(x: left, y: top, width: max(card.minX - margin - left, 1), height: max(bottom - top, 1)), card: card)
        }
        let height = min(max(cardHeight, 120), (bottom - top) * 0.45)
        let card = CGRect(x: left, y: bottom - height, width: max(right - left, 1), height: height)
        return Plan(stage: CGRect(x: left, y: top, width: max(right - left, 1), height: max(card.minY - margin - top, 1)), card: card)
    }

    struct Lock: Equatable {
        /// Canvas zoom (points per layout unit).
        var zoom: CGFloat
        /// The part of the document (layout coordinates) put into the stage.
        var shown: CGRect
        /// Layout point p is on screen at p · zoom − visibleOffset.
        var visibleOffset: CGPoint
        /// The example is too tall for the stage: the lock follows the spot.
        var follows: Bool
    }

    /// The lock for `example` (layout coordinates, padded a little) in `stage`: the whole example as large as it fits,
    /// at most `maxZoom`. When fitting its height would make it smaller than about half of what its width allows, the
    /// width decides and the window follows `spot` (centred on it, kept inside the example), or the example's top.
    static func lock(example: CGRect, spot: CGRect?, stage: CGRect, minZoom: CGFloat, maxZoom: CGFloat) -> Lock {
        let pad = max(12, example.width * 0.03)
        let target = example.insetBy(dx: -pad, dy: -pad)
        let low = max(minZoom, 0.0001), high = max(maxZoom, low)
        let byWidth = min(max(stage.width / max(target.width, 1), low), high)
        let whole = min(max(min(stage.width / max(target.width, 1), stage.height / max(target.height, 1)), low), high)
        var shown: CGRect
        let zoom: CGFloat
        let follows = whole < byWidth * 0.55
        if follows {
            zoom = byWidth
            let height = stage.height / zoom
            let width = stage.width / zoom
            var centerY = spot.map { $0.midY } ?? (target.minY + height / 2)
            centerY = min(max(centerY, target.minY + height / 2), target.maxY - height / 2)
            shown = CGRect(x: target.midX - width / 2, y: centerY - height / 2, width: width, height: height)
        } else {
            zoom = whole
            let width = stage.width / zoom, height = stage.height / zoom
            shown = CGRect(x: target.midX - width / 2, y: target.midY - height / 2, width: width, height: height)
        }
        let offset = CGPoint(x: shown.midX * zoom - stage.midX, y: shown.midY * zoom - stage.midY)
        return Lock(zoom: zoom, shown: shown, visibleOffset: offset, follows: follows)
    }

    /// A layout rect on screen under a lock. The one conversion of the mode: the reader's view and the mode's overlay
    /// share their origin (both fill the screen), so everything drawn over the page (outline, spotlight, highlights,
    /// the blur's hole) takes these rects as they are, never relative to another frame.
    static func screenRect(_ rect: CGRect, zoom: CGFloat, visibleOffset: CGPoint) -> CGRect {
        CGRect(x: rect.minX * zoom - visibleOffset.x, y: rect.minY * zoom - visibleOffset.y,
               width: rect.width * zoom, height: rect.height * zoom)
    }

    /// The clear part of the blur around an example on screen.
    static func blurHole(_ example: CGRect) -> CGRect { example.insetBy(dx: -10, dy: -10) }

    /// Corner radius of the blur's clear part.
    static let blurRadius: CGFloat = 20

    /// How far outside the clear part the blur fades in: 80 for examples of some size, down to 40 for small ones
    /// (half their shorter side), in steps of 8 (one mask image per step).
    static func blurFeather(_ hole: CGSize) -> CGFloat {
        let feather = min(80, max(40, 0.5 * min(hole.width, hole.height)))
        return (feather / 8).rounded() * 8
    }

    /// The blur's mask alpha at `t` of the feather (0: the clear part's edge, 1: fully blurred): smootherstep, flat
    /// at both ends, so no band shows where the ramp starts or stops.
    static func blurRamp(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * x * (x * (6 * x - 15) + 10)
    }

    /// The mask alpha at `point`: 0 inside `hole` (rounded by `radius`), rising over `feather` outside it by the
    /// distance to the rounded rect (round around the corners, straight along the sides: no seams).
    static func blurAlpha(at point: CGPoint, hole: CGRect, radius: CGFloat, feather: CGFloat) -> Double {
        let r = min(radius, hole.width / 2, hole.height / 2)
        let qx = abs(point.x - hole.midX) - (hole.width / 2 - r)
        let qy = abs(point.y - hole.midY) - (hole.height / 2 - r)
        let outside = (max(qx, 0) * max(qx, 0) + max(qy, 0) * max(qy, 0)).squareRoot() + min(max(qx, qy), 0) - r
        return blurRamp(Double(outside / max(feather, 1)))
    }

    /// What lies around the sheets while the mode is open: the paper of the example's sheet (a blank sheet's fill,
    /// else white), with "Papierfarbe wärmer".
    static func modeBackdrop(fill: ReaderColor?, paperTint: Double) -> ReaderColor {
        let fill = fill ?? .white
        let tinted = PaperTint.apply(red: fill.red, green: fill.green, blue: fill.blue, strength: paperTint)
        return ReaderColor(red: tinted.red, green: tinted.green, blue: tinted.blue)
    }

    /// The bright patch around the current spot on screen.
    static func spotlight(_ spot: CGRect) -> CGRect { spot.insetBy(dx: -12, dy: -10) }

    /// While correcting: the visible offsets (layout point p on screen at p · zoom − offset) that keep the padded
    /// example within reach of `stage` at `zoom` — scrolled no further than its edges and `margin` points beyond; an
    /// axis on which it fits stays centred.
    static func scrollRange(example: CGRect, stage: CGRect, zoom: CGFloat, margin: CGFloat = 24) -> CGRect {
        let pad = max(12, example.width * 0.03)
        let target = example.insetBy(dx: -pad, dy: -pad)
        func axis(_ lo: CGFloat, _ hi: CGFloat, _ mid: CGFloat, _ stageLo: CGFloat, _ stageHi: CGFloat, _ stageMid: CGFloat) -> (CGFloat, CGFloat) {
            let low = lo * zoom - stageLo - margin, high = hi * zoom - stageHi + margin
            if high < low { let centre = mid * zoom - stageMid; return (centre, centre) }
            return (low, high)
        }
        let x = axis(target.minX, target.maxX, target.midX, stage.minX, stage.maxX, stage.midX)
        let y = axis(target.minY, target.maxY, target.midY, stage.minY, stage.maxY, stage.midY)
        return CGRect(x: x.0, y: y.0, width: x.1 - x.0, height: y.1 - y.0)
    }
}
