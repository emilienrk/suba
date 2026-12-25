import SubaCore
import SwiftUI

/// How far a file is, around the cross that stops it. Nothing while nothing moves.
public struct TransferRing: View {
    private let state: Transfer.State
    private let stop: (() -> Void)?

    /// Without `stop`, it only shows.
    public init(_ state: Transfer.State, stop: (() -> Void)? = nil) {
        self.state = state
        self.stop = stop
    }

    public var body: some View {
        switch state {
        case .idle: EmptyView()
        case .waiting, .moving:
            if let stop {
                Button(action: stop) { ring }.buttonStyle(.plain).accessibilityLabel(Text("Annuler", bundle: .module)).accessibilityValue(value)
            } else {
                ring.accessibilityElement(children: .ignore).accessibilityLabel(Text("En cours", bundle: .module)).accessibilityValue(value)
            }
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.white)
                .frame(width: Touch.size, height: Touch.size)
                .background(.black.opacity(0.55), in: .circle)
                .accessibilityHidden(true)
        }
    }

    private var fraction: Double {
        if case .moving(let fraction) = state { fraction } else { 0 }
    }

    private var value: Text { Text(fraction, format: .percent.precision(.fractionLength(0))) }

    private var ring: some View {
        Image(systemName: stop == nil ? "arrow.up" : "xmark")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: Touch.size, height: Touch.size)
            .background(.black.opacity(0.55), in: .circle)
            .overlay {
                Circle()
                    .trim(from: 0, to: max(fraction, 0.03))
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(4)
                    .animation(.linear(duration: 0.25), value: fraction)
            }
            .contentShape(.circle)
    }
}

extension View {
    /// Over a picture or an album: how its file goes. The size does not change.
    public func transfer(_ transfer: Transfer, stop: (() -> Void)? = nil) -> some View {
        overlay { TransferRing(transfer.state, stop: stop) }
    }
}
