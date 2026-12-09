
import UIKit

enum HUDStyle {
    static func applyShadow(to context: CGContext) {
        context.setShadow(
            offset: CGSize(width: 0, height: 1),
            blur: 2,
            color: UIColor.black.withAlphaComponent(0.85).cgColor
        )
    }

    static func font(_ size: CGFloat, _ weight: UIFont.Weight = .semibold) -> UIFont {
        return UIFont.monospacedSystemFont(ofSize: size, weight: weight)
    }
}

/// Вертикальная бегущая шкала (скорость / высота) в стиле Betaflight / DJI.
final class TapeView: UIView {

    enum Side { case left, right }

    var side: Side = .left
    var majorStep: Double = 10
    var minorStep: Double = 5
    var pointsPerUnit: CGFloat = 3
    var minValue: Double? = nil
    var valueFormat = "%.0f"
    var color: UIColor = .white { didSet { setNeedsDisplay() } }

    private var target: Double?
    private var shown: Double = 0
    private let maskLayer = CAGradientLayer()
    private let labelFont = HUDStyle.font(11, .medium)
    private let valueFont = HUDStyle.font(17, .bold)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw

        maskLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.black.cgColor,
            UIColor.black.cgColor,
            UIColor.clear.cgColor
        ]
        maskLayer.locations = [0, 0.2, 0.8, 1]
        layer.mask = maskLayer
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        maskLayer.frame = bounds
    }

    func setValue(_ value: Double?) {
        target = value
        setNeedsDisplay()
    }

    /// Плавное движение шкалы, вызывается из CADisplayLink.
    func step() {
        guard let goal = target else { return }

        let delta = goal - shown

        if abs(delta) > 0.002 {
            shown += delta * 0.25
            setNeedsDisplay()
        } else if shown != goal {
            shown = goal
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        let w = bounds.width
        let h = bounds.height
        let midY = h / 2

        let isLeft = side == .left
        let baseX: CGFloat = isLeft ? w - 2 : 2
        let dir: CGFloat = isLeft ? -1 : 1

        ctx.saveGState()
        HUDStyle.applyShadow(to: ctx)

        color.setStroke()

        let ticks = UIBezierPath()
        ticks.lineWidth = 1.5
        ticks.lineCapStyle = .round

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: color
        ]

        let half = Double(midY / pointsPerUnit) + minorStep * 2
        let first = Int(floor((shown - half) / minorStep))
        let last = Int(ceil((shown + half) / minorStep))
        let majorEvery = max(1, Int((majorStep / minorStep).rounded()))

        if first <= last {
            for n in first...last {
                let value = Double(n) * minorStep

                if let minimum = minValue, value < minimum - 0.0001 {
                    continue
                }

                let y = midY - CGFloat(value - shown) * pointsPerUnit
                let isMajor = n % majorEvery == 0
                let length: CGFloat = isMajor ? 12 : 6

                ticks.move(to: CGPoint(x: baseX, y: y))
                ticks.addLine(to: CGPoint(x: baseX + dir * length, y: y))

                if isMajor {
                    let text = String(format: "%.0f", value) as NSString
                    let size = text.size(withAttributes: labelAttrs)

                    let anchor = baseX + dir * (length + 5)
                    let x = isLeft ? anchor - size.width : anchor

                    text.draw(
                        at: CGPoint(x: x, y: y - size.height / 2),
                        withAttributes: labelAttrs
                    )
                }
            }
        }

        ticks.stroke()

        // Рамка с текущим значением и указателем
        func X(_ x: CGFloat) -> CGFloat {
            return isLeft ? x : w - x
        }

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

        color.setStroke()
        box.stroke()

        let text: String = target.map {
            String(format: valueFormat, $0)
        } ?? "--"

        let valueAttrs: [NSAttributedString.Key: Any] = [
            .font: valueFont,
            .foregroundColor: color
        ]

        let size = (text as NSString).size(withAttributes: valueAttrs)

        let boxMinX: CGFloat = isLeft ? 0 : notch + 2
        let boxWidth = w - notch - 2

        (text as NSString).draw(
            at: CGPoint(
                x: boxMinX + (boxWidth - size.width) / 2,
                y: midY - size.height / 2
            ),
            withAttributes: valueAttrs
        )

        ctx.restoreGState()
    }
}
