import SwiftUI
import Charts

struct PingChart: View {
    let targets: [PingTarget]
    let autoScaleCN: Bool

    private struct Sample: Identifiable {
        let id: String
        let series: String
        let date: Date
        let ms: Double
        let loss: Double
        let color: Color
    }

    private struct LossMarker: Identifiable {
        let id: String
        let date: Date
        let ms: Double
        let loss: Double
    }

    private var samples: [Sample] {
        var out: [Sample] = []
        for t in targets {
            for (i, p) in t.points.enumerated() {
                if let ms = p.ms {
                    out.append(Sample(
                        id: "\(t.id)-\(p.ts)-\(i)",
                        series: t.shortName,
                        date: Date(timeIntervalSince1970: TimeInterval(p.ts)),
                        ms: ms,
                        loss: p.loss,
                        color: t.lineColor
                    ))
                }
            }
        }
        return out
    }

    private var yDomain: ClosedRange<Double> {
        let vals = samples.map(\.ms)
        guard let lo = vals.min(), let hi = vals.max() else { return 0...200 }
        if autoScaleCN {
            let margin = max(10, (hi - lo) * 0.25)
            let minY = max(0, floor((lo - margin) / 5) * 5)
            let maxY = max(minY + 15, ceil((hi + margin) / 5) * 5)
            return minY...maxY
        }
        let maxY = max(10, ceil((hi * 1.15) / 10) * 10)
        return 0...maxY
    }

    private var lossMarkers: [LossMarker] {
        let baseY = yDomain.lowerBound
        var out: [LossMarker] = []
        for t in targets {
            for (i, p) in t.points.enumerated() where p.loss > 0 {
                out.append(LossMarker(
                    id: "loss-\(t.id)-\(p.ts)-\(i)",
                    date: Date(timeIntervalSince1970: TimeInterval(p.ts)),
                    ms: p.ms ?? baseY,
                    loss: p.loss
                ))
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ForEach(targets) { t in
                    HStack(spacing: 3) {
                        Circle().fill(t.lineColor).frame(width: 6, height: 6)
                        Text(t.shortName)
                    }
                }
                Spacer()
                HStack(spacing: 3) {
                    Circle().fill(Color.red).frame(width: 5, height: 5)
                    Text("Loss")
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if samples.isEmpty {
                Text("Waiting for ping samples...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 115, alignment: .center)
            } else {
                Chart {
                    ForEach(targets) { t in
                        ForEach(Array(t.points.enumerated()), id: \.offset) { _, p in
                            if let ms = p.ms {
                                LineMark(
                                    x: .value("Time", Date(timeIntervalSince1970: TimeInterval(p.ts))),
                                    y: .value("Latency", ms),
                                    series: .value("Route", t.shortName)
                                )
                                .foregroundStyle(t.lineColor)
                                .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                            }
                        }
                    }
                    ForEach(lossMarkers) { m in
                        PointMark(
                            x: .value("Time", m.date),
                            y: .value("Latency", m.ms)
                        )
                        .foregroundStyle(Color.red)
                        .symbolSize(24)
                    }
                }
                .chartYScale(domain: yDomain)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text("\(Int(v))ms").font(.system(size: 9, design: .monospaced))
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { value in
                        AxisValueLabel {
                            if let d = value.as(Date.self) {
                                Text(d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                                    .font(.system(size: 9, design: .monospaced))
                            }
                        }
                    }
                }
                .chartLegend(.hidden)
                .frame(height: 122)
            }
        }
    }
}
