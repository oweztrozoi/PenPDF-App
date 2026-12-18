import Foundation

//  Tells the hand that holds the Pencil from a finger that means to scroll, and decides what becomes of a movement of
//  the document when the Pencil touches down. Pure decisions, Foundation only, so they can be checked off the device;
//  the reader feeds them (ReaderPalm.swift). Times are system uptime in seconds, places window coordinates in points.
//
//  The rules (named as in the diagnostics):
//  • Refused when it begins (it never scrolls or zooms; other fingers still do): a contact too large for a fingertip
//    ("Größe"), at any time; a contact larger than a fingertip that begins while the Pencil touches the screen
//    ("Strich"); a touch that begins in the instant between two strokes right beside the tip ("Absetzen").
//    Everything else is let through, also with the Pencil hovering in the same hand and right after a stroke: when
//    the Pencil is not on the glass, a finger scrolls.
//  • While the Pencil touches the screen, scrolling and zooming do not begin at all ("Stift auf"). A fingertip that
//    began during a stroke and lay still is not refused: once the Pencil is lifted, it scrolls. (One that slid while
//    the Pencil was down made scrolling fail, and UIKit lets that touch scroll again only after it was lifted.)
//  • When the Pencil touches down, a drag or glide of the page stops where it is. It goes back to where it began
//    instead when the movement began at most `restingWindow` before and the hand that holds the Pencil made it: the
//    contact that moved the page still lies on the screen beside the Pencil (R1: the hand was set down with the
//    Pencil and slid; a finger that scrolled on purpose has been lifted by then), or a suspect contact moved it and
//    was lifted only a moment before (R2: the hand brushed the page on its way down). Suspect is a contact larger
//    than a fingertip, or one that began while the Pencil wrote — never a fingertip only because the Pencil hovered
//    near it: a finger of the hand that holds the Pencil scrolls on purpose, and the Pencil comes down right after.
//    A movement by a finger lifted earlier stays. Hover takes nothing back, stops nothing and refuses nothing; it is
//    tracked for the diagnostics only.
//  • A contact that grows to palm size while it scrolls stops the scrolling, and takes the movement back only when it
//    made it and the movement is young; a quick movement whose touch the system cancels is taken back.

enum PalmLogic {
    /// A contact whose radius is at least this even at the low end of its tolerance is a palm or the side of the hand
    /// (points). A fingertip reports a major radius of about 20–30 pt, a finger or thumb pressed flat up to about
    /// 45 pt, each give or take a tolerance of about 5 pt; the side of the hand and the palm 55 pt and more. The low
    /// end (radius − tolerance) is compared, so a big fingertip whose size is uncertain still scrolls. Kept high: a
    /// finger taken for a palm would not scroll at all. Not measured on a device yet; see the diagnostics.
    static let palmRadius: CGFloat = 45

    /// A contact this large at the low end is no finger wherever it lies (points). On the user's iPad the thumb of
    /// the free hand reached `palmRadius`, so that size alone refuses only beside the Pencil (`isPalm`).
    static let hugeRadius: CGFloat = 90

    /// How long after the Pencil was last seen a palm-sized contact near it still counts as the hand that holds it
    /// (seconds): the hand often lands well before the tip, on iPads that report no hover too.
    static let palmWindow: TimeInterval = 30

    /// A contact at least this large at the low end of its tolerance is larger than a fingertip (points): a thumb or a
    /// finger pressed flat, or the edge of the hand as it lands. It scrolls, but it is suspect (`isSuspect`), and it
    /// is refused when it begins while the Pencil writes.
    static let suspectRadius: CGFloat = 30

    /// The instant between two strokes (seconds): a touch that begins at most this long after the Pencil was lifted,
    /// within `tipReach` of where it was lifted, is the hand that holds it settling. Shorter than anyone brings a
    /// finger down there on purpose after lifting the Pencil; a finger that scrolls right after writing is not held.
    static let strokeGap: TimeInterval = 0.15

    /// How close to where the Pencil was lifted a touch in `strokeGap` is refused (points; about 3 cm): the fingers
    /// that hold the Pencil. The edge of the hand and a finger of the other hand land farther out and are let through.
    static let tipReach: CGFloat = 150

    /// A hover that has not moved by `hoverStir` for this long no longer counts (seconds): a Pencil lying on the glass
    /// is reported as hovering. For the diagnostics only.
    static let staleHover: TimeInterval = 1.5

    /// A hover moves when its tip gets at least this far from where it last moved (points); a hand holding the Pencil
    /// still trembles by less.
    static let hoverStir: CGFloat = 8

    /// A movement of the page is taken back only when the Pencil touches down at most this long after the movement
    /// began (seconds): the hand lands, slides, and the Pencil follows within a few tenths of a second.
    static let restingWindow: TimeInterval = 1

    /// How far from the Pencil's tip the hand that holds it rests while it writes (points; about 9 cm): the heel of
    /// the palm included. A contact farther out is the other hand.
    static let restReach: CGFloat = 480

    /// A suspect contact that moved the page and was lifted at most this long before the Pencil touched down was the
    /// hand brushing the page on its way down (seconds). A finger is not lifted after scrolling and the Pencil set
    /// down this quickly (that takes a quarter of a second at least): a finger lifted earlier scrolled on purpose.
    static let liftWindow: TimeInterval = 0.15

    /// A movement whose touch the system cancelled is taken back only when it took at most this long (seconds): the
    /// system took the touch for a palm, or for a gesture of its own (going home); a longer scroll was meant.
    static let quickDrag: TimeInterval = 0.4

    /// A movement shorter than this is not worth taking back, and a contact that got no farther did not move the page
    /// (points on screen).
    static let minimumTakeBack: CGFloat = 8

    /// Reports of one touch event that reach the reader on different paths lie at most this far apart (seconds).
    static let sameMoment: TimeInterval = 0.05

    /// A Pencil touch that reported nothing for this long no longer counts as down (seconds): one whose end got lost
    /// cannot hold scrolling back for good. A Pencil on the glass reports its pressure many times a second.
    static let stuckPencil: TimeInterval = 10

    // MARK: The Pencil

    /// What is known about the Pencil at one moment.
    struct Pencil: Equatable {
        /// It touches the screen now.
        var isTouching = false
        /// When it last touched the screen (its last report while it touches, or when it was lifted); nil: not yet.
        var touched: TimeInterval?
        /// Where it last touched the screen.
        var touchedAt: CGPoint?
        /// It hovers over the screen now (only iPads that can report this).
        var isHovering = false
        /// When it was last seen hovering (its last report while it hovers, or when the hover ended); nil: not yet.
        var hovered: TimeInterval?
        /// Where it was last seen hovering.
        var hoveredAt: CGPoint?
        /// When its hover last moved (`hoverStir`) or began.
        var hoverMoved: TimeInterval?

        /// Seconds since the Pencil last touched the screen, at `time`: 0 while it touches, nil if it never did.
        func sinceTouch(at time: TimeInterval) -> TimeInterval? {
            if isTouching { return 0 }
            return touched.map { max(0, time - $0) }
        }

        /// Seconds since the Pencil was last seen hovering with a hover that had not gone still (`staleHover`), at
        /// `time`: 0 while it hovers so, nil if it never did or the hover had gone still.
        func sinceFreshHover(at time: TimeInterval) -> TimeInterval? {
            guard let moved = hoverMoved, let hovered else { return nil }
            if isHovering { return time - moved <= staleHover ? 0 : nil }
            guard hovered - moved <= staleHover else { return nil }
            return max(0, time - hovered)
        }

        /// How long ago and where the Pencil was last seen, touching or hovering freshly; nil if not at all.
        func lastSeen(at time: TimeInterval) -> (since: TimeInterval, location: CGPoint)? {
            var seen: (since: TimeInterval, location: CGPoint)?
            if let since = sinceTouch(at: time), let at = touchedAt { seen = (since, at) }
            if let since = sinceFreshHover(at: time), let at = hoveredAt, seen.map({ since < $0.since }) ?? true {
                seen = (since, at)
            }
            return seen
        }
    }

    /// Whether a Pencil touch counts as on the screen at `time`: UIKit reports it down, and it reported something
    /// (`lastReport`, its timestamp) within `stuckPencil`.
    static func isTouching(reportedDown: Bool, lastReport: TimeInterval, at time: TimeInterval) -> Bool {
        reportedDown && time - lastReport <= stuckPencil
    }

    /// Whether a hover now at `location` has moved from where it last moved (`anchor`); nil: it has just begun.
    static func hoverHasMoved(from anchor: CGPoint?, to location: CGPoint) -> Bool {
        guard let anchor else { return true }
        return distance(anchor, location) >= hoverStir
    }

    /// Whether the canvas's scrolling and zooming may begin now (`enabled`: the setting): not while the Pencil touches
    /// the screen, so that a finger that was down already does not move the page under the stroke. Nothing but the
    /// Pencil's own touch holds it back, and that touch's end, lost or not, lets it go (`isTouching`).
    static func mayScroll(enabled: Bool, pencil: Pencil) -> Bool {
        !enabled || !pencil.isTouching
    }

    // MARK: Touches when they begin

    /// What a finger touch is taken for when it begins; all but `.finger` are refused, and name the rule.
    enum Kind: Equatable {
        /// A finger: it may scroll and zoom.
        case finger
        /// Too large for a fingertip ("Größe").
        case large
        /// Larger than a fingertip, and began while the Pencil wrote ("Strich").
        case duringStroke
        /// Began right beside the tip in the instant after the Pencil was lifted ("Absetzen").
        case afterStroke
    }

    /// The low end of a contact's size: its radius less the tolerance UIKit gives for it (points; 0 for nonsense).
    static func lowEnd(radius: CGFloat, tolerance: CGFloat) -> CGFloat {
        guard radius.isFinite, tolerance.isFinite else { return 0 }
        return radius - max(tolerance, 0)
    }

    /// The contact is too large for a fingertip, even at the low end of its tolerance.
    static func isLarge(radius: CGFloat, tolerance: CGFloat) -> Bool {
        lowEnd(radius: radius, tolerance: tolerance) >= palmRadius
    }

    /// The contact at `location` is the hand at the Pencil by its size: palm-sized (`isLarge`) within `restReach` of
    /// where the Pencil was seen in the last `palmWindow`, or `hugeRadius` anywhere. A contact as large farther out
    /// is the other hand's thumb, and scrolls.
    static func isPalm(radius: CGFloat, tolerance: CGFloat, location: CGPoint, at time: TimeInterval, pencil: Pencil) -> Bool {
        guard isLarge(radius: radius, tolerance: tolerance) else { return false }
        if lowEnd(radius: radius, tolerance: tolerance) >= hugeRadius { return true }
        return besidePencil(location, at: time, pencil: pencil, within: palmWindow)
    }

    /// `location` is within `restReach` of where the Pencil touches, or was seen at most `window` seconds ago.
    static func besidePencil(_ location: CGPoint, at time: TimeInterval, pencil: Pencil, within window: TimeInterval) -> Bool {
        guard let seen = pencil.lastSeen(at: time), seen.since <= window else { return false }
        return distance(location, seen.location) <= restReach
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = Double(a.x - b.x), dy = Double(a.y - b.y)
        return CGFloat((dx * dx + dy * dy).squareRoot())
    }

    /// A finger touch that begins at `time` at `location`, `radius` ± `tolerance` points large. Only `.finger`
    /// scrolls. The hovering Pencil plays no part.
    static func classify(radius: CGFloat, tolerance: CGFloat, location: CGPoint, at time: TimeInterval,
                         pencil: Pencil) -> Kind {
        if isPalm(radius: radius, tolerance: tolerance, location: location, at: time, pencil: pencil) { return .large }
        if pencil.isTouching {
            // A fingertip is let through, and so is the other hand farther out: `mayScroll` holds them back until
            // the Pencil is lifted.
            return lowEnd(radius: radius, tolerance: tolerance) >= suspectRadius
                && besidePencil(location, at: time, pencil: pencil, within: 0) ? .duringStroke : .finger
        }
        if let since = pencil.sinceTouch(at: time), since <= strokeGap, let at = pencil.touchedAt,
           distance(location, at) <= tipReach { return .afterStroke }
        return .finger
    }

    /// A finger touch let scroll that may still be the hand that holds the Pencil: larger than a fingertip
    /// (`suspectRadius`), or begun while the Pencil touched the screen. Not a fingertip near the hovering Pencil.
    static func isSuspect(lowEnd: CGFloat, pencil: Pencil) -> Bool {
        lowEnd >= suspectRadius || pencil.isTouching
    }

    // MARK: Movements of the document

    /// A movement of the document by fingers, as far as it matters for taking it back.
    struct Movement: Equatable {
        /// When the page began to move.
        var began: TimeInterval
        /// When the fingers that moved it let go (scrollViewDidEndDragging); nil while they still drag.
        var ended: TimeInterval?
        /// Where the contacts that moved the page and still lie on the screen are now.
        var resting: [CGPoint] = []
        /// When and where the last suspect contact that moved the page was lifted.
        var suspectLifted: Lift?
    }

    /// A contact lifted off the screen.
    struct Lift: Equatable {
        var time: TimeInterval
        var location: CGPoint
    }

    /// Whether a finger moves the page in the movement under way: scrolling has it, and it got at least
    /// `minimumTakeBack` from where it was when the movement began (`travel`). A palm that lay still while another
    /// finger scrolled did not move the page, nor did one that only stirred before the movement began.
    static func movesPage(scrolls: Bool, travel: CGFloat, movementUnderWay: Bool) -> Bool {
        scrolls && movementUnderWay && travel.isFinite && travel >= minimumTakeBack
    }

    /// Why a movement is taken back when the Pencil touches down.
    enum TakeBack: Equatable {
        /// A contact that moved the page still lies on the screen beside the Pencil.
        case resting
        /// A suspect contact that moved the page was lifted a moment ago.
        case brushed
    }

    /// What becomes of the movement when the Pencil touches down at `time` at `location`, the page having moved
    /// `distance` points since the movement began: taken back (and why), or nil — then a drag or glide only stops.
    static func takeBack(_ movement: Movement, distance moved: CGFloat, pencilAt time: TimeInterval,
                         location: CGPoint) -> TakeBack? {
        guard moved.isFinite, moved >= minimumTakeBack else { return nil }
        guard time >= movement.began, time - movement.began <= restingWindow else { return nil }
        if movement.resting.contains(where: { distance($0, location) <= restReach }) { return .resting }
        if let lift = movement.suspectLifted, lift.time >= movement.began, time >= lift.time,
           time - lift.time <= liftWindow, distance(lift.location, location) <= restReach { return .brushed }
        return nil
    }

    /// Whether the movement is taken back because a contact that scrolls grew to palm size at `time`: only when that
    /// contact moved the page itself (`travel`, points), was down when the movement began (`contactBegan`), and the
    /// movement is still under way and young. Otherwise the scrolling only stops: another finger moved the page, or it
    /// went on too long to be a slip of the hand.
    static func shouldTakeBack(grown contactBegan: TimeInterval, travel: CGFloat, movement: Movement,
                               distance moved: CGFloat, at time: TimeInterval) -> Bool {
        guard moved.isFinite, moved >= minimumTakeBack, travel.isFinite, travel >= minimumTakeBack else { return false }
        guard contactBegan <= movement.began, time >= movement.began, time - movement.began <= restingWindow else { return false }
        if let ended = movement.ended, time - ended > sameMoment { return false }
        return true
    }

    /// Whether the movement is taken back because UIKit cancelled the touch that made it, at `time`: the system took
    /// it for a palm after all, or for a gesture of its own (going home, Control Center), so the user did not mean to
    /// scroll. Only a quick movement still under way (the scroll view may have heard of the cancellation a moment
    /// earlier), made by that touch (`travel`) from its start (`contactBegan`).
    static func shouldTakeBack(cancelled contactBegan: TimeInterval, travel: CGFloat, movement: Movement,
                               distance moved: CGFloat, at time: TimeInterval) -> Bool {
        guard moved.isFinite, moved >= minimumTakeBack, travel.isFinite, travel >= minimumTakeBack else { return false }
        guard contactBegan <= movement.began, time >= movement.began else { return false }
        if let ended = movement.ended, time - ended > sameMoment { return false }
        return time - movement.began <= quickDrag
    }
}
