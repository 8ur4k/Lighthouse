import CoreGraphics
import LighthouseKit

/// Something without a sensor, for finding one's way.
struct HeatShape {
    enum Kind { case box, keys, fan }
    var kind: Kind
    var box: CGRect
}

/// A part in its place. `sensors`: only these of the part count, empty: all of them.
struct HeatSpot {
    var part: HeatPart
    var sensors: [String] = []
    var box: CGRect

    /// What this place tells: the warmest of its sensors.
    func reads(_ reading: HeatSensors.Reading) -> Double? {
        sensors.isEmpty ? reading.now : sensors.compactMap { reading.sensors[$0] }.max()
    }
}

/// One side of a Mac. Spots further down lie above the others.
struct HeatFace {
    enum Side {
        case top, bottom, front, drawing
        var title: String {
            switch self {
            case .top: return String(localized: "Top")
            case .bottom: return String(localized: "Seen from Below")
            case .front: return String(localized: "Seen from the Front")
            case .drawing: return String(localized: "Drawing")
            }
        }
    }
    var side: Side
    var frame: CGRect
    var plain: [HeatShape]
    var spots: [HeatSpot]
}

/// Where the parts of the Macs lie, measured in photographs taken from above: Apple's repair manuals, and iFixit's teardowns
/// for Macs with an Intel processor (those taken over from PharOS). Numbers are the corners in the pixels of the photograph.
/// A part no photograph shows for certain is left out here; its temperature is in the list. A Mac that is not in here gets
/// `drawing(of:)`, which says that it is none. Two models share a map only when Apple's photographs show the same inside.
enum HeatMaps {
    static func faces(_ model: String) -> [HeatFace]? { all[model] }

    private static func r(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) -> CGRect { CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1) }
    private static func spot(_ part: HeatPart, _ boxes: CGRect...) -> [HeatSpot] { boxes.map { HeatSpot(part: part, box: $0) } }
    private static func only(_ part: HeatPart, _ sensors: String, _ box: CGRect) -> [HeatSpot] {
        [HeatSpot(part: part, sensors: sensors.split(separator: " ").map(String.init), box: box)]
    }
    private static func fan(_ box: CGRect) -> HeatShape { HeatShape(kind: .fan, box: box) }
    private static func box(_ box: CGRect) -> HeatShape { HeatShape(kind: .box, box: box) }
    /// Apple's own chips hold processor and graphics; each gets a half, whichever side it really is on.
    private static func chip(_ b: CGRect) -> [HeatSpot] {
        let halves = b.divided(atDistance: b.width / 2, from: .minXEdge)
        return spot(.processor, halves.slice.insetBy(dx: 1, dy: 0)) + spot(.graphics, halves.remainder.insetBy(dx: 1, dy: 0))
    }
    private static func below(_ frame: CGRect, _ plain: [HeatShape] = [], _ spots: [HeatSpot]...) -> [HeatFace] {
        [HeatFace(side: .bottom, frame: frame, plain: plain, spots: spot(.bottom, frame) + spots.flatMap { $0 })]
    }

    /// The chip lies under the heat sink (the box), between its four screws: measured on the back of the board in iFixit's teardown
    /// 156488, by the two screws both photographs show. The Wi-Fi chip is in neither.
    private static let mini2020 = below(r(103, -3, 922, 740), [fan(r(345, 99, 660, 414)), box(r(685, 60, 895, 690)), box(r(365, 445, 660, 690))],
        spot(.storage, r(328, 402, 375, 458), r(386, 402, 436, 445)), spot(.power, r(470, 422, 640, 444)), chip(r(426, 507, 568, 593)),
        spot(.thunderbolt, r(507, 706, 542, 738), r(568, 706, 603, 738)))

    private static let mini2024 = below(r(205, 68, 820, 665), [], spot(.heatsink, r(262, 435, 762, 635)),
        chip(r(428, 252, 638, 417)), spot(.storage, r(460, 133, 502, 248)))

    private static let air2020 = below(r(42, 78, 1000, 692), [], spot(.battery, r(145, 262, 333, 625), r(340, 235, 705, 418), r(708, 262, 893, 625)),
        spot(.speakers, r(82, 205, 148, 640), r(890, 205, 948, 640)), chip(r(286, 126, 374, 226)),
        spot(.storage, r(647, 132, 692, 165), r(697, 128, 738, 170)), spot(.wireless, r(853, 126, 892, 180)))

    private static let air13M2 = below(r(95, 98, 938, 665), [], spot(.battery, r(118, 305, 490, 430), r(538, 305, 908, 430), r(115, 435, 355, 627), r(672, 435, 915, 627)),
        spot(.speakers, r(210, 115, 285, 155), r(750, 115, 825, 155)), chip(r(498, 193, 580, 262)), spot(.storage, r(426, 180, 458, 218)),
        spot(.power, r(668, 210, 703, 270), r(755, 185, 795, 258)), spot(.thunderbolt, r(888, 190, 910, 255)))

    /// The chip lies between the four screws of its plate.
    private static let air13 = below(r(121, 107, 897, 658), [box(r(131, 180, 872, 300))],
        spot(.battery, r(135, 320, 487, 438), r(528, 320, 882, 438), r(140, 445, 343, 624), r(677, 445, 881, 624)),
        chip(r(490, 223, 572, 278)), spot(.thunderbolt, r(877, 195, 892, 271)))

    private static let air15 = below(r(183, 150, 874, 631), [box(r(240, 210, 818, 310))],
        spot(.battery, r(203, 320, 515, 432), r(538, 320, 852, 432), r(195, 438, 400, 610), r(690, 438, 862, 605)),
        chip(r(512, 244, 577, 292)), spot(.thunderbolt, r(858, 235, 871, 296)))

    private static let pro13 = below(r(85, 103, 938, 662), [fan(r(155, 200, 340, 360))],
        spot(.battery, r(107, 415, 383, 628), r(385, 362, 637, 612), r(640, 415, 920, 628)), spot(.heatsink, r(185, 140, 350, 212)),
        chip(r(488, 228, 612, 320)), spot(.storage, r(460, 187, 547, 219)))

    private static let pro14oneFan = below(r(125, 140, 910, 630), [fan(r(653, 224, 817, 358))],
        spot(.battery, r(195, 425, 362, 605), r(383, 425, 497, 550), r(540, 425, 655, 550), r(675, 425, 845, 605)),
        spot(.speakers, r(143, 512, 192, 600), r(848, 512, 893, 600)), spot(.heatsink, r(655, 180, 800, 222)),
        chip(r(462, 238, 570, 320)), spot(.storage, r(296, 210, 358, 243)))

    private static let pro14 = below(r(155, 135, 853, 628), [fan(r(220, 230, 375, 368)), fan(r(633, 230, 788, 368))],
        spot(.battery, r(210, 435, 362, 520), r(225, 525, 362, 617), r(380, 437, 483, 568), r(522, 437, 627, 568), r(645, 435, 803, 520), r(645, 525, 787, 617)),
        spot(.speakers, r(173, 525, 221, 612), r(789, 525, 835, 612)), spot(.heatsink, r(238, 170, 365, 222), r(635, 170, 772, 222)),
        chip(r(446, 232, 556, 358)), spot(.storage, r(708, 386, 771, 421)))

    private static let pro16 = below(r(155, 140, 867, 636), [fan(r(217, 228, 392, 395)), fan(r(629, 228, 804, 395))],
        spot(.battery, r(197, 435, 342, 523), r(225, 530, 342, 622), r(370, 435, 492, 580), r(530, 435, 652, 580), r(680, 435, 820, 523), r(680, 530, 795, 622)),
        spot(.speakers, r(173, 532, 218, 612), r(803, 532, 848, 612)), spot(.heatsink, r(230, 177, 395, 225), r(628, 177, 812, 225)),
        chip(r(465, 218, 560, 355)), spot(.storage, r(175, 335, 202, 385), r(190, 395, 235, 422), r(817, 338, 847, 390), r(783, 397, 832, 425)))

    /// Seen from the front, without the display. The Macs with four ports have a second fan.
    private static func iMac24(_ fans: [HeatShape]) -> [HeatFace] {
        [HeatFace(side: .front, frame: r(248, 153, 774, 513),
                  plain: [box(r(259, 234, 421, 428)), box(r(582, 234, 762, 388))] + fans,
                  spots: spot(.speakers, r(258, 460, 334, 508), r(703, 460, 772, 508)) + chip(r(498, 474, 525, 503)))]
    }
    private static let iMacOneFan = iMac24([fan(r(335, 464, 380, 510))])
    private static let iMacTwoFans = iMac24([fan(r(335, 464, 380, 510)), fan(r(599, 464, 644, 510))])

    // MARK: Intel

    private static let pro16Intel = [
        // the side with the keyboard, in millimetres
        HeatFace(side: .top, frame: r(0, 0, 358, 246), plain: [HeatShape(kind: .keys, box: r(28, 24, 330, 130))],
                 spots: only(.top, "Ts1S", r(16, 6, 342, 20)) + only(.palm, "Ts0P Ts1P", r(16, 139, 93, 236)) + only(.palm, "Ts0P Ts1P", r(265, 139, 342, 236))
                    + only(.palm, "Ts2S", r(99, 135, 259, 235))),
    ] + below(r(30, 57, 1180, 845), [fan(r(142, 180, 380, 412)), fan(r(828, 180, 1066, 412))],
        spot(.battery, r(128, 500, 352, 655), r(90, 660, 332, 810), r(378, 533, 598, 748), r(612, 533, 836, 748), r(878, 500, 1085, 655), r(878, 660, 1122, 810)),
        only(.speakers, "TaRC", r(50, 415, 122, 650)), only(.speakers, "TaLC", r(1092, 415, 1160, 650)),
        only(.heatsink, "Th1H", r(143, 118, 385, 185)), only(.heatsink, "Th2H", r(828, 118, 1065, 185)),
        only(.power, "TGVP", r(386, 222, 422, 312)), only(.power, "TGVP", r(465, 143, 545, 176)), only(.power, "TCVP", r(572, 143, 705, 198)),
        spot(.graphics, r(430, 186, 550, 303)), spot(.processor, r(615, 207, 760, 299)), spot(.memory, r(598, 315, 806, 417)),
        only(.board, "TPCD", r(524, 384, 584, 430)), spot(.storage, r(1092, 285, 1152, 388)), spot(.wireless, r(780, 250, 810, 308)),
        only(.thunderbolt, "TTRD", r(80, 175, 136, 235)), only(.thunderbolt, "TTLD", r(1075, 172, 1136, 235)))

    private static let iMac27 = [HeatFace(side: .front, frame: r(0, 0, 650, 448), plain: [box(r(0, 383, 650, 448))],
        spots: spot(.heatsink, r(262, 192, 377, 243)) + spot(.processor, r(321, 278, 359, 316)) + spot(.graphics, r(426, 221, 466, 259)) + spot(.wireless, r(515, 173, 544, 194)))]

    /// Between the first and the last year of a case that was photographed, the years in between are taken to be alike.
    static let all: [String: [HeatFace]] = {
        var all: [String: [HeatFace]] = ["Macmini9,1": mini2020, "Mac16,10": mini2024, "MacBookAir10,1": air2020, "Mac14,2": air13M2, "MacBookPro17,1": pro13]
        for m in ["Mac15,12", "Mac16,12", "Mac17,3"] { all[m] = air13 }
        for m in ["Mac15,13", "Mac16,13", "Mac17,4"] { all[m] = air15 }
        for m in ["Mac16,1", "Mac17,2", "Mac18,1"] { all[m] = pro14oneFan }
        for m in ["MacBookPro18,3", "MacBookPro18,4", "Mac14,5", "Mac14,9", "Mac15,6", "Mac15,8", "Mac15,10", "Mac16,6", "Mac16,8", "Mac17,7", "Mac17,9"] { all[m] = pro14 }
        for m in ["MacBookPro18,1", "MacBookPro18,2", "Mac14,6", "Mac14,10", "Mac15,7", "Mac15,9", "Mac15,11", "Mac16,5", "Mac16,7", "Mac17,6", "Mac17,8"] { all[m] = pro16 }
        for m in ["iMac21,2", "Mac15,4", "Mac16,2", "Mac18,3"] { all[m] = iMacOneFan }
        for m in ["iMac21,1", "Mac15,5", "Mac16,3", "Mac18,4"] { all[m] = iMacTwoFans }
        for m in ["MacBookPro16,1", "MacBookPro16,4"] { all[m] = pro16Intel }
        for m in ["iMac20,1", "iMac20,2"] { all[m] = iMac27 }
        return all
    }()

    /// Whether processor and graphics share a chip (`chip`): then the two halves touch.
    static func halved(_ faces: [HeatFace]) -> Bool {
        faces.contains { f in
            guard let a = f.spots.first(where: { $0.part == .processor })?.box, let b = f.spots.first(where: { $0.part == .graphics })?.box else { return false }
            return a.minY == b.minY && a.size == b.size
        }
    }

    /// The parts that tell a temperature but have no place on these faces.
    static func missing(_ parts: [HeatPart: HeatSensors.Reading], on faces: [HeatFace]) -> [HeatPart] {
        HeatPart.allCases.filter { part in
            guard let reading = parts[part] else { return false }
            return !faces.contains { $0.spots.contains { $0.part == part && $0.reads(reading) != nil } }
        }
    }

    /// The parts side by side, for a Mac whose inside is not known.
    static func drawing(of parts: [HeatPart]) -> HeatFace {
        let columns = max(1, min(4, parts.count)), rows = max(1, (parts.count + columns - 1) / columns)
        let gap: CGFloat = 12, wide: CGFloat = 150, high: CGFloat = rows > 2 ? 58 : 84
        let frame = CGRect(x: 0, y: 0, width: gap + CGFloat(columns) * (wide + gap), height: gap + CGFloat(rows) * (high + gap))
        return HeatFace(side: .drawing, frame: frame, plain: [], spots: parts.enumerated().map { i, part in
            HeatSpot(part: part, box: CGRect(x: gap + CGFloat(i % columns) * (wide + gap), y: gap + CGFloat(i / columns) * (high + gap), width: wide, height: high))
        })
    }
}
