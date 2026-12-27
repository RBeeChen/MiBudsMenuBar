import SwiftUI
import Charts

enum HistoryRange: String, CaseIterable, Identifiable {
    case sixHours = "6小時"
    case twentyFourHours = "24小時"
    case sevenDays = "7天"

    var id: String { rawValue }

    var seconds: Double {
        switch self {
        case .sixHours: return 6 * 3600
        case .twentyFourHours: return 24 * 3600
        case .sevenDays: return 7 * 24 * 3600
        }
    }
}

struct BatteryHistoryView: View {
    @ObservedObject var preferences: AppPreferences
    @ObservedObject var uiState: MenuBarUIState

    private var filtered: [BatteryHistorySample] {
        let cutoff = Date().timeIntervalSince1970 - uiState.historyRange.seconds
        return preferences.batteryHistory.filter { $0.timestamp >= cutoff }
    }

    var body: some View {
        MiCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionHeader(title: "電池歷史紀錄", icon: "chart.xyaxis.line")
                    Picker("", selection: $uiState.historyRange) {
                        ForEach(HistoryRange.allCases) { r in
                            Text(r.rawValue).tag(r)
                        }
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 150)
                }

                if filtered.isEmpty {
                    Text(preferences.batteryHistory.isEmpty ? "尚無電池歷史紀錄。" : "此時間範圍內沒有資料。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
                } else {
                    Chart {
                        ForEach(filtered) { sample in
                            let date = Date(timeIntervalSince1970: sample.timestamp)
                            if let l = sample.left {
                                LineMark(
                                    x: .value("時間", date),
                                    y: .value("電量", l),
                                    series: .value("部位", "左耳")
                                )
                                .foregroundStyle(by: .value("部位", "左耳"))
                                .interpolationMethod(.monotone)
                            }
                            if let r = sample.right {
                                LineMark(
                                    x: .value("時間", date),
                                    y: .value("電量", r),
                                    series: .value("部位", "右耳")
                                )
                                .foregroundStyle(by: .value("部位", "右耳"))
                                .interpolationMethod(.monotone)
                            }
                            if let c = sample.chargingCase {
                                LineMark(
                                    x: .value("時間", date),
                                    y: .value("電量", c),
                                    series: .value("部位", "充電盒")
                                )
                                .foregroundStyle(by: .value("部位", "充電盒"))
                                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                                .interpolationMethod(.monotone)
                            }
                        }
                    }
                    .chartYScale(domain: 0...100)
                    .chartForegroundStyleScale([
                        "左耳": Color.blue,
                        "右耳": Color.green,
                        "充電盒": Color.orange
                    ])
                    .chartLegend(position: .bottom, spacing: 8)
                    .frame(height: 130)
                }

                if !preferences.batteryHistory.isEmpty {
                    HStack {
                        Spacer()
                        Button("清除本機紀錄") {
                            preferences.clearBatteryHistory()
                        }
                        .font(.caption2)
                        .buttonStyle(.link)
                    }
                }
            }
        }
    }
}
