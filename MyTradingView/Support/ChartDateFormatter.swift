import Foundation
import TradingCore

/// Cached date formatters for the time axis and the crosshair label.
final class ChartDateFormatter {
    let timeZone: TimeZone
    private let clock = DateFormatter()
    private let day = DateFormatter()
    private let month = DateFormatter()
    private let year = DateFormatter()
    private let fullIntraday = DateFormatter()
    private let fullDaily = DateFormatter()
    private let fullMonthly = DateFormatter()

    init(timeZone: TimeZone, locale: Locale = .autoupdatingCurrent) {
        self.timeZone = timeZone
        for formatter in [clock, day, month, year, fullIntraday, fullDaily, fullMonthly] {
            formatter.timeZone = timeZone
            formatter.locale = locale
        }
        clock.dateFormat = "HH:mm"
        day.dateFormat = "d"
        month.setLocalizedDateFormatFromTemplate("MMM")
        year.dateFormat = "yyyy"
        fullIntraday.setLocalizedDateFormatFromTemplate("EEE d MMM yyyy HH:mm")
        fullDaily.setLocalizedDateFormatFromTemplate("EEE d MMM yyyy")
        fullMonthly.setLocalizedDateFormatFromTemplate("MMMM yyyy")
    }

    func axisLabel(_ time: TimeInterval, weight: UInt8) -> String {
        let date = Date(timeIntervalSince1970: time)
        switch weight {
        case TimeMarks.year...: return year.string(from: date)
        case TimeMarks.month...: return month.string(from: date)
        case TimeMarks.day...: return day.string(from: date)
        default: return clock.string(from: date)
        }
    }

    func crosshairLabel(_ time: TimeInterval, timeframe: Timeframe) -> String {
        let date = Date(timeIntervalSince1970: time)
        switch timeframe.unit {
        case .month: return fullMonthly.string(from: date)
        case .day, .week: return fullDaily.string(from: date)
        case .minute, .hour: return fullIntraday.string(from: date)
        }
    }
}
