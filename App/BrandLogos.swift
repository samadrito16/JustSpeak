import JustSpeakCore
import SwiftUI

/// Crisp vector brand badges for local dictation models (no external asset files required).
struct LocalModelLogoView: View {
    let brand: LocalModelBrand

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(backgroundColor)
                .frame(width: 32, height: 32)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                )
            glyph
        }
    }

    private var backgroundColor: Color {
        switch brand {
        case .cohere: return Color.white
        case .nvidia: return Color(red: 0.46, green: 0.72, blue: 0.0)
        case .conway: return Color(red: 0.96, green: 0.96, blue: 0.97)
        case .phonon: return Color.white
        case .openai: return Color(red: 0.11, green: 0.11, blue: 0.12)
        case .senseVoice: return Color(red: 0.16, green: 0.24, blue: 0.48)
        case .apple: return Color(red: 0.96, green: 0.96, blue: 0.97)
        }
    }

    @ViewBuilder
    private var glyph: some View {
        switch brand {
        case .cohere:
            VStack(spacing: 2.5) {
                Capsule()
                    .fill(Color(red: 0.16, green: 0.29, blue: 0.25))
                    .frame(width: 15, height: 6.5)
                    .rotationEffect(.degrees(-8))
                HStack(spacing: 2.5) {
                    Circle()
                        .fill(Color(red: 0.95, green: 0.44, blue: 0.30))
                        .frame(width: 6, height: 6)
                    Capsule()
                        .fill(Color(red: 0.78, green: 0.66, blue: 0.92))
                        .frame(width: 10, height: 6)
                }
            }

        case .nvidia:
            Canvas { context, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                var outer = Path()
                outer.move(to: CGPoint(x: c.x - 10, y: c.y))
                outer.addQuadCurve(to: CGPoint(x: c.x + 10, y: c.y), control: CGPoint(x: c.x, y: c.y - 9))
                outer.addQuadCurve(to: CGPoint(x: c.x - 10, y: c.y), control: CGPoint(x: c.x, y: c.y + 9))
                context.stroke(outer, with: .color(.white), lineWidth: 2)

                var inner = Path()
                inner.addEllipse(in: CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7))
                context.fill(inner, with: .color(.white))
            }
            .frame(width: 24, height: 24)

        case .conway:
            Canvas { context, size in
                let w = size.width
                let h = size.height
                var earLeft = Path()
                earLeft.addEllipse(in: CGRect(x: w * 0.20, y: h * 0.22, width: 5, height: 8))
                var earRight = Path()
                earRight.addEllipse(in: CGRect(x: w * 0.62, y: h * 0.22, width: 5, height: 8))
                var head = Path()
                head.addEllipse(in: CGRect(x: w * 0.26, y: h * 0.30, width: w * 0.48, height: h * 0.45))
                context.fill(earLeft, with: .color(Color(red: 0.78, green: 0.34, blue: 0.24)))
                context.fill(earRight, with: .color(Color(red: 0.78, green: 0.34, blue: 0.24)))
                context.fill(head, with: .color(Color(red: 0.18, green: 0.18, blue: 0.20)))
                var nose = Path()
                nose.addEllipse(in: CGRect(x: w * 0.44, y: h * 0.56, width: 4, height: 3))
                context.fill(nose, with: .color(.white))
            }
            .frame(width: 24, height: 24)

        case .phonon:
            ZStack {
                Ellipse()
                    .stroke(Color.black.opacity(0.85), lineWidth: 1.3)
                    .frame(width: 19, height: 8)
                    .rotationEffect(.degrees(35))
                Ellipse()
                    .stroke(Color.black.opacity(0.85), lineWidth: 1.3)
                    .frame(width: 19, height: 8)
                    .rotationEffect(.degrees(-35))
                Circle()
                    .fill(Color.black.opacity(0.9))
                    .frame(width: 3.5, height: 3.5)
            }

        case .openai:
            Canvas { context, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                for i in 0..<6 {
                    let angle = Double(i) * .pi / 3.0
                    let ox = c.x + cos(angle) * 3.6
                    let oy = c.y + sin(angle) * 3.6
                    var petal = Path()
                    petal.addRoundedRect(
                        in: CGRect(x: ox - 4.2, y: oy - 2.6, width: 8.4, height: 5.2),
                        cornerSize: CGSize(width: 2.6, height: 2.6)
                    )
                    let transform = CGAffineTransform(translationX: ox, y: oy)
                        .rotated(by: angle + .pi / 2)
                        .translatedBy(x: -ox, y: -oy)
                    context.stroke(petal.applying(transform), with: .color(.white.opacity(0.95)), lineWidth: 1.35)
                }
            }
            .frame(width: 24, height: 24)

        case .senseVoice:
            HStack(spacing: 2) {
                ForEach([6.0, 12.0, 16.0, 10.0, 6.0], id: \.self) { h in
                    Capsule()
                        .fill(.white)
                        .frame(width: 2.4, height: h)
                }
            }

        case .apple:
            AppleMarkShape()
                .fill(Color.black.opacity(0.88))
                .frame(width: 16, height: 19)
        }
    }
}

/// Crisp vector brand badges for cloud API provider pills.
struct ProviderLogoView: View {
    let provider: APIProviderKind

    var body: some View {
        ZStack {
            Circle()
                .fill(badgeColor)
                .frame(width: 16, height: 16)
            switch provider {
            case .openai:
                Canvas { context, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    for i in 0..<6 {
                        let a = Double(i) * .pi / 3.0
                        var p = Path()
                        p.addEllipse(in: CGRect(x: c.x + cos(a) * 2.2 - 1.8, y: c.y + sin(a) * 2.2 - 1.8, width: 3.6, height: 3.6))
                        context.stroke(p, with: .color(.white), lineWidth: 0.9)
                    }
                }
                .frame(width: 14, height: 14)
            case .gemini:
                FourPointSparkShape()
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.26, green: 0.52, blue: 0.96), Color(red: 0.62, green: 0.44, blue: 0.96)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 11, height: 11)
            case .groq:
                Text("g")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            case .soniox:
                Text("S")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            case .sarvam:
                Text("S")
                    .font(.system(size: 9.5, weight: .bold, design: .serif))
                    .foregroundStyle(.white)
            case .openrouter:
                Text("OR")
                    .font(.system(size: 7.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            case .mistral:
                Text("M")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
            case .together:
                Text("T")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            case .custom:
                Text("C")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
    }

    private var badgeColor: Color {
        switch provider {
        case .openai: return Color(red: 0.12, green: 0.12, blue: 0.14)
        case .gemini: return Color.white
        case .groq: return Color(red: 0.95, green: 0.34, blue: 0.18)
        case .soniox: return Color(red: 0.18, green: 0.45, blue: 0.95)
        case .sarvam: return Color(red: 0.85, green: 0.42, blue: 0.15)
        case .openrouter: return Color(red: 0.38, green: 0.32, blue: 0.88)
        case .mistral: return Color(red: 0.94, green: 0.56, blue: 0.14)
        case .together: return Color(red: 0.16, green: 0.56, blue: 0.72)
        case .custom: return Color.secondary
        }
    }
}

private struct FourPointSparkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: c.y), control: c)
        path.addQuadCurve(to: CGPoint(x: c.x, y: rect.maxY), control: c)
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: c.y), control: c)
        path.addQuadCurve(to: CGPoint(x: c.x, y: rect.minY), control: c)
        return path
    }
}

private struct AppleMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height
        // Leaf
        path.move(to: CGPoint(x: w * 0.52, y: h * 0.22))
        path.addQuadCurve(to: CGPoint(x: w * 0.68, y: h * 0.02), control: CGPoint(x: w * 0.52, y: h * 0.05))
        path.addQuadCurve(to: CGPoint(x: w * 0.52, y: h * 0.22), control: CGPoint(x: w * 0.68, y: h * 0.18))
        path.closeSubpath()

        // Body
        path.move(to: CGPoint(x: w * 0.50, y: h * 0.30))
        path.addCurve(
            to: CGPoint(x: w * 0.16, y: h * 0.48),
            control1: CGPoint(x: w * 0.35, y: h * 0.23),
            control2: CGPoint(x: w * 0.16, y: h * 0.32)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.36, y: h * 0.96),
            control1: CGPoint(x: w * 0.16, y: h * 0.72),
            control2: CGPoint(x: w * 0.26, y: h * 0.96)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.91),
            control1: CGPoint(x: w * 0.43, y: h * 0.96),
            control2: CGPoint(x: w * 0.46, y: h * 0.91)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.64, y: h * 0.96),
            control1: CGPoint(x: w * 0.54, y: h * 0.91),
            control2: CGPoint(x: w * 0.57, y: h * 0.96)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.85, y: h * 0.68),
            control1: CGPoint(x: w * 0.74, y: h * 0.96),
            control2: CGPoint(x: w * 0.81, y: h * 0.80)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.83, y: h * 0.36),
            control1: CGPoint(x: w * 0.70, y: h * 0.62),
            control2: CGPoint(x: w * 0.70, y: h * 0.42)
        )
        path.addCurve(
            to: CGPoint(x: w * 0.50, y: h * 0.30),
            control1: CGPoint(x: w * 0.74, y: h * 0.26),
            control2: CGPoint(x: w * 0.60, y: h * 0.26)
        )
        path.closeSubpath()
        return path
    }
}
