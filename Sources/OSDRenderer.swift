import UIKit

// MARK: - Общая раскладка OSD (экран и запись используют одну и ту же)

struct OSDLayout {
    static let tapeWidth: CGFloat = 84

    let canvas: CGSize
    let recDot: CGRect
    let recLabel: CGRect
    let attitudeLabel: CGRect
    let batteryLabel: CGRect
    let batteryIcon: CGRect
    let gpsLabel: CGRect
    let signalBars: CGRect
    let speedTape: CGRect
    let altTape: CGRect
    let speedCaption: CGRect
    let altCaption: CGRect
    let speedWarning: CGRect
    let horizon: CGRect
    let info: CGRect
    let controls: CGRect

    /// size — размер рамки видео (16:9) в пунктах. Safe area не учитывается:
    /// OSD привязан к кадру видео, а не к экрану.
    init(size: CGSize) {
        let W = size.width
        let H = size.height
        let left: CGFloat = 20
        let right = W - 20
        let top: CGFloat = 10
        let bottom = H - 12

        let recDot = CGRect(x: left, y: top + 5, width: 12, height: 12)
        let recLabel = CGRect(x: left + 20, y: top, width: 130, height: 22)
        let attitude = CGRect(x: W / 2 - 90, y: top, width: 180, height: 22)
        let batteryLabel = CGRect(x: right - 44, y: top, width: 44, height: 22)
        let batteryIcon = CGRect(x: batteryLabel.minX - 32, y: top + 4, width: 28, height: 14)
        let gpsLabel = CGRect(x: batteryIcon.minX - 8 - 66, y: top, width: 66, height: 22)
        let signal = CGRect(x: gpsLabel.minX - 24, y: top + 4, width: 20, height: 14)

        let tapeW = OSDLayout.tapeWidth
        let tapeH = min(230, H - 150)
        let midY = H / 2
        let speedTape = CGRect(x: left, y: midY - tapeH / 2, width: tapeW, height: tapeH)
        let altTape = CGRect(x: right - tapeW, y: midY - tapeH / 2, width: tapeW, height: tapeH)
        let speedCaption = CGRect(x: speedTape.minX, y: speedTape.minY - 20, width: tapeW, height: 16)
        let altCaption = CGRect(x: altTape.minX, y: altTape.minY - 20, width: tapeW, height: 16)
        let speedWarning = CGRect(x: speedTape.minX - 10, y: speedTape.maxY + 4, width: tapeW + 20, height: 18)

        let halfW = min(W / 2 - speedTape.maxX, altTape.minX - W / 2) - 8
        let hh = max(100, H - 160)
        let horizon = CGRect(x: W / 2 - max(60, halfW),
                             y: H / 2 - hh / 2,
                             width: max(120, halfW * 2),
                             height: hh)

        let info = CGRect(x: left, y: bottom - 14, width: 240, height: 14)
        let controlsW: CGFloat = 220
        let controlsH: CGFloat = 64
        let controls = CGRect(x: (W - controlsW) / 2, y: bottom - controlsH, width: controlsW, height: controlsH)

        self.canvas = size
        self.recDot = recDot
        self.recLabel = recLabel
        self.attitudeLabel = attitude
        self.batteryLabel = batteryLabel
        self.batteryIcon = batteryIcon
        self.gpsLabel = gpsLabel
        self.signalBars = signal
        self.speedTape = speedTape
        self.altTape = altTape
        self.speedCaption = speedCaption
        self.altCaption = altCaption
        self.speedWarning = speedWarning
        self.horizon = horizon
        self.info = info
        self.controls = controls
    }
}

// MARK: - Рендер OSD в кадр видео (фоновый поток)

/// Хранит последнее состояние OSD (обновляется с главного потока)
/// и рисует его через Core Graphics прямо в пиксельный буфер кадра.
final class OSDRenderer {

    private struct State {
        var canvas = CGSize(width: 693, height: 390)
        var roll = 0.0                 // радианы
        var pitchDeg = 0.0
        var status = TelemetryStatus()
        var color = UIColor(red: 0.25, green: 1.0, blue: 0.35, alpha: 1)
        var info = ""
        var infoVisible = true
    }

    private let lock = NSLock()
    private var state = State()

    // Сглаживание шкал (под lock)
    private var shownSpeed = 0.0
    private var shownAlt = 0.0
    private var needsSnap = true

    // Ресурсы рисования
    private let shadowColor = UIColor.black.withAlphaComponent(0.85)
    private let redColor = UIColor(red: 1.0, green: 0.231, blue: 0.188, alpha: 1)
    private let orangeColor = UIColor(red: 1.0, green: 0.584, blue: 0.0, alpha: 1)
    private let fontCaption = HUDStyle.font(11, .semibold)
    private let fontRec = HUDStyle.font(15, .semibold)
    private let fontSmall = HUDStyle.font(12, .semibold)
    private let fontInfo = HUDStyle.font(10, .medium)
    private let fontTapeLabel = HUDStyle.font(11, .medium)
    private let fontTapeValue = HUDStyle.font(17, .bold)
    private let fontLadder = UIFont(name: "Menlo-Bold", size: 12) ?? HUDStyle.font(12, .bold)
    private let fadeGradient: CGGradient?

    init() {
        let colors = [
            UIColor(white: 0, alpha: 0).cgColor,
            UIColor(white: 0, alpha: 1).cgColor,
            UIColor(white: 0, alpha: 1).cgColor,
            UIColor(white: 0, alpha: 0).cgColor
        ] as CFArray
        fadeGradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                                  colors: colors,
                                  locations: [0, 0.2, 0.8, 1])
    }

    // MARK: Обновление состояния (любой поток)

    func setCanvas(_ size: CGSize) {
        guard size.width > 10, size.height > 10 else { return }
        lock.lock(); state.canvas = size; lock.unlock()
    }

    func setAttitude(roll: Double, pitchDeg: Double) {
        lock.lock(); state.roll = roll; state.pitchDeg = pitchDeg; lock.unlock()
    }

    func setStatus(_ status: TelemetryStatus) {
        lock.lock(); state.status = status; lock.unlock()
    }

    func setColor(_ color: UIColor) {
        lock.lock(); state.color = color; lock.unlock()
    }

    func setInfo(_ text: String, visible: Bool) {
        lock.lock(); state.info = text; state.infoVisible = visible; lock.unlock()
    }

    /// Вызывается при старте записи: шкалы сразу встают на текущие значения.
    func resetSmoothing() {
        lock.lock(); needsSnap = true; lock.unlock()
    }

    static func formatElapsed(_ elapsed: TimeInterval) -> String {
        let total = max(0, Int(elapsed))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%02d:%02d", m, s)
    }

    // MARK: Рисование

    /// ctx — контекст поверх BGRA-буфера кадра (начало координат внизу слева).
    func draw(in ctx: CGContext, pixelSize: CGSize, elapsed: TimeInterval) {
        lock.lock()
        let s = state
        if needsSnap {
            shownSpeed = s.status.speedKmh ?? 0
            shownAlt = s.status.altitude ?? 0
            needsSnap = false
        } else {
            shownSpeed = OSDRenderer.smooth(shownSpeed, toward: s.status.speedKmh)
            shownAlt = OSDRenderer.smooth(shownAlt, toward: s.status.altitude)
        }
        let speedShown = shownSpeed
        let altShown = shownAlt
        lock.unlock()

        let L = OSDLayout(size: s.canvas)
        let color = s.color

        ctx.saveGState()
        // Система координат UIKit в пунктах «рамки видео»: начало слева сверху.
        ctx.translateBy(x: 0, y: pixelSize.height)
        ctx.scaleBy(x: pixelSize.width / s.canvas.width, y: -pixelSize.height / s.canvas.height)
        ctx.setShouldSmoothFonts(false)
        ctx.setAllowsAntialiasing(true)
        UIGraphicsPushContext(ctx)

        drawHorizon(ctx, rect: L.horizon, roll: s.roll, pitchDeg: s.pitchDeg, color: color)
        drawCrosshair(ctx, canvas: s.canvas, color: color)

        drawTape(ctx, rect: L.speedTape, isLeft: true,
                 majorStep: 10, minorStep: 5, ppu: 3, minValue: 0, valueFormat: "%.0f",
                 shown: speedShown, target: s.status.speedKmh, color: color)
        drawTape(ctx, rect: L.altTape, isLeft: false,
                 majorStep: 5, minorStep: 1, ppu: 7, minValue: nil, valueFormat: "%.1f",
                 shown: altShown, target: s.status.altitude, color: color)

        drawLabel("KM/H", in: L.speedCaption, font: fontCaption, color: color, alignment: .center)
        let altText: String
        switch s.status.altitudeSource {
        case .barometer: altText = "ALT M BARO"
        case .gps: altText = "ALT M GPS"
        case .none: altText = "ALT M"
        }
        drawLabel(altText, in: L.altCaption, font: fontCaption, color: color, alignment: .center)

        let warning: String
        switch s.status.gps {
        case .locked: warning = ""
        case .searching: warning = "NO GPS FIX"
        case .denied: warning = "GPS OFF"
        }
        drawLabel(warning, in: L.speedWarning, font: fontSmall, color: orangeColor, alignment: .center)

        // Индикатор записи (мигает по времени кадров)
        let phase = elapsed.truncatingRemainder(dividingBy: 1.0)
        let tri = phase < 0.5 ? phase * 2 : (1 - phase) * 2
        ctx.saveGState()
        ctx.setAlpha(CGFloat(1 - 0.9 * tri))
        redColor.setFill()
        UIBezierPath(ovalIn: L.recDot).fill()
        ctx.restoreGState()
        drawLabel("REC " + OSDRenderer.formatElapsed(elapsed), in: L.recLabel,
                  font: fontRec, color: color, alignment: .left)

        // Верхняя панель
        let r = Int((s.roll * 180 / Double.pi).rounded())
        let p = Int(s.pitchDeg.rounded())
        drawLabel(String(format: "R%+03ld° P%+03ld°", r, p), in: L.attitudeLabel,
                  font: fontSmall, color: color, alignment: .center)

        let gpsText: String
        switch s.status.gps {
        case .locked: gpsText = "GPS"
        case .searching: gpsText = "NO GPS"
        case .denied: gpsText = "GPS OFF"
        }
        drawLabel(gpsText, in: L.gpsLabel, font: fontSmall, color: color, alignment: .right)
        drawSignal(ctx, rect: L.signalBars, bars: s.status.gpsBars, color: color)

        let lowBattery = (s.status.batteryLevel ?? 1) <= 0.2 && !s.status.isCharging
        let batteryText: String
        if let level = s.status.batteryLevel {
            batteryText = "\(Int((level * 100).rounded()))%"
        } else {
            batteryText = "--%"
        }
        drawLabel(batteryText, in: L.batteryLabel, font: fontSmall,
                  color: lowBattery ? redColor : color, alignment: .right)
        drawBattery(ctx, rect: L.batteryIcon, level: s.status.batteryLevel,
                    charging: s.status.isCharging, color: color)

        if s.infoVisible {
            drawLabel(s.info, in: L.info, font: fontInfo, color: color, alignment: .left)
        }

        UIGraphicsPopContext()
        ctx.restoreGState()
    }

    private static func smooth(_ current: Double, toward goal: Double?) -> Double {
        guard let goal = goal else { return current }
        let delta = goal - current
        return abs(delta) > 0.002 ? current + delta * 0.25 : goal
    }

    // MARK: Помощники

    /// Сначала тёмная копия со смещением вниз (имитация тени), затем сам элемент.
    private func shadowed(_ ctx: CGContext, _ draw: (_ isShadow: Bool) -> Void) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: 1)
        draw(true)
        ctx.restoreGState()
        draw(false)
    }

    private func drawLabel(_ text: String, in rect: CGRect, font: UIFont,
                           color: UIColor, alignment: NSTextAlignment) {
        guard !text.isEmpty else { return }
        let ns = text as NSString
        let size = ns.size(withAttributes: [.font: font])
        let x: CGFloat
        switch alignment {
        case .center: x = rect.midX - size.width / 2
        case .right: x = rect.maxX - size.width
        default: x = rect.minX
        }
        let y = rect.midY - size.height / 2
        ns.draw(at: CGPoint(x: x, y: y + 1),
                withAttributes: [.font: font, .foregroundColor: shadowColor])
        ns.draw(at: CGPoint(x: x, y: y),
                withAttributes: [.font: font, .foregroundColor: color])
    }

    // MARK: Прицел

    private func drawCrosshair(_ ctx: CGContext, canvas: CGSize, color: UIColor) {
        ctx.saveGState()
        ctx.translateBy(x: canvas.width / 2, y: canvas.height / 2)
        shadowed(ctx) { shadow in
            let path = UIBezierPath(arcCenter: .zero, radius: 7, startAngle: 0,
                                    endAngle: .pi * 2, clockwise: true)
            path.move(to: CGPoint(x: -36, y: 0)); path.addLine(to: CGPoint(x: -15, y: 0))
            path.move(to: CGPoint(x: 15, y: 0)); path.addLine(to: CGPoint(x: 36, y: 0))
            path.move(to: CGPoint(x: 0, y: 15)); path.addLine(to: CGPoint(x: 0, y: 25))
            path.lineWidth = 2
            path.lineCapStyle = .round
            (shadow ? shadowColor : color).setStroke()
            path.stroke()
        }
        ctx.restoreGState()
    }

    // MARK: Горизонт

    private func drawHorizon(_ ctx: CGContext, rect: CGRect, roll: Double,
                             pitchDeg: Double, color: UIColor) {
        let ppd: CGFloat = 9
        let pitch = CGFloat(max(-45.0, min(45.0, pitchDeg)))
        let shift = pitch * ppd
        let reach = hypot(rect.width, rect.height) / 2 + 24

        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.translateBy(x: rect.midX, y: rect.midY)
        ctx.rotate(by: CGFloat(-roll))
        ctx.translateBy(x: 0, y: shift)

        // Видимые ступени лесенки
        var rungs: [(degrees: Int, sign: CGFloat, y: CGFloat)] = []
        for step in 1...6 {
            for sign: CGFloat in [1, -1] {
                let y = -sign * CGFloat(step * 10) * ppd
                if abs(y + shift) <= reach {
                    rungs.append((step * 10, sign, y))
                }
            }
        }

        shadowed(ctx) { shadow in
            let c = shadow ? shadowColor : color

            let horizon = UIBezierPath()
            horizon.move(to: CGPoint(x: -320, y: 0)); horizon.addLine(to: CGPoint(x: -48, y: 0))
            horizon.move(to: CGPoint(x: 48, y: 0)); horizon.addLine(to: CGPoint(x: 320, y: 0))
            horizon.lineWidth = 2.5
            horizon.lineCapStyle = .round
            horizon.lineJoinStyle = .round
            c.setStroke()
            horizon.stroke()

            let solid = UIBezierPath()
            let dashed = UIBezierPath()
            for rung in rungs {
                let path = rung.sign > 0 ? solid : dashed
                let tick: CGFloat = rung.sign > 0 ? 8 : -8
                let y = rung.y
                path.move(to: CGPoint(x: -64, y: y + tick))
                path.addLine(to: CGPoint(x: -64, y: y))
                path.addLine(to: CGPoint(x: -24, y: y))
                path.move(to: CGPoint(x: 24, y: y))
                path.addLine(to: CGPoint(x: 64, y: y))
                path.addLine(to: CGPoint(x: 64, y: y + tick))
            }
            for path in [solid, dashed] {
                path.lineWidth = 1.8
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
            }
            dashed.setLineDash([5, 4], count: 2, phase: 0)
            c.setStroke()
            solid.stroke()
            dashed.stroke()

            let attrs: [NSAttributedString.Key: Any] = [.font: fontLadder, .foregroundColor: c]
            for rung in rungs {
                let text = "\(rung.degrees)" as NSString
                let size = text.size(withAttributes: attrs)
                let ty = rung.y - size.height / 2
                text.draw(at: CGPoint(x: -68 - size.width, y: ty), withAttributes: attrs)
                text.draw(at: CGPoint(x: 68, y: ty), withAttributes: attrs)
            }
        }
        ctx.restoreGState()
    }

    // MARK: Шкалы

    private func drawTape(_ ctx: CGContext, rect: CGRect, isLeft: Bool,
                          majorStep: Double, minorStep: Double, ppu: CGFloat,
                          minValue: Double?, valueFormat: String,
                          shown: Double, target: Double?, color: UIColor) {
        let w = rect.width
        let h = rect.height
        let midY = h / 2
        let baseX: CGFloat = isLeft ? w - 2 : 2
        let dir: CGFloat = isLeft ? -1 : 1
        let full = CGRect(x: 0, y: 0, width: w, height: h)

        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.clip(to: full)
        ctx.beginTransparencyLayer(in: full, auxiliaryInfo: nil)

        // Засечки и подписи
        let ticks = UIBezierPath()
        ticks.lineWidth = 1.5
        ticks.lineCapStyle = .round
        var labels: [(text: String, origin: CGPoint)] = []
        let measureAttrs: [NSAttributedString.Key: Any] = [.font: fontTapeLabel]

        let half = Double(midY / ppu) + minorStep * 2
        let first = Int(floor((shown - half) / minorStep))
        let last = Int(ceil((shown + half) / minorStep))
        let majorEvery = max(1, Int((majorStep / minorStep).rounded()))
        if first <= last {
            for n in first...last {
                let value = Double(n) * minorStep
                if let minimum = minValue, value < minimum - 0.0001 { continue }
                let y = midY - CGFloat(value - shown) * ppu
                let isMajor = n % majorEvery == 0
                let length: CGFloat = isMajor ? 12 : 6
                ticks.move(to: CGPoint(x: baseX, y: y))
                ticks.addLine(to: CGPoint(x: baseX + dir * length, y: y))
                if isMajor {
                    let text = String(format: "%.0f", value)
                    let size = (text as NSString).size(withAttributes: measureAttrs)
                    let anchor = baseX + dir * (length + 5)
                    let x = isLeft ? anchor - size.width : anchor
                    labels.append((text, CGPoint(x: x, y: y - size.height / 2)))
                }
            }
        }

        shadowed(ctx) { shadow in
            let c = shadow ? shadowColor : color
            c.setStroke()
            ticks.stroke()
            let attrs: [NSAttributedString.Key: Any] = [.font: fontTapeLabel, .foregroundColor: c]
            for label in labels {
                (label.text as NSString).draw(at: label.origin, withAttributes: attrs)
            }
        }

        // Рамка текущего значения с указателем
        func X(_ x: CGFloat) -> CGFloat { return isLeft ? x : w - x }
        let boxH: CGFloat = 28
        let top = midY - boxH / 2
        let bottom = midY + boxH / 2
        let notch: CGFloat = 14
        let bodyEnd = w - notch - 2
        let box = UIBezierPath()
        box.move(to: CGPoint(x: X(0), y: top))
        box.addLine(to: CGPoint(x: X(bodyEnd), y: top))
        box.addLine(to: CGPoint(x: X(bodyEnd), y: midY - 7))
        box.addLine(to: CGPoint(x: X(w - 2), y: midY))
        box.addLine(to: CGPoint(x: X(bodyEnd), y: midY + 7))
        box.addLine(to: CGPoint(x: X(bodyEnd), y: bottom))
        box.addLine(to: CGPoint(x: X(0), y: bottom))
        box.close()
        box.lineWidth = 1.5
        box.lineJoinStyle = .round

        UIColor.black.withAlphaComponent(0.4).setFill()
        box.fill()

        let valueText = target.map { String(format: valueFormat, $0) } ?? "--"
        let boxMinX: CGFloat = isLeft ? 0 : notch + 2
        let boxWidth = w - notch - 2

        shadowed(ctx) { shadow in
            let c = shadow ? shadowColor : color
            c.setStroke()
            box.stroke()
            let attrs: [NSAttributedString.Key: Any] = [.font: fontTapeValue, .foregroundColor: c]
            let size = (valueText as NSString).size(withAttributes: attrs)
            (valueText as NSString).draw(
                at: CGPoint(x: boxMinX + (boxWidth - size.width) / 2, y: midY - size.height / 2),
                withAttributes: attrs)
        }

        // Затухание сверху и снизу (как маска на экране)
        if let gradient = fadeGradient {
            ctx.setBlendMode(.destinationIn)
            ctx.drawLinearGradient(gradient,
                                   start: CGPoint(x: 0, y: 0),
                                   end: CGPoint(x: 0, y: h),
                                   options: [])
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    // MARK: GPS и батарея

    private func drawSignal(_ ctx: CGContext, rect: CGRect, bars: Int, color: UIColor) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        shadowed(ctx) { shadow in
            for i in 0..<4 {
                let height = 4 + CGFloat(i) * 3
                let r = CGRect(x: CGFloat(i) * 5,
                               y: rect.height - height - 0.5,
                               width: 3.5,
                               height: height)
                let lit = i < bars
                let c: UIColor
                if shadow {
                    c = shadowColor.withAlphaComponent(lit ? 0.85 : 0.25)
                } else {
                    c = lit ? color : color.withAlphaComponent(0.3)
                }
                c.setFill()
                UIBezierPath(roundedRect: r, cornerRadius: 1).fill()
            }
        }
        ctx.restoreGState()
    }

    private func drawBattery(_ ctx: CGContext, rect: CGRect, level: Float?,
                             charging: Bool, color: UIColor) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)

        let low = (level ?? 1) <= 0.2 && !charging
        let tint = low ? redColor : color
        let body = CGRect(x: 1, y: 1, width: rect.width - 5, height: rect.height - 2)

        shadowed(ctx) { shadow in
            let c = shadow ? shadowColor : tint
            let outline = UIBezierPath(roundedRect: body, cornerRadius: 2.5)
            outline.lineWidth = 1.5
            c.setStroke()
            outline.stroke()

            c.setFill()
            UIBezierPath(roundedRect: CGRect(x: body.maxX + 1, y: rect.height / 2 - 2.5,
                                             width: 2.5, height: 5),
                         cornerRadius: 1).fill()

            if let lv = level {
                let inner = body.insetBy(dx: 3, dy: 3)
                let fill = CGRect(x: inner.minX, y: inner.minY,
                                  width: max(1, inner.width * CGFloat(max(0, min(1, lv)))),
                                  height: inner.height)
                UIBezierPath(roundedRect: fill, cornerRadius: 1).fill()
            }
        }

        if charging {
            let mx = body.midX
            let my = body.midY
            let bolt = UIBezierPath()
            bolt.move(to: CGPoint(x: mx + 1.5, y: my - 5))
            bolt.addLine(to: CGPoint(x: mx - 3, y: my + 0.5))
            bolt.addLine(to: CGPoint(x: mx - 0.3, y: my + 0.5))
            bolt.addLine(to: CGPoint(x: mx - 1.5, y: my + 5))
            bolt.addLine(to: CGPoint(x: mx + 3, y: my - 0.5))
            bolt.addLine(to: CGPoint(x: mx + 0.3, y: my - 0.5))
            bolt.close()
            UIColor.black.withAlphaComponent(0.85).setFill()
            bolt.fill()
        }
        ctx.restoreGState()
    }
}
