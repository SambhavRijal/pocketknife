import AppKit
import SwiftUI

// Building blocks for the popover's information cards (System, Battery, …):
// one rounded card split into sections by hairlines, small grey section titles,
// rows with a coloured icon and a bold value on the right, mini stat tiles,
// coloured meters and area charts with a dashed scale line.

/// A rounded card holding one or more `PKCardSection`s; put a `PKDivider()` between them.
public struct PKCard<Content: View>: View {
    @ViewBuilder public var content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }
    @Environment(\.colorScheme) private var scheme

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PanelChrome.cardFill(scheme)))
        .overlay(shape.strokeBorder(PanelChrome.border(scheme), lineWidth: 0.7))
    }
}

/// Hairline between sections of a `PKCard`.
public struct PKDivider: View {
    public init() {}

    // Installed tools are compiled against this type's exact stored properties: don't add any.
    @Environment(\.colorScheme) private var scheme

    public var body: some View {
        Hairline(color: PanelChrome.border(scheme))
            .padding(.horizontal, 10)
    }
}

/// The thinnest line the display can show; anything under one pixel vanishes on a non-Retina one.
private struct Hairline: View {
    let color: Color
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: max(0.7, 1 / displayScale))
    }
}

/// One block inside a `PKCard`, with an optional small grey title and trailing accessory.
public struct PKCardSection<Content: View, Accessory: View>: View {
    public var title: String?
    public var accessory: Accessory
    public var content: Content

    public init(_ title: String? = nil, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    accessory
                }
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

public extension PKCardSection where Accessory == EmptyView {
    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, accessory: { EmptyView() }, content: content)
    }
}

/// "⚡ System  ···  6.0 W" — coloured icon, title (+ optional subtitle), bold value.
public struct PKStatRow: View {
    public let symbol: String
    public var color: Color = .accentColor
    public let title: String
    public var subtitle: String?
    public let value: String
    public var valueColor: Color = .primary

    public init(symbol: String, color: Color = .accentColor, title: String, subtitle: String? = nil,
                value: String, valueColor: Color = .primary) {
        self.symbol = symbol
        self.color = color
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.valueColor = valueColor
    }

    public var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(valueColor)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

/// A plain "Compressed ··· 1.19 GB" line for detail lists.
public struct PKDetailRow: View {
    public let title: String
    public let value: String

    public init(title: String, value: String) {
        self.title = title
        self.value = value
    }

    public var body: some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit()
        }
        .font(.system(size: 11))
    }
}

/// A small boxed reading, e.g. "CPU / 49 °C".
public struct PKMiniStat: View {
    public let symbol: String
    public let title: String
    public let value: String
    public var color: Color = .primary
    @Environment(\.colorScheme) private var scheme

    public init(symbol: String, title: String, value: String, color: Color = .primary) {
        self.symbol = symbol
        self.title = title
        self.value = value
        self.color = color
    }

    public var body: some View {
        VStack(spacing: 3) {
            Label(title, systemImage: symbol)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(height: 13)
            Text(value)
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(scheme == .dark ? 0.05 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(PanelChrome.border(scheme), lineWidth: 0.7)
        )
    }
}

/// A rounded progress bar in a given colour.
public struct PKMeter: View {
    public let fraction: Double
    public var color: Color = .accentColor
    public var height: CGFloat = 6

    public init(fraction: Double, color: Color = .accentColor, height: CGFloat = 6) {
        self.fraction = fraction
        self.color = color
        self.height = height
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                Capsule()
                    .fill(color.gradient)
                    .frame(width: max(height, proxy.size.width * min(max(fraction, 0), 1)))
                    .opacity(fraction > 0 ? 1 : 0)
            }
        }
        .frame(height: height)
        .animation(PKMotion.shift, value: fraction)
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

/// "CPU ━━━━━──── 20%": title, meter, value on one line.
public struct PKMeterRow: View {
    public let title: String
    public let fraction: Double
    public var color: Color = .accentColor
    public var value: String?

    public init(title: String, fraction: Double, color: Color = .accentColor, value: String? = nil) {
        self.title = title
        self.fraction = fraction
        self.color = color
        self.value = value
    }

    public var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12))
                .frame(width: 58, alignment: .leading)
            PKMeter(fraction: fraction, color: color)
            Text(value ?? "\(Int((fraction * 100).rounded()))%")
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .frame(minWidth: 40, alignment: .trailing)
        }
    }
}

/// Coloured capsule label, e.g. "● Normal".
public struct PKBadge: View {
    public let text: String
    public var color: Color = .green

    public init(text: String, color: Color = .green) {
        self.text = text
        self.color = color
    }

    public var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.16), in: Capsule())
    }
}

/// An area chart of recent samples, newest on the right, with a dashed line at the top
/// of the scale and its label (e.g. "100%").
///
/// `series` can hold one or two lines (download and upload, say); each is drawn in its colour.
public struct PKChart: View {
    public struct Series {
        public var values: [Double]
        public var color: Color

        public init(values: [Double], color: Color) {
            self.values = values
            self.color = color
        }
    }

    public let series: [Series]
    public let capacity: Int
    /// The value at the top of the chart. Nil scales to the largest value shown.
    public var maximum: Double?
    public var scaleLabel: ((Double) -> String)?
    public var height: CGFloat = 34

    public init(values: [Double], color: Color, capacity: Int, maximum: Double? = 1, height: CGFloat = 34, scaleLabel: ((Double) -> String)? = { "\(Int(($0 * 100).rounded()))%" }) {
        self.series = [Series(values: values, color: color)]
        self.capacity = capacity
        self.maximum = maximum
        self.height = height
        self.scaleLabel = scaleLabel
    }

    public init(series: [Series], capacity: Int, maximum: Double? = nil, height: CGFloat = 34, scaleLabel: ((Double) -> String)? = nil) {
        self.series = series
        self.capacity = capacity
        self.maximum = maximum
        self.height = height
        self.scaleLabel = scaleLabel
    }

    private var top: Double {
        if let maximum { return maximum }
        let peak = series.flatMap(\.values).max() ?? 0
        return Self.niceCeiling(peak)
    }

    public var body: some View {
        let scaleTop = max(top, .ulpOfOne)
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                // Scale line at the top.
                Path { path in
                    path.move(to: CGPoint(x: 0, y: 0.5))
                    path.addLine(to: CGPoint(x: size.width, y: 0.5))
                }
                .stroke(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 0.7, dash: [2, 3]))

                ForEach(Array(series.enumerated()), id: \.offset) { _, line in
                    let points = Self.points(line.values, capacity: capacity, top: scaleTop, in: size)
                    if let first = points.first, let last = points.last, points.count > 1 {
                        Path { path in
                            path.move(to: CGPoint(x: first.x, y: size.height))
                            points.forEach { path.addLine(to: $0) }
                            path.addLine(to: CGPoint(x: last.x, y: size.height))
                            path.closeSubpath()
                        }
                        .fill(LinearGradient(colors: [line.color.opacity(0.30), line.color.opacity(0.02)],
                                             startPoint: .top, endPoint: .bottom))
                        Path { path in
                            path.move(to: first)
                            points.dropFirst().forEach { path.addLine(to: $0) }
                        }
                        .stroke(line.color, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                    }
                }

                if let scaleLabel {
                    Text(scaleLabel(scaleTop))
                        .font(.system(size: 8.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 3)
                        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                        .offset(x: 2, y: -6)
                }
            }
        }
        .frame(height: height)
        .padding(.top, scaleLabel == nil ? 0 : 6)
        .accessibilityHidden(true)
    }

    private static func points(_ values: [Double], capacity: Int, top: Double, in size: CGSize) -> [CGPoint] {
        let shown = values.suffix(capacity)
        let step = size.width / CGFloat(max(capacity - 1, 1))
        let offset = CGFloat(capacity - shown.count) * step
        return shown.enumerated().map { index, value in
            CGPoint(x: offset + CGFloat(index) * step,
                    y: 1 + (size.height - 2) * (1 - CGFloat(min(max(value / top, 0), 1))))
        }
    }

    /// Rounds a peak up to 1, 2 or 5 × a power of ten so the scale label reads nicely.
    public static func niceCeiling(_ value: Double) -> Double {
        guard value > 0 else { return 1 }
        let magnitude = pow(10, floor(log10(value)))
        for step in [1.0, 2.0, 5.0, 10.0] where value <= step * magnitude {
            return step * magnitude
        }
        return 10 * magnitude
    }
}

/// Ring buffer helper for chart histories.
public extension Array where Element == Double {
    mutating func appendCapped(_ value: Double, capacity: Int) {
        append(value)
        if count > capacity { removeFirst(count - capacity) }
    }
}
