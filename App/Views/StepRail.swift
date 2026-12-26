// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import ErgoLabKit

/// A column with one button per stop (like the quick-pick columns on a NordicTrack console), highest stop at the
/// top. Not all stops fit on the screen, so the column scrolls; it opens on the current value. The current value is
/// the filled button; when the rider picked something other than the workout's target, the target is an outlined
/// button.
struct StepRail: View {
    let title: String
    let unit: String
    let stops: [Double]
    /// What the treadmill reports, or the last value asked for.
    let current: Double?
    /// The workout's target for this segment, if it has one.
    var target: Double?
    /// Where the column opens when nothing is selected (for example the power being ridden); the top is used otherwise.
    var scrollAnchor: Double?
    var tint: Color = .accentColor
    var width: CGFloat = 56
    var buttonHeight: CGFloat = 44
    let format: (Double) -> String
    let onSelect: (Double) -> Void

    /// The button that was just pressed, shown as selected until the treadmill reports it (or a moment has passed).
    @State private var pendingIndex: Int?

    private var currentIndex: Int? { current.flatMap { QuickSteps.nearestIndex(of: $0, in: stops) } }
    private var targetIndex: Int? { target.flatMap { QuickSteps.nearestIndex(of: $0, in: stops) } }
    private var highlighted: Int? { pendingIndex ?? currentIndex }

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(stops.enumerated().reversed()), id: \.offset) { entry in
                            stopButton(index: entry.offset, value: entry.element)
                                .id(entry.offset)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .mask(fade)
                .onAppear {
                    let anchorIndex = scrollAnchor.flatMap { QuickSteps.nearestIndex(of: $0, in: stops) }
                    proxy.scrollTo(highlighted ?? anchorIndex ?? 0, anchor: .center)
                }
                .onChange(of: highlighted) { _, index in
                    guard let index else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(index, anchor: .center) }
                }
            }
            .frame(maxHeight: .infinity)
            Text(unit).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(width: width)
        .onChange(of: current) { _, _ in
            if let pending = pendingIndex, pending == currentIndex { pendingIndex = nil }
        }
        .sensoryFeedback(.selection, trigger: pendingIndex)
    }

    private func stopButton(index: Int, value: Double) -> some View {
        let isSelected = index == highlighted
        let isTarget = index == targetIndex && !isSelected
        return Button {
            pendingIndex = index
            onSelect(value)
            Task {
                try? await Task.sleep(for: .seconds(Tuning.pendingPressSeconds))
                if pendingIndex == index { pendingIndex = nil }
            }
        } label: {
            Text(format(value))
                .font(.system(size: min(22, buttonHeight * 0.5), weight: isSelected ? .bold : .medium, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: buttonHeight)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background(isSelected ? tint : Color.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
                .overlay { if isTarget { RoundedRectangle(cornerRadius: 12).strokeBorder(tint, lineWidth: 3) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) \(format(value)) \(unit)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Soft edges at the top and bottom hint that there are more buttons to scroll to.
    private var fade: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                               .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }
}
