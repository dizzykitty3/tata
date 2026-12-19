import Foundation

nonisolated struct SwipeGesture {
    enum Direction { case forward, backward, delete }
    private(set) var direction: Direction?
    private(set) var peak: CGFloat = 0
    private(set) var crossedThreshold = false

    static func threshold(in size: CGSize) -> CGFloat {
        min(46, max(30, min(size.width, size.height) * 0.085))
    }

    static func duration(speed: CGFloat) -> Double {
        0.22 - 0.12 * min(1, Double(abs(speed)) / 1600)
    }

    static func previewSize(in size: CGSize, scale: CGFloat) -> CGSize {
        let edge = min(2048, max(960, ceil(max(size.width, size.height) * scale / 256) * 256))
        return CGSize(width: edge, height: edge)
    }

    func distance(_ value: CGSize) -> CGFloat {
        switch direction {
        case .forward: -value.width
        case .backward: value.width
        case .delete: -value.height
        case nil: 0
        }
    }

    // Lock the direction only after a clear lead. Deletion needs a stronger vertical bias.
    mutating func update(_ translation: CGSize, in size: CGSize) {
        let x = abs(translation.width)
        let y = abs(translation.height)
        if direction == nil, max(x, y) >= 8 {
            if x > y * 1.12 {
                direction = translation.width < 0 ? .forward : .backward
            } else if -translation.height > x * 1.4 {
                direction = .delete
            }
        }
        let travel = distance(translation)
        peak = max(peak, travel)
        if travel >= Self.threshold(in: size), aligned(translation) { crossedThreshold = true }
    }

    private func aligned(_ value: CGSize) -> Bool {
        direction == .delete ? -value.height > abs(value.width) * 1.4 : abs(value.width) > abs(value.height)
    }

    func accepts(_ translation: CGSize, velocity: CGSize, in size: CGSize) -> Bool {
        let travel = distance(translation)
        let speed = distance(velocity)
        guard direction != nil, aligned(translation), speed > -120,
              peak - travel < max(12, peak * 0.2) else { return false }
        if travel >= Self.threshold(in: size) { return true }
        let minimum: CGFloat = direction == .delete ? 20 : 14
        let flick: CGFloat = direction == .delete ? 950 : 700
        return !crossedThreshold && travel >= minimum && speed >= flick && aligned(velocity)
    }
}
