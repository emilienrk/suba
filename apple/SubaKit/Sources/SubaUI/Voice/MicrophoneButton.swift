import SubaCore
import SwiftUI

/// The button on the right of an empty field: a touch dictates, holding it records a voice note. It has to stay in place while the
/// rest of the bar changes, or the finger would lose it.
public struct MicrophoneButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding private var gesture: VoiceGesture
    private let isDictating: Bool
    private let height: Double
    private let perform: (VoiceGesture.Outcome) -> Void
    @GestureState private var isDown = false
    @State private var isTouched = false

    /// `height` is how loud the voice is, between 0 and 1. While it dictates, a touch gives `dictate` again: it is over.
    public init(
        _ gesture: Binding<VoiceGesture>, isDictating: Bool, height: Double, perform: @escaping (VoiceGesture.Outcome) -> Void
    ) {
        _gesture = gesture
        self.isDictating = isDictating
        self.height = height
        self.perform = perform
    }

    private var isHeld: Bool { gesture.phase == .holding }
    /// It stands out of its place, without pushing the rest.
    private var size: CGFloat { isHeld ? 58 : 44 }

    public var body: some View {
        symbol
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .contentShape(.circle)
            .glassEffect(.regular.tint(Palette.accent).interactive(), in: .circle)
            .background { if isHeld || isDictating { halo } }
            .frame(width: 44, height: 44)
            .animation(.smooth(duration: 0.15), value: size)
            .overlay(alignment: .bottom) { if isHeld { lock } }
            .gesture(touch)
            .task(id: isDown) {
                guard isDown else {
                    // After `onEnded`, unless iOS took the finger away without a word.
                    isTouched = false
                    return tell(gesture.lose())
                }
                guard (try? await Task.sleep(for: VoiceGesture.holdDelay)) != nil else { return }
                tell(gesture.hold())
            }
            .sensoryFeedback(trigger: gesture.phase) { old, new in
                if new == .holding { .impact(weight: .medium) } else if old == .holding { .impact(weight: .light) } else { nil }
            }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(label, bundle: .module))
            .accessibilityAction {
                gesture.press()
                tell(gesture.release())
            }
            .accessibilityActions {
                if !gesture.isRecording, !isDictating {
                    Button {
                        gesture.startLocked()
                        perform(.start)
                    } label: { Text("Enregistrer un vocal", bundle: .module) }
                }
            }
            .accessibilityIdentifier("microphone")
    }

    @ViewBuilder private var symbol: some View {
        if isDictating, !gesture.isLocked {
            Image(systemName: "stop.fill").font(.system(size: 17, weight: .semibold))
        } else {
            (gesture.isLocked ? Icon.send : .microphone).sized(24)
        }
    }

    private var label: LocalizedStringKey {
        gesture.isLocked ? "Envoyer le vocal" : isDictating ? "Arrêter la dictée" : "Dicter"
    }

    private var touch: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($isDown) { _, isDown, _ in isDown = true }
            .onChanged { value in
                if isTouched {
                    tell(gesture.move(x: value.translation.width, y: value.translation.height))
                } else {
                    isTouched = true
                    gesture.press()
                }
            }
            .onEnded { _ in
                isTouched = false
                tell(gesture.release())
            }
    }

    private func tell(_ outcome: VoiceGesture.Outcome?) {
        if let outcome { perform(outcome) }
    }

    /// It grows with the voice, or only gets brighter for those who want less motion.
    private var halo: some View {
        Circle()
            .fill(Palette.accent)
            .opacity(reduceMotion ? 0.5 * height : 0.4)
            .frame(width: size + (reduceMotion ? 20 : 44 * height), height: size + (reduceMotion ? 20 : 44 * height))
            .animation(.smooth(duration: 0.15), value: height)
            .allowsHitTesting(false)
    }

    /// Where to slide so that the recording goes on without the finger.
    private var lock: some View {
        VStack(spacing: 8) {
            Image(systemName: gesture.locking > 0.5 ? "lock.fill" : "lock.open.fill")
            Image(systemName: "chevron.up").opacity(1 - gesture.locking)
        }
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(Palette.text)
        .frame(width: 44, height: 76 - 24 * gesture.locking)
        .glassEffect(.regular, in: .capsule)
        .offset(y: -68 - 14 * gesture.locking)
        .opacity(1 - gesture.canceling)
        .allowsHitTesting(false)
        .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
        .accessibilityHidden(true)
    }
}
