import AppKit
import CoreText

/// Usage-bar and menu-bar ring rendering.
/// Geometry still carries the core reading (fill = used, empty = remaining,
/// tick = pace), while provider accents give Claude (terracotta) and Gemini
/// (periwinkle blue) an understated, appearance-aware identity on both light
/// and dark macOS surfaces.
enum Bar {
    enum Accent {
        /// Monochrome template (adapts automatically via macOS template tinting).
        case neutral
        /// Anthropic terracotta / clay (outer ring & primary Claude bars).
        case claude
        /// Warm amber gold (inner concentric ring & inner-ring Claude bar).
        case claudeInner
        /// Google Gemini periwinkle / cobalt blue (outer ring & primary Gemini bars).
        case gemini
        /// Cool sky cyan (inner concentric ring & inner-ring Gemini bar).
        case geminiInner

        fileprivate var isTemplate: Bool { self == .neutral }

        /// Paired tone-on-tone accent for the inner concentric ring.
        var inner: Accent {
            switch self {
            case .claude, .claudeInner: return .claudeInner
            case .gemini, .geminiInner: return .geminiInner
            case .neutral: return .neutral
            }
        }

        /// Refined, slightly muted brand hue tuned per macOS appearance.
        fileprivate func strokeColor(dark: Bool) -> NSColor {
            switch self {
            case .neutral:
                return NSColor.black
            case .claude:
                return dark
                    ? NSColor(srgbRed: 0.89, green: 0.51, blue: 0.36, alpha: 1) // #E3825C
                    : NSColor(srgbRed: 0.80, green: 0.40, blue: 0.25, alpha: 1) // #CC6640
            case .claudeInner:
                return dark
                    ? NSColor(srgbRed: 0.95, green: 0.71, blue: 0.43, alpha: 1) // #F2B46E
                    : NSColor(srgbRed: 0.88, green: 0.60, blue: 0.31, alpha: 1) // #E09850
            case .gemini:
                return dark
                    ? NSColor(srgbRed: 0.44, green: 0.65, blue: 1.00, alpha: 1) // #70A6FF
                    : NSColor(srgbRed: 0.24, green: 0.47, blue: 0.88, alpha: 1) // #3D78E0
            case .geminiInner:
                return dark
                    ? NSColor(srgbRed: 0.36, green: 0.82, blue: 0.93, alpha: 1) // #5CD0EE
                    : NSColor(srgbRed: 0.17, green: 0.65, blue: 0.78, alpha: 1) // #2BA5C8
            }
        }

        /// Neutral foreground ink for pace ticks and center glyphs.
        fileprivate func inkColor(dark: Bool) -> NSColor {
            switch self {
            case .neutral:
                return NSColor.black
            case .claude, .claudeInner, .gemini, .geminiInner:
                return dark ? NSColor.white : NSColor(white: 0.12, alpha: 1)
            }
        }
    }

    private static var isDarkDrawingAppearance: Bool {
        let match = NSAppearance.currentDrawing().bestMatch(
            from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]
        )
        return match == .darkAqua || match == .vibrantDark
    }

    /// Draw one horizontal bar into `rect` on the current graphics context.
    /// `used`/`pace` are 0...1.
    static func draw(in rect: CGRect, used: Double, pace: Double?, accent: Accent = .neutral) {
        let dark = isDarkDrawingAppearance
        let brand = accent.strokeColor(dark: dark)
        let ink = accent.inkColor(dark: dark)
        let h = rect.height
        let r = min(3, h / 2)

        // track (faint neutral)
        ink.withAlphaComponent(accent == .neutral ? 0.20 : 0.15).setFill()
        NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()

        // fill (used) — grows left→right, like Claude's native usage bars
        let u = CGFloat(max(0, min(1, used)))
        if u > 0 {
            let w = max(h, rect.width * u)              // keep a visible nub when tiny
            let fr = CGRect(x: rect.minX, y: rect.minY, width: w, height: h)
            brand.withAlphaComponent(0.92).setFill()
            NSBezierPath(roundedRect: fr, xRadius: r, yRadius: r).fill()
        }

        // pace tick — "where you should be by now". Pokes above/below the bar
        // so it reads as a separate marker without relying on color.
        if let pace, pace >= 0, pace <= 1 {
            let x = rect.minX + rect.width * CGFloat(pace)
            ink.withAlphaComponent(accent == .neutral ? 1.0 : 0.85).setFill()
            NSBezierPath(rect: CGRect(x: x - 0.75, y: rect.minY - 1.5, width: 1.5, height: h + 3)).fill()
        }
    }

    /// A single bar image (for dropdown rows). Uses a drawing handler so
    /// accented bars adapt live to light/dark menu appearances and Retina scale.
    static func image(
        used: Double,
        pace: Double?,
        width: CGFloat = 140,
        height: CGFloat = 9,
        accent: Accent = .neutral
    ) -> NSImage {
        // Vertical padding (3pt) lets the pace tick poke cleanly above/below
        // without clipping at the image edge.
        let padY: CGFloat = 2
        let size = NSSize(width: width, height: height + padY * 2)
        let img = NSImage(size: size, flipped: false) { _ in
            draw(in: CGRect(x: 0, y: padY, width: width, height: height), used: used, pace: pace, accent: accent)
            return true
        }
        img.isTemplate = accent.isTemplate
        return img
    }

    /// Compact ring for the menu bar (the window the ring setting picks, see
    /// RingChoice). Square footprint.
    /// Fill arc = used (grows clockwise from 12 o'clock); radial tick = pace
    /// ("where you should be by now" = elapsed fraction).
    /// `dimmed` fades the whole ring for a reading that has stopped updating,
    /// so an old number does not look like a live one at a glance.
    static func ringImage(
        used: Double,
        pace: Double?,
        dimmed: Bool = false,
        diameter: CGFloat = 17,
        lineWidth: CGFloat = 3,
        accent: Accent = .neutral
    ) -> NSImage {
        let size = diameter + 4                 // padding so the pace tick can poke out
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            let dark = isDarkDrawingAppearance
            let brand = accent.strokeColor(dark: dark)
            let ink = accent.inkColor(dark: dark)
            let fade: CGFloat = dimmed ? 0.4 : 1
            let c = NSPoint(x: size / 2, y: size / 2)
            let r = diameter / 2 - lineWidth / 2

            // track
            let track = NSBezierPath()
            track.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 360)
            track.lineWidth = lineWidth
            (accent == .neutral ? ink : brand).withAlphaComponent(0.24 * fade).setStroke()
            track.stroke()

            // used arc — start at top (90°), sweep clockwise
            let u = max(0, min(1, used))
            if u > 0 {
                let arc = NSBezierPath()
                arc.lineWidth = lineWidth
                arc.lineCapStyle = .round
                arc.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: 90 - CGFloat(u) * 360, clockwise: true)
                brand.withAlphaComponent(0.95 * fade).setStroke()
                arc.stroke()
            }

            // pace marker — radial tick at the elapsed-fraction position
            if let pace, pace >= 0, pace <= 1 {
                let a = (90 - Double(pace) * 360) * .pi / 180
                let inner = r - lineWidth / 2 - 1.0
                let outer = r + lineWidth / 2 + 1.0
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: c.x + CGFloat(cos(a)) * inner, y: c.y + CGFloat(sin(a)) * inner))
                tick.line(to: NSPoint(x: c.x + CGFloat(cos(a)) * outer, y: c.y + CGFloat(sin(a)) * outer))
                tick.lineWidth = 1.3
                tick.lineCapStyle = .round
                ink.withAlphaComponent((accent == .neutral ? 1.0 : 0.88) * fade).setStroke()
                tick.stroke()
            }
            return true
        }
        img.isTemplate = accent.isTemplate
        return img
    }

    /// Single-provider concentric double ring (Activity-ring style): outer =
    /// weekly limit, inner = secondary limit (Claude model bucket / 5h, or
    /// Gemini 5h). Omits center letters so the inner hole stays crisp.
    static func concentricRingImage(
        _ ring: ConcentricRing,
        accent: Accent,
        accessibilityDescription: String
    ) -> NSImage {
        let size = NSSize(width: 22, height: 22)
        let img = NSImage(size: size, flipped: false) { _ in
            drawConcentricRings(ring, center: NSPoint(x: size.width / 2, y: size.height / 2), accent: accent)
            return true
        }
        img.isTemplate = accent.isTemplate
        img.accessibilityDescription = accessibilityDescription
        return img
    }

    /// Two compact gauges side by side for dual-provider mode: Claude
    /// (terracotta / amber) on the left, Gemini (cobalt / cyan) on the right.
    /// Each side renders as either a concentric double ring (no center letter),
    /// a single ring ("C" / "G"), or a dashed "?" when unavailable.
    static func dualRingImage(
        claude: DualRingSlot,
        gemini: DualRingSlot,
        accessibilityDescription: String,
        diameter: CGFloat = 17,
        lineWidth: CGFloat = 2.6
    ) -> NSImage {
        let hasConcentric = isConcentric(claude) || isConcentric(gemini)
        let size = NSSize(width: 46, height: 22)
        let leftCenter = NSPoint(x: 10.75, y: size.height / 2)
        let rightCenter = NSPoint(x: size.width - 10.75, y: size.height / 2)
        let img = NSImage(size: size, flipped: false) { _ in
            drawDualSlot(
                claude, center: leftCenter, badge: "C", accent: .claude,
                diameter: diameter, lineWidth: lineWidth, matchConcentricRadius: hasConcentric
            )
            drawDualSlot(
                gemini, center: rightCenter, badge: "G", accent: .gemini,
                diameter: diameter, lineWidth: lineWidth, matchConcentricRadius: hasConcentric
            )
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = accessibilityDescription
        return img
    }

    private static func isConcentric(_ slot: DualRingSlot) -> Bool {
        if case .concentric = slot { return true }
        return false
    }

    private static func drawDualSlot(
        _ slot: DualRingSlot,
        center c: NSPoint,
        badge: String,
        accent: Accent,
        diameter: CGFloat,
        lineWidth: CGFloat,
        matchConcentricRadius: Bool
    ) {
        let dark = isDarkDrawingAppearance
        let brand = accent.strokeColor(dark: dark)
        let ink = accent.inkColor(dark: dark)
        let r = diameter / 2 - lineWidth / 2

        switch slot {
        case .concentric(let ring):
            drawConcentricRings(ring, center: c, accent: accent)

        case .ring(let ring):
            let fade: CGFloat = ring.dimmed ? 0.42 : 1

            let track = NSBezierPath()
            track.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 360)
            track.lineWidth = lineWidth
            brand.withAlphaComponent(0.24 * fade).setStroke()
            track.stroke()

            let u = max(0, min(1, ring.used / 100))
            if u > 0 {
                let arc = NSBezierPath()
                arc.lineWidth = lineWidth
                arc.lineCapStyle = .round
                arc.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: 90 - CGFloat(u) * 360, clockwise: true)
                brand.withAlphaComponent(0.96 * fade).setStroke()
                arc.stroke()
            }

            if let pace = ring.pace, pace >= 0, pace <= 1 {
                let a = (90 - Double(pace) * 360) * .pi / 180
                let inner = r - lineWidth / 2 - 0.55
                let outer = r + lineWidth / 2 + 1.0
                let tick = NSBezierPath()
                tick.move(to: NSPoint(x: c.x + CGFloat(cos(a)) * inner, y: c.y + CGFloat(sin(a)) * inner))
                tick.line(to: NSPoint(x: c.x + CGFloat(cos(a)) * outer, y: c.y + CGFloat(sin(a)) * outer))
                tick.lineWidth = 1.25
                tick.lineCapStyle = .round
                ink.withAlphaComponent(0.86 * fade).setStroke()
                tick.stroke()
            }

            drawCenteredGlyph(badge, at: c, fontSize: 7.2, weight: .semibold, color: ink.withAlphaComponent(0.82 * fade))

        case .unavailable:
            let unavailableRadius: CGFloat = matchConcentricRadius ? 8.3 : r
            let track = NSBezierPath()
            track.appendArc(withCenter: c, radius: unavailableRadius, startAngle: 0, endAngle: 360)
            track.lineWidth = 1.5
            let dash: [CGFloat] = [2.2, 2.0]
            track.setLineDash(dash, count: dash.count, phase: 0)
            brand.withAlphaComponent(0.48).setStroke()
            track.stroke()

            drawCenteredGlyph("?", at: c, fontSize: 8.2, weight: .semibold, color: ink.withAlphaComponent(0.78))
        }
    }

    /// Concentric double ring geometry tuned for a 22pt menu-bar slot:
    /// - Outer ring: diameter 19.0pt (radius 8.3, stroke 2.4 -> 7.1...9.5pt)
    /// - Clear gap:  1.3pt (5.8...7.1pt)
    /// - Inner ring: radius 4.7, stroke 2.2 -> 3.6...5.8pt (7.2pt open hole)
    /// Outer pace tick protrudes outward only (never enters the 1.3pt gap);
    /// inner pace tick stays strictly within the inner ring thickness.
    private static func drawConcentricRings(
        _ ring: ConcentricRing,
        center c: NSPoint,
        accent: Accent
    ) {
        let dark = isDarkDrawingAppearance
        let outerColor = accent.strokeColor(dark: dark)
        let innerColor = accent.inner.strokeColor(dark: dark)
        let ink = accent.inkColor(dark: dark)
        let fade: CGFloat = ring.dimmed ? 0.46 : 1

        let outerRadius: CGFloat = 8.3
        let outerWidth: CGFloat = 2.4
        let innerRadius: CGFloat = 4.7
        let innerWidth: CGFloat = 2.2

        // Outer layer
        switch ring.outer {
        case .value(let arc):
            drawRingArc(
                arc, center: c, radius: outerRadius, lineWidth: outerWidth,
                color: outerColor, trackAlpha: 0.24 * fade, arcAlpha: 0.96 * fade
            )
            if let pace = arc.pace, pace >= 0, pace <= 1 {
                let tickWidth: CGFloat = 1.2
                // Ink spans (outerRadius - outerWidth/2) = 7.1pt to 10.35pt (0.85pt outside outer edge).
                let startR = outerRadius - outerWidth / 2 + tickWidth / 2
                let endR = outerRadius + outerWidth / 2 + 0.25
                drawPaceTick(
                    at: pace, center: c, from: startR, to: endR,
                    lineWidth: tickWidth, color: ink.withAlphaComponent(0.90 * fade)
                )
            }
        case .missing:
            drawDashedTrack(
                center: c, radius: outerRadius, lineWidth: 1.5,
                dash: [2.2, 2.0], color: outerColor.withAlphaComponent(0.52 * fade)
            )
        }

        // Inner layer
        switch ring.inner {
        case .value(let arc):
            drawRingArc(
                arc, center: c, radius: innerRadius, lineWidth: innerWidth,
                color: innerColor, trackAlpha: 0.25 * fade, arcAlpha: 0.96 * fade
            )
            if let pace = arc.pace, pace >= 0, pace <= 1 {
                let tickWidth: CGFloat = 1.15
                // Outer edge stays flush with inner ring (5.8pt) so the 1.3pt moat stays clean;
                // inner tip pokes 0.45pt into the open center hole for crisp dark/light contrast.
                let startR = innerRadius - innerWidth / 2 + tickWidth / 2 - 0.45
                let endR = innerRadius + innerWidth / 2 - tickWidth / 2
                drawPaceTick(
                    at: pace, center: c, from: startR, to: endR,
                    lineWidth: tickWidth, color: ink.withAlphaComponent(0.92 * fade)
                )
            }
        case .missing:
            drawDashedTrack(
                center: c, radius: innerRadius, lineWidth: 1.35,
                dash: [1.8, 1.8], color: innerColor.withAlphaComponent(0.54 * fade)
            )
        }
    }

    private static func drawRingArc(
        _ arc: RingArc,
        center c: NSPoint,
        radius r: CGFloat,
        lineWidth: CGFloat,
        color: NSColor,
        trackAlpha: CGFloat,
        arcAlpha: CGFloat
    ) {
        let track = NSBezierPath()
        track.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 360)
        track.lineWidth = lineWidth
        color.withAlphaComponent(trackAlpha).setStroke()
        track.stroke()

        let u = max(0, min(1, arc.used / 100))
        if u > 0 {
            let path = NSBezierPath()
            path.lineWidth = lineWidth
            path.lineCapStyle = .round
            path.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: 90 - CGFloat(u) * 360, clockwise: true)
            color.withAlphaComponent(arcAlpha).setStroke()
            path.stroke()
        }
    }

    private static func drawDashedTrack(
        center c: NSPoint,
        radius r: CGFloat,
        lineWidth: CGFloat,
        dash: [CGFloat],
        color: NSColor
    ) {
        let track = NSBezierPath()
        track.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 360)
        track.lineWidth = lineWidth
        track.setLineDash(dash, count: dash.count, phase: 0)
        color.setStroke()
        track.stroke()
    }

    private static func drawPaceTick(
        at pace: Double,
        center c: NSPoint,
        from inner: CGFloat,
        to outer: CGFloat,
        lineWidth: CGFloat,
        color: NSColor
    ) {
        let a = (90 - Double(pace) * 360) * .pi / 180
        let tick = NSBezierPath()
        tick.move(to: NSPoint(x: c.x + CGFloat(cos(a)) * inner, y: c.y + CGFloat(sin(a)) * inner))
        tick.line(to: NSPoint(x: c.x + CGFloat(cos(a)) * outer, y: c.y + CGFloat(sin(a)) * outer))
        tick.lineWidth = lineWidth
        tick.lineCapStyle = .round
        color.setStroke()
        tick.stroke()
    }

    /// Optically centers a single glyph using its actual ink path bounds,
    /// avoiding vertical shift from font ascender/descender padding.
    private static func drawCenteredGlyph(
        _ text: String,
        at center: NSPoint,
        fontSize: CGFloat,
        weight: NSFont.Weight,
        color: NSColor
    ) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        let attr = NSAttributedString(
            string: text,
            attributes: [.font: font, .foregroundColor: color]
        )
        let line = CTLineCreateWithAttributedString(attr)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(
            x: center.x - (bounds.origin.x + bounds.width / 2),
            y: center.y - (bounds.origin.y + bounds.height / 2)
        )
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
