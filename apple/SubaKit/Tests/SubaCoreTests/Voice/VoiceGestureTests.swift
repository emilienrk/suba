import Testing
@testable import SubaCore

@Suite struct VoiceGestureTests {
    private var held: VoiceGesture {
        var gesture = VoiceGesture()
        gesture.press()
        #expect(gesture.hold() == .start && gesture.isRecording)
        return gesture
    }

    @Test func aTouchDictates() {
        var gesture = VoiceGesture()
        gesture.press()
        #expect(gesture.move(x: 5, y: -4) == nil && gesture.release() == .dictate && gesture.phase == .idle)
    }

    @Test func aScrollDoesNothing() {
        var gesture = VoiceGesture()
        gesture.press()
        #expect(gesture.move(x: 0, y: -30) == nil && gesture.hold() == nil && gesture.release() == nil)
    }

    @Test func holdingSends() {
        var gesture = held
        #expect(gesture.move(x: -60, y: 10) == nil && gesture.canceling > 0.4 && gesture.locking == 0)
        #expect(gesture.release() == .send && gesture == VoiceGesture())
    }

    @Test func slidingToTheLeftCancelsOnce() {
        var gesture = held
        #expect(gesture.move(x: -130, y: 8) == .cancel && !gesture.isRecording)
        #expect(gesture.move(x: -160, y: 8) == nil && gesture.release() == nil)
    }

    @Test func slidingUpLocks() {
        var gesture = held
        #expect(gesture.move(x: 4, y: -40) == nil && gesture.locking > 0.3 && gesture.canceling == 0)
        #expect(gesture.move(x: 4, y: -90) == .lock && gesture.isLocked)
        // The finger that locked it goes on and leaves.
        #expect(gesture.move(x: -200, y: -90) == nil && gesture.release() == nil && gesture.isLocked)
        gesture.press()
        #expect(gesture.release() == .send && !gesture.isRecording)
    }

    @Test func aCallLosesNothing() {
        var gesture = held
        #expect(gesture.lose() == .lock && gesture.isLocked)
        gesture.press()
        #expect(gesture.lose() == nil && gesture.release() == nil && gesture.isLocked)
    }

    @Test func anAlertDuringATouchDoesNotDictate() {
        var gesture = VoiceGesture()
        gesture.press()
        #expect(gesture.lose() == nil && gesture.phase == .idle)
    }

    @Test(arguments: [(-10_000.0, 0.0), (0, -10_000), (10_000, 10_000), (0, 0)])
    func theWayStaysBetween0And1(x: Double, y: Double) {
        var gesture = held
        _ = gesture.move(x: x, y: y)
        #expect(0...1 ~= gesture.canceling && 0...1 ~= gesture.locking)
    }
}
