import SwiftUI
import UserNotifications
import UniformTypeIdentifiers
import Network

// ============================================================================
// MARK: - App Entry Point
// ============================================================================

@main
struct EGETrackerApp: App {
    @StateObject private var store = EGEStore()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        NotificationManager.shared.configure()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .preferredColorScheme(store.data.theme == "dark" ? .dark : .light)
                .onAppear {
                    store.checkDayRollover()
                    NotificationManager.shared.requestPermission()
                    NotificationManager.shared.rescheduleAll(from: store.data, todayStats: store.todayStats())
                    store.syncNow(showFeedback: false)
                }
                .onChange(of: scenePhase) { newPhase in
                    if newPhase == .active {
                        store.checkDayRollover()
                        store.syncNow(showFeedback: false)
                    }
                }
        }
    }
}

// ============================================================================
// MARK: - Data Models (100% Compatible with PC index.html & Legacy Saves)
// ============================================================================

enum TaskStatus: String, Codable, Equatable {
    case empty
    case done
    case failed
    case excused

    var next: TaskStatus {
        switch self {
        case .empty: return .done
        case .done: return .failed
        case .failed: return .excused
        case .excused: return .empty
        }
    }
}

struct TaskItem: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var status: TaskStatus = .empty
    var isBonus: Bool = false
    var updatedAt: TimeInterval = 0

    init(
        id: String = UUID().uuidString,
        status: TaskStatus = .empty,
        isBonus: Bool = false,
        updatedAt: TimeInterval = 0
    ) {
        self.id = id
        self.status = status
        self.isBonus = isBonus
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, status, isBonus, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        status = try c.decodeIfPresent(TaskStatus.self, forKey: .status) ?? .empty
        isBonus = try c.decodeIfPresent(Bool.self, forKey: .isBonus) ?? false
        updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0
    }
}

struct CustomSubjectMeta: Codable, Equatable {
    var name: String
    var shortName: String
    var hexColor: String
}

struct ScheduleItem: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var day: Int // 0 = Пн ... 6 = Вс
    var type: String // "school" | "tutor" | "driving" | "other"
    var title: String
    var time: String
    var note: String = ""
    var tempTime: String? = nil

    init(
        id: String = UUID().uuidString,
        day: Int,
        type: String,
        title: String,
        time: String,
        note: String = "",
        tempTime: String? = nil
    ) {
        self.id = id
        self.day = day
        self.type = type
        self.title = title
        self.time = time
        self.note = note
        self.tempTime = tempTime
    }

    enum CodingKeys: String, CodingKey {
        case id, day, type, title, time, note, tempTime
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        day = try c.decodeIfPresent(Int.self, forKey: .day) ?? 0
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "other"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Занятие"
        time = try c.decodeIfPresent(String.self, forKey: .time) ?? "17:00–18:00"
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        tempTime = try c.decodeIfPresent(String.self, forKey: .tempTime)
    }
}

struct StudyBlock: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var subject: String // "russian", "info", "math", or custom key
    var hasTime: Bool = false
    var timeStart: String = "16:00"
    var timeEnd: String = "17:00"
    var description: String
    var tasks: [TaskItem]
    var timerAccumulatedSec: Int = 0
    var timerStartedAt: TimeInterval? = nil // Unix timestamp (seconds) while running
    var timerUpdatedAt: TimeInterval = 0

    init(
        id: String = UUID().uuidString,
        subject: String,
        hasTime: Bool = false,
        timeStart: String = "16:00",
        timeEnd: String = "17:00",
        description: String,
        tasks: [TaskItem],
        timerAccumulatedSec: Int = 0,
        timerStartedAt: TimeInterval? = nil,
        timerUpdatedAt: TimeInterval = 0
    ) {
        self.id = id
        self.subject = subject
        self.hasTime = hasTime
        self.timeStart = timeStart
        self.timeEnd = timeEnd
        self.description = description
        self.tasks = tasks
        self.timerAccumulatedSec = timerAccumulatedSec
        self.timerStartedAt = timerStartedAt
        self.timerUpdatedAt = timerUpdatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, subject, hasTime, timeStart, timeEnd, description, tasks
        case timerAccumulatedSec, timerStartedAt, timerUpdatedAt, timerMinutes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? "russian"
        hasTime = try c.decodeIfPresent(Bool.self, forKey: .hasTime) ?? false
        timeStart = try c.decodeIfPresent(String.self, forKey: .timeStart) ?? "16:00"
        timeEnd = try c.decodeIfPresent(String.self, forKey: .timeEnd) ?? "17:00"
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? "Самостоятельная практика"
        tasks = try c.decodeIfPresent([TaskItem].self, forKey: .tasks) ?? []
        if let sec = try c.decodeIfPresent(Int.self, forKey: .timerAccumulatedSec) {
            timerAccumulatedSec = sec
        } else if let legacyMin = try c.decodeIfPresent(Int.self, forKey: .timerMinutes) {
            timerAccumulatedSec = legacyMin * 60
        } else {
            timerAccumulatedSec = 0
        }
        if let started = try c.decodeIfPresent(TimeInterval.self, forKey: .timerStartedAt) {
            timerStartedAt = started > 1_000_000_000_000 ? started / 1000.0 : started
        } else {
            timerStartedAt = nil
        }
        timerUpdatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .timerUpdatedAt) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(subject, forKey: .subject)
        try c.encode(hasTime, forKey: .hasTime)
        try c.encode(timeStart, forKey: .timeStart)
        try c.encode(timeEnd, forKey: .timeEnd)
        try c.encode(description, forKey: .description)
        try c.encode(tasks, forKey: .tasks)
        try c.encode(timerAccumulatedSec, forKey: .timerAccumulatedSec)
        try c.encode(timerStartedAt, forKey: .timerStartedAt)
        try c.encode(timerUpdatedAt, forKey: .timerUpdatedAt)
    }

    func elapsedSeconds(now: Date = Date()) -> Int {
        var sec = timerAccumulatedSec
        if let started = timerStartedAt {
            sec += max(0, Int(now.timeIntervalSince1970 - started))
        }
        return sec
    }
}

struct NotificationSettings: Codable, Equatable {
    var tutor30: Bool = true
    var tutor15: Bool = true
    var prep10: Bool = true
    var eveningEnabled: Bool = true
    var eveningTime: String = "20:00"

    init(
        tutor30: Bool = true,
        tutor15: Bool = true,
        prep10: Bool = true,
        eveningEnabled: Bool = true,
        eveningTime: String = "20:00"
    ) {
        self.tutor30 = tutor30
        self.tutor15 = tutor15
        self.prep10 = prep10
        self.eveningEnabled = eveningEnabled
        self.eveningTime = eveningTime
    }

    enum CodingKeys: String, CodingKey {
        case tutor30, tutor15, prep10, eveningEnabled, eveningTime
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tutor30 = try c.decodeIfPresent(Bool.self, forKey: .tutor30) ?? true
        tutor15 = try c.decodeIfPresent(Bool.self, forKey: .tutor15) ?? true
        prep10 = try c.decodeIfPresent(Bool.self, forKey: .prep10) ?? true
        eveningEnabled = try c.decodeIfPresent(Bool.self, forKey: .eveningEnabled) ?? true
        eveningTime = try c.decodeIfPresent(String.self, forKey: .eveningTime) ?? "20:00"
    }
}

struct ExamDates: Codable, Equatable {
    var russian: String = "2027-06-04"
    var math: String = "2027-06-07"
    var info: String = "2027-06-18"

    init(russian: String = "2027-06-04", math: String = "2027-06-07", info: String = "2027-06-18") {
        self.russian = russian
        self.math = math
        self.info = info
    }

    enum CodingKeys: String, CodingKey {
        case russian, math, info
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        russian = try c.decodeIfPresent(String.self, forKey: .russian) ?? "2027-06-04"
        math = try c.decodeIfPresent(String.self, forKey: .math) ?? "2027-06-07"
        info = try c.decodeIfPresent(String.self, forKey: .info) ?? "2027-06-18"
    }
}

struct DayLog: Codable, Equatable {
    var status: String = "none" // "green" | "yellow" | "red" | "none"
    var soloSeconds: Int = 0
    var solvedBySubject: [String: Int] = [:]
    var notes: [String: String] = [:]

    init(
        status: String = "none",
        soloSeconds: Int = 0,
        solvedBySubject: [String: Int] = [:],
        notes: [String: String] = [:]
    ) {
        self.status = status
        self.soloSeconds = soloSeconds
        self.solvedBySubject = solvedBySubject
        self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case status, soloSeconds, solvedBySubject, notes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "none"
        soloSeconds = try c.decodeIfPresent(Int.self, forKey: .soloSeconds) ?? 0
        solvedBySubject = try c.decodeIfPresent([String: Int].self, forKey: .solvedBySubject) ?? [:]
        notes = try c.decodeIfPresent([String: String].self, forKey: .notes) ?? [:]
    }
}

struct MockGoals: Codable, Equatable {
    var russian: Int = 85
    var math: Int = 80
    var info: Int = 85

    init(russian: Int = 85, math: Int = 80, info: Int = 85) {
        self.russian = russian
        self.math = math
        self.info = info
    }

    enum CodingKeys: String, CodingKey {
        case russian, math, info
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        russian = try c.decodeIfPresent(Int.self, forKey: .russian) ?? 85
        math = try c.decodeIfPresent(Int.self, forKey: .math) ?? 80
        info = try c.decodeIfPresent(Int.self, forKey: .info) ?? 85
    }
}

struct MockExam: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var subject: String // "russian" | "math" | "info"
    var score: Int
    var dateISO: String
    var note: String = ""

    init(id: String = UUID().uuidString, subject: String, score: Int, dateISO: String, note: String = "") {
        self.id = id
        self.subject = subject
        self.score = score
        self.dateISO = dateISO
        self.note = note
    }

    enum CodingKeys: String, CodingKey {
        case id, subject, score, dateISO, note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? "russian"
        score = try c.decodeIfPresent(Int.self, forKey: .score) ?? 0
        dateISO = try c.decodeIfPresent(String.self, forKey: .dateISO) ?? DateHelper.todayISO()
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

struct AppData: Codable, Equatable {
    var updatedAt: TimeInterval = 0
    var resetAt: TimeInterval = 0
    var theme: String = "dark"
    var lastActiveDateISO: String
    var customSubjects: [String: CustomSubjectMeta] = [:]
    var defaultNorms: [String: Int] = ["russian": 10, "info": 8]
    var exams: ExamDates = ExamDates()
    var notifications: NotificationSettings = NotificationSettings()
    var baseStreak: Int = 0
    var bestStreak: Int = 0
    var historicalSoloSeconds: Int = 0
    var historicalSolved: [String: Int] = ["russian": 0, "info": 0]
    var todaySavedSoloSec: Int = 0
    var todayStopwatchSec: Int = 0
    var todayStopwatchStartedAt: TimeInterval? = nil
    var todayStopwatchUpdatedAt: TimeInterval = 0
    var dayLogs: [String: DayLog] = [:]
    var todayNotes: [String: String] = [:]
    var todayNotesUpdatedAt: [String: TimeInterval] = [:]
    var deletedTaskIds: [String: TimeInterval] = [:]
    var mocksExpanded: Bool = false
    var mockGoals: MockGoals = MockGoals()
    var mockExams: [MockExam] = []
    var schedule: [ScheduleItem]
    var studyBlocks: [Int: [StudyBlock]]

    init(
        updatedAt: TimeInterval = 0,
        resetAt: TimeInterval = 0,
        theme: String = "dark",
        lastActiveDateISO: String,
        customSubjects: [String: CustomSubjectMeta] = [:],
        defaultNorms: [String: Int] = ["russian": 10, "info": 8],
        exams: ExamDates = ExamDates(),
        notifications: NotificationSettings = NotificationSettings(),
        baseStreak: Int = 0,
        bestStreak: Int = 0,
        historicalSoloSeconds: Int = 0,
        historicalSolved: [String: Int] = ["russian": 0, "info": 0],
        todaySavedSoloSec: Int = 0,
        todayStopwatchSec: Int = 0,
        todayStopwatchStartedAt: TimeInterval? = nil,
        todayStopwatchUpdatedAt: TimeInterval = 0,
        dayLogs: [String: DayLog] = [:],
        todayNotes: [String: String] = [:],
        todayNotesUpdatedAt: [String: TimeInterval] = [:],
        deletedTaskIds: [String: TimeInterval] = [:],
        mocksExpanded: Bool = false,
        mockGoals: MockGoals = MockGoals(),
        mockExams: [MockExam] = [],
        schedule: [ScheduleItem],
        studyBlocks: [Int: [StudyBlock]]
    ) {
        self.updatedAt = updatedAt
        self.resetAt = resetAt
        self.theme = theme
        self.lastActiveDateISO = lastActiveDateISO
        self.customSubjects = customSubjects
        self.defaultNorms = defaultNorms
        self.exams = exams
        self.notifications = notifications
        self.baseStreak = baseStreak
        self.bestStreak = bestStreak
        self.historicalSoloSeconds = historicalSoloSeconds
        self.historicalSolved = historicalSolved
        self.todaySavedSoloSec = todaySavedSoloSec
        self.todayStopwatchSec = todayStopwatchSec
        self.todayStopwatchStartedAt = todayStopwatchStartedAt
        self.todayStopwatchUpdatedAt = todayStopwatchUpdatedAt
        self.dayLogs = dayLogs
        self.todayNotes = todayNotes
        self.todayNotesUpdatedAt = todayNotesUpdatedAt
        self.deletedTaskIds = deletedTaskIds
        self.mocksExpanded = mocksExpanded
        self.mockGoals = mockGoals
        self.mockExams = mockExams
        self.schedule = schedule
        self.studyBlocks = studyBlocks
    }

    enum CodingKeys: String, CodingKey {
        case updatedAt, resetAt
        case theme, lastActiveDateISO, customSubjects, defaultNorms, exams, notifications
        case baseStreak, bestStreak, historicalSoloSeconds, historicalSolved
        case todaySavedSoloSec, todayStopwatchSec, todayStopwatchStartedAt, todayStopwatchUpdatedAt
        case dayLogs, calendarHistory, todayNotes, todayNotesUpdatedAt, deletedTaskIds
        case mocksExpanded, mockGoals, mockExams
        case schedule, studyBlocks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0
        resetAt = try c.decodeIfPresent(TimeInterval.self, forKey: .resetAt) ?? 0
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? "dark"
        lastActiveDateISO = try c.decodeIfPresent(String.self, forKey: .lastActiveDateISO) ?? DateHelper.todayISO()
        customSubjects = try c.decodeIfPresent([String: CustomSubjectMeta].self, forKey: .customSubjects) ?? [:]
        defaultNorms = try c.decodeIfPresent([String: Int].self, forKey: .defaultNorms) ?? ["russian": 10, "info": 8]
        exams = try c.decodeIfPresent(ExamDates.self, forKey: .exams) ?? ExamDates()
        notifications = try c.decodeIfPresent(NotificationSettings.self, forKey: .notifications) ?? NotificationSettings()
        baseStreak = try c.decodeIfPresent(Int.self, forKey: .baseStreak) ?? 0
        bestStreak = try c.decodeIfPresent(Int.self, forKey: .bestStreak) ?? baseStreak
        historicalSoloSeconds = try c.decodeIfPresent(Int.self, forKey: .historicalSoloSeconds) ?? 0
        historicalSolved = try c.decodeIfPresent([String: Int].self, forKey: .historicalSolved) ?? ["russian": 0, "info": 0]
        todaySavedSoloSec = try c.decodeIfPresent(Int.self, forKey: .todaySavedSoloSec) ?? 0
        todayStopwatchSec = try c.decodeIfPresent(Int.self, forKey: .todayStopwatchSec) ?? 0
        if let started = try c.decodeIfPresent(TimeInterval.self, forKey: .todayStopwatchStartedAt) {
            todayStopwatchStartedAt = started > 1_000_000_000_000 ? started / 1000.0 : started
        } else {
            todayStopwatchStartedAt = nil
        }
        todayStopwatchUpdatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .todayStopwatchUpdatedAt) ?? 0
        todayNotes = try c.decodeIfPresent([String: String].self, forKey: .todayNotes) ?? [:]
        todayNotesUpdatedAt = try c.decodeIfPresent([String: TimeInterval].self, forKey: .todayNotesUpdatedAt) ?? [:]
        deletedTaskIds = try c.decodeIfPresent([String: TimeInterval].self, forKey: .deletedTaskIds) ?? [:]
        mocksExpanded = try c.decodeIfPresent(Bool.self, forKey: .mocksExpanded) ?? false
        mockGoals = try c.decodeIfPresent(MockGoals.self, forKey: .mockGoals) ?? MockGoals()
        mockExams = try c.decodeIfPresent([MockExam].self, forKey: .mockExams) ?? []
        schedule = try c.decodeIfPresent([ScheduleItem].self, forKey: .schedule) ?? EGEStore.defaultSchedule()

        // Decode studyBlocks from string-keyed JSON {"0": [...]} (PC/Cloud) OR legacy Swift [Int: [StudyBlock]]
        if let strMap = try? c.decode([String: [StudyBlock]].self, forKey: .studyBlocks) {
            var parsed: [Int: [StudyBlock]] = [:]
            for d in 0..<7 {
                parsed[d] = strMap[String(d)] ?? []
            }
            studyBlocks = parsed
        } else if let intMap = try? c.decode([Int: [StudyBlock]].self, forKey: .studyBlocks) {
            studyBlocks = intMap
        } else {
            studyBlocks = EGEStore.defaultStudyBlocks()
        }

        if let logs = try c.decodeIfPresent([String: DayLog].self, forKey: .dayLogs) {
            dayLogs = logs
        } else if let legacyHistory = try c.decodeIfPresent([String: String].self, forKey: .calendarHistory) {
            var migrated: [String: DayLog] = [:]
            for (iso, status) in legacyHistory {
                migrated[iso] = DayLog(status: status)
            }
            dayLogs = migrated
        } else {
            dayLogs = [:]
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(resetAt, forKey: .resetAt)
        try c.encode(theme, forKey: .theme)
        try c.encode(lastActiveDateISO, forKey: .lastActiveDateISO)
        try c.encode(customSubjects, forKey: .customSubjects)
        try c.encode(defaultNorms, forKey: .defaultNorms)
        try c.encode(exams, forKey: .exams)
        try c.encode(notifications, forKey: .notifications)
        try c.encode(baseStreak, forKey: .baseStreak)
        try c.encode(bestStreak, forKey: .bestStreak)
        try c.encode(historicalSoloSeconds, forKey: .historicalSoloSeconds)
        try c.encode(historicalSolved, forKey: .historicalSolved)
        try c.encode(todaySavedSoloSec, forKey: .todaySavedSoloSec)
        try c.encode(todayStopwatchSec, forKey: .todayStopwatchSec)
        try c.encode(todayStopwatchStartedAt, forKey: .todayStopwatchStartedAt)
        try c.encode(todayStopwatchUpdatedAt, forKey: .todayStopwatchUpdatedAt)
        try c.encode(dayLogs, forKey: .dayLogs)
        try c.encode(todayNotes, forKey: .todayNotes)
        try c.encode(todayNotesUpdatedAt, forKey: .todayNotesUpdatedAt)
        try c.encode(deletedTaskIds, forKey: .deletedTaskIds)
        try c.encode(mocksExpanded, forKey: .mocksExpanded)
        try c.encode(mockGoals, forKey: .mockGoals)
        try c.encode(mockExams, forKey: .mockExams)
        try c.encode(schedule, forKey: .schedule)

        // Always encode studyBlocks as string-keyed JSON object {"0": [...]} for 100% PC compatibility
        var strMap: [String: [StudyBlock]] = [:]
        for d in 0..<7 {
            strMap[String(d)] = studyBlocks[d] ?? []
        }
        try c.encode(strMap, forKey: .studyBlocks)
    }
}

// ============================================================================
// MARK: - Helper Utilities
// ============================================================================

enum DateHelper {
    static let dayShort = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
    static let dayFull = ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"]
    static let dayAccusative = ["понедельник", "вторник", "среду", "четверг", "пятницу", "субботу", "воскресенье"]
    static let monthsRu = ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь", "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"]

    static var isoFormatter: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }

    static func todayISO() -> String {
        isoFormatter.string(from: Date())
    }

    static func todayDayIndex() -> Int {
        let weekday = Calendar.current.component(.weekday, from: Date())
        return (weekday + 5) % 7 // 0 = Пн ... 6 = Вс
    }

    static func appleWeekday(for appDayIndex: Int) -> Int {
        appDayIndex == 6 ? 1 : appDayIndex + 2
    }

    static func shortDateLabel(for date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "EE, d MMM"
        let str = f.string(from: date).replacingOccurrences(of: ".", with: "")
        return str.prefix(1).uppercased() + str.dropFirst()
    }

    static func monthTitle(year: Int, month: Int) -> String {
        let idx = max(1, min(12, month)) - 1
        return "\(monthsRu[idx]) \(year)"
    }

    static func date(fromISO iso: String) -> Date {
        isoFormatter.date(from: iso) ?? Date()
    }

    static func dayMonthLabel(fromISO iso: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM"
        return f.string(from: date(fromISO: iso))
    }

    static func fullDateLabel(fromISO iso: String) -> String {
        let dt = date(fromISO: iso)
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM yyyy"
        let weekday = (Calendar.current.component(.weekday, from: dt) + 5) % 7
        return "\(f.string(from: dt)) • \(dayFull[weekday])"
    }

    static func timeToDate(_ timeStr: String) -> Date {
        let parts = timeStr.split(separator: ":").compactMap { Int($0) }
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = parts.count > 0 ? parts[0] : 16
        comps.minute = parts.count > 1 ? parts[1] : 0
        return Calendar.current.date(from: comps) ?? Date()
    }

    static func dateToTimeString(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", comps.hour ?? 16, comps.minute ?? 0)
    }

    static func calcLessonsRemaining(examDateISO: String, lessonsPerWeek: Int) -> (days: Int, lessons: Int) {
        let now = Calendar.current.startOfDay(for: Date())
        let target = Calendar.current.startOfDay(for: date(fromISO: examDateISO))
        let days = Calendar.current.dateComponents([.day], from: now, to: target).day ?? 0
        if days <= 0 { return (0, 0) }
        let lessons = max(1, Int(floor((Double(days) / 7.0) * Double(lessonsPerWeek))))
        return (days, lessons)
    }

    static func formatHHMMSS(_ totalSeconds: Int) -> String {
        let s = max(0, totalSeconds)
        let h = s / 3600
        let m = (s % 3600) / 60
        let sec = s % 60
        return String(format: "%02d:%02d:%02d", h, m, sec)
    }

    static func formatHumanDuration(_ totalSeconds: Int) -> String {
        let s = max(0, totalSeconds)
        if s == 0 { return "0 мин" }
        let h = s / 3600
        let m = (s % 3600) / 60
        if h > 0 && m > 0 { return "\(h) ч \(m) м" }
        if h > 0 { return "\(h) ч" }
        if m > 0 { return "\(m) мин" }
        return "\(s) сек"
    }
}

extension Color {
    init(hex: String) {
        let clean = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: clean).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

enum Haptics {
    static func light() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func medium() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}

// ============================================================================
// MARK: - Notification Manager (Local Push Notifications + Smart Evening Push)
// ============================================================================

final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    private let motivationPhrases = [
        "Не откладывай на потом — сделаешь сейчас и будешь спокойно отдыхать.",
        "Лучше закрыть это сейчас, чтобы потом не копить на завтра.",
        "Просто начни с первого номера — дальше пойдёт легче."
    ]

    func configure() {
        UNUserNotificationCenter.current().delegate = self
    }

    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func rescheduleAll(from data: AppData, todayStats: EGEStore.TodayStats) {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()

        // 1. Tutor reminders (30 min & 15 min before)
        for item in data.schedule where item.type == "tutor" {
            let activeRange = item.tempTime ?? item.time
            let startStr = activeRange.components(separatedBy: CharacterSet(charactersIn: "–-")).first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let (hour, minute) = parseHourMinute(startStr) else { continue }

            if data.notifications.tutor30 {
                scheduleWeekly(
                    id: "tutor30_\(item.id)",
                    title: "ЕГЭ Трекер • Репетитор через 30 мин",
                    body: "В \(startStr) начнётся занятие: \(item.title) (\(activeRange)).",
                    appDay: item.day,
                    hour: hour,
                    minute: minute,
                    offsetMinutes: -30
                )
            }
            if data.notifications.tutor15 {
                scheduleWeekly(
                    id: "tutor15_\(item.id)",
                    title: "ЕГЭ Трекер • Репетитор через 15 мин",
                    body: "В \(startStr) начнётся занятие: \(item.title) (\(activeRange)). Подготовь материалы.",
                    appDay: item.day,
                    hour: hour,
                    minute: minute,
                    offsetMinutes: -15
                )
            }
        }

        // 2. Self-prep reminders ONLY for blocks where user explicitly turned on time
        if data.notifications.prep10 {
            for (dayIdx, blocks) in data.studyBlocks {
                for (bIdx, block) in blocks.enumerated() where block.hasTime {
                    guard let (hour, minute) = parseHourMinute(block.timeStart) else { continue }
                    let subjName = subjectDisplayName(block.subject, custom: data.customSubjects)
                    let phrase = motivationPhrases[(dayIdx + bIdx) % motivationPhrases.count]
                    scheduleWeekly(
                        id: "prep10_\(block.id)",
                        title: "ЕГЭ Трекер • Подготовка через 10 мин",
                        body: "Скоро старт: \(subjName) (\(block.timeStart)–\(block.timeEnd)). \(phrase)",
                        appDay: dayIdx,
                        hour: hour,
                        minute: minute,
                        offsetMinutes: -10
                    )
                }
            }
        }

        // 3. Smart Evening Reminder
        updateEveningReminder(data: data, todayStats: todayStats)
    }

    func updateEveningReminder(data: AppData, todayStats: EGEStore.TodayStats) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["evening_today_reminder"])

        guard data.notifications.eveningEnabled, todayStats.empty > 0,
              let (hour, minute) = parseHourMinute(data.notifications.eveningTime) else {
            return
        }

        var parts: [String] = []
        if todayStats.rusRemaining > 0 { parts.append("\(todayStats.rusRemaining) по русскому") }
        if todayStats.infRemaining > 0 { parts.append("\(todayStats.infRemaining) по инфе") }
        let bodyText = parts.isEmpty
            ? "Осталось \(todayStats.empty) заданий — успеешь закрыть до конца дня!"
            : "Осталось \(parts.joined(separator: " и ")) — успеешь закрыть до конца дня!"

        let now = Date()
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: now)
        comps.hour = hour
        comps.minute = minute
        guard let fireDate = Calendar.current.date(from: comps), fireDate > now else { return }

        let content = UNMutableNotificationContent()
        content.title = "ЕГЭ Трекер • Не забудь закрыть норму"
        content.body = bodyText
        content.sound = .default
        content.interruptionLevel = .timeSensitive

        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        let req = UNNotificationRequest(identifier: "evening_today_reminder", content: content, trigger: trigger)
        center.add(req)
    }

    func sendTestTutorNotification() {
        sendImmediate(
            title: "ЕГЭ Трекер • Репетитор через 15 мин",
            body: "Скоро начнётся занятие с репетитором. Подготовь тетрадь и материалы."
        )
    }

    func sendTestEveningNotification(todayStats: EGEStore.TodayStats, timeStr: String) {
        if todayStats.empty == 0 {
            sendImmediate(
                title: "Вечерний пуш не придёт ✅",
                body: "На сегодня уже нет незакрытых заданий — можешь спокойно отдыхать!"
            )
            return
        }
        var parts: [String] = []
        if todayStats.rusRemaining > 0 { parts.append("\(todayStats.rusRemaining) по русскому") }
        if todayStats.infRemaining > 0 { parts.append("\(todayStats.infRemaining) по инфе") }
        let bodyText = parts.isEmpty
            ? "Осталось \(todayStats.empty) заданий — успеешь закрыть до конца дня!"
            : "Осталось \(parts.joined(separator: " и ")) — успеешь закрыть до конца дня!"
        sendImmediate(title: "ЕГЭ Трекер • Напоминание (\(timeStr))", body: bodyText)
    }

    private func sendImmediate(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1.0, repeats: false)
        let req = UNNotificationRequest(identifier: "test_\(UUID().uuidString)", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req)
    }

    private func scheduleWeekly(id: String, title: String, body: String, appDay: Int, hour: Int, minute: Int, offsetMinutes: Int) {
        var totalMins = hour * 60 + minute + offsetMinutes
        var targetDay = appDay
        if totalMins < 0 {
            totalMins += 1440
            targetDay = (appDay + 6) % 7
        }
        let finalHour = (totalMins / 60) % 24
        let finalMin = totalMins % 60

        var comps = DateComponents()
        comps.weekday = DateHelper.appleWeekday(for: targetDay)
        comps.hour = finalHour
        comps.minute = finalMin

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive

        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

    private func parseHourMinute(_ str: String) -> (Int, Int)? {
        let parts = str.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return (parts[0], parts[1])
    }

    private func subjectDisplayName(_ key: String, custom: [String: CustomSubjectMeta]) -> String {
        if key == "russian" { return "Русский язык" }
        if key == "info" { return "Информатика" }
        if key == "math" { return "Математика (профиль)" }
        return custom[key]?.name ?? key
    }
}

// ============================================================================
// MARK: - Store (State Management + Persistence + GitHub Gist Cloud Sync)
// ============================================================================

enum CloudSyncStatus: Equatable {
    case disconnected
    case offline
    case syncing
    case synced
    case error

    var color: Color {
        switch self {
        case .disconnected: return .gray
        case .offline: return .orange
        case .syncing: return Color(hex: "0A84FF")
        case .synced: return Color(hex: "34C759")
        case .error: return Color(hex: "FF453A")
        }
    }
}

private struct GistFileContent: Decodable {
    let content: String?
}

private struct GistResponse: Decodable {
    let id: String
    let files: [String: GistFileContent]?
}

final class EGEStore: ObservableObject {
    @Published var data: AppData
    @Published var toastMessage: String?
    @Published var syncStatus: CloudSyncStatus = .disconnected
    @Published var syncSubtitle: String = "Не подключено"

    private let storageKey = "ege_tracker_swiftui_v1"
    private let tokenKey = "ege_tracker_github_token"
    private let gistIdKey = "ege_tracker_github_gist_id"
    private let lastSyncedKey = "ege_tracker_last_synced_at"
    private let dirtyKey = "ege_tracker_has_pending_local"
    private let syncBaseKey = "ege_tracker_sync_base_v1"
    private let syncFilename = "ege_tracker_sync.json"

    private let customPalette = ["30D158", "64D2FF", "FF375F", "FFD60A"]
    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "ege.network.monitor")
    private var isOnline = true
    private var isSyncBusy = false
    private var pushWorkItem: DispatchWorkItem?
    private var bgSyncTimer: Timer?

    var hasGitHubToken: Bool {
        !githubToken.isEmpty
    }

    private var githubToken: String {
        (UserDefaults.standard.string(forKey: tokenKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init() {
        if let saved = UserDefaults.standard.data(forKey: "ege_tracker_swiftui_v1"),
           let decoded = try? JSONDecoder().decode(AppData.self, from: saved) {
            self.data = decoded
        } else {
            self.data = EGEStore.defaultData()
        }

        if hasGitHubToken {
            syncStatus = .syncing
            syncSubtitle = "Подключение…"
        }

        startNetworkMonitor()
        startPeriodicSync()
    }

    deinit {
        pathMonitor.cancel()
        bgSyncTimer?.invalidate()
    }

    private func startNetworkMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                let nowOnline = (path.status == .satisfied)
                let wasOffline = !self.isOnline
                self.isOnline = nowOnline

                guard self.hasGitHubToken else { return }
                if !nowOnline {
                    self.syncStatus = .offline
                    self.syncSubtitle = "Офлайн • сохранено локально"
                } else if wasOffline {
                    self.syncStatus = .syncing
                    self.syncSubtitle = "Сеть вернулась…"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                        self?.syncNow(showFeedback: false)
                    }
                }
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    private func startPeriodicSync() {
        bgSyncTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.isOnline && self.hasGitHubToken && self.pushWorkItem == nil && !self.isSyncBusy {
                self.syncNow(showFeedback: false)
            }
        }
    }

    func save(rescheduleNotifications: Bool = false, triggerCloudPush: Bool = true) {
        if triggerCloudPush {
            data.updatedAt = Date().timeIntervalSince1970
            UserDefaults.standard.set(true, forKey: dirtyKey)
        }
        if let encoded = try? JSONEncoder().encode(data) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
        let stats = todayStats()
        if rescheduleNotifications {
            NotificationManager.shared.rescheduleAll(from: data, todayStats: stats)
        } else {
            NotificationManager.shared.updateEveningReminder(data: data, todayStats: stats)
        }
        if triggerCloudPush {
            scheduleCloudPush()
        }
    }

    func showToast(_ message: String) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            toastMessage = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
            if self?.toastMessage == message {
                withAnimation { self?.toastMessage = nil }
            }
        }
    }

    // MARK: - GitHub Secret Gist Sync Engine
    func connectGitHubToken(_ rawToken: String) {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            showToast("Вставь скопированный токен GitHub")
            return
        }
        UserDefaults.standard.set(token, forKey: tokenKey)
        UserDefaults.standard.removeObject(forKey: gistIdKey)
        UserDefaults.standard.removeObject(forKey: lastSyncedKey)
        syncNow(showFeedback: true)
    }

    func disconnectGitHubToken() {
        pushWorkItem?.cancel()
        pushWorkItem = nil
        UserDefaults.standard.removeObject(forKey: tokenKey)
        UserDefaults.standard.removeObject(forKey: gistIdKey)
        UserDefaults.standard.removeObject(forKey: lastSyncedKey)
        UserDefaults.standard.removeObject(forKey: syncBaseKey)
        syncStatus = .disconnected
        syncSubtitle = "Не подключено"
        showToast("Синхронизация отключена на этом iPhone")
    }

    private func scheduleCloudPush() {
        guard hasGitHubToken else { return }
        guard isOnline else {
            syncStatus = .offline
            syncSubtitle = "Офлайн • ждёт сеть"
            return
        }
        pushWorkItem?.cancel()
        syncStatus = .syncing
        syncSubtitle = "Сохранение в облако…"
        let item = DispatchWorkItem { [weak self] in
            self?.pushWorkItem = nil
            self?.syncNow(forcePush: true, showFeedback: false)
        }
        pushWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: item)
    }

    private func recordSyncCheckpoint(_ snapshot: AppData) {
        var blockSec: [String: Int] = [
            "__saved__": snapshot.todaySavedSoloSec,
            "__global__": snapshot.todayStopwatchSec
        ]
        for d in 0..<7 {
            for b in (snapshot.studyBlocks[d] ?? []) {
                blockSec[b.id] = b.timerAccumulatedSec
            }
        }
        UserDefaults.standard.set(snapshot.updatedAt > 0 ? snapshot.updatedAt : Date().timeIntervalSince1970, forKey: lastSyncedKey)
        UserDefaults.standard.set(false, forKey: dirtyKey)
        if let encoded = try? JSONEncoder().encode(blockSec) {
            UserDefaults.standard.set(encoded, forKey: syncBaseKey)
        }
    }

    private func loadSyncBase() -> [String: Int] {
        guard let raw = UserDefaults.standard.data(forKey: syncBaseKey),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: raw) else {
            return [:]
        }
        return decoded
    }

    private func clockNowString() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }

    func syncNow(forcePush: Bool = false, showFeedback: Bool = false) {
        let token = githubToken
        guard !token.isEmpty else {
            syncStatus = .disconnected
            syncSubtitle = "Не подключено"
            return
        }
        guard isOnline else {
            syncStatus = .offline
            syncSubtitle = "Офлайн • сохранено локально"
            if showFeedback { showToast("Нет сети — синхронизируется при подключении") }
            return
        }
        guard !isSyncBusy else { return }
        isSyncBusy = true
        syncStatus = .syncing
        syncSubtitle = "Синхронизация…"

        Task {
            do {
                let (gistId, remoteContent, justCreated) = try await findOrCreateSyncGist(token: token)

                if justCreated {
                    await MainActor.run {
                        self.save(triggerCloudPush: false)
                        self.recordSyncCheckpoint(self.data)
                        self.syncStatus = .synced
                        self.syncSubtitle = "Создано • \(self.clockNowString())"
                        if showFeedback { self.showToast("Облако подключено!") }
                        self.isSyncBusy = false
                    }
                    return
                }

                var remoteData: AppData? = nil
                if let content = remoteContent, let rawBytes = content.data(using: .utf8) {
                    remoteData = try? JSONDecoder().decode(AppData.self, from: rawBytes)
                }

                let localSnapshot = await MainActor.run { self.data }
                let localTs = localSnapshot.updatedAt
                let remoteTs = remoteData?.updatedAt ?? 0
                let lastSyncedAt = UserDefaults.standard.double(forKey: lastSyncedKey)
                let isDirty = UserDefaults.standard.bool(forKey: dirtyKey)

                guard let remote = remoteData else {
                    try await pushDataToGist(token: token, gistId: gistId, appData: localSnapshot)
                    await MainActor.run {
                        self.recordSyncCheckpoint(localSnapshot)
                        self.syncStatus = .synced
                        self.syncSubtitle = "Отправлено • \(self.clockNowString())"
                        self.isSyncBusy = false
                    }
                    return
                }

                let remoteChangedSinceSync = remoteTs > lastSyncedAt + 0.5
                let localChangedSinceSync = isDirty || (localTs > lastSyncedAt + 0.5 && localTs > 0)

                if localTs == 0 && remoteTs > 0 {
                    // Fresh device connecting to existing cloud data -> pull cleanly
                    await MainActor.run {
                        self.data = remote
                        self.save(rescheduleNotifications: true, triggerCloudPush: false)
                        self.recordSyncCheckpoint(remote)
                        self.syncStatus = .synced
                        self.syncSubtitle = "Загружено • \(self.clockNowString())"
                        if showFeedback { self.showToast("Данные загружены с ПК / облака!") }
                        self.isSyncBusy = false
                    }
                } else if remoteChangedSinceSync && localChangedSinceSync {
                    // Both PC & iPhone edited offline -> smart deterministic merge!
                    let baseSec = loadSyncBase()
                    let merged = EGEStore.mergeAppData(local: localSnapshot, remote: remote, baseSecMap: baseSec)
                    try await pushDataToGist(token: token, gistId: gistId, appData: merged)
                    await MainActor.run {
                        self.data = merged
                        self.save(rescheduleNotifications: true, triggerCloudPush: false)
                        self.recordSyncCheckpoint(merged)
                        self.syncStatus = .synced
                        self.syncSubtitle = "Объединено • \(self.clockNowString())"
                        if showFeedback { self.showToast("Офлайн-данные с ПК и iPhone объединены!") }
                        self.isSyncBusy = false
                    }
                } else if remoteTs > localTs + 0.5 && !isDirty {
                    // Only remote changed -> pull
                    await MainActor.run {
                        self.data = remote
                        self.save(rescheduleNotifications: true, triggerCloudPush: false)
                        self.recordSyncCheckpoint(remote)
                        self.syncStatus = .synced
                        self.syncSubtitle = "Обновлено • \(self.clockNowString())"
                        if showFeedback { self.showToast("Обновлено из облака!") }
                        self.isSyncBusy = false
                    }
                } else if localChangedSinceSync || forcePush || localTs > remoteTs + 0.5 {
                    // Only local changed -> push
                    try await pushDataToGist(token: token, gistId: gistId, appData: localSnapshot)
                    await MainActor.run {
                        self.recordSyncCheckpoint(localSnapshot)
                        self.syncStatus = .synced
                        self.syncSubtitle = "Сохранено • \(self.clockNowString())"
                        if showFeedback { self.showToast("Синхронизировано с облаком!") }
                        self.isSyncBusy = false
                    }
                } else {
                    await MainActor.run {
                        self.recordSyncCheckpoint(localSnapshot)
                        self.syncStatus = .synced
                        self.syncSubtitle = "Актуально • \(self.clockNowString())"
                        if showFeedback { self.showToast("Всё актуально") }
                        self.isSyncBusy = false
                    }
                }
            } catch {
                await MainActor.run {
                    if !self.isOnline {
                        self.syncStatus = .offline
                        self.syncSubtitle = "Офлайн • ждёт сеть"
                    } else {
                        self.syncStatus = .error
                        self.syncSubtitle = error.localizedDescription
                        if showFeedback { self.showToast("Ошибка: \(error.localizedDescription)") }
                    }
                    self.isSyncBusy = false
                }
            }
        }
    }

    private func githubRequest(path: String, method: String = "GET", token: String, body: Data? = nil) async throws -> Data {
        guard let url = URL(string: "https://api.github.com\(path)") else {
            throw NSError(domain: "EGE", code: -1, userInfo: [NSLocalizedDescriptionKey: "Неверный URL"])
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (respData, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let msg: String
            switch http.statusCode {
            case 401: msg = "Неверный токен (401)"
            case 403: msg = "Нет права gist у токена (403)"
            case 404: msg = "Gist не найден (404)"
            default: msg = "Ошибка GitHub (\(http.statusCode))"
            }
            throw NSError(domain: "GitHub", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        return respData
    }

    private func findOrCreateSyncGist(token: String) async throws -> (String, String?, Bool) {
        if let cachedId = UserDefaults.standard.string(forKey: gistIdKey), !cachedId.isEmpty {
            do {
                let raw = try await githubRequest(path: "/gists/\(cachedId)", token: token)
                let gist = try JSONDecoder().decode(GistResponse.self, from: raw)
                if let file = gist.files?[syncFilename] {
                    return (gist.id, file.content, false)
                }
            } catch let err as NSError where err.code == 404 {
                UserDefaults.standard.removeObject(forKey: gistIdKey)
            }
        }

        // Search existing gists
        let listRaw = try await githubRequest(path: "/gists?per_page=100", token: token)
        let list = (try? JSONDecoder().decode([GistResponse].self, from: listRaw)) ?? []
        if let found = list.first(where: { $0.files?[syncFilename] != nil }) {
            UserDefaults.standard.set(found.id, forKey: gistIdKey)
            let fullRaw = try await githubRequest(path: "/gists/\(found.id)", token: token)
            let fullGist = try JSONDecoder().decode(GistResponse.self, from: fullRaw)
            return (fullGist.id, fullGist.files?[syncFilename]?.content, false)
        }

        // Create new secret Gist
        var snapshot = await MainActor.run { self.data }
        if snapshot.updatedAt == 0 {
            snapshot.updatedAt = Date().timeIntervalSince1970
            await MainActor.run { self.data.updatedAt = snapshot.updatedAt }
        }
        let jsonStr = try encodePrettyJSON(snapshot)
        let payload: [String: Any] = [
            "description": "ЕГЭ Трекер — облачная синхронизация (ПК + iPhone)",
            "public": false,
            "files": [syncFilename: ["content": jsonStr]]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let createdRaw = try await githubRequest(path: "/gists", method: "POST", token: token, body: body)
        let created = try JSONDecoder().decode(GistResponse.self, from: createdRaw)
        UserDefaults.standard.set(created.id, forKey: gistIdKey)
        return (created.id, nil, true)
    }

    private func pushDataToGist(token: String, gistId: String, appData: AppData) async throws {
        let jsonStr = try encodePrettyJSON(appData)
        let payload: [String: Any] = [
            "files": [syncFilename: ["content": jsonStr]]
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await githubRequest(path: "/gists/\(gistId)", method: "PATCH", token: token, body: body)
    }

    private func encodePrettyJSON(_ appData: AppData) throws -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let raw = try enc.encode(appData)
        return String(data: raw, encoding: .utf8) ?? "{}"
    }

    // Conflict-free deterministic merge matching PC index.html 1:1
    static func mergeAppData(local: AppData, remote: AppData, baseSecMap: [String: Int]) -> AppData {
        let now = Date().timeIntervalSince1970

        // 1. Respect explicit full reset if newer
        if remote.resetAt > local.resetAt && remote.resetAt >= local.updatedAt {
            return remote
        }
        if local.resetAt > remote.resetAt && local.resetAt >= remote.updatedAt {
            return local
        }

        let localIsNewer = local.updatedAt >= remote.updatedAt
        let newer = localIsNewer ? local : remote
        let older = localIsNewer ? remote : local
        var merged = newer

        // 2. Merge deletedTaskIds (keep last 14 days)
        let cutoff = now - 14.0 * 86400.0
        var deleted: [String: TimeInterval] = [:]
        for (id, ts) in older.deletedTaskIds where ts > cutoff { deleted[id] = max(deleted[id] ?? 0, ts) }
        for (id, ts) in newer.deletedTaskIds where ts > cutoff { deleted[id] = max(deleted[id] ?? 0, ts) }
        merged.deletedTaskIds = deleted

        // 3. Merge customSubjects
        var mergedCustom = older.customSubjects
        for (k, v) in newer.customSubjects { mergedCustom[k] = v }
        merged.customSubjects = mergedCustom

        // 4. Merge streaks & cumulative counters
        merged.bestStreak = max(local.bestStreak, remote.bestStreak)
        merged.historicalSoloSeconds = max(local.historicalSoloSeconds, remote.historicalSoloSeconds)
        var mergedSolved: [String: Int] = [:]
        let allSubjs = Set(local.historicalSolved.keys).union(remote.historicalSolved.keys)
        for s in allSubjs {
            mergedSolved[s] = max(local.historicalSolved[s] ?? 0, remote.historicalSolved[s] ?? 0)
        }
        merged.historicalSolved = mergedSolved

        // 5. Merge dayLogs
        let statusRank: [String: Int] = ["green": 3, "yellow": 2, "red": 1, "pending": 0, "none": 0]
        var mergedLogs: [String: DayLog] = [:]
        let allDates = Set(local.dayLogs.keys).union(remote.dayLogs.keys)
        for iso in allDates {
            if let a = local.dayLogs[iso], let b = remote.dayLogs[iso] {
                var solved: [String: Int] = [:]
                for k in Set(a.solvedBySubject.keys).union(b.solvedBySubject.keys) {
                    solved[k] = max(a.solvedBySubject[k] ?? 0, b.solvedBySubject[k] ?? 0)
                }
                var notes = older.dayLogs[iso]?.notes ?? [:]
                for (k, v) in (newer.dayLogs[iso]?.notes ?? [:]) { notes[k] = v }
                let bestStatus = (statusRank[a.status] ?? 0) >= (statusRank[b.status] ?? 0) ? a.status : b.status
                mergedLogs[iso] = DayLog(
                    status: bestStatus,
                    soloSeconds: max(a.soloSeconds, b.soloSeconds),
                    solvedBySubject: solved,
                    notes: notes
                )
            } else {
                mergedLogs[iso] = local.dayLogs[iso] ?? remote.dayLogs[iso]
            }
        }
        merged.dayLogs = mergedLogs

        // 6. Merge todayNotes per subject using per-subject timestamps
        let allNoteKeys = Set(local.todayNotes.keys)
            .union(remote.todayNotes.keys)
            .union(local.todayNotesUpdatedAt.keys)
            .union(remote.todayNotesUpdatedAt.keys)
        var mergedNotes: [String: String] = [:]
        var mergedNoteTs: [String: TimeInterval] = [:]
        for subj in allNoteKeys {
            let lTs = local.todayNotesUpdatedAt[subj] ?? ((local.todayNotes[subj] ?? "").isEmpty ? 0 : 1)
            let rTs = remote.todayNotesUpdatedAt[subj] ?? ((remote.todayNotes[subj] ?? "").isEmpty ? 0 : 1)
            let winTs = max(lTs, rTs)
            if winTs > 0 { mergedNoteTs[subj] = winTs }
            let winText = lTs >= rTs ? local.todayNotes[subj] : remote.todayNotes[subj]
            if let t = winText, !t.isEmpty { mergedNotes[subj] = t }
        }
        merged.todayNotes = mergedNotes
        merged.todayNotesUpdatedAt = mergedNoteTs

        // 7. Merge mockExams (union by id)
        var mockById: [String: MockExam] = [:]
        for m in older.mockExams { mockById[m.id] = m }
        for m in newer.mockExams { mockById[m.id] = m }
        merged.mockExams = mockById.values.sorted { $0.dateISO < $1.dateISO }

        // 8. Merge studyBlocks, per-task statuses, bonus tasks & stopwatch deltas
        for d in 0..<7 {
            let newerBlocks = newer.studyBlocks[d] ?? []
            let olderBlocks = older.studyBlocks[d] ?? []
            let localBlocks = local.studyBlocks[d] ?? []
            let remoteBlocks = remote.studyBlocks[d] ?? []

            let olderById = Dictionary(uniqueKeysWithValues: olderBlocks.map { ($0.id, $0) })
            let newerIds = Set(newerBlocks.map { $0.id })

            var resultBlocks: [StudyBlock] = newerBlocks.map { nb in
                guard let ob = olderById[nb.id] else { return nb }
                let lb = localBlocks.first(where: { $0.id == nb.id }) ?? nb
                let rb = remoteBlocks.first(where: { $0.id == nb.id }) ?? ob

                // Base tasks
                let nBase = nb.tasks.filter { !$0.isBonus }
                let oBase = ob.tasks.filter { !$0.isBonus }
                let oBaseById = Dictionary(uniqueKeysWithValues: oBase.map { ($0.id, $0) })

                let mergedBase: [TaskItem] = nBase.enumerated().map { idx, nt in
                    let ot = oBaseById[nt.id] ?? (idx < oBase.count ? oBase[idx] : nil)
                    guard let ot else { return nt }
                    let nTs = nt.updatedAt > 0 ? nt.updatedAt : (nt.status != .empty ? 1 : 0)
                    let oTs = ot.updatedAt > 0 ? ot.updatedAt : (ot.status != .empty ? 1 : 0)
                    if oTs > nTs {
                        return TaskItem(id: nt.id, status: ot.status, isBonus: false, updatedAt: oTs)
                    }
                    return TaskItem(id: nt.id, status: nt.status, isBonus: false, updatedAt: nTs)
                }

                // Bonus tasks
                var bonusOrdered: [TaskItem] = []
                var seenBonus = Set<String>()
                for bt in (ob.tasks.filter { $0.isBonus } + nb.tasks.filter { $0.isBonus }) {
                    if deleted[bt.id] == nil && !seenBonus.contains(bt.id) {
                        seenBonus.insert(bt.id)
                        bonusOrdered.append(bt)
                    }
                }

                // Stopwatch merge
                let lSec = lb.timerAccumulatedSec
                let rSec = rb.timerAccumulatedSec
                let baseSec = baseSecMap[nb.id] ?? 0
                let lTimerTs = lb.timerUpdatedAt
                let rTimerTs = rb.timerUpdatedAt

                var mergedSec = max(lSec, rSec)
                if lSec == 0 && lTimerTs > rTimerTs && lTimerTs > 0 {
                    mergedSec = 0
                } else if rSec == 0 && rTimerTs > lTimerTs && rTimerTs > 0 {
                    mergedSec = 0
                } else if lSec > baseSec && rSec > baseSec && baseSec >= 0 {
                    mergedSec = baseSec + (lSec - baseSec) + (rSec - baseSec)
                }

                let mergedStartedAt: TimeInterval?
                if let ls = lb.timerStartedAt, let rs = rb.timerStartedAt {
                    mergedStartedAt = min(ls, rs)
                } else if lTimerTs >= rTimerTs {
                    mergedStartedAt = lb.timerStartedAt
                } else {
                    mergedStartedAt = rb.timerStartedAt
                }

                var out = nb
                out.tasks = mergedBase + bonusOrdered
                out.timerAccumulatedSec = mergedSec
                out.timerStartedAt = mergedStartedAt
                out.timerUpdatedAt = max(lTimerTs, rTimerTs)
                return out
            }
            merged.studyBlocks[d] = resultBlocks
        }

        // 9. Merge unified daily stopwatch & saved today seconds
        let lSavedSec = local.todaySavedSoloSec
        let rSavedSec = remote.todaySavedSoloSec
        let baseSavedSec = baseSecMap["__saved__"] ?? 0
        let lGlobSec = local.todayStopwatchSec
        let rGlobSec = remote.todayStopwatchSec
        let baseGlobSec = baseSecMap["__global__"] ?? 0
        let lGlobTs = local.todayStopwatchUpdatedAt
        let rGlobTs = remote.todayStopwatchUpdatedAt

        var mergedSavedSec = max(lSavedSec, rSavedSec)
        if lSavedSec == 0 && lGlobTs > rGlobTs && lGlobTs > 0 && lGlobSec == 0 {
            mergedSavedSec = 0
        } else if rSavedSec == 0 && rGlobTs > lGlobTs && rGlobTs > 0 && rGlobSec == 0 {
            mergedSavedSec = 0
        } else if lSavedSec > baseSavedSec && rSavedSec > baseSavedSec && baseSavedSec >= 0 {
            mergedSavedSec = baseSavedSec + (lSavedSec - baseSavedSec) + (rSavedSec - baseSavedSec)
        }

        var mergedGlobSec = max(lGlobSec, rGlobSec)
        if lGlobSec == 0 && lGlobTs > rGlobTs && lGlobTs > 0 {
            mergedGlobSec = 0
        } else if rGlobSec == 0 && rGlobTs > lGlobTs && rGlobTs > 0 {
            mergedGlobSec = 0
        } else if lGlobSec > baseGlobSec && rGlobSec > baseGlobSec && baseGlobSec >= 0 {
            mergedGlobSec = baseGlobSec + (lGlobSec - baseGlobSec) + (rGlobSec - baseGlobSec)
        }

        let mergedGlobStartedAt: TimeInterval?
        if let ls = local.todayStopwatchStartedAt, let rs = remote.todayStopwatchStartedAt {
            mergedGlobStartedAt = min(ls, rs)
        } else if lGlobTs >= rGlobTs {
            mergedGlobStartedAt = local.todayStopwatchStartedAt
        } else {
            mergedGlobStartedAt = remote.todayStopwatchStartedAt
        }

        merged.todaySavedSoloSec = mergedSavedSec
        merged.todayStopwatchSec = mergedGlobSec
        merged.todayStopwatchStartedAt = mergedGlobStartedAt
        merged.todayStopwatchUpdatedAt = max(lGlobTs, rGlobTs)

        merged.updatedAt = now
        merged.resetAt = max(local.resetAt, remote.resetAt)
        return merged
    }

    // Automatic rollover when a new calendar day arrives
    func checkDayRollover() {
        let todayISO = DateHelper.todayISO()
        guard data.lastActiveDateISO != todayISO else { return }

        let prevDate = DateHelper.date(fromISO: data.lastActiveDateISO)
        let prevWeekday = (Calendar.current.component(.weekday, from: prevDate) + 5) % 7
        let prevBlocks = data.studyBlocks[prevWeekday] ?? []

        if !prevBlocks.isEmpty || todaySoloSeconds() > 0 {
            let status = dayStatus(for: prevWeekday)
            let prevStats = stats(for: prevWeekday)
            let prevSoloSec = todaySoloSeconds()
            let finalStatus = (status == "green" || status == "yellow") ? status : "red"

            data.dayLogs[data.lastActiveDateISO] = DayLog(
                status: finalStatus,
                soloSeconds: prevSoloSec,
                solvedBySubject: prevStats.doneBySubject,
                notes: data.todayNotes
            )

            if finalStatus == "green" || finalStatus == "yellow" {
                data.baseStreak += 1
                if data.baseStreak > data.bestStreak { data.bestStreak = data.baseStreak }
            } else {
                data.baseStreak = 0
            }

            data.historicalSoloSeconds += prevSoloSec
            for (subj, cnt) in prevStats.doneBySubject {
                data.historicalSolved[subj, default: 0] += cnt
            }

            // Reset tasks (remove bonus tasks, reset base tasks)
            for bIdx in prevBlocks.indices {
                var resetTasks = prevBlocks[bIdx].tasks
                    .filter { !$0.isBonus }
                    .map { TaskItem(id: $0.id, status: .empty, isBonus: false) }
                if resetTasks.isEmpty {
                    let norm = data.defaultNorms[prevBlocks[bIdx].subject] ?? 8
                    resetTasks = EGEStore.makeTasks(norm)
                }
                data.studyBlocks[prevWeekday]?[bIdx].tasks = resetTasks
                data.studyBlocks[prevWeekday]?[bIdx].timerAccumulatedSec = 0
                data.studyBlocks[prevWeekday]?[bIdx].timerStartedAt = nil
            }
        }
        data.todaySavedSoloSec = 0
        data.todayStopwatchSec = 0
        data.todayStopwatchStartedAt = nil
        data.todayStopwatchUpdatedAt = 0
        data.todayNotes = [:]
        data.lastActiveDateISO = todayISO
        save(rescheduleNotifications: true)
    }

    func currentSessionSeconds(now: Date = Date()) -> Int {
        var sec = data.todayStopwatchSec
        if let started = data.todayStopwatchStartedAt {
            sec += max(0, Int(now.timeIntervalSince1970 - started))
        }
        return sec
    }

    func todaySoloSeconds(now: Date = Date()) -> Int {
        data.todaySavedSoloSec + currentSessionSeconds(now: now)
    }

    // MARK: Subject Metadata
    func subjectInfo(for key: String) -> (name: String, short: String, color: Color) {
        if key == "russian" { return ("Русский язык", "Русский", Color(hex: "0A84FF")) }
        if key == "info" { return ("Информатика", "Информатика", Color(hex: "BF5AF2")) }
        if key == "math" { return ("Математика (профиль)", "Проф. мат", Color(hex: "FF9F0A")) }
        if let meta = data.customSubjects[key] {
            return (meta.name, meta.shortName, Color(hex: meta.hexColor))
        }
        return (key, key, Color(hex: "64D2FF"))
    }

    func addCustomSubject(name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = "custom_\(Int(Date().timeIntervalSince1970))"
        let hex = customPalette[data.customSubjects.count % customPalette.count]
        let short = trimmed.count > 14 ? String(trimmed.prefix(14)) + "…" : trimmed
        data.customSubjects[key] = CustomSubjectMeta(name: trimmed, shortName: short, hexColor: hex)
        save()
        return key
    }

    // MARK: Stats Calculations
    struct TodayStats {
        var baseTotal = 0
        var baseDone = 0
        var bonusDone = 0
        var failed = 0
        var excused = 0
        var empty = 0
        var rusRemaining = 0
        var infRemaining = 0
        var doneBySubject: [String: Int] = [:]

        var totalDone: Int { baseDone + bonusDone }
        var progressRatio: Double {
            baseTotal > 0 ? min(1.0, Double(baseDone) / Double(baseTotal)) : 0
        }
        var progressPct: Int {
            Int(round(progressRatio * 100.0))
        }
    }

    func todayStats() -> TodayStats {
        stats(for: DateHelper.todayDayIndex())
    }

    func stats(for dayIdx: Int) -> TodayStats {
        var s = TodayStats()
        for block in (data.studyBlocks[dayIdx] ?? []) {
            for task in block.tasks {
                if task.isBonus {
                    if task.status == .done {
                        s.bonusDone += 1
                        s.doneBySubject[block.subject, default: 0] += 1
                    }
                    continue
                }
                s.baseTotal += 1
                switch task.status {
                case .done:
                    s.baseDone += 1
                    s.doneBySubject[block.subject, default: 0] += 1
                case .failed:
                    s.failed += 1
                case .excused:
                    s.excused += 1
                case .empty:
                    s.empty += 1
                    if block.subject == "russian" { s.rusRemaining += 1 }
                    if block.subject == "info" { s.infRemaining += 1 }
                }
            }
        }
        return s
    }

    func dayStatus(for dayIdx: Int) -> String {
        let s = stats(for: dayIdx)
        if s.baseTotal == 0 { return "none" }
        if s.failed > 0 { return "red" }
        if s.empty == 0 && s.excused == 0 && s.baseDone > 0 { return "green" }
        if s.empty == 0 && s.excused > 0 { return "yellow" }
        return "pending"
    }

    func currentStreak() -> Int {
        let st = dayStatus(for: DateHelper.todayDayIndex())
        if st == "red" { return 0 }
        if st == "green" || st == "yellow" { return data.baseStreak + 1 }
        return data.baseStreak
    }

    func bestStreak() -> Int {
        max(data.bestStreak, currentStreak())
    }

    // MARK: Task Actions (Simple Cycle + Animated Bonus Tasks)
    func cycleOrRemoveTask(dayIdx: Int, blockId: String, taskId: String) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }),
              let tIdx = blocks[bIdx].tasks.firstIndex(where: { $0.id == taskId }) else { return }

        let now = Date().timeIntervalSince1970

        if blocks[bIdx].tasks[tIdx].isBonus {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                blocks[bIdx].tasks.remove(at: tIdx)
                data.deletedTaskIds[taskId] = now
                data.studyBlocks[dayIdx] = blocks
            }
            Haptics.light()
            save()
            return
        }

        let nextStatus = blocks[bIdx].tasks[tIdx].status.next
        withAnimation(.spring(response: 0.24, dampingFraction: 0.76)) {
            blocks[bIdx].tasks[tIdx].status = nextStatus
            blocks[bIdx].tasks[tIdx].updatedAt = now
            data.studyBlocks[dayIdx] = blocks
        }
        if nextStatus == .done { Haptics.light() }
        else if nextStatus == .failed { Haptics.warning() }
        else { Haptics.light() }

        let cur = currentStreak()
        if cur > data.bestStreak { data.bestStreak = cur }
        save()
    }

    func addBonusTask(dayIdx: Int, blockId: String) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }) else { return }

        let now = Date().timeIntervalSince1970
        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
            blocks[bIdx].tasks.append(TaskItem(status: .done, isBonus: true, updatedAt: now))
            data.studyBlocks[dayIdx] = blocks
        }
        Haptics.light()
        save()
    }

    func toggleSolveAll(dayIdx: Int, blockId: String) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }) else { return }

        let baseIndices = blocks[bIdx].tasks.indices.filter { !blocks[bIdx].tasks[$0].isBonus }
        let allDone = !baseIndices.isEmpty && baseIndices.allSatisfy { blocks[bIdx].tasks[$0].status == .done }
        let nextStatus: TaskStatus = allDone ? .empty : .done
        let now = Date().timeIntervalSince1970

        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
            for i in baseIndices {
                blocks[bIdx].tasks[i].status = nextStatus
                blocks[bIdx].tasks[i].updatedAt = now
            }
            data.studyBlocks[dayIdx] = blocks
        }
        if nextStatus == .done { Haptics.success() } else { Haptics.light() }
        let cur = currentStreak()
        if cur > data.bestStreak { data.bestStreak = cur }
        save()
    }

    func applyExcusedDayToday() {
        let todayIdx = DateHelper.todayDayIndex()
        guard var blocks = data.studyBlocks[todayIdx] else { return }
        let now = Date().timeIntervalSince1970
        var changed = false
        for bIdx in blocks.indices {
            for tIdx in blocks[bIdx].tasks.indices {
                if !blocks[bIdx].tasks[tIdx].isBonus && blocks[bIdx].tasks[tIdx].status == .empty {
                    blocks[bIdx].tasks[tIdx].status = .excused
                    blocks[bIdx].tasks[tIdx].updatedAt = now
                    changed = true
                }
            }
        }
        if changed {
            data.studyBlocks[todayIdx] = blocks
            let cur = currentStreak()
            if cur > data.bestStreak { data.bestStreak = cur }
            Haptics.warning()
            save()
            showToast("Уважительный день отмечен — серия сохранена")
        } else {
            showToast("На сегодня не осталось серых квадратиков")
        }
    }

    // MARK: Stopwatch Actions (Background-safe via timestamp)
    // MARK: Unified Daily Stopwatch Actions (Background-safe via timestamp)
    func toggleGlobalStopwatch() {
        let now = Date().timeIntervalSince1970
        if let started = data.todayStopwatchStartedAt {
            data.todayStopwatchSec += max(0, Int(now - started))
            data.todayStopwatchStartedAt = nil
        } else {
            data.todayStopwatchStartedAt = now
        }
        data.todayStopwatchUpdatedAt = now
        Haptics.light()
        save()
    }

    func saveGlobalStopwatchSession() {
        let sessionSec = currentSessionSeconds()
        guard sessionSec > 0 else { return }
        data.todaySavedSoloSec += sessionSec
        data.todayStopwatchSec = 0
        data.todayStopwatchStartedAt = nil
        data.todayStopwatchUpdatedAt = Date().timeIntervalSince1970
        Haptics.success()
        save()
        showToast("Сохранено +\(DateHelper.formatHumanDuration(sessionSec)) в общую статистику")
    }

    func resetGlobalStopwatch() {
        data.todayStopwatchSec = 0
        data.todayStopwatchStartedAt = nil
        data.todayStopwatchUpdatedAt = Date().timeIntervalSince1970
        Haptics.light()
        save()
    }

    // MARK: Notes
    func setTodayNote(subject: String, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        data.todayNotesUpdatedAt[subject] = Date().timeIntervalSince1970
        if trimmed.isEmpty {
            data.todayNotes.removeValue(forKey: subject)
        } else {
            data.todayNotes[subject] = trimmed
            showToast("Заметка сохранена в календаре")
        }
        save()
    }

    // MARK: Schedule CRUD (Week Tab Editor)
    func addScheduleItem(day: Int, type: String, title: String, time: String, note: String) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTime = time.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }
        data.schedule.append(ScheduleItem(
            day: day,
            type: type,
            title: cleanTitle,
            time: cleanTime.isEmpty ? "17:00–18:00" : cleanTime,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        ))
        save(rescheduleNotifications: true)
    }

    func updateScheduleItem(_ updated: ScheduleItem) {
        guard let idx = data.schedule.firstIndex(where: { $0.id == updated.id }) else { return }
        data.schedule[idx] = updated
        save(rescheduleNotifications: true)
    }

    func deleteScheduleItem(id: String) {
        data.schedule.removeAll { $0.id == id }
        save(rescheduleNotifications: true)
    }

    // MARK: Study Blocks CRUD & Default Norms
    func addBlock(dayIdx: Int, subject: String, hasTime: Bool, start: String, end: String, count: Int, description: String) {
        var blocks = data.studyBlocks[dayIdx] ?? []
        let tasks = EGEStore.makeTasks(max(1, min(30, count)))
        let desc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        blocks.append(StudyBlock(
            subject: subject,
            hasTime: hasTime,
            timeStart: start,
            timeEnd: end,
            description: desc.isEmpty ? "Самостоятельная практика по пройденным темам" : desc,
            tasks: tasks
        ))
        data.studyBlocks[dayIdx] = blocks
        save(rescheduleNotifications: true)
    }

    func editBlock(dayIdx: Int, blockId: String, hasTime: Bool, start: String, end: String, count: Int, description: String) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }) else { return }

        blocks[bIdx].hasTime = hasTime
        blocks[bIdx].timeStart = start
        blocks[bIdx].timeEnd = end
        let desc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !desc.isEmpty { blocks[bIdx].description = desc }

        var baseTasks = blocks[bIdx].tasks.filter { !$0.isBonus }
        let bonusTasks = blocks[bIdx].tasks.filter { $0.isBonus }
        let target = max(1, min(30, count))
        if target > baseTasks.count {
            baseTasks.append(contentsOf: EGEStore.makeTasks(target - baseTasks.count))
        } else if target < baseTasks.count {
            baseTasks = Array(baseTasks.prefix(target))
        }
        blocks[bIdx].tasks = baseTasks + bonusTasks
        data.studyBlocks[dayIdx] = blocks
        save(rescheduleNotifications: true)
    }

    func deleteBlock(dayIdx: Int, blockId: String) {
        guard var blocks = data.studyBlocks[dayIdx] else { return }
        blocks.removeAll { $0.id == blockId }
        data.studyBlocks[dayIdx] = blocks
        save(rescheduleNotifications: true)
    }

    func applyDefaultNormsToWeek() {
        for day in 0..<7 {
            guard var blocks = data.studyBlocks[day] else { continue }
            for idx in blocks.indices {
                guard let target = data.defaultNorms[blocks[idx].subject] else { continue }
                var baseTasks = blocks[idx].tasks.filter { !$0.isBonus }
                let bonusTasks = blocks[idx].tasks.filter { $0.isBonus }
                if target > baseTasks.count {
                    baseTasks.append(contentsOf: EGEStore.makeTasks(target - baseTasks.count))
                } else if target < baseTasks.count {
                    baseTasks = Array(baseTasks.prefix(target))
                }
                blocks[idx].tasks = baseTasks + bonusTasks
            }
            data.studyBlocks[day] = blocks
        }
        save()
        let rus = data.defaultNorms["russian"] ?? 10
        let inf = data.defaultNorms["info"] ?? 8
        showToast("Норма применена: Русский \(rus), Инфа \(inf)")
    }

    // MARK: Mock Exams
    func addMockExam(subject: String, score: Int, dateISO: String, note: String) {
        let clamped = max(0, min(100, score))
        data.mockExams.append(MockExam(
            subject: subject,
            score: clamped,
            dateISO: dateISO,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        ))
        data.mockExams.sort { $0.dateISO < $1.dateISO }
        data.mocksExpanded = true
        save()
    }

    func deleteMockExam(id: String) {
        data.mockExams.removeAll { $0.id == id }
        save()
    }

    // MARK: Reset Actions
    func resetTodayOnly() {
        let todayIdx = DateHelper.todayDayIndex()
        let now = Date().timeIntervalSince1970
        if var blocks = data.studyBlocks[todayIdx] {
            for bIdx in blocks.indices {
                for bt in blocks[bIdx].tasks where bt.isBonus {
                    data.deletedTaskIds[bt.id] = now
                }
                blocks[bIdx].tasks = blocks[bIdx].tasks
                    .filter { !$0.isBonus }
                    .map { TaskItem(id: $0.id, status: .empty, isBonus: false, updatedAt: now) }
                blocks[bIdx].timerAccumulatedSec = 0
                blocks[bIdx].timerStartedAt = nil
                blocks[bIdx].timerUpdatedAt = now
            }
            data.studyBlocks[todayIdx] = blocks
        }
        for key in data.todayNotes.keys {
            data.todayNotesUpdatedAt[key] = now
        }
        data.todaySavedSoloSec = 0
        data.todayStopwatchSec = 0
        data.todayStopwatchStartedAt = nil
        data.todayStopwatchUpdatedAt = now
        data.todayNotes = [:]
        save(rescheduleNotifications: true)
        showToast("Сегодняшний день сброшен")
    }

    func resetAll() {
        let now = Date().timeIntervalSince1970
        var fresh = EGEStore.defaultData()
        fresh.resetAt = now
        fresh.updatedAt = now
        data = fresh
        UserDefaults.standard.removeObject(forKey: syncBaseKey)
        save(rescheduleNotifications: true)
        showToast("Все данные сброшены")
    }

    // MARK: Default Template (Norm 10 Russian / 8 Info, Flexible Time by Default)
    static func makeTasks(_ count: Int) -> [TaskItem] {
        (0..<count).map { _ in TaskItem() }
    }

    static func defaultSchedule() -> [ScheduleItem] {
        [
            ScheduleItem(id: "s_mon", day: 0, type: "school", title: "Школа", time: "08:00–14:10", note: "Дома к 15:00, отдых 15:00–15:30"),
            ScheduleItem(id: "s_tue", day: 1, type: "school", title: "Школа", time: "08:00–14:10", note: "Дома к 15:00, отдых 15:00–15:30"),
            ScheduleItem(id: "t_phys", day: 1, type: "tutor", title: "Репетитор: Физика", time: "16:30–17:30", note: "Для вуза"),
            ScheduleItem(id: "d_tue", day: 1, type: "driving", title: "Автошкола", time: "17:30–19:00", note: ""),

            ScheduleItem(id: "s_wed", day: 2, type: "school", title: "Школа", time: "08:00–14:10", note: "Дома к 15:00, отдых 15:00–15:30"),
            ScheduleItem(id: "t_rus1", day: 2, type: "tutor", title: "Репетитор: Русский", time: "17:00–18:00", note: "ЕГЭ"),

            ScheduleItem(id: "s_thu", day: 3, type: "school", title: "Школа", time: "08:00–14:10", note: "Дома к 15:00, отдых 15:00–15:30"),
            ScheduleItem(id: "t_eng", day: 3, type: "tutor", title: "Репетитор: Английский", time: "16:30–17:30", note: ""),
            ScheduleItem(id: "d_thu", day: 3, type: "driving", title: "Автошкола", time: "17:30–19:00", note: ""),
            ScheduleItem(id: "t_inf1", day: 3, type: "tutor", title: "Репетитор: Информатика", time: "20:00–21:30", note: "ЕГЭ"),

            ScheduleItem(id: "s_fri", day: 4, type: "school", title: "Школа", time: "08:00–13:00", note: "Дома в 14:00"),
            ScheduleItem(id: "d_fri", day: 4, type: "driving", title: "Автошкола", time: "17:30–19:00", note: ""),

            ScheduleItem(id: "t_rus2", day: 6, type: "tutor", title: "Репетитор: Русский", time: "13:00–14:00", note: "ЕГЭ")
        ]
    }

    static func defaultStudyBlocks() -> [Int: [StudyBlock]] {
        [
            0: [
                StudyBlock(id: "b_mon_1", subject: "russian", hasTime: false, description: "Самостоятельная практика + повторение прошлых тем", tasks: makeTasks(10)),
                StudyBlock(id: "b_mon_2", subject: "info", hasTime: false, description: "Самостоятельная практика по текущей теме", tasks: makeTasks(8))
            ],
            1: [
                StudyBlock(id: "b_tue_1", subject: "russian", hasTime: false, description: "Самостоятельная практика + повторение прошлых тем", tasks: makeTasks(10)),
                StudyBlock(id: "b_tue_2", subject: "info", hasTime: false, description: "Закрепление пройденных тем", tasks: makeTasks(8))
            ],
            2: [
                StudyBlock(id: "b_wed_1", subject: "russian", hasTime: false, description: "Самостоятельная практика + повторение прошлых тем", tasks: makeTasks(10)),
                StudyBlock(id: "b_wed_2", subject: "info", hasTime: false, description: "Самостоятельная практика по текущей теме", tasks: makeTasks(8))
            ],
            3: [
                StudyBlock(id: "b_thu_1", subject: "russian", hasTime: false, description: "Самостоятельная практика + повторение прошлых тем", tasks: makeTasks(10)),
                StudyBlock(id: "b_thu_2", subject: "info", hasTime: false, description: "Самостоятельная подготовка по текущим номерам", tasks: makeTasks(8))
            ],
            4: [],
            5: [],
            6: [
                StudyBlock(id: "b_sun_1", subject: "russian", hasTime: false, description: "Самостоятельная практика + закрепление прошлых тем", tasks: makeTasks(10)),
                StudyBlock(id: "b_sun_2", subject: "info", hasTime: false, description: "Самостоятельная подготовка по номерам", tasks: makeTasks(8))
            ]
        ]
    }

    static func defaultData() -> AppData {
        AppData(
            theme: "dark",
            lastActiveDateISO: DateHelper.todayISO(),
            schedule: defaultSchedule(),
            studyBlocks: defaultStudyBlocks()
        )
    }
}

// ============================================================================
// MARK: - JSON Backup Document
// ============================================================================

struct JSONBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents,
           let str = String(data: data, encoding: .utf8) {
            self.text = str
        } else {
            self.text = "{}"
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: text.data(using: .utf8) ?? Data())
    }
}

// ============================================================================
// MARK: - Root TabView & Shared Card Styling
// ============================================================================

struct ContentView: View {
    @EnvironmentObject var store: EGEStore
    @State private var selectedTab = 0

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $selectedTab) {
                TodayView()
                    .tabItem { Label("Сегодня", systemImage: "calendar") }
                    .tag(0)

                WeekView()
                    .tabItem { Label("Неделя", systemImage: "list.bullet.rectangle") }
                    .tag(1)

                ProgressTabView()
                    .tabItem { Label("Прогресс", systemImage: "chart.bar.fill") }
                    .tag(2)

                SettingsView()
                    .tabItem { Label("Настройки", systemImage: "gearshape.fill") }
                    .tag(3)
            }
            .tint(Color(hex: "0A84FF"))

            if let toast = store.toastMessage {
                Text(toast)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .shadow(radius: 10)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }
}

struct IOSCardModifier: ViewModifier {
    @Environment(\.colorScheme) var scheme

    func body(content: Content) -> some View {
        content
            .background(scheme == .dark ? Color(hex: "1C1C1E") : Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06), lineWidth: 1)
            )
    }
}

extension View {
    func iosCard() -> some View {
        modifier(IOSCardModifier())
    }
}

// ============================================================================
// MARK: - Tab 1: TodayView
// ============================================================================

struct NoteSubjectRef: Identifiable {
    let id: String
    var subjectKey: String { id }
}

struct TodayView: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.colorScheme) var scheme

    @State private var showingAddBlock = false
    @State private var editingNoteForSubject: NoteSubjectRef?

    private var todayIdx: Int { DateHelper.todayDayIndex() }

    var body: some View {
        let stats = store.todayStats()
        let status = store.dayStatus(for: todayIdx)
        let rusRem = DateHelper.calcLessonsRemaining(examDateISO: store.data.exams.russian, lessonsPerWeek: 2)
        let infRem = DateHelper.calcLessonsRemaining(examDateISO: store.data.exams.info, lessonsPerWeek: 1)
        let todayBlocks = store.data.studyBlocks[todayIdx] ?? []
        let todaySchedule = store.data.schedule.filter { $0.day == todayIdx }

        ScrollView {
            VStack(spacing: 14) {
                // 4x2 Widget Card
                TodayWidgetCard(stats: stats, rusLessons: rusRem.lessons, infLessons: infRem.lessons)

                // Multi-level Status Card
                TodayStatusCard(stats: stats, status: status, rusLessons: rusRem.lessons, infLessons: infRem.lessons)

                // Today's Schedule (clean view)
                VStack(alignment: .leading, spacing: 6) {
                    Text("РАСПИСАНИЕ ДНЯ")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)

                    if todaySchedule.isEmpty {
                        Text("Школы и автошколы сегодня нет — отличный день для практики.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(Array(todaySchedule.enumerated()), id: \.element.id) { idx, item in
                            HStack(spacing: 12) {
                                Text(scheduleIcon(for: item.type))
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                    HStack(spacing: 6) {
                                        Text(item.tempTime ?? item.time)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        if item.tempTime != nil {
                                            Text("Перенесён")
                                                .font(.caption2.weight(.bold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.blue.opacity(0.18), in: Capsule())
                                                .foregroundColor(.blue)
                                        }
                                    }
                                }
                                Spacer()
                            }
                            .padding(.vertical, 6)

                            if idx < todaySchedule.count - 1 {
                                Divider().opacity(0.4)
                            }
                        }
                    }
                }
                .padding(16)
                .iosCard()

                // Study Blocks Header
                HStack {
                    Text("Учебные блоки")
                        .font(.headline.weight(.bold))
                    Spacer()
                    Button("+ Добавить") {
                        showingAddBlock = true
                    }
                    .font(.caption.weight(.bold))
                    .foregroundColor(Color(hex: "0A84FF"))
                }
                .padding(.horizontal, 4)
                .padding(.top, 2)

                // Single Unified Stopwatch for all today's blocks
                TodayStopwatchCard()

                if todayBlocks.isEmpty {
                    VStack(spacing: 8) {
                        Text("📚").font(.largeTitle)
                        Text("На сегодня нет учебных блоков")
                            .font(.subheadline.weight(.semibold))
                        Text("Добавь блок, если хочешь порешать сегодня")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button("+ Добавить блок") { showingAddBlock = true }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color(hex: "0A84FF"), in: RoundedRectangle(cornerRadius: 12))
                            .foregroundColor(.white)
                            .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .iosCard()
                } else {
                    ForEach(todayBlocks) { block in
                        StudyBlockCard(
                            block: block,
                            dayIdx: todayIdx,
                            onOpenNote: { editingNoteForSubject = NoteSubjectRef(id: block.subject) }
                        )
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(scheme == .dark ? Color.black : Color(hex: "F2F2F7"))
        .sheet(isPresented: $showingAddBlock) {
            AddBlockSheet(dayIdx: todayIdx)
        }
        .sheet(item: $editingNoteForSubject) { ref in
            BlockNoteSheet(subjectKey: ref.subjectKey)
                .presentationDetents([.height(340)])
        }
    }

    private func scheduleIcon(for type: String) -> String {
        switch type {
        case "school": return "🏫"
        case "driving": return "🚗"
        case "tutor": return "👨‍🏫"
        default: return "📌"
        }
    }
}

struct TodayWidgetCard: View {
    let stats: EGEStore.TodayStats
    let rusLessons: Int
    let infLessons: Int

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(DateHelper.shortDateLabel().uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundColor(Color(hex: "0A84FF"))
                    Text(DateHelper.dayFull[DateHelper.todayDayIndex()])
                        .font(.title3.weight(.heavy))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                VStack(spacing: 5) {
                    HStack {
                        Text("Русский").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Text("\(rusLessons) зан.").font(.caption.weight(.bold)).foregroundColor(Color(hex: "0A84FF"))
                    }
                    HStack {
                        Text("Информатика").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Text("\(infLessons) зан.").font(.caption.weight(.bold)).foregroundColor(Color(hex: "BF5AF2"))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().frame(height: 92)

            VStack(alignment: .leading, spacing: 8) {
                Text("ПЛАН НА СЕГОДНЯ")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.secondary)

                VStack(spacing: 5) {
                    HStack {
                        Circle().fill(Color(hex: "34C759")).frame(width: 7, height: 7)
                        Text("Сделано").font(.caption)
                        Spacer()
                        Text("\(stats.totalDone)").font(.caption.weight(.heavy)).foregroundColor(Color(hex: "34C759"))
                    }
                    HStack {
                        Circle().fill(Color(hex: "0A84FF")).frame(width: 7, height: 7)
                        Text("Русский").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Text("ост. \(stats.rusRemaining)").font(.caption.weight(.bold))
                    }
                    HStack {
                        Circle().fill(Color(hex: "BF5AF2")).frame(width: 7, height: 7)
                        Text("Информ.").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        Text("ост. \(stats.infRemaining)").font(.caption.weight(.bold))
                    }
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.2))
                        Capsule()
                            .fill(LinearGradient(colors: [Color(hex: "34C759"), Color(hex: "28A745")], startPoint: .leading, endPoint: .trailing))
                            .frame(width: geo.size.width * stats.progressRatio)
                            .animation(.easeInOut(duration: 0.3), value: stats.progressRatio)
                    }
                }
                .frame(height: 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .iosCard()
    }
}

struct TodayStatusCard: View {
    let stats: EGEStore.TodayStats
    let status: String
    let rusLessons: Int
    let infLessons: Int

    private var config: (emoji: String, title: String, subtitle: String, color: Color, level: Int?, badge: String?) {
        if status == "green" {
            let badge = stats.bonusDone > 0 ? "100% +\(stats.bonusDone)" : "100%"
            return ("🔥", "Норма за сегодня закрыта!", "Красавчик! Можешь отдыхать или докинуть бонусные задания через «+».", Color(hex: "34C759"), 4, badge)
        }
        if status == "yellow" {
            return ("⚠️", "Уважительная причина учтена", "Серия сохранена. Отдохни и возвращайся в ритм — до информатики осталось \(infLessons) занятий.", Color(hex: "FF9F0A"), nil, nil)
        }
        if status == "red" {
            return ("🛑", "Есть невыполненные задания", "Закрыто \(stats.baseDone) из \(stats.baseTotal). Красный квадратик сбивает серию — постарайся дожать до конца дня.", Color(hex: "FF453A"), nil, nil)
        }
        if stats.baseDone == 0 {
            return ("📌", "План на сегодня ещё не начат", "До ЕГЭ по информатике осталось \(infLessons) зан., по русскому — \(rusLessons). Не откладывай — начни с первого номера.", Color(hex: "FF453A"), 0, "0%")
        }
        if stats.progressPct < 40 {
            return ("🚀", "Начало положено!", "Уже закрыто \(stats.baseDone) из \(stats.baseTotal). Самое сложное — начать, продолжай в своём темпе.", Color(hex: "0A84FF"), 1, "\(stats.progressPct)%")
        }
        if stats.progressPct < 75 {
            return ("⚡", "Середина пути — отличный темп", "Сделано уже \(stats.baseDone) из \(stats.baseTotal). Половина позади — не сбавляй обороты.", Color(hex: "BF5AF2"), 2, "\(stats.progressPct)%")
        }
        return ("🏁", "Финишная прямая!", "Закрыто \(stats.baseDone) из \(stats.baseTotal), осталось всего \(stats.empty). Добей норму!", Color(hex: "2DD4BF"), 3, "\(stats.progressPct)%")
    }

    var body: some View {
        let c = config
        HStack(alignment: .top, spacing: 12) {
            Text(c.emoji).font(.title3)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(c.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(c.color)
                    Spacer()
                    if let badge = c.badge {
                        Text(badge)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(c.color.opacity(0.2), in: Capsule())
                            .foregroundColor(c.color)
                    }
                }
                Text(c.subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let lvl = c.level {
                    HStack(spacing: 4) {
                        ForEach(1...4, id: \.self) { step in
                            Capsule()
                                .fill(step <= lvl ? c.color : Color.secondary.opacity(0.25))
                                .frame(height: 4)
                                .animation(.easeInOut(duration: 0.25), value: lvl)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(16)
        .background(c.color.opacity(0.11), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(c.color.opacity(0.32), lineWidth: 1)
        )
    }
}

struct TodayStopwatchCard: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.colorScheme) var scheme

    var body: some View {
        let isRunning = store.data.todayStopwatchStartedAt != nil
        let savedToday = store.data.todaySavedSoloSec

        TimelineView(.periodic(from: .now, by: isRunning ? 1.0 : 60.0)) { context in
            let sessionSec = store.currentSessionSeconds(now: context.date)
            VStack(spacing: 10) {
                // Top row: Title + saved badge on left, subtle Reset button far away in top-right corner
                HStack(spacing: 6) {
                    Circle()
                        .fill(isRunning ? Color(hex: "34C759") : Color.gray)
                        .frame(width: 8, height: 8)

                    Text("СЕКУНДОМЕР")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)

                    if savedToday > 0 {
                        Text("Сохранено: \(DateHelper.formatHumanDuration(savedToday))")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color(hex: "34C759").opacity(0.16), in: Capsule())
                            .foregroundColor(Color(hex: "34C759"))
                    }

                    Spacer()

                    if sessionSec > 0 {
                        Button {
                            store.resetGlobalStopwatch()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 10, weight: .bold))
                                Text("Сброс")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundColor(.secondary.opacity(0.8))
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Bottom row: 00:00:00 digits on left, [Сохранить] + [Старт / Пауза] on right
                HStack(spacing: 8) {
                    Text(DateHelper.formatHHMMSS(sessionSec))
                        .font(.title2.weight(.heavy).monospacedDigit())
                        .foregroundColor(isRunning ? Color(hex: "34C759") : .primary)

                    Spacer()

                    if sessionSec > 0 {
                        Button("Сохранить") {
                            store.saveGlobalStopwatchSession()
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(hex: "34C759").opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
                        .foregroundColor(Color(hex: "34C759"))
                    }

                    Button(isRunning ? "Пауза" : "Старт") {
                        store.toggleGlobalStopwatch()
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(
                        (isRunning ? Color.orange : Color(hex: "0A84FF")).opacity(0.18),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                    .foregroundColor(isRunning ? .orange : Color(hex: "0A84FF"))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .iosCard()
        }
    }
}

struct StudyBlockCard: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.colorScheme) var scheme

    let block: StudyBlock
    let dayIdx: Int
    let onOpenNote: () -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 6)

    var body: some View {
        let meta = store.subjectInfo(for: block.subject)
        let baseTasks = block.tasks.filter { !$0.isBonus }
        let doneCount = block.tasks.filter { $0.status == .done }.count
        let allBaseDone = !baseTasks.isEmpty && baseTasks.allSatisfy { $0.status == .done }
        let hasNote = !(store.data.todayNotes[block.subject] ?? "").isEmpty

        VStack(alignment: .leading, spacing: 12) {
            // Header with subject pill, optional time, subtle Note pen button & counter
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(meta.short)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(meta.color.opacity(0.18), in: Capsule())
                            .foregroundColor(meta.color)

                        if block.hasTime {
                            Text("\(block.timeStart)–\(block.timeEnd)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    Text(block.description)
                        .font(.subheadline.weight(.bold))
                }
                Spacer()

                HStack(spacing: 6) {
                    Button(action: onOpenNote) {
                        Image(systemName: "pencil")
                            .font(.caption.weight(.bold))
                            .frame(width: 28, height: 28)
                            .background(
                                hasNote ? Color.orange.opacity(0.2) : (scheme == .dark ? Color(hex: "2C2C2E") : Color(hex: "F2F2F7")),
                                in: RoundedRectangle(cornerRadius: 9)
                            )
                            .foregroundColor(hasNote ? .orange : .secondary)
                    }
                    .buttonStyle(.plain)

                    Text("\(doneCount)/\(baseTasks.count)")
                        .font(.caption.weight(.bold))
                        .foregroundColor(doneCount > baseTasks.count ? Color(hex: "34C759") : .primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(scheme == .dark ? Color(hex: "2C2C2E") : Color(hex: "F2F2F7"), in: RoundedRectangle(cornerRadius: 10))
                }
            }

            // Hint + "Решил все"
            HStack {
                Text("1 нажатие — решил, 2 — нет")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                Button {
                    store.toggleSolveAll(dayIdx: dayIdx, blockId: block.id)
                } label: {
                    Text("✓ Решил все")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            allBaseDone ? Color(hex: "34C759").opacity(0.2) : Color.secondary.opacity(0.18),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .foregroundColor(allBaseDone ? Color(hex: "34C759") : .secondary)
                }
                .buttonStyle(.plain)
            }

            // Numbered Squares Grid + Animated "+" button
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(Array(block.tasks.enumerated()), id: \.element.id) { idx, task in
                    TaskSquareView(number: idx + 1, task: task) {
                        store.cycleOrRemoveTask(dayIdx: dayIdx, blockId: block.id, taskId: task.id)
                    }
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.45).combined(with: .opacity),
                        removal: .scale(scale: 0.35).combined(with: .opacity)
                    ))
                }

                // Animated "+" button to add extra bonus tasks
                Button {
                    store.addBonusTask(dayIdx: dayIdx, blockId: block.id)
                } label: {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                        .foregroundColor(Color.secondary.opacity(0.55))
                        .frame(height: 44)
                        .overlay(
                            Image(systemName: "plus")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.secondary)
                        )
                }
                .buttonStyle(.plain)
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.78), value: block.tasks.map(\.id))
        }
        .padding(16)
        .iosCard()
    }
}

struct TaskSquareView: View {
    @Environment(\.colorScheme) var scheme
    let number: Int
    let task: TaskItem
    let onTap: () -> Void

    private var bg: Color {
        if task.isBonus { return Color(hex: "30D158") }
        switch task.status {
        case .empty: return scheme == .dark ? Color(hex: "2C2C2E") : Color(hex: "E5E5EA")
        case .done: return Color(hex: "34C759")
        case .failed: return Color(hex: "FF453A")
        case .excused: return Color(hex: "FFD60A")
        }
    }

    private var fg: Color {
        if task.isBonus { return .white }
        switch task.status {
        case .empty: return .secondary
        case .done, .failed: return .white
        case .excused: return .black
        }
    }

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(bg)
                    .frame(height: 44)
                    .overlay(
                        Text("\(number)")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(fg)
                    )

                if task.isBonus {
                    Text("+")
                        .font(.system(size: 9, weight: .black))
                        .foregroundColor(.white.opacity(0.9))
                        .padding(.top, 2)
                        .padding(.trailing, 4)
                }
            }
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.22, dampingFraction: 0.78), value: task.status)
    }
}

struct BlockNoteSheet: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.dismiss) var dismiss

    let subjectKey: String
    @State private var text: String = ""

    var body: some View {
        let meta = store.subjectInfo(for: subjectKey)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(meta.short)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(meta.color.opacity(0.18), in: Capsule())
                    .foregroundColor(meta.color)
                Text("Заметка за сегодня")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Text("Что повторить или спросить?")
                .font(.headline.weight(.bold))

            TextEditor(text: $text)
                .frame(height: 110)
                .padding(8)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                .scrollContentBackground(.hidden)

            Button("Сохранить заметку") {
                store.setTodayNote(subject: subjectKey, text: text)
                dismiss()
            }
            .font(.subheadline.weight(.bold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Color(hex: "0A84FF"), in: RoundedRectangle(cornerRadius: 14))
            .foregroundColor(.white)

            if !(store.data.todayNotes[subjectKey] ?? "").isEmpty {
                Button("Удалить заметку", role: .destructive) {
                    store.setTodayNote(subject: subjectKey, text: "")
                    dismiss()
                }
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity)
            }

            Spacer()
        }
        .padding(20)
        .onAppear {
            text = store.data.todayNotes[subjectKey] ?? ""
        }
    }
}

// ============================================================================
// MARK: - Tab 2: WeekView (Full Schedule Editor + Flexible Study Blocks)
// ============================================================================

struct WeekView: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.colorScheme) var scheme

    @State private var selectedDay: Int = DateHelper.todayDayIndex()
    @State private var showingScheduleEditor = false
    @State private var showingAddBlock = false
    @State private var editingBlock: StudyBlock?

    var body: some View {
        let daySchedule = store.data.schedule.filter { $0.day == selectedDay }
        let dayBlocks = store.data.studyBlocks[selectedDay] ?? []

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Неделя")
                        .font(.largeTitle.weight(.heavy))
                    Text("Настрой занятия и учебные блоки")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                // 7-day selector
                HStack(spacing: 6) {
                    ForEach(0..<7, id: \.self) { idx in
                        let isSelected = idx == selectedDay
                        let hasBlocks = !(store.data.studyBlocks[idx] ?? []).isEmpty
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { selectedDay = idx }
                            Haptics.light()
                        } label: {
                            VStack(spacing: 4) {
                                Text(DateHelper.dayShort[idx])
                                    .font(.caption.weight(.bold))
                                Circle()
                                    .fill(hasBlocks ? (isSelected ? Color.white : Color(hex: "0A84FF")) : Color.clear)
                                    .frame(width: 5, height: 5)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                isSelected ? Color(hex: "0A84FF") : (scheme == .dark ? Color(hex: "1C1C1E") : Color.white),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                            .foregroundColor(isSelected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Fixed Schedule Card with single "Изменить" button in header
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(DateHelper.dayFull[selectedDay].uppercased()) • ЗАНЯТИЯ")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("Изменить") {
                            showingScheduleEditor = true
                        }
                        .font(.caption.weight(.bold))
                        .foregroundColor(Color(hex: "0A84FF"))
                    }

                    if daySchedule.isEmpty {
                        Text("Свободный день — занятий нет")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(Array(daySchedule.enumerated()), id: \.element.id) { idx, item in
                            HStack(spacing: 10) {
                                Text(scheduleIcon(for: item.type)).font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.subheadline.weight(.semibold))
                                    HStack(spacing: 6) {
                                        Text("\(item.tempTime ?? item.time)\(item.note.isEmpty ? "" : " • \(item.note)")")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        if item.tempTime != nil {
                                            Text("На этой нед.")
                                                .font(.caption2.weight(.bold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.blue.opacity(0.18), in: Capsule())
                                                .foregroundColor(.blue)
                                        }
                                    }
                                }
                                Spacer()
                            }
                            .padding(.vertical, 6)
                            if idx < daySchedule.count - 1 { Divider().opacity(0.4) }
                        }
                    }
                }
                .padding(16)
                .iosCard()

                // Study Blocks Header
                HStack {
                    Text("Учебные блоки").font(.headline.weight(.bold))
                    Spacer()
                    Button("+ Добавить") { showingAddBlock = true }
                        .font(.caption.weight(.bold))
                        .foregroundColor(Color(hex: "0A84FF"))
                }
                .padding(.horizontal, 4)

                if dayBlocks.isEmpty {
                    VStack(spacing: 8) {
                        Text("🛋️").font(.largeTitle)
                        Text("Свободный день").font(.subheadline.weight(.semibold))
                        Text("На \(DateHelper.dayAccusative[selectedDay]) учебные блоки не запланированы")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button("+ Добавить блок") { showingAddBlock = true }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Color(hex: "0A84FF"), in: RoundedRectangle(cornerRadius: 12))
                            .foregroundColor(.white)
                            .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .iosCard()
                } else {
                    ForEach(dayBlocks) { block in
                        let meta = store.subjectInfo(for: block.subject)
                        let baseCount = block.tasks.filter { !$0.isBonus }.count
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Text(meta.short)
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 3)
                                        .background(meta.color.opacity(0.18), in: Capsule())
                                        .foregroundColor(meta.color)
                                    Text(block.hasTime ? "\(block.timeStart)–\(block.timeEnd)" : "В течение дня")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Text(block.description).font(.subheadline.weight(.bold))
                                Text("Норма: \(baseCount) номеров")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("Изменить") { editingBlock = block }
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                                .foregroundColor(Color(hex: "0A84FF"))
                        }
                        .padding(16)
                        .iosCard()
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(scheme == .dark ? Color.black : Color(hex: "F2F2F7"))
        .sheet(isPresented: $showingScheduleEditor) {
            DayScheduleEditorSheet(dayIdx: selectedDay)
        }
        .sheet(isPresented: $showingAddBlock) {
            AddBlockSheet(dayIdx: selectedDay)
        }
        .sheet(item: $editingBlock) { block in
            EditBlockSheet(dayIdx: selectedDay, block: block)
        }
    }

    private func scheduleIcon(for type: String) -> String {
        switch type {
        case "school": return "🏫"
        case "driving": return "🚗"
        case "tutor": return "👨‍🏫"
        default: return "📌"
        }
    }
}

// MARK: Full Schedule Editor Sheet (Add / Edit / Delete any schedule item)
struct DayScheduleEditorSheet: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.dismiss) var dismiss

    let dayIdx: Int
    @State private var showingAddItem = false
    @State private var editingItem: ScheduleItem?

    var body: some View {
        let items = store.data.schedule.filter { $0.day == dayIdx }
        NavigationStack {
            List {
                if items.isEmpty {
                    Text("В этот день пока нет занятий")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(items) { item in
                        Button {
                            editingItem = item
                        } label: {
                            HStack(spacing: 10) {
                                Text(item.type == "school" ? "🏫" : item.type == "driving" ? "🚗" : item.type == "tutor" ? "👨‍🏫" : "📌")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)
                                    Text("\(item.tempTime ?? item.time)\(item.note.isEmpty ? "" : " • \(item.note)")")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .onDelete { indexSet in
                        for idx in indexSet {
                            store.deleteScheduleItem(id: items[idx].id)
                        }
                    }
                }

                Section {
                    Button {
                        showingAddItem = true
                    } label: {
                        Label("Добавить занятие", systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(Color(hex: "0A84FF"))
                    }
                }
            }
            .navigationTitle("Занятия • \(DateHelper.dayShort[dayIdx])")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }.fontWeight(.bold)
                }
            }
            .sheet(isPresented: $showingAddItem) {
                ScheduleItemFormSheet(dayIdx: dayIdx, existing: nil)
            }
            .sheet(item: $editingItem) { item in
                ScheduleItemFormSheet(dayIdx: dayIdx, existing: item)
            }
        }
    }
}

struct ScheduleItemFormSheet: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.dismiss) var dismiss

    let dayIdx: Int
    let existing: ScheduleItem?

    @State private var type: String
    @State private var title: String
    @State private var time: String
    @State private var tempTime: String
    @State private var note: String

    init(dayIdx: Int, existing: ScheduleItem?) {
        self.dayIdx = dayIdx
        self.existing = existing
        _type = State(initialValue: existing?.type ?? "tutor")
        _title = State(initialValue: existing?.title ?? "")
        _time = State(initialValue: existing?.time ?? "17:00–18:00")
        _tempTime = State(initialValue: existing?.tempTime ?? "")
        _note = State(initialValue: existing?.note ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Основное") {
                    Picker("Тип", selection: $type) {
                        Text("👨‍🏫 Репетитор").tag("tutor")
                        Text("🏫 Школа").tag("school")
                        Text("🚗 Автошкола").tag("driving")
                        Text("📌 Другое").tag("other")
                    }
                    TextField("Название (напр. Репетитор: Русский)", text: $title)
                    TextField("Постоянное время (напр. 17:00–18:00)", text: $time)
                }

                if existing != nil {
                    Section("Временный перенос (только эта неделя)") {
                        TextField("Оставь пустым, если без переноса", text: $tempTime)
                    }
                }

                Section("Описание") {
                    TextField("Заметка (необязательно)", text: $note)
                }

                if let existing {
                    Section {
                        Button("Удалить занятие", role: .destructive) {
                            store.deleteScheduleItem(id: existing.id)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "Новое занятие" : "Редактировать")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanTitle.isEmpty else { return }
                        if var updated = existing {
                            updated.type = type
                            updated.title = cleanTitle
                            updated.time = time.trimmingCharacters(in: .whitespacesAndNewlines)
                            let cleanTemp = tempTime.trimmingCharacters(in: .whitespacesAndNewlines)
                            updated.tempTime = cleanTemp.isEmpty ? nil : cleanTemp
                            updated.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
                            store.updateScheduleItem(updated)
                        } else {
                            store.addScheduleItem(day: dayIdx, type: type, title: cleanTitle, time: time, note: note)
                        }
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
        }
    }
}

struct AddBlockSheet: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.dismiss) var dismiss

    let dayIdx: Int
    @State private var selectedSubject = "russian"
    @State private var customSubjectName = ""
    @State private var hasTime = false
    @State private var startDate = DateHelper.timeToDate("16:00")
    @State private var endDate = DateHelper.timeToDate("17:00")
    @State private var count = 10
    @State private var description = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Предмет") {
                    Picker("Предмет", selection: $selectedSubject) {
                        Text("Русский язык").tag("russian")
                        Text("Информатика").tag("info")
                        Text("Математика (профиль)").tag("math")
                        ForEach(Array(store.data.customSubjects.keys.sorted()), id: \.self) { key in
                            Text(store.data.customSubjects[key]?.name ?? key).tag(key)
                        }
                        Text("+ Добавить свой предмет...").tag("__custom__")
                    }
                    .onChange(of: selectedSubject) { newVal in
                        if let norm = store.data.defaultNorms[newVal] {
                            count = norm
                        }
                    }

                    if selectedSubject == "__custom__" {
                        TextField("Название предмета (напр. Физика)", text: $customSubjectName)
                    }
                }

                Section {
                    Toggle("Указать время", isOn: $hasTime)
                    if hasTime {
                        DatePicker("Начало", selection: $startDate, displayedComponents: .hourAndMinute)
                            .environment(\.locale, Locale(identifier: "ru_RU"))
                        DatePicker("Конец", selection: $endDate, displayedComponents: .hourAndMinute)
                            .environment(\.locale, Locale(identifier: "ru_RU"))
                    }
                } footer: {
                    Text("По умолчанию время не привязано — выполняешь в течение дня.")
                }

                Section("Задания") {
                    Stepper("Норма номеров: \(count)", value: $count, in: 1...30)
                    TextField("Описание (напр. повторение прошлых тем)", text: $description)
                }
            }
            .navigationTitle("Новый блок • \(DateHelper.dayShort[dayIdx])")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                count = store.data.defaultNorms["russian"] ?? 10
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Добавить") {
                        var finalSubject = selectedSubject
                        if selectedSubject == "__custom__" {
                            let clean = customSubjectName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty else { return }
                            finalSubject = store.addCustomSubject(name: clean)
                        }
                        store.addBlock(
                            dayIdx: dayIdx,
                            subject: finalSubject,
                            hasTime: hasTime,
                            start: DateHelper.dateToTimeString(startDate),
                            end: DateHelper.dateToTimeString(endDate),
                            count: count,
                            description: description
                        )
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
        }
    }
}

struct EditBlockSheet: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.dismiss) var dismiss

    let dayIdx: Int
    let block: StudyBlock

    @State private var hasTime: Bool
    @State private var startDate: Date
    @State private var endDate: Date
    @State private var count: Int
    @State private var description: String
    @State private var showingExcusedConfirm = false

    init(dayIdx: Int, block: StudyBlock) {
        self.dayIdx = dayIdx
        self.block = block
        _hasTime = State(initialValue: block.hasTime)
        _startDate = State(initialValue: DateHelper.timeToDate(block.timeStart))
        _endDate = State(initialValue: DateHelper.timeToDate(block.timeEnd))
        _count = State(initialValue: max(1, block.tasks.filter { !$0.isBonus }.count))
        _description = State(initialValue: block.description)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Указать время", isOn: $hasTime)
                    if hasTime {
                        DatePicker("Начало", selection: $startDate, displayedComponents: .hourAndMinute)
                            .environment(\.locale, Locale(identifier: "ru_RU"))
                        DatePicker("Конец", selection: $endDate, displayedComponents: .hourAndMinute)
                            .environment(\.locale, Locale(identifier: "ru_RU"))
                    }
                } footer: {
                    Text("Если включено — время видно в карточке и придёт пуш за 10 мин.")
                }

                Section("Задания") {
                    Stepper("Норма номеров: \(count)", value: $count, in: 1...30)
                    TextField("Описание", text: $description)
                }

                Section {
                    Button {
                        showingExcusedConfirm = true
                    } label: {
                        Text("🟡 Уважительный день (сегодня)")
                            .foregroundColor(.orange)
                            .fontWeight(.semibold)
                    }
                } footer: {
                    Text("Перекрасит оставшиеся серые квадратики за сегодня в жёлтые, чтобы сохранить серию.")
                }

                Section {
                    Button("Удалить блок", role: .destructive) {
                        store.deleteBlock(dayIdx: dayIdx, blockId: block.id)
                        dismiss()
                    }
                }
            }
            .navigationTitle("Редактировать блок")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        store.editBlock(
                            dayIdx: dayIdx,
                            blockId: block.id,
                            hasTime: hasTime,
                            start: DateHelper.dateToTimeString(startDate),
                            end: DateHelper.dateToTimeString(endDate),
                            count: count,
                            description: description
                        )
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
            .confirmationDialog("Отметить сегодняшний день как уважительный?", isPresented: $showingExcusedConfirm, titleVisibility: .visible) {
                Button("Да, сохранить серию") {
                    store.applyExcusedDayToday()
                    dismiss()
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Все незакрытые серые квадратики за сегодня станут жёлтыми.")
            }
        }
    }
}

// ============================================================================
// MARK: - Tab 3: ProgressTabView (Compact iPhone 13 Layout + Smart Calendar)
// ============================================================================

struct SelectedCalendarDay: Identifiable {
    let id: String // ISO date "YYYY-MM-DD"
}

struct ProgressTabView: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.colorScheme) var scheme

    @State private var viewYear: Int = Calendar.current.component(.year, from: Date())
    @State private var viewMonth: Int = Calendar.current.component(.month, from: Date())
    @State private var selectedDay: SelectedCalendarDay?
    @State private var showingAddMock = false
    @State private var showingMockGoals = false

    private let calColumns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        let stats = store.todayStats()
        let streak = store.currentStreak()
        let best = store.bestStreak()
        let todayISO = DateHelper.todayISO()
        let todayStatus = store.dayStatus(for: DateHelper.todayDayIndex())
        let rusRem = DateHelper.calcLessonsRemaining(examDateISO: store.data.exams.russian, lessonsPerWeek: 2)
        let mathRem = DateHelper.calcLessonsRemaining(examDateISO: store.data.exams.math, lessonsPerWeek: 1)
        let infRem = DateHelper.calcLessonsRemaining(examDateISO: store.data.exams.info, lessonsPerWeek: 1)

        let allSubjectKeys = Array(Set(
            ["russian", "info"]
            + Array(store.data.customSubjects.keys)
            + Array(store.data.historicalSolved.keys)
            + Array(stats.doneBySubject.keys)
        )).sorted { a, b in
            if a == "russian" { return true }
            if b == "russian" { return false }
            if a == "info" { return true }
            if b == "info" { return false }
            return a < b
        }

        let totalsBySubject: [(key: String, count: Int)] = allSubjectKeys.map { key in
            (key, (store.data.historicalSolved[key] ?? 0) + (stats.doneBySubject[key] ?? 0))
        }
        let totalSolved = totalsBySubject.reduce(0) { $0 + $1.count }

        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Прогресс").font(.title2.weight(.heavy))
                    Text("Статистика, календарь и время в подготовке")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 2)

                // 1. Top Compact Metrics: Streak (+ Record) & Total Solved (with Russian / Info inside)
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Серия дней")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("\(streak)").font(.title.weight(.heavy))
                            Text("🔥").font(.subheadline)
                        }
                        Spacer(minLength: 2)
                        Text("Рекорд: \(best) дн.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
                    .padding(12)
                    .iosCard()

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Всего решено")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("\(totalSolved)")
                                .font(.title2.weight(.heavy))
                                .foregroundColor(Color(hex: "34C759"))
                        }

                        Divider().opacity(0.35)

                        VStack(spacing: 3) {
                            ForEach(totalsBySubject, id: \.key) { item in
                                let meta = store.subjectInfo(for: item.key)
                                let shortLabel = item.key == "info" ? "Информ." : meta.short
                                HStack(spacing: 5) {
                                    Circle().fill(meta.color).frame(width: 6, height: 6)
                                    Text(shortLabel)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(item.count)")
                                        .font(.caption2.weight(.bold))
                                        .foregroundColor(meta.color)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
                    .padding(12)
                    .iosCard()
                }

                // 2. Compact Exam Countdown Card
                VStack(alignment: .leading, spacing: 6) {
                    Text("ДО ЕГЭ ОСТАЛОСЬ")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)

                    HStack {
                        Circle().fill(Color(hex: "0A84FF")).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Русский язык").font(.caption.weight(.semibold))
                            Text(DateHelper.dayMonthLabel(fromISO: store.data.exams.russian))
                                .font(.system(size: 10)).foregroundColor(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 0) {
                            Text("\(rusRem.days) дн.").font(.caption.weight(.bold)).foregroundColor(Color(hex: "0A84FF"))
                            Text("\(rusRem.lessons) зан.").font(.system(size: 10)).foregroundColor(.secondary)
                        }
                    }

                    Divider().opacity(0.35)

                    HStack {
                        Circle().fill(Color(hex: "FF9F0A")).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Математика (профиль)").font(.caption.weight(.semibold))
                            Text(DateHelper.dayMonthLabel(fromISO: store.data.exams.math))
                                .font(.system(size: 10)).foregroundColor(.secondary)
                        }
                        Spacer()
                        Text("\(mathRem.days) дн.")
                            .font(.caption.weight(.bold))
                            .foregroundColor(Color(hex: "FF9F0A"))
                    }

                    Divider().opacity(0.35)

                    HStack {
                        Circle().fill(Color(hex: "BF5AF2")).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Информатика").font(.caption.weight(.semibold))
                            Text(DateHelper.dayMonthLabel(fromISO: store.data.exams.info))
                                .font(.system(size: 10)).foregroundColor(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 0) {
                            Text("\(infRem.days) дн.").font(.caption.weight(.bold)).foregroundColor(Color(hex: "BF5AF2"))
                            Text("\(infRem.lessons) зан.").font(.system(size: 10)).foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .iosCard()

                // 3. Smart Calendar with Month Arrows & Note Pen Corner Icon
                SmartCalendarCard(
                    year: viewYear,
                    month: viewMonth,
                    dayLogs: store.data.dayLogs,
                    todayISO: todayISO,
                    todayStatus: todayStatus,
                    todayHasNote: !store.data.todayNotes.isEmpty,
                    columns: calColumns,
                    onShiftMonth: shiftMonth,
                    onTapDay: { iso in selectedDay = SelectedCalendarDay(id: iso) }
                )

                // 4. Steam-style Study Time Card
                TimelineView(.periodic(from: .now, by: 5.0)) { context in
                    let todaySec = store.todaySoloSeconds(now: context.date)
                    let totalSec = store.data.historicalSoloSeconds + todaySec
                    HStack(spacing: 12) {
                        Text("⏱️")
                            .font(.title3)
                            .frame(width: 40, height: 40)
                            .background(Color(hex: "0A84FF").opacity(0.16), in: RoundedRectangle(cornerRadius: 14))

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Проведено в подготовке")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                            Text(DateHelper.formatHumanDuration(totalSec))
                                .font(.title3.weight(.heavy))
                        }

                        Spacer()

                        VStack(alignment: .trailing, spacing: 2) {
                            Text("СЕГОДНЯ")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.secondary)
                            Text(DateHelper.formatHumanDuration(todaySec))
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(Color(hex: "0A84FF"))
                        }
                    }
                    .padding(14)
                    .iosCard()
                }

                // 5. Collapsible Mock Exams (Пробники)
                MockExamsCollapsibleCard(
                    onAddMock: { showingAddMock = true },
                    onEditGoals: { showingMockGoals = true }
                )
            }
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 24)
        }
        .background(scheme == .dark ? Color.black : Color(hex: "F2F2F7"))
        .sheet(item: $selectedDay) { sel in
            DayDetailSheet(iso: sel.id)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingAddMock) {
            AddMockExamSheet()
        }
        .sheet(isPresented: $showingMockGoals) {
            MockGoalsSheet()
                .presentationDetents([.height(320)])
        }
    }

    private func shiftMonth(_ delta: Int) {
        var m = viewMonth + delta
        var y = viewYear
        if m < 1 { m = 12; y -= 1 }
        else if m > 12 { m = 1; y += 1 }
        viewMonth = m
        viewYear = y
        Haptics.light()
    }
}

struct SmartCalendarCard: View {
    @Environment(\.colorScheme) var scheme
    let year: Int
    let month: Int
    let dayLogs: [String: DayLog]
    let todayISO: String
    let todayStatus: String
    let todayHasNote: Bool
    let columns: [GridItem]
    let onShiftMonth: (Int) -> Void
    let onTapDay: (String) -> Void

    private var monthCells: [(id: String, day: Int?, iso: String?)] {
        let cal = Calendar.current
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        guard let monthStart = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: monthStart) else { return [] }

        let firstWeekday = (cal.component(.weekday, from: monthStart) + 5) % 7
        var result: [(String, Int?, String?)] = (0..<firstWeekday).map { ("empty_\($0)", nil, nil) }

        for d in range {
            let iso = String(format: "%04d-%02d-%02d", year, month, d)
            result.append((iso, d, iso))
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 6) {
                    Button { onShiftMonth(-1) } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption2.weight(.bold))
                            .frame(width: 24, height: 24)
                            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)

                    Text(DateHelper.monthTitle(year: year, month: month))
                        .font(.caption.weight(.bold))
                        .frame(minWidth: 102)

                    Button { onShiftMonth(1) } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .frame(width: 24, height: 24)
                            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                HStack(spacing: 6) {
                    Label("Ок", systemImage: "circle.fill").foregroundColor(Color(hex: "34C759"))
                    Label("Ув.", systemImage: "circle.fill").foregroundColor(.orange)
                    Label("Нет", systemImage: "circle.fill").foregroundColor(Color(hex: "FF453A"))
                }
                .font(.system(size: 9))
                .labelStyle(.titleAndIcon)
            }

            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(DateHelper.dayShort, id: \.self) { label in
                    Text(label)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.secondary)
                }

                ForEach(monthCells, id: \.id) { cell in
                    if let day = cell.day, let iso = cell.iso {
                        let isToday = iso == todayISO
                        let log = dayLogs[iso]
                        let status = isToday ? todayStatus : (log?.status ?? "none")
                        let hasNote = isToday ? todayHasNote : !(log?.notes.values.filter { !$0.isEmpty }.isEmpty ?? true)

                        Button {
                            Haptics.light()
                            onTapDay(iso)
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                Text("\(day)")
                                    .font(.caption.weight(isToday || status != "none" ? .bold : .regular))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 29)
                                    .background(cellColor(for: status), in: RoundedRectangle(cornerRadius: 8))
                                    .foregroundColor(cellTextColor(for: status))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(isToday ? Color(hex: "0A84FF") : Color.clear, lineWidth: 2)
                                    )

                                if hasNote {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 8, weight: .black))
                                        .foregroundColor(penColor(for: status))
                                        .padding(.top, 2)
                                        .padding(.trailing, 3)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    } else {
                        Color.clear.frame(height: 29)
                    }
                }
            }

            Text("Нажми на любой день для подробной сводки и заметок")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .iosCard()
    }

    private func cellColor(for status: String) -> Color {
        switch status {
        case "green": return Color(hex: "34C759")
        case "yellow": return Color(hex: "FFD60A")
        case "red": return Color(hex: "FF453A")
        default: return Color.clear
        }
    }

    private func cellTextColor(for status: String) -> Color {
        switch status {
        case "green", "red": return .white
        case "yellow": return .black
        default: return .secondary
        }
    }

    private func penColor(for status: String) -> Color {
        switch status {
        case "green", "red": return .white
        case "yellow": return .black
        default: return .orange
        }
    }
}

struct DayDetailSheet: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.dismiss) var dismiss
    let iso: String

    var body: some View {
        let isToday = iso == DateHelper.todayISO()
        let log = store.data.dayLogs[iso]
        let status = isToday ? store.dayStatus(for: DateHelper.todayDayIndex()) : (log?.status ?? "none")
        let soloSec = isToday ? store.todaySoloSeconds() : (log?.soloSeconds ?? 0)
        let solvedMap = isToday ? store.todayStats().doneBySubject : (log?.solvedBySubject ?? [:])
        let notesMap = isToday ? store.data.todayNotes : (log?.notes ?? [:])
        let totalDay = solvedMap.values.reduce(0, +)
        let badge = badgeMeta(for: status)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(badge.text)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(badge.color.opacity(0.18), in: Capsule())
                            .foregroundColor(badge.color)
                        if isToday {
                            Text("Сегодня")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(Color(hex: "0A84FF"))
                        }
                        Spacer()
                    }

                    Text(DateHelper.fullDateLabel(fromISO: iso))
                        .font(.title3.weight(.heavy))

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Решено номеров").font(.caption2).foregroundColor(.secondary)
                            Text("\(totalDay)").font(.title2.weight(.heavy)).foregroundColor(Color(hex: "34C759"))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))

                        VStack(alignment: .leading, spacing: 4) {
                            Text("В подготовке").font(.caption2).foregroundColor(.secondary)
                            Text(DateHelper.formatHumanDuration(soloSec)).font(.title3.weight(.heavy)).foregroundColor(Color(hex: "0A84FF"))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("ПО ПРЕДМЕТАМ").font(.caption2.weight(.bold)).foregroundColor(.secondary)
                        let sortedSolved = solvedMap.filter { $0.value > 0 }.sorted { $0.key < $1.key }
                        if sortedSolved.isEmpty {
                            Text("Решённых номеров нет").font(.caption).foregroundColor(.secondary)
                        } else {
                            ForEach(sortedSolved, id: \.key) { subj, cnt in
                                let meta = store.subjectInfo(for: subj)
                                HStack {
                                    Circle().fill(meta.color).frame(width: 8, height: 8)
                                    Text(meta.name).font(.caption.weight(.semibold))
                                    Spacer()
                                    Text("\(cnt) шт.").font(.caption.weight(.bold)).foregroundColor(meta.color)
                                }
                            }
                        }
                    }
                    .padding(12)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("✒️ ЗАМЕТКИ ДНЯ").font(.caption2.weight(.bold)).foregroundColor(.secondary)
                        let nonEmptyNotes = notesMap.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.sorted { $0.key < $1.key }
                        if nonEmptyNotes.isEmpty {
                            Text("Заметок за этот день нет").font(.caption).foregroundColor(.secondary)
                        } else {
                            ForEach(nonEmptyNotes, id: \.key) { subj, text in
                                let meta = store.subjectInfo(for: subj)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(meta.name).font(.caption2.weight(.bold)).foregroundColor(meta.color)
                                    Text(text).font(.caption).fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                            }
                        }
                    }
                }
                .padding(20)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Закрыть") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
    }

    private func badgeMeta(for status: String) -> (text: String, color: Color) {
        switch status {
        case "green": return ("Норма закрыта", Color(hex: "34C759"))
        case "yellow": return ("Уважительный день", .orange)
        case "red": return ("Есть пропуски", Color(hex: "FF453A"))
        case "pending": return ("В процессе", Color(hex: "0A84FF"))
        default: return ("Нет данных", .gray)
        }
    }
}

// MARK: Collapsible Mock Exams (Пробники)
struct MockExamsCollapsibleCard: View {
    @EnvironmentObject var store: EGEStore
    let onAddMock: () -> Void
    let onEditGoals: () -> Void

    var body: some View {
        let mocks = store.data.mockExams
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    store.data.mocksExpanded.toggle()
                    store.save()
                }
            } label: {
                HStack(spacing: 8) {
                    Text("📝")
                    Text("Пробники").font(.subheadline.weight(.bold))
                    Text(mocks.isEmpty ? "• свернуто" : "(\(mocks.count))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Spacer()
                    Image(systemName: store.data.mocksExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.secondary)
                }
                .padding(14)
            }
            .buttonStyle(.plain)

            if store.data.mocksExpanded {
                Divider().opacity(0.35)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Button("Настроить цели", action: onEditGoals)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(Color(hex: "0A84FF"))
                        Spacer()
                        Button("+ Пробник", action: onAddMock)
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(hex: "0A84FF").opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                            .foregroundColor(Color(hex: "0A84FF"))
                    }

                    ForEach(["russian", "math", "info"], id: \.self) { subj in
                        let meta = store.subjectInfo(for: subj)
                        let list = mocks.filter { $0.subject == subj }
                        let latest = list.last
                        let prev = list.count > 1 ? list[list.count - 2] : nil
                        let goal = subj == "russian" ? store.data.mockGoals.russian : (subj == "math" ? store.data.mockGoals.math : store.data.mockGoals.info)
                        let ratio = latest.map { min(1.0, Double($0.score) / Double(max(1, goal))) } ?? 0

                        VStack(spacing: 5) {
                            HStack {
                                Circle().fill(meta.color).frame(width: 7, height: 7)
                                Text(meta.short).font(.caption.weight(.semibold))
                                Spacer()
                                if let latest {
                                    Text("\(latest.score)").font(.caption.weight(.heavy)).foregroundColor(meta.color)
                                    if let prev {
                                        let diff = latest.score - prev.score
                                        Text(diff >= 0 ? "+\(diff)" : "\(diff)")
                                            .font(.caption2.weight(.bold))
                                            .foregroundColor(diff >= 0 ? Color(hex: "34C759") : Color(hex: "FF453A"))
                                    }
                                } else {
                                    Text("нет").font(.caption2).foregroundColor(.secondary)
                                }
                                Text("/ \(goal)").font(.caption2).foregroundColor(.secondary)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.secondary.opacity(0.2))
                                    Capsule().fill(meta.color).frame(width: geo.size.width * ratio)
                                }
                            }
                            .frame(height: 5)
                        }
                        .padding(10)
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    }

                    if !mocks.isEmpty {
                        Text("ИСТОРИЯ").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary).padding(.top, 2)
                        ForEach(mocks.reversed()) { m in
                            let meta = store.subjectInfo(for: m.subject)
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(meta.short).font(.caption.weight(.bold)).foregroundColor(meta.color)
                                        Text(DateHelper.dayMonthLabel(fromISO: m.dateISO)).font(.caption2).foregroundColor(.secondary)
                                    }
                                    if !m.note.isEmpty {
                                        Text(m.note).font(.caption2).foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
                                Text("\(m.score)").font(.subheadline.weight(.heavy))
                                Button {
                                    store.deleteMockExam(id: m.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2.weight(.bold))
                                        .foregroundColor(.red.opacity(0.75))
                                }
                                .buttonStyle(.plain)
                                .padding(.leading, 6)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
                .padding(14)
            }
        }
        .iosCard()
    }
}

struct AddMockExamSheet: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.dismiss) var dismiss

    @State private var subject = "russian"
    @State private var scoreText = ""
    @State private var date = Date()
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Picker("Предмет", selection: $subject) {
                    Text("Русский язык").tag("russian")
                    Text("Информатика").tag("info")
                    Text("Математика (профиль)").tag("math")
                }
                TextField("Балл (0–100)", text: $scoreText)
                    .keyboardType(.numberPad)
                DatePicker("Дата", selection: $date, displayedComponents: .date)
                    .environment(\.locale, Locale(identifier: "ru_RU"))
                TextField("Комментарий (необязательно)", text: $note)
            }
            .navigationTitle("Новый пробник")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        guard let score = Int(scoreText), (0...100).contains(score) else { return }
                        store.addMockExam(
                            subject: subject,
                            score: score,
                            dateISO: DateHelper.isoFormatter.string(from: date),
                            note: note
                        )
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
        }
    }
}

struct MockGoalsSheet: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.dismiss) var dismiss

    @State private var rus = 85
    @State private var math = 80
    @State private var info = 85

    var body: some View {
        NavigationStack {
            Form {
                Stepper("Русский язык: \(rus)", value: $rus, in: 1...100)
                Stepper("Математика (профиль): \(math)", value: $math, in: 1...100)
                Stepper("Информатика: \(info)", value: $info, in: 1...100)
            }
            .navigationTitle("Цели по баллам")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                rus = store.data.mockGoals.russian
                math = store.data.mockGoals.math
                info = store.data.mockGoals.info
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        store.data.mockGoals = MockGoals(russian: rus, math: math, info: info)
                        store.save()
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
        }
    }
}

// ============================================================================
// MARK: - Tab 4: SettingsView
// ============================================================================

struct SettingsView: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.colorScheme) var scheme

    @State private var tokenDraft = ""
    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var exportDoc = JSONBackupDocument(text: "{}")
    @State private var showingResetDialog = false

    private var darkModeBinding: Binding<Bool> {
        Binding(
            get: { store.data.theme == "dark" },
            set: {
                store.data.theme = $0 ? "dark" : "light"
                store.save()
            }
        )
    }

    private var rusExamBinding: Binding<Date> {
        Binding(
            get: { DateHelper.date(fromISO: store.data.exams.russian) },
            set: {
                store.data.exams.russian = DateHelper.isoFormatter.string(from: $0)
                store.save()
            }
        )
    }

    private var mathExamBinding: Binding<Date> {
        Binding(
            get: { DateHelper.date(fromISO: store.data.exams.math) },
            set: {
                store.data.exams.math = DateHelper.isoFormatter.string(from: $0)
                store.save()
            }
        )
    }

    private var infExamBinding: Binding<Date> {
        Binding(
            get: { DateHelper.date(fromISO: store.data.exams.info) },
            set: {
                store.data.exams.info = DateHelper.isoFormatter.string(from: $0)
                store.save()
            }
        )
    }

    private var eveningTimeBinding: Binding<Date> {
        Binding(
            get: { DateHelper.timeToDate(store.data.notifications.eveningTime) },
            set: {
                store.data.notifications.eveningTime = DateHelper.dateToTimeString($0)
                store.save(rescheduleNotifications: true)
            }
        )
    }

    var body: some View {
        let rusNorm = store.data.defaultNorms["russian"] ?? 10
        let infNorm = store.data.defaultNorms["info"] ?? 8

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Настройки").font(.largeTitle.weight(.heavy))
                    Text("Синхронизация, нормы, экзамены и бэкап").font(.caption).foregroundColor(.secondary)
                }

                // Cloud Sync Card (PC <-> iPhone via GitHub Secret Gist)
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 8) {
                        Text("☁️").font(.title3)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Синхронизация ПК ↔ iPhone")
                                .font(.subheadline.weight(.bold))
                            Text("Автообмен через твой приватный GitHub Gist")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                    }

                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.syncStatus.color)
                            .frame(width: 8, height: 8)
                        Text(store.syncSubtitle)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(store.syncStatus == .error ? Color(hex: "FF453A") : .secondary)
                    }

                    if store.hasGitHubToken {
                        HStack(spacing: 10) {
                            Button("🔄 Синхронизировать") {
                                store.syncNow(showFeedback: true)
                            }
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color(hex: "0A84FF"), in: RoundedRectangle(cornerRadius: 14))
                            .foregroundColor(.white)

                            Button("Отключить") {
                                store.disconnectGitHubToken()
                            }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
                            .foregroundColor(Color(hex: "FF453A"))
                        }
                    } else {
                        SecureField("Вставь токен GitHub (ghp_...)", text: $tokenDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                            .font(.caption)

                        Button("Подключить синхронизацию") {
                            store.connectGitHubToken(tokenDraft)
                            tokenDraft = ""
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color(hex: "0A84FF"), in: RoundedRectangle(cornerRadius: 14))
                        .foregroundColor(.white)
                    }
                }
                .padding(16)
                .iosCard()

                // Theme
                Toggle(isOn: darkModeBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Тёмная тема").font(.subheadline.weight(.bold))
                        Text("В стиле минималистичного iOS").font(.caption).foregroundColor(.secondary)
                    }
                }
                .padding(16)
                .iosCard()

                // Flexible Default Norms
                VStack(alignment: .leading, spacing: 12) {
                    Text("НОРМА ЗАДАНИЙ ПО УМОЛЧАНИЮ")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)

                    HStack {
                        Text("Русский язык").font(.subheadline)
                        Spacer()
                        HStack(spacing: 10) {
                            Button("−") {
                                store.data.defaultNorms["russian"] = max(1, rusNorm - 1)
                                store.save()
                            }
                            .font(.subheadline.weight(.bold))
                            .frame(width: 30, height: 30)
                            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 9))

                            Text("\(rusNorm)")
                                .font(.subheadline.weight(.heavy))
                                .foregroundColor(Color(hex: "0A84FF"))
                                .frame(minWidth: 24)

                            Button("+") {
                                store.data.defaultNorms["russian"] = min(30, rusNorm + 1)
                                store.save()
                            }
                            .font(.subheadline.weight(.bold))
                            .frame(width: 30, height: 30)
                            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                    }

                    HStack {
                        Text("Информатика").font(.subheadline)
                        Spacer()
                        HStack(spacing: 10) {
                            Button("−") {
                                store.data.defaultNorms["info"] = max(1, infNorm - 1)
                                store.save()
                            }
                            .font(.subheadline.weight(.bold))
                            .frame(width: 30, height: 30)
                            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 9))

                            Text("\(infNorm)")
                                .font(.subheadline.weight(.heavy))
                                .foregroundColor(Color(hex: "BF5AF2"))
                                .frame(minWidth: 24)

                            Button("+") {
                                store.data.defaultNorms["info"] = min(30, infNorm + 1)
                                store.save()
                            }
                            .font(.subheadline.weight(.bold))
                            .frame(width: 30, height: 30)
                            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                    }

                    Button("Применить ко всем учебным дням недели") {
                        store.applyDefaultNormsToWeek()
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color(hex: "0A84FF").opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
                    .foregroundColor(Color(hex: "0A84FF"))
                }
                .padding(16)
                .iosCard()

                // Exam Dates
                VStack(alignment: .leading, spacing: 12) {
                    Text("ДАТЫ ЭКЗАМЕНОВ ЕГЭ")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)

                    DatePicker("Русский язык", selection: rusExamBinding, displayedComponents: .date)
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                        .font(.subheadline)

                    Divider().opacity(0.4)

                    DatePicker("Математика (профиль)", selection: mathExamBinding, displayedComponents: .date)
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                        .font(.subheadline)

                    Divider().opacity(0.4)

                    DatePicker("Информатика", selection: infExamBinding, displayedComponents: .date)
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                        .font(.subheadline)
                }
                .padding(16)
                .iosCard()

                // Notifications
                VStack(alignment: .leading, spacing: 12) {
                    Text("УВЕДОМЛЕНИЯ")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)

                    Toggle("За 30 минут до репетитора", isOn: $store.data.notifications.tutor30)
                        .font(.subheadline)
                        .onChange(of: store.data.notifications.tutor30) { _ in store.save(rescheduleNotifications: true) }

                    Toggle("За 15 минут до репетитора", isOn: $store.data.notifications.tutor15)
                        .font(.subheadline)
                        .onChange(of: store.data.notifications.tutor15) { _ in store.save(rescheduleNotifications: true) }

                    Divider().opacity(0.4)

                    Toggle(isOn: $store.data.notifications.prep10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("За 10 минут до подготовки").font(.subheadline)
                            Text("Только для блоков, где ты сам указал время")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                    }
                    .onChange(of: store.data.notifications.prep10) { _ in store.save(rescheduleNotifications: true) }

                    Divider().opacity(0.4)

                    Toggle(isOn: $store.data.notifications.eveningEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Вечернее напоминание").font(.subheadline)
                            Text("Придёт, только если остались серые квадратики")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                    }
                    .onChange(of: store.data.notifications.eveningEnabled) { _ in store.save(rescheduleNotifications: true) }

                    if store.data.notifications.eveningEnabled {
                        DatePicker("Время напоминания", selection: eveningTimeBinding, displayedComponents: .hourAndMinute)
                            .environment(\.locale, Locale(identifier: "ru_RU"))
                            .font(.caption)
                    }

                    Button("🌙 Тест: вечерний пуш") {
                        NotificationManager.shared.sendTestEveningNotification(
                            todayStats: store.todayStats(),
                            timeStr: store.data.notifications.eveningTime
                        )
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color(hex: "34C759").opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
                    .foregroundColor(Color(hex: "34C759"))

                    Button("🔔 Тест: репетитор (за 15 мин)") {
                        NotificationManager.shared.sendTestTutorNotification()
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color(hex: "0A84FF").opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
                    .foregroundColor(Color(hex: "0A84FF"))
                }
                .padding(16)
                .iosCard()

                // Backup & Reset
                VStack(alignment: .leading, spacing: 10) {
                    Text("СОХРАННОСТЬ ДАННЫХ (БЭКАП)")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)

                    HStack(spacing: 10) {
                        Button("⬇ Экспорт (.json)") {
                            if let encoded = try? JSONEncoder().encode(store.data),
                               let str = String(data: encoded, encoding: .utf8) {
                                exportDoc = JSONBackupDocument(text: str)
                                showingExporter = true
                            }
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                        .foregroundColor(Color(hex: "0A84FF"))

                        Button("⬆ Импорт (.json)") {
                            showingImporter = true
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                        .foregroundColor(Color(hex: "34C759"))
                    }

                    Button("Сбросить данные") {
                        showingResetDialog = true
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    .foregroundColor(Color(hex: "FF453A"))
                }
                .padding(16)
                .iosCard()
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(scheme == .dark ? Color.black : Color(hex: "F2F2F7"))
        .fileExporter(
            isPresented: $showingExporter,
            document: exportDoc,
            contentType: .json,
            defaultFilename: "ege-tracker-backup-\(DateHelper.todayISO())"
        ) { result in
            if case .success = result {
                store.showToast("Бэкап сохранён в «Файлы»")
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.json]
        ) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let raw = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode(AppData.self, from: raw) {
                store.data = decoded
                store.save(rescheduleNotifications: true)
                store.showToast("Бэкап успешно восстановлен!")
            } else {
                store.showToast("Ошибка: неверный формат файла")
            }
        }
        .confirmationDialog("Сброс данных", isPresented: $showingResetDialog, titleVisibility: .visible) {
            Button("Сбросить только сегодняшний день", role: .destructive) {
                store.resetTodayOnly()
            }
            Button("Полный сброс всех данных", role: .destructive) {
                store.resetAll()
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Если подключена синхронизация, сброс автоматически применится и на ПК.")
        }
    }
}
