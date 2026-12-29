// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import UIKit
import ErgoLabKit

/// Draws the lettering of the signs of one detail piece (`SignLabel`) into a common picture, in the system font.
enum SignPainter {
    struct Lettering: @unchecked Sendable {          // (a CGImage does not change)
        let image: CGImage
        let mesh: MeshData
    }

    private static let black = UIColor(white: 0.08, alpha: 1), blue = UIColor(red: 0.05, green: 0.25, blue: 0.62, alpha: 1)
    private static let green = UIColor(red: 0.0, green: 0.42, blue: 0.24, alpha: 1), white = UIColor(white: 0.96, alpha: 1)
    /// (The colour of the plates, `ObjectPalette.Index.flowerYellow`.)
    private static let yellow = UIColor(red: 246 / 255, green: 214 / 255, blue: 60 / 255, alpha: 1)

    static func paint(_ labels: [SignLabel], tint: Double) -> Lettering? {
        let atlas = SignAtlas(labels)
        guard !atlas.cells.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let size = CGSize(width: SignAtlas.width, height: atlas.height)
        let picture = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for cell in atlas.cells {
                let box = CGRect(x: cell.x, y: cell.y, width: cell.width, height: cell.height)
                context.cgContext.saveGState()
                context.cgContext.clip(to: box.insetBy(dx: -1, dy: -1))
                draw(labels[cell.label], in: box, context.cgContext)
                context.cgContext.restoreGState()
            }
            // Evening light: as dark as the board around it.
            if tint < 1 {
                UIColor(white: 0, alpha: 1 - tint).setFill()
                context.cgContext.fill(CGRect(origin: .zero, size: size))
            }
        }
        return picture.cgImage.map { Lettering(image: $0, mesh: atlas.mesh) }
    }

    private static func draw(_ label: SignLabel, in box: CGRect, _ context: CGContext) {
        let ground: UIColor = label.style == .hiking || label.style == .townYellow ? yellow : white
        ground.setFill()
        context.fill(box.insetBy(dx: -1, dy: -1))
        switch label.style {
        case .hiking:
            let line = box.height / CGFloat(label.lines.count)
            for (i, text) in label.lines.enumerated() {
                let row = CGRect(x: box.minX, y: box.minY + CGFloat(i) * line, width: box.width, height: line).insetBy(dx: line * 0.25, dy: 0)
                let used = write(text.trailing, in: row, size: line * 0.72, weight: .medium, colour: black, alignment: .right)
                write(text.text, in: CGRect(x: row.minX, y: row.minY, width: row.width - used - (used > 0 ? line * 0.4 : 0), height: row.height), size: line * 0.78,
                      weight: .bold, colour: black)
            }
        case .town, .townYellow:
            let edge = box.height * 0.07
            (label.style == .town ? blue : black).setStroke()
            context.stroke(box.insetBy(dx: edge * 0.9, dy: edge * 0.9), width: edge)
            let inner = box.insetBy(dx: edge * 2.6, dy: edge * 2), line = inner.height / CGFloat(label.lines.count)
            for (i, text) in label.lines.enumerated() {
                write(text.text, in: CGRect(x: inner.minX, y: inner.minY + CGFloat(i) * line, width: inner.width, height: line), size: min(line * 0.8, box.height * 0.42),
                      weight: .semibold, colour: black, alignment: .center)
            }
        case .road:
            let edge: CGFloat = 6
            blue.setStroke()
            context.stroke(box.insetBy(dx: edge, dy: edge), width: edge)
            var inner = box.insetBy(dx: edge * 2.6, dy: edge * 2.2)
            // The arrow stands on the side it points to; straight on, on the left.
            if let arrow = label.arrow {
                let size = min(inner.height, 90), isRight = arrow > 0.45
                let centre = CGPoint(x: isRight ? inner.maxX - size / 2 : inner.minX + size / 2, y: inner.midY)
                drawArrow(at: centre, size: size * 0.8, angle: CGFloat(arrow), context)
                inner = CGRect(x: isRight ? inner.minX : inner.minX + size + 8, y: inner.minY, width: inner.width - size - 8, height: inner.height)
            }
            if !label.ref.isEmpty {
                let height = inner.height * 0.34 / (0.34 + CGFloat(label.lines.count) * 0.34)
                let font = UIFont.systemFont(ofSize: height * 0.72, weight: .bold)
                let text = label.ref.replacingOccurrences(of: ";", with: " ")
                let width = min((text as NSString).size(withAttributes: [.font: font]).width + height * 0.6, inner.width)
                let shield = CGRect(x: inner.minX, y: inner.minY, width: width, height: height * 0.9)
                blue.setFill()
                UIBezierPath(roundedRect: shield, cornerRadius: height * 0.15).fill()
                write(text, in: shield, size: height * 0.68, weight: .bold, colour: white, alignment: .center)
                inner = CGRect(x: inner.minX, y: inner.minY + height, width: inner.width, height: inner.height - height)
            }
            let line = inner.height / CGFloat(max(label.lines.count, 1))
            for (i, text) in label.lines.enumerated() {
                var row = CGRect(x: inner.minX, y: inner.minY + CGFloat(i) * line, width: inner.width, height: line)
                if text.isLocal {
                    green.setFill()
                    UIBezierPath(roundedRect: row.insetBy(dx: 0, dy: line * 0.06), cornerRadius: line * 0.12).fill()
                    row = row.insetBy(dx: line * 0.15, dy: 0)
                }
                write(text.text, in: row, size: line * 0.72, weight: .semibold, colour: text.isLocal ? white : black)
            }
        }
    }

    /// One line of text, made smaller until it fits. Returns its width.
    @discardableResult
    private static func write(_ text: String, in box: CGRect, size: CGFloat, weight: UIFont.Weight, colour: UIColor, alignment: NSTextAlignment = .left) -> CGFloat {
        guard !text.isEmpty, box.width > 4 else { return 0 }
        let string = text as NSString
        var font = UIFont.systemFont(ofSize: size, weight: weight)
        var measured = string.size(withAttributes: [.font: font])
        if measured.width > box.width {
            font = UIFont.systemFont(ofSize: max(size * box.width / measured.width * 0.98, 6), weight: weight)
            measured = string.size(withAttributes: [.font: font])
        }
        let x = alignment == .right ? box.maxX - measured.width : (alignment == .center ? box.midX - measured.width / 2 : box.minX)
        string.draw(at: CGPoint(x: x, y: box.midY - measured.height / 2), withAttributes: [.font: font, .foregroundColor: colour])
        return measured.width
    }

    private static func drawArrow(at centre: CGPoint, size: CGFloat, angle: CGFloat, _ context: CGContext) {
        context.saveGState()
        context.translateBy(x: centre.x, y: centre.y)
        context.rotate(by: angle)
        let path = UIBezierPath()
        let half = size / 2
        for (i, p) in [(0, -half), (half * 0.7, -half * 0.2), (half * 0.24, -half * 0.2), (half * 0.24, half), (-half * 0.24, half), (-half * 0.24, -half * 0.2),
                       (-half * 0.7, -half * 0.2)].enumerated() {
            if i == 0 { path.move(to: CGPoint(x: p.0, y: p.1)) } else { path.addLine(to: CGPoint(x: p.0, y: p.1)) }
        }
        path.close()
        black.setFill()
        path.fill()
        context.restoreGState()
    }
}
