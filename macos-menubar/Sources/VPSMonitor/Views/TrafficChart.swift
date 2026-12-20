import SwiftUI
import Charts

struct TrafficChart: View {
    let days: [DayUsage]

    private func amount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                legendItem("Inbound", color: .teal)
                legendItem("Outbound", color: .indigo)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Chart {
                ForEach(days, id: \.date) { day in
                    BarMark(
                        x: .value("Date", String(day.date.suffix(5)).replacingOccurrences(of: "-", with: "/")),
                        y: .value("Inbound", day.rx)
                    )
                    .foregroundStyle(Color.teal)

                    BarMark(
                        x: .value("Date", String(day.date.suffix(5)).replacingOccurrences(of: "-", with: "/")),
                        y: .value("Outbound", day.tx)
                    )
                    .foregroundStyle(Color.indigo)
                    .annotation(position: .top, spacing: 3) {
                        Text(day.date == days.last?.date ? amount(day.rx + day.tx) : "")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let bytes = value.as(Int64.self) {
                            Text(amount(bytes))
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks { _ in
                    AxisValueLabel()
                }
            }
            .chartLegend(.hidden)
        }
        .frame(height: 145)
    }

    private func legendItem(_ title: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title)
        }
    }
}
