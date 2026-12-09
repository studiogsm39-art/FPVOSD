
import UIKit

// MARK: - Индикатор уровня GPS-сигнала

final class SignalBarsView: UIView {
    var bars: Int = 0 {
        didSet {
            if bars != oldValue {
                setNeedsDisplay()
            }
        }
    }

    var color: UIColor = .white {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        ctx.saveGState()
        HUDStyle.applyShadow(to: ctx)

        let barW: CGFloat = 3.5
        let gap: CGFloat = 1.5

        for i in 0..<4 {
            let h = 4 + CGFloat(i) * 3

            let r = CGRect(
                x: CGFloat(i) * (barW + gap),
                y: bounds.height - h - 0.5,
                width: barW,
                height: h
            )

            (i < bars ? color : color.withAlphaComponent(0.3)).setFill()
            UIBezierPath(roundedRect: r, cornerRadius: 1).fill()
        }

        ctx.restoreGState()
    }
}

// MARK: - Иконка батареи

final class BatteryView: UIView {
    var level: Float? {
        didSet { setNeedsDisplay() }
    }

    var charging = false {
        didSet { setNeedsDisplay() }
    }

    var color: UIColor = .white {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        ctx.saveGState()
        HUDStyle.applyShadow(to: ctx)

        let body = CGRect(
            x: 1,
            y: 1,
            width: bounds.width - 5,
            height: bounds.height - 2
        )

        let low = (level ?? 1) <= 0.2 && !charging
        let tint = low ? UIColor.systemRed : color

        let outline = UIBezierPath(
            roundedRect: body,
            cornerRadius: 2.5
        )

        outline.lineWidth = 1.5
        tint.setStroke()
        outline.stroke()

        let nub = UIBezierPath(
            roundedRect: CGRect(
                x: body.maxX + 1,
                y: bounds.midY - 2.5,
                width: 2.5,
                height: 5
            ),
            cornerRadius: 1
        )

        tint.setFill()
        nub.fill()

        if let lv = level {
            let inner = body.insetBy(dx: 3, dy: 3)

            let fill = CGRect(
                x: inner.minX,
                y: inner.minY,
                width: max(1, inner.width * CGFloat(max(0, min(1, lv)))),
                height: inner.height
            )

            UIBezierPath(
                roundedRect: fill,
                cornerRadius: 1
            ).fill()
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

// MARK: - Кнопка записи

final class RecordButton: UIControl {
    var ringColor: UIColor = .white {
        didSet { ring.strokeColor = ringColor.cgColor }
    }

    private let ring = CAShapeLayer()
    private let inner = UIView()
    private var recording = false

    override init(frame: CGRect) {
        super.init(frame: frame)

        ring.path = UIBezierPath(
            ovalIn: CGRect(x: 2, y: 2, width: 60, height: 60)
        ).cgPath

        ring.fillColor = UIColor.black.withAlphaComponent(0.25).cgColor
        ring.strokeColor = ringColor.cgColor
        ring.lineWidth = 3
        ring.shadowColor = UIColor.black.cgColor
        ring.shadowOpacity = 0.8
        ring.shadowRadius = 2
        ring.shadowOffset = CGSize(width: 0, height: 1)

        layer.addSublayer(ring)

        inner.frame = CGRect(x: 8, y: 8, width: 48, height: 48)
        inner.backgroundColor = .systemRed
        inner.layer.cornerRadius = 24
        inner.isUserInteractionEnabled = false

        addSubview(inner)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHighlighted: Bool {
        didSet {
            alpha = isHighlighted ? 0.7 : 1
        }
    }

    func setRecording(_ on: Bool) {
        guard on != recording else { return }

        recording = on

        let newRadius: CGFloat = on ? 10 : 24

        let animation = CABasicAnimation(keyPath: "cornerRadius")
        animation.fromValue = inner.layer.cornerRadius
        animation.toValue = newRadius
        animation.duration = 0.2

        inner.layer.add(animation, forKey: "cornerRadius")
        inner.layer.cornerRadius = newRadius

        UIView.animate(withDuration: 0.2) {
            self.inner.transform = on
                ? CGAffineTransform(scaleX: 0.6, y: 0.6)
                : .identity
        }
    }
}

// MARK: - Основной OSD

final class OSDView: UIView {

    var onRecordTap: (() -> Void)?
    var onHideTap: (() -> Void)?
    var onColorTap: (() -> Void)?
    var onAltitudeReset: (() -> Void)?

    private static let paletteKey = "fpv.hud.paletteIndex"

    private static let palette: [UIColor] = [
        UIColor(red: 0.25, green: 1.0, blue: 0.35, alpha: 1),
        .white
    ]

    private var paletteIndex = 0

    private var hudColor: UIColor {
        return OSDView.palette[paletteIndex]
    }

    private let horizon = HorizonView()
    private let crosshair = CAShapeLayer()

    private let speedTape = TapeView()
    private let altTape = TapeView()

    private let speedCaption = UILabel()
    private let altCaption = UILabel()
    private let speedWarning = UILabel()

    private let recDot = UIView()
    private let recLabel = UILabel()
    private let attitudeLabel = UILabel()

    private let signalView = SignalBarsView()
    private let gpsLabel = UILabel()

    private let batteryView = BatteryView()
    private let batteryLabel = UILabel()

    private let infoLabel = UILabel()
    private let toastLabel = UILabel()

    private let controls = UIView()
    private let recordButton = RecordButton()
    private let hideButton = UIButton(type: .system)
    private let colorButton = UIButton(type: .system)

    private var hudLabels: [UILabel] = []

    private var lastStatus = TelemetryStatus()
    private var lastRollInt = Int.max
    private var lastPitchInt = Int.max

    private var displayLink: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)

        let saved = UserDefaults.standard.integer(
            forKey: OSDView.paletteKey
        )

        paletteIndex = (saved >= 0 && saved < OSDView.palette.count)
            ? saved
            : 0

        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        displayLink?.invalidate()
    }

    // MARK: Setup

    private func setup() {
        backgroundColor = .clear

        addSubview(horizon)

        crosshair.fillColor = nil
        crosshair.lineWidth = 2
        crosshair.lineCap = .round
        crosshair.bounds = CGRect(x: 0, y: 0, width: 80, height: 80)

        let c = UIBezierPath()

        c.append(
            UIBezierPath(
                arcCenter: CGPoint(x: 40, y: 40),
                radius: 7,
                startAngle: 0,
                endAngle: .pi * 2,
                clockwise: true
            )
        )

        c.move(to: CGPoint(x: 40 - 36, y: 40))
        c.addLine(to: CGPoint(x: 40 - 15, y: 40))

        c.move(to: CGPoint(x: 40 + 15, y: 40))
        c.addLine(to: CGPoint(x: 40 + 36, y: 40))

        c.move(to: CGPoint(x: 40, y: 40 + 15))
        c.addLine(to: CGPoint(x: 40, y: 40 + 25))

        crosshair.path = c.cgPath
        crosshair.shadowColor = UIColor.black.cgColor
        crosshair.shadowOpacity = 0.85
        crosshair.shadowRadius = 1.5
        crosshair.shadowOffset = CGSize(width: 0, height: 1)

        layer.addSublayer(crosshair)

        speedTape.side = .left
        speedTape.majorStep = 10
        speedTape.minorStep = 5
        speedTape.pointsPerUnit = 3
        speedTape.minValue = 0
        speedTape.valueFormat = "%.0f"
        speedTape.isUserInteractionEnabled = false

        altTape.side = .right
        altTape.majorStep = 5
        altTape.minorStep = 1
        altTape.pointsPerUnit = 7
        altTape.valueFormat = "%.1f"
        altTape.isUserInteractionEnabled = true

        altTape.addGestureRecognizer(
            UILongPressGestureRecognizer(
                target: self,
                action: #selector(altLongPress(_:))
            )
        )

        addSubview(speedTape)
        addSubview(altTape)

        style(speedCaption, size: 11, alignment: .center)
        speedCaption.text = "KM/H"

        style(altCaption, size: 11, alignment: .center)
        altCaption.text = "ALT M"

        style(speedWarning, size: 12, alignment: .center, tinted: false)
        speedWarning.textColor = .systemOrange

        style(recLabel, size: 15)
        recLabel.text = "STBY"

        style(attitudeLabel, size: 12, alignment: .center)
        attitudeLabel.text = "R+00° P+00°"

        style(gpsLabel, size: 12, alignment: .right)
        gpsLabel.text = "NO GPS"

        style(batteryLabel, size: 12, alignment: .right)
        batteryLabel.text = "--%"

        style(infoLabel, size: 10, weight: .medium)

        [
            speedCaption,
            altCaption,
            speedWarning,
            recLabel,
            attitudeLabel,
            gpsLabel,
            batteryLabel,
            infoLabel
        ].forEach {
            addSubview($0)
        }

        recDot.isUserInteractionEnabled = false
        recDot.backgroundColor = UIColor.white.withAlphaComponent(0.5)
        addSubview(recDot)

        addSubview(signalView)
        addSubview(batteryView)

        // Контролы
        addSubview(controls)

        for button in [colorButton, hideButton] {
            button.backgroundColor = UIColor.black.withAlphaComponent(0.35)
            button.layer.cornerRadius = 22
            controls.addSubview(button)
        }

        let config = UIImage.SymbolConfiguration(
            pointSize: 19,
            weight: .bold
        )

        colorButton.setImage(
            UIImage(
                systemName: "circle.lefthalf.filled",
                withConfiguration: config
            ),
            for: .normal
        )

        hideButton.setImage(
            UIImage(
                systemName: "eye.slash",
                withConfiguration: config
            ),
            for: .normal
        )

        colorButton.addTarget(
            self,
            action: #selector(colorTapped),
            for: .touchUpInside
        )

        hideButton.addTarget(
            self,
            action: #selector(hideTapped),
            for: .touchUpInside
        )

        recordButton.addTarget(
            self,
            action: #selector(recordTapped),
            for: .touchUpInside
        )

        controls.addSubview(recordButton)

        // Уведомления
        toastLabel.font = HUDStyle.font(12, .semibold)
        toastLabel.textColor = .white
        toastLabel.textAlignment = .center
        toastLabel.numberOfLines = 0
        toastLabel.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        toastLabel.layer.cornerRadius = 8
        toastLabel.clipsToBounds = true
        toastLabel.alpha = 0
        toastLabel.isUserInteractionEnabled = false

        addSubview(toastLabel)

        applyColor()
    }

    private func style(
        _ label: UILabel,
        size: CGFloat,
        weight: UIFont.Weight = .semibold,
        alignment: NSTextAlignment = .left,
        tinted: Bool = true
    ) {
        label.font = HUDStyle.font(size, weight)
        label.textAlignment = alignment
        label.isUserInteractionEnabled = false

        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowOpacity = 0.9
        label.layer.shadowRadius = 1.5
        label.layer.shadowOffset = CGSize(width: 0, height: 1)
        label.layer.masksToBounds = false

        if tinted {
            hudLabels.append(label)
        }
    }

    private func applyColor() {
        let color = hudColor

        hudLabels.forEach {
            $0.textColor = color
        }

        crosshair.strokeColor = color.cgColor

        speedTape.color = color
        altTape.color = color
        horizon.color = color

        signalView.color = color
        batteryView.color = color

        hideButton.tintColor = color
        colorButton.tintColor = color
        recordButton.ringColor = color

        refreshBatteryLabelColor()
    }

    private func refreshBatteryLabelColor() {
        let low = (lastStatus.batteryLevel ?? 1) <= 0.2
            && !lastStatus.isCharging

        batteryLabel.textColor = low ? .systemRed : hudColor
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()

        let W = bounds.width
        let H = bounds.height

        let insets = safeAreaInsets

        let left = max(insets.left, 0) + 20
        let right = W - max(insets.right, 0) - 20
        let top = max(insets.top, 0) + 10
        let bottom = H - max(insets.bottom, 0) - 12

        // Верхняя панель
        recDot.frame = CGRect(
            x: left,
            y: top + 5,
            width: 12,
            height: 12
        )

        recDot.layer.cornerRadius = 6

        recLabel.frame = CGRect(
            x: left + 20,
            y: top,
            width: 130,
            height: 22
        )

        attitudeLabel.frame = CGRect(
            x: W / 2 - 90,
            y: top,
            width: 180,
            height: 22
        )

        batteryLabel.frame = CGRect(
            x: right - 44,
            y: top,
            width: 44,
            height: 22
        )

        batteryView.frame = CGRect(
            x: batteryLabel.frame.minX - 32,
            y: top + 4,
            width: 28,
            height: 14
        )

        gpsLabel.frame = CGRect(
            x: batteryView.frame.minX - 8 - 66,
            y: top,
            width: 66,
            height: 22
        )

        signalView.frame = CGRect(
            x: gpsLabel.frame.minX - 24,
            y: top + 4,
            width: 20,
            height: 14
        )

        // Шкалы
        let tapeW: CGFloat = 84
        let tapeH = min(230, H - 150)
        let midY = H / 2

        speedTape.frame = CGRect(
            x: left,
            y: midY - tapeH / 2,
            width: tapeW,
            height: tapeH
        )

        altTape.frame = CGRect(
            x: right - tapeW,
            y: midY - tapeH / 2,
            width: tapeW,
            height: tapeH
        )

        speedCaption.frame = CGRect(
            x: speedTape.frame.minX,
            y: speedTape.frame.minY - 20,
            width: tapeW,
            height: 16
        )

        altCaption.frame = CGRect(
            x: altTape.frame.minX,
            y: altTape.frame.minY - 20,
            width: tapeW,
            height: 16
        )

        speedWarning.frame = CGRect(
            x: speedTape.frame.minX - 10,
            y: speedTape.frame.maxY + 4,
            width: tapeW + 20,
            height: 18
        )

        // Горизонт: центр совпадает с прицелом
        let halfW = min(
            W / 2 - speedTape.frame.maxX,
            altTape.frame.minX - W / 2
        ) - 8

        let hh = max(100, H - 160)

        horizon.frame = CGRect(
            x: W / 2 - max(60, halfW),
            y: H / 2 - hh / 2,
            width: max(120, halfW * 2),
            height: hh
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        crosshair.position = CGPoint(
            x: W / 2,
            y: H / 2
        )

        CATransaction.commit()

        infoLabel.frame = CGRect(
            x: left,
            y: bottom - 14,
            width: 240,
            height: 14
        )

        // Кнопки
        let controlsW: CGFloat = 220
        let controlsH: CGFloat = 64

        controls.frame = CGRect(
            x: (W - controlsW) / 2,
            y: bottom - controlsH,
            width: controlsW,
            height: controlsH
        )

        colorButton.frame = CGRect(
            x: 0,
            y: 10,
            width: 44,
            height: 44
        )

        recordButton.frame = CGRect(
            x: 78,
            y: 0,
            width: 64,
            height: 64
        )

        hideButton.frame = CGRect(
            x: 176,
            y: 10,
            width: 44,
            height: 44
        )
    }

    // Пропускаем касания «сквозь» OSD,
    // реагируют только кнопки и шкала высоты.
    override func hitTest(
        _ point: CGPoint,
        with event: UIEvent?
    ) -> UIView? {
        let view = super.hitTest(point, with: event)
        return view === self ? nil : view
    }

    // MARK: Display link (плавность шкал)

    override func didMoveToWindow() {
        super.didMoveToWindow()

        if window != nil {
            guard displayLink == nil else { return }

            let link = CADisplayLink(
                target: self,
                selector: #selector(stepTapes)
            )

            link.preferredFramesPerSecond = 30
            link.add(to: .main, forMode: .common)

            displayLink = link
        } else {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    @objc private func stepTapes() {
        speedTape.step()
        altTape.step()
    }

    // MARK: Публичный API

    func updateAttitude(roll: Double, pitchDeg: Double) {
        horizon.update(
            roll: roll,
            pitchDeg: pitchDeg
        )

        let r = Int((roll * 180 / Double.pi).rounded())
        let p = Int(pitchDeg.rounded())

        if r != lastRollInt || p != lastPitchInt {
            lastRollInt = r
            lastPitchInt = p

            attitudeLabel.text = String(
                format: "R%+03ld° P%+03ld°",
                r,
                p
            )
        }
    }

    func updateTelemetry(_ s: TelemetryStatus) {
        lastStatus = s

        speedTape.setValue(s.speedKmh)
        altTape.setValue(s.altitude)

        switch s.gps {
        case .locked:
            gpsLabel.text = "GPS"
            speedWarning.text = ""

        case .searching:
            gpsLabel.text = "NO GPS"
            speedWarning.text = "NO GPS FIX"

        case .denied:
            gpsLabel.text = "GPS OFF"
            speedWarning.text = "GPS OFF"
        }

        signalView.bars = s.gpsBars

        switch s.altitudeSource {
        case .barometer:
            altCaption.text = "ALT M BARO"

        case .gps:
            altCaption.text = "ALT M GPS"

        case .none:
            altCaption.text = "ALT M"
        }

        if let level = s.batteryLevel {
            batteryLabel.text = "\(Int((level * 100).rounded()))%"
        } else {
            batteryLabel.text = "--%"
        }

        batteryView.level = s.batteryLevel
        batteryView.charging = s.isCharging

        refreshBatteryLabelColor()
    }

    func setRecording(
        _ recording: Bool,
        elapsed: TimeInterval
    ) {
        if recording {
            recLabel.text = "REC " + OSDView.format(elapsed)
            recDot.backgroundColor = .systemRed

            if recDot.layer.animation(forKey: "blink") == nil {
                let blink = CABasicAnimation(keyPath: "opacity")

                blink.fromValue = 1.0
                blink.toValue = 0.1
                blink.duration = 0.5
                blink.autoreverses = true
                blink.repeatCount = .infinity

                recDot.layer.add(blink, forKey: "blink")
            }
        } else {
            recLabel.text = "STBY"

            recDot.layer.removeAnimation(forKey: "blink")

            recDot.backgroundColor = UIColor.white.withAlphaComponent(0.5)
        }

        recordButton.setRecording(recording)
    }

    func setRecordEnabled(_ enabled: Bool) {
        recordButton.isEnabled = enabled
    }

    func setControlsHidden(
        _ hidden: Bool,
        animated: Bool
    ) {
        controls.isUserInteractionEnabled = !hidden

        let target: CGFloat = hidden ? 0 : 1

        if animated {
            UIView.animate(withDuration: 0.25) {
                self.controls.alpha = target
            }
        } else {
            controls.alpha = target
        }
    }

    func setCleanMode(_ on: Bool) {
        let config = UIImage.SymbolConfiguration(
            pointSize: 19,
            weight: .bold
        )

        hideButton.setImage(
            UIImage(
                systemName: on ? "eye" : "eye.slash",
                withConfiguration: config
            ),
            for: .normal
        )

        infoLabel.isHidden = on
    }

    func setInfo(_ text: String) {
        infoLabel.text = text
    }

    func showMessage(
        _ text: String,
        duration: TimeInterval = 2.5
    ) {
        toastLabel.text = text

        let maxWidth = max(160, bounds.width - 120)

        var size = toastLabel.sizeThatFits(
            CGSize(
                width: maxWidth - 24,
                height: .greatestFiniteMagnitude
            )
        )

        size.width = min(maxWidth, size.width + 24)
        size.height += 12

        let y = max(safeAreaInsets.top, 0) + 46

        toastLabel.frame = CGRect(
            x: (bounds.width - size.width) / 2,
            y: y,
            width: size.width,
            height: size.height
        )

        toastLabel.layer.removeAllAnimations()
        toastLabel.alpha = 1

        UIView.animate(
            withDuration: 0.4,
            delay: duration,
            options: [.allowUserInteraction],
            animations: {
                self.toastLabel.alpha = 0
            }
        )
    }

    private static func format(_ elapsed: TimeInterval) -> String {
        let total = max(0, Int(elapsed))

        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60

        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%02d:%02d", m, s)
    }

    // MARK: Действия

    @objc private func recordTapped() {
        onRecordTap?()
    }

    @objc private func hideTapped() {
        onHideTap?()
    }

    @objc private func colorTapped() {
        paletteIndex = (paletteIndex + 1) % OSDView.palette.count

        UserDefaults.standard.set(
            paletteIndex,
            forKey: OSDView.paletteKey
        )

        applyColor()
        onColorTap?()
    }

    @objc private func altLongPress(
        _ gesture: UILongPressGestureRecognizer
    ) {
        guard gesture.state == .began else { return }

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onAltitudeReset?()
    }
}

