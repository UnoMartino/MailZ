import Foundation

nonisolated enum SLAState: String, Sendable, Hashable {
    case none
    case ok
    case warning
    case breached
}

nonisolated struct SLAEvaluation: Sendable, Hashable {
    var state: SLAState
    var waitingMinutes: Int
    var thresholdMinutes: Int
    var remainingMinutes: Int

    var formattedBadgeText: String {
        switch state {
        case .none:
            return ""
        case .breached:
            let over = max(1, waitingMinutes - thresholdMinutes)
            return "SLA +\(Self.formatDuration(minutes: over))"
        case .warning, .ok:
            return "SLA \(Self.formatDuration(minutes: max(0, remainingMinutes)))"
        }
    }

    static func formatDuration(minutes: Int) -> String {
        if minutes >= 60 {
            let h = minutes / 60
            let m = minutes % 60
            return m == 0 ? "\(h)h" : "\(h)h \(m)m"
        }
        return "\(minutes)m"
    }
}

nonisolated enum TicketSLAEvaluator {
    private static let holidayDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone.current
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    static func evaluate(
        ticket: Ticket,
        lastMessageDate: Date,
        lastMessageIsOutgoing: Bool,
        defaultSLAMinutes: Int,
        businessHours: SLABusinessHoursConfig? = nil,
        now: Date = Date()
    ) -> SLAEvaluation {
        let threshold = max(15, ticket.slaThresholdMinutes ?? defaultSLAMinutes)
        guard ticket.status == .new || ticket.status == .open, !lastMessageIsOutgoing else {
            return SLAEvaluation(state: .none, waitingMinutes: 0, thresholdMinutes: threshold, remainingMinutes: threshold)
        }
        let elapsedMinutes: Int
        if let businessHours, businessHours.enabled {
            elapsedMinutes = elapsedBusinessMinutes(from: lastMessageDate, to: now, config: businessHours)
        } else {
            elapsedMinutes = max(0, Int(now.timeIntervalSince(lastMessageDate) / 60.0))
        }
        let remaining = threshold - elapsedMinutes
        let state: SLAState
        if elapsedMinutes >= threshold {
            state = .breached
        } else if Double(elapsedMinutes) >= Double(threshold) * 0.75 {
            state = .warning
        } else {
            state = .ok
        }
        return SLAEvaluation(
            state: state,
            waitingMinutes: elapsedMinutes,
            thresholdMinutes: threshold,
            remainingMinutes: remaining
        )
    }

    static func elapsedBusinessMinutes(
        from start: Date,
        to end: Date,
        config: SLABusinessHoursConfig,
        calendar: Calendar = .current
    ) -> Int {
        guard end > start else { return 0 }
        let startMinOfDay = min(max(0, config.startHour * 60 + config.startMinute), 24 * 60)
        let endMinOfDay = min(max(0, config.endHour * 60 + config.endMinute), 24 * 60)
        guard endMinOfDay > startMinOfDay else {
            return max(0, Int(end.timeIntervalSince(start) / 60.0))
        }

        let allowedWeekdays = Set(config.workDays)
        guard !allowedWeekdays.isEmpty else { return 0 }
        let holidaySet = Set(config.holidays.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })

        var totalSeconds: TimeInterval = 0
        var dayStart = calendar.startOfDay(for: start)
        let lastDayStart = calendar.startOfDay(for: end)

        while dayStart <= lastDayStart {
            let weekday = calendar.component(.weekday, from: dayStart)
            let isHoliday: Bool = {
                guard !holidaySet.isEmpty else { return false }
                return holidaySet.contains(holidayDateFormatter.string(from: dayStart))
            }()

            if allowedWeekdays.contains(weekday) && !isHoliday {
                if let winStart = calendar.date(byAdding: .minute, value: startMinOfDay, to: dayStart),
                   let winEnd = calendar.date(byAdding: .minute, value: endMinOfDay, to: dayStart) {
                    let effectiveStart = max(start, winStart)
                    let effectiveEnd = min(end, winEnd)
                    if effectiveEnd > effectiveStart {
                        totalSeconds += effectiveEnd.timeIntervalSince(effectiveStart)
                    }
                }
            }

            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else { break }
            dayStart = nextDay
        }

        return max(0, Int(totalSeconds / 60.0))
    }
}
