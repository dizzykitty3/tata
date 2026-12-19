import CoreGraphics
import Testing
@testable import TATA

struct SwipeGestureTests {
    private let phone = CGSize(width: 390, height: 844)

    @Test func shortFlickRequiresSpeedInTheSameDirection() {
        var drag = SwipeGesture()
        let short = CGSize(width: -18, height: 2)
        drag.update(short, in: phone)
        #expect(drag.direction == .forward)
        #expect(!drag.accepts(short, velocity: .zero, in: phone))
        #expect(drag.accepts(short, velocity: CGSize(width: -950, height: 0), in: phone))
        #expect(!drag.accepts(short, velocity: CGSize(width: 950, height: 0), in: phone))
    }

    @Test func diagonalAndDownwardGesturesCannotDelete() {
        var drag = SwipeGesture()
        let diagonal = CGSize(width: 60, height: -64)
        drag.update(diagonal, in: phone)
        #expect(drag.direction == nil)
        #expect(!drag.accepts(diagonal, velocity: CGSize(width: 0, height: -1500), in: phone))
        drag.update(CGSize(width: 0, height: 80), in: phone)
        #expect(drag.direction == nil)
        drag.update(CGSize(width: 0, height: -55), in: phone)
        #expect(!drag.accepts(diagonal, velocity: .zero, in: phone))
    }

    @Test func deletionCanBeCancelledAfterCrossingThreshold() {
        var drag = SwipeGesture()
        let up = CGSize(width: 3, height: -80)
        drag.update(up, in: phone)
        #expect(drag.crossedThreshold)
        #expect(drag.accepts(up, velocity: .zero, in: phone))
        #expect(!drag.accepts(up, velocity: CGSize(width: 0, height: 200), in: phone))
        #expect(!drag.accepts(CGSize(width: 3, height: -45), velocity: .zero, in: phone))
        #expect(!drag.accepts(CGSize(width: 3, height: -22), velocity: CGSize(width: 0, height: -1500), in: phone))
    }

    @Test func fastUpwardFlickRequiresClearIntent() {
        var drag = SwipeGesture()
        let up = CGSize(width: 1, height: -24)
        drag.update(up, in: phone)
        #expect(!drag.crossedThreshold)
        #expect(!drag.accepts(up, velocity: CGSize(width: 0, height: -750), in: phone))
        #expect(drag.accepts(up, velocity: CGSize(width: 0, height: -1200), in: phone))
    }

    @Test func thresholdsAndTimingAreBounded() {
        let pad = CGSize(width: 1366, height: 1024)
        #expect(SwipeGesture.threshold(in: pad) == 46)
        #expect(SwipeGesture.threshold(in: phone) == SwipeGesture.threshold(in: CGSize(width: 844, height: 390)))
        #expect(SwipeGesture.duration(speed: 0) == 0.22)
        #expect(SwipeGesture.duration(speed: 1200) < SwipeGesture.duration(speed: 500))
        #expect(SwipeGesture.duration(speed: 5000) >= 0.1)
        #expect(SwipeGesture.previewSize(in: pad, scale: 2).width == 2048)
    }
}
