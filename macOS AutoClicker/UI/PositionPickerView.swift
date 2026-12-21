//
//  PositionPickerView.swift
//  macOS AutoClicker
//
//  Click-on-image coordinate picker. Replaces PyQt6 ClickPositionPicker.
//  Displays a reference screenshot and lets the user click to set the
//  click target (x, y). A single SF-Symbol "scope" reticle marks the
//  selected point; position changes are undoable/redoable. Cancel on the
//  editor sheet still discards everything (edits live on the sheet's copy).
//

import SwiftUI
import AppKit

struct PositionPickerView: View {
    let image: NSImage
    @Binding var x: Int
    @Binding var y: Int
    /// U05: sub-rectangle (normalized 0...1) to watch instead of the whole image.
    @Binding var matchArea: MatchArea?
    /// Click-to-set-position is only meaningful for positional gestures.
    var positionEnabled = true
    /// Drag-to-draw the watch area is only meaningful for screen-match triggers.
    var areaEnabled = false
    @State private var dragArea: MatchArea?
    @State private var imageSize: CGSize = .zero
    @State private var displayedSize: CGSize = .zero
    /// Position history for Undo/Redo. Each entry is a previous (x, y).
    @State private var undoStack: [(x: Int, y: Int)] = []
    @State private var redoStack: [(x: Int, y: Int)] = []

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Button(action: undo) {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.borderless)
                .disabled(undoStack.isEmpty)
                .accessibilityLabel("Undo position change")
                .help("Undo the last click-position change")
                .accessibilityIdentifier("positionUndoButton")

                Button(action: redo) {
                    Image(systemName: "arrow.uturn.forward")
                }
                .buttonStyle(.borderless)
                .disabled(redoStack.isEmpty)
                .accessibilityLabel("Redo position change")
                .help("Redo a position change you just undid")
                .accessibilityIdentifier("positionRedoButton")

                Spacer()

                if areaEnabled {
                    Text(matchArea == nil ? "Watching the whole screenshot" : "Watching part of the screenshot")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.Text.secondary)
                        .accessibilityIdentifier("watchAreaStatus")
                    Button("Clear area") { matchArea = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .disabled(matchArea == nil)
                        .help("Go back to watching the whole screenshot")
                        .accessibilityIdentifier("clearWatchAreaButton")
                }

                if positionEnabled {
                    Text("x \(x)  ·  y \(y)")
                        .font(.caption.monospaced())
                        .foregroundStyle(DesignTokens.Text.secondary)
                        .help("Where the click will land, in pixels from the top-left corner of the screenshot")
                }
            }

            if areaEnabled {
                Text(positionEnabled
                     ? "Click to set where to click. Drag to watch only that part of the screenshot."
                     : "Drag on the screenshot to watch only that part.")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            imageArea
        }
    }

    private var imageArea: some View {
        GeometryReader { geo in
            ZStack {
                let fit = aspectFitSize(image.size, in: geo.size)
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: fit.width, height: fit.height)
                    .background(Color.black.opacity(0.05))
                    .overlay(areaOverlay)
                    .overlay(crosshairOverlay)
                    .contentShape(Rectangle())
                    .help("Your screenshot. Click anywhere on it to choose where this action clicks. The cross-hair shows the current spot.")
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard areaEnabled, travel(value) > DesignTokens.Spacing.s else { return }
                                dragArea = area(from: value.startLocation, to: value.location, in: fit)
                            }
                            .onEnded { value in
                                dragArea = nil
                                if travel(value) > DesignTokens.Spacing.s {
                                    if areaEnabled, let a = area(from: value.startLocation, to: value.location, in: fit),
                                       a.width > minAreaSide, a.height > minAreaSide {
                                        matchArea = a
                                    }
                                } else if positionEnabled {
                                    setPosition(at: value.location, fit: fit)
                                }
                            }
                    )
                    .accessibilityLabel(areaEnabled
                        ? "Reference screenshot. Click to set the click position, drag to choose the part to watch."
                        : "Reference screenshot. Click to set the click position.")
            }
            .onAppear {
                imageSize = image.size
                displayedSize = geo.size
            }
        }
        .aspectRatio(image.size.width / image.size.height, contentMode: .fit)
        .frame(maxHeight: 440)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.medium))
    }

    /// Smallest drawn watch-area side, as a fraction of the image.
    private let minAreaSide = 0.02

    private func travel(_ value: DragGesture.Value) -> CGFloat {
        hypot(value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
    }

    /// Normalized rectangle spanned by two points in the fitted image frame.
    private func area(from a: CGPoint, to b: CGPoint, in fit: CGSize) -> MatchArea? {
        guard fit.width > 0, fit.height > 0 else { return nil }
        func unit(_ v: CGFloat, _ side: CGFloat) -> Double { Double(min(max(v / side, 0), 1)) }
        let x0 = unit(min(a.x, b.x), fit.width), x1 = unit(max(a.x, b.x), fit.width)
        let y0 = unit(min(a.y, b.y), fit.height), y1 = unit(max(a.y, b.y), fit.height)
        return MatchArea(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private func setPosition(at loc: CGPoint, fit: CGSize) {
        guard imageSize.width > 0 else { return }
        let scaleX = imageSize.width / fit.width
        let scaleY = imageSize.height / fit.height
        // loc is relative to the image frame (top-left origin in SwiftUI).
        // Convert to image pixel coords.
        let imgX = Int(loc.x * scaleX)
        let imgY = Int(loc.y * scaleY)
        undoStack.append((x: x, y: y))
        redoStack.removeAll()
        x = max(0, min(Int(imageSize.width), imgX))
        y = max(0, min(Int(imageSize.height), imgY))
    }

    /// Outline of the watch area (being drawn, or saved).
    @ViewBuilder
    private var areaOverlay: some View {
        if let a = dragArea ?? matchArea {
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.accentColor.opacity(0.15))
                    .overlay(Rectangle().strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [5])))
                    .frame(width: a.width * geo.size.width, height: a.height * geo.size.height)
                    .offset(x: a.x * geo.size.width, y: a.y * geo.size.height)
                    .allowsHitTesting(false)
            }
        }
    }

    private func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append((x: x, y: y))
        x = prev.x
        y = prev.y
    }

    private func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append((x: x, y: y))
        x = next.x
        y = next.y
    }

    private func aspectFitSize(_ input: CGSize, in box: CGSize) -> CGSize {
        let scale = min(box.width / input.width, box.height / input.height)
        return CGSize(width: input.width * scale, height: input.height * scale)
    }

    /// Single precise reticle at the selected (x, y): the system "scope"
    /// symbol (macOS's own crosshair glyph), red with a soft white halo so it
    /// reads on any screenshot content.
    @ViewBuilder
    private var crosshairOverlay: some View {
        if positionEnabled && imageSize.width > 0 && imageSize.height > 0 {
            GeometryReader { geo in
                let fit = aspectFitSize(image.size, in: geo.size)
                let scaleX = fit.width / imageSize.width
                let scaleY = fit.height / imageSize.height
                let cx = CGFloat(x) * scaleX
                let cy = CGFloat(y) * scaleY
                Image(systemName: "scope")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(.red)
                    .shadow(color: .white.opacity(0.9), radius: 1.5)
                    .position(x: cx, y: cy)
                    .allowsHitTesting(false)
                    .help("Marks where the click will land. Click somewhere else on the picture to move it.")
            }
        }
    }
}
