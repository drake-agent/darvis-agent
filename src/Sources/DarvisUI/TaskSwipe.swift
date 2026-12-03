import SwiftUI

package enum TaskSwipe {
    package static let maxStretch: CGFloat = 0.05
    package static let stretchTravel: CGFloat = 180
    package static let decideDistance: CGFloat = 8
    package static let horizontalRatio: CGFloat = 2
    package static let commitDistance: CGFloat = 70
    package static let snap = Animation.smooth(duration: 0.18)

    package enum Phase: Sendable, Equatable { case began, changed, ended, cancelled, other }

    package struct Sample: Sendable, Equatable {
        package var dx: CGFloat
        package var dy: CGFloat
        package var phase: Phase
        package var momentum: Bool
        package var precise: Bool
        package init(dx: CGFloat, dy: CGFloat, phase: Phase, momentum: Bool = false, precise: Bool = true) {
            self.dx = dx; self.dy = dy; self.phase = phase; self.momentum = momentum; self.precise = precise
        }
    }

    package struct Output: Sendable, Equatable {
        package var consumed = false
        package var stretch: CGFloat?
        package var release: Int?
    }

    package static func stretch(for travel: CGFloat) -> CGFloat {
        let amount = maxStretch * CGFloat(tanh(Double(abs(travel) / stretchTravel)))
        return travel < 0 ? -amount : amount
    }

    package static func step(for travel: CGFloat) -> Int {
        abs(travel) < commitDistance ? 0 : (travel < 0 ? 1 : -1)
    }

    package struct Tracker: Sendable {
        package enum Axis: Sendable { case horizontal, vertical }
        package private(set) var axis: Axis?
        package private(set) var travel: CGPoint = .zero
        package private(set) var swallowsMomentum = false
        package init() {}

        package mutating func feed(_ sample: Sample) -> Output {
            guard sample.precise else { return Output() }
            if sample.momentum {
                let swallow = swallowsMomentum
                if sample.phase == .ended || sample.phase == .cancelled { swallowsMomentum = false }
                return Output(consumed: swallow)
            }
            switch sample.phase {
            case .began, .changed:
                if sample.phase == .began { axis = nil; travel = .zero; swallowsMomentum = false }
                travel.x += sample.dx; travel.y += sample.dy
                if axis == nil, hypot(travel.x, travel.y) >= decideDistance {
                    axis = abs(travel.x) >= horizontalRatio * abs(travel.y) ? .horizontal : .vertical
                }
                guard axis == .horizontal else { return Output() }
                return Output(consumed: true, stretch: TaskSwipe.stretch(for: travel.x))
            case .ended, .cancelled:
                defer { axis = nil; travel = .zero }
                guard axis == .horizontal else { return Output() }
                swallowsMomentum = true
                return Output(consumed: true, stretch: 0, release: sample.phase == .ended ? step(for: travel.x) : 0)
            case .other:
                return Output(consumed: axis == .horizontal)
            }
        }
    }
}
