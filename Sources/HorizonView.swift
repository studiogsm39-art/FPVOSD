import UIKit

/// Искусственный горизонт + шкала тангажа. Вращается и сдвигается от гироскопа.
final class HorizonView: UIView {

    var color: UIColor = .white { didSet { applyColor() } }
    let pointsPerDegree: CGFloat = 9

    private let rotorSize = CGSize(width: 640, height: 1260)
    private let rotor = CALayer()
    private let horizonLayer = CAShapeLayer()
    private let solidLadder = CAShapeLayer()
    private let dashedLadder = CAShapeLayer()
    private var labelLayers: [CATextLayer] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
        clipsToBounds = true
        isUserInteractionEnabled = false
        backgroundColor = .clear

        let scale = UIScreen.main.scale
        rotor.bounds = CGRect(origin: .zero, size: rotorSize)
        rotor.shouldRasterize = true          // тень считается один раз, дальше вращается готовая текстура
        rotor.rasterizationScale = scale
        layer.addSublayer(rotor)

        let cx = rotorSize.width / 2
        let cy = rotorSize.height / 2

        // Линия горизонта с разрывом под прицел
        let horizonPath = UIBezierPath()
        horizonPath.move(to: CGPoint(x: cx - 320, y: cy))
        horizonPath.addLine(to: CGPoint(x: cx - 48, y: cy))
        horizonPath.move(to: CGPoint(x: cx + 48, y: cy))
        horizonPath.addLine(to: CGPoint(x: cx + 320, y: cy))
        horizonLayer.path = horizonPath.cgPath
        horizonLayer.lineWidth = 2.5

        // Лесенка тангажа: выше горизонта сплошные, ниже пунктирные
        let solid = UIBezierPath()
        let dashed = UIBezierPath()
        for step in 1...6 {
            let degrees = CGFloat(step * 10)
            for sign: CGFloat in [1, -1] {
                let y = cy - sign * degrees * pointsPerDegree
                let path = sign > 0 ? solid : dashed
                let tick: CGFloat = sign > 0 ? 8 : -8     // засечки смотрят в сторону горизонта

                path.move(to: CGPoint(x: cx - 64, y: y + tick))
                path.addLine(to: CGPoint(x: cx - 64, y: y))
                path.addLine(to: CGPoint(x: cx - 24, y: y))
                path.move(to: CGPoint(x: cx + 24, y: y))
                path.addLine(to: CGPoint(x: cx + 64, y: y))
                path.addLine(to: CGPoint(x: cx + 64, y: y + tick))

                addLabel("\(step * 10)", frame: CGRect(x: cx - 64 - 34, y: y - 7, width: 30, height: 14),
                         alignment: .right, scale: scale)
                addLabel("\(step * 10)", frame: CGRect(x: cx + 64 + 4, y: y - 7, width: 30, height: 14),
                         alignment: .left, scale: scale)
            }
        }
        solidLadder.path = solid.cgPath
        dashedLadder.path = dashed.cgPath
        dashedLadder.lineDashPattern = [5, 4]

        for shape in [horizonLayer, solidLadder, dashedLadder] {
            shape.fillColor = nil
            shape.lineCap = .round
            shape.lineJoin = .round
            if shape !== horizonLayer { shape.lineWidth = 1.8 }
            shape.frame = rotor.bounds
            rotor.addSublayer(shape)
        }

        let layersWithShadow: [CALayer] = [horizonLayer, solidLadder, dashedLadder] + labelLayers
        for l in layersWithShadow {
            l.shadowColor = UIColor.black.cgColor
            l.shadowOpacity = 0.85
            l.shadowRadius = 1.5
            l.shadowOffset = CGSize(width: 0, height: 1)
        }
        applyColor()
    }

    private func addLabel(_ text: String, frame: CGRect, alignment: CATextLayerAlignmentMode, scale: CGFloat) {
        let label = CATextLayer()
        label.string = text
        label.font = CTFontCreateWithName("Menlo-Bold" as CFString, 12, nil)
        label.fontSize = 12
        label.alignmentMode = alignment
        label.contentsScale = scale
        label.frame = frame
        rotor.addSublayer(label)
        labelLayers.append(label)
    }

    private func applyColor() {
        let cg = color.cgColor
        horizonLayer.strokeColor = cg
        solidLadder.strokeColor = cg
        dashedLadder.strokeColor = cg
        labelLayers.forEach { $0.foregroundColor = cg }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rotor.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    /// roll: радианы (+ = телефон наклонен по часовой), pitch: градусы (+ = камера вверх).
    func update(roll: Double, pitchDeg: Double) {
        let pitch = CGFloat(max(-45.0, min(45.0, pitchDeg)))
        // Сначала сдвиг вдоль «вертикали» горизонта, затем поворот в противоположную сторону крена.
        let transform = CGAffineTransform(rotationAngle: CGFloat(-roll))
            .translatedBy(x: 0, y: pitch * pointsPerDegree)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rotor.setAffineTransform(transform)
        CATransaction.commit()
    }
}
