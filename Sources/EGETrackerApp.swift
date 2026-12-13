import SwiftUI
import UserNotifications
import UniformTypeIdentifiers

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
                    NotificationManager.shared.rescheduleAll(from: store.data)
                }
                .onChange(of: scenePhase) { newPhase in
                    if newPhase == .active {
                        store.checkDayRollover()
                    }
                }
        }
    }
}

// ============================================================================
// MARK: - Data Models
// ============================================================================

enum TaskStatus: String, Codable, Equatable {
    case empty
    case done
    case failed
    case excused
}

struct TaskItem: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var status: TaskStatus = .empty
    var carriedOver: Bool = false
}

struct CustomSubjectMeta: Codable, Equatable {
    var name: String
    var shortName: String
    var hexColor: String
}

struct ScheduleItem: Identifiable, Codable, Equatable {
    var id: String
    var day: Int // 0 = Пн ... 6 = Вс
    var type: String // "school" | "tutor" | "driving"
    var title: String
    var time: String
    var note: String
    var tempTime: String?
}

struct StudyBlock: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var subject: String // "russian", "info", or custom key
    var timeStart: String
    var timeEnd: String
    var timeNote: String = ""
    var description: String
    var tasks: [TaskItem]
    var timerMinutes: Int = 0
    var timerRunning: Bool = false
    var postponed: Bool = false
}

struct NotificationSettings: Codable, Equatable {
    var tutor30: Bool = true
    var tutor15: Bool = true
    var prep10: Bool = true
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

struct AppData: Codable, Equatable {
    var theme: String = "dark"
    var lastActiveDateISO: String
    var customSubjects: [String: CustomSubjectMeta] = [:]
    var exams: ExamDates = ExamDates()
    var notifications: NotificationSettings = NotificationSettings()
    var baseStreak: Int = 0
    var schedule: [ScheduleItem]
    var studyBlocks: [Int: [StudyBlock]]
    var calendarHistory: [String: String] = [:] // "YYYY-MM-DD": "green" | "yellow" | "red"
    var historicalSolved: [String: Int] = ["russian": 0, "info": 0]
}

// ============================================================================
// MARK: - Helper Utilities
// ============================================================================

enum DateHelper {
    static let dayShort = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
    static let dayFull = ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"]
    static let dayAccusative = ["понедельник", "вторник", "среду", "четверг", "пятницу", "субботу", "воскресенье"]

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
        // Apple: 1=Sun, 2=Mon...7=Sat -> App: 0=Mon...6=Sun
        return (weekday + 5) % 7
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

    static func currentMonthTitle(for date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "LLLL yyyy"
        let str = f.string(from: date)
        return str.prefix(1).uppercased() + str.dropFirst()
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
    static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    static func medium() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

// ============================================================================
// MARK: - Notification Manager (Real Local Push Notifications)
// ============================================================================

final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    private let motivationPhrases = [
        "Не откладывай на потом — сделаешь сейчас и будешь спокойно отдыхать.",
        "Лучше закрыть это сейчас, чтобы потом не копить на завтра.",
        "Просто начни с первого номера — дальше пойдёт легче. Не откладывай."
    ]

    func configure() {
        UNUserNotificationCenter.current().delegate = self
    }

    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    // Show banners even when app is open (great for test buttons!)
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func rescheduleAll(from data: AppData) {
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

        // 2. Self-prep reminders (10 min before every study block)
        if data.notifications.prep10 {
            for (dayIdx, blocks) in data.studyBlocks {
                for (bIdx, block) in blocks.enumerated() {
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
    }

    func sendTestTutorNotification() {
        sendImmediate(
            title: "ЕГЭ Трекер • Репетитор через 15 мин",
            body: "Скоро начнётся занятие с репетитором. Подготовь тетрадь и материалы."
        )
    }

    func sendTestPrepNotification(subjectName: String, timeRange: String) {
        let phrase = motivationPhrases.randomElement() ?? motivationPhrases[0]
        sendImmediate(
            title: "ЕГЭ Трекер • Подготовка через 10 мин",
            body: "Скоро старт: \(subjectName) (\(timeRange)). \(phrase)"
        )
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
        return custom[key]?.name ?? key
    }
}

// ============================================================================
// MARK: - Store (State Management + Persistence)
// ============================================================================

final class EGEStore: ObservableObject {
    @Published var data: AppData
    @Published var toastMessage: String?

    private let storageKey = "ege_tracker_swiftui_v1"
    private let customPalette = ["30D158", "FF9F0A", "64D2FF", "FF375F"]

    init() {
        if let saved = UserDefaults.standard.data(forKey: "ege_tracker_swiftui_v1"),
           let decoded = try? JSONDecoder().decode(AppData.self, from: saved) {
            self.data = decoded
        } else {
            self.data = EGEStore.defaultData()
        }
    }

    func save(rescheduleNotifications: Bool = false) {
        if let encoded = try? JSONEncoder().encode(data) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
        if rescheduleNotifications {
            NotificationManager.shared.rescheduleAll(from: data)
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

    // Automatic rollover when a new calendar day arrives
    func checkDayRollover() {
        let todayISO = DateHelper.todayISO()
        guard data.lastActiveDateISO != todayISO else { return }

        let prevDate = DateHelper.date(fromISO: data.lastActiveDateISO)
        let prevWeekday = (Calendar.current.component(.weekday, from: prevDate) + 5) % 7
        let prevBlocks = data.studyBlocks[prevWeekday] ?? []

        // Save previous day's results into history
        if !prevBlocks.isEmpty {
            let status = dayStatus(for: prevWeekday)
            if status == "green" || status == "yellow" {
                data.calendarHistory[data.lastActiveDateISO] = status
                data.baseStreak += 1
            } else if status == "red" || status == "pending" {
                data.calendarHistory[data.lastActiveDateISO] = "red"
                data.baseStreak = 0
            }

            // Add solved tasks to historical totals and reset tasks for next week's cycle
            for bIdx in prevBlocks.indices {
                let subj = prevBlocks[bIdx].subject
                let solvedCount = prevBlocks[bIdx].tasks.filter { $0.status == .done }.count
                data.historicalSolved[subj, default: 0] += solvedCount

                // Keep only regular tasks and reset them to empty; remove old carried-over tasks
                var resetTasks = prevBlocks[bIdx].tasks
                    .filter { !$0.carriedOver }
                    .map { TaskItem(id: $0.id, status: .empty, carriedOver: false) }
                if resetTasks.isEmpty && !prevBlocks[bIdx].tasks.isEmpty {
                    resetTasks = [TaskItem(status: .empty, carriedOver: false)]
                }
                data.studyBlocks[prevWeekday]?[bIdx].tasks = resetTasks
                data.studyBlocks[prevWeekday]?[bIdx].timerMinutes = 0
                data.studyBlocks[prevWeekday]?[bIdx].timerRunning = false
                data.studyBlocks[prevWeekday]?[bIdx].postponed = false
            }
        }

        data.lastActiveDateISO = todayISO
        save(rescheduleNotifications: true)
    }

    // MARK: Subject Metadata
    func subjectInfo(for key: String) -> (name: String, short: String, color: Color) {
        if key == "russian" {
            return ("Русский язык", "Русский", Color(hex: "0A84FF"))
        }
        if key == "info" {
            return ("Информатика", "Информатика", Color(hex: "BF5AF2"))
        }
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
        var total = 0
        var done = 0
        var failed = 0
        var excused = 0
        var empty = 0
        var rusRemaining = 0
        var infRemaining = 0
        var doneBySubject: [String: Int] = [:]
    }

    func todayStats() -> TodayStats {
        stats(for: DateHelper.todayDayIndex())
    }

    func stats(for dayIdx: Int) -> TodayStats {
        var s = TodayStats()
        for block in (data.studyBlocks[dayIdx] ?? []) {
            for task in block.tasks {
                s.total += 1
                switch task.status {
                case .done:
                    s.done += 1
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
        if s.total == 0 { return "none" }
        if s.failed > 0 { return "red" }
        if s.empty == 0 && s.done > 0 && s.excused == 0 { return "green" }
        if s.empty == 0 && s.excused > 0 { return "yellow" }
        return "pending"
    }

    func currentStreak() -> Int {
        let st = dayStatus(for: DateHelper.todayDayIndex())
        if st == "red" { return 0 }
        if st == "green" || st == "yellow" { return data.baseStreak + 1 }
        return data.baseStreak
    }

    // MARK: Task Actions
    func setTaskStatus(dayIdx: Int, blockId: String, taskId: String, status: TaskStatus) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }),
              let tIdx = blocks[bIdx].tasks.firstIndex(where: { $0.id == taskId }) else { return }

        blocks[bIdx].tasks[tIdx].status = status
        data.studyBlocks[dayIdx] = blocks
        save()
    }

    func toggleSolveAll(dayIdx: Int, blockId: String) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }) else { return }

        let allDone = !blocks[bIdx].tasks.isEmpty && blocks[bIdx].tasks.allSatisfy { $0.status == .done }
        let nextStatus: TaskStatus = allDone ? .empty : .done
        for i in blocks[bIdx].tasks.indices {
            blocks[bIdx].tasks[i].status = nextStatus
        }
        data.studyBlocks[dayIdx] = blocks
        if nextStatus == .done { Haptics.success() } else { Haptics.light() }
        save()
    }

    func confirmExcusedAndCarryOver(dayIdx: Int, blockId: String, taskId: String) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }),
              let tIdx = blocks[bIdx].tasks.firstIndex(where: { $0.id == taskId }) else { return }

        let subject = blocks[bIdx].subject
        blocks[bIdx].tasks[tIdx].status = .excused
        data.studyBlocks[dayIdx] = blocks

        // Force-add +1 mandatory carried-over task to tomorrow
        let nextDayIdx = (dayIdx + 1) % 7
        var nextBlocks = data.studyBlocks[nextDayIdx] ?? []
        if let targetIdx = nextBlocks.firstIndex(where: { $0.subject == subject }) {
            nextBlocks[targetIdx].tasks.append(TaskItem(status: .empty, carriedOver: true))
        } else {
            let newBlock = StudyBlock(
                subject: subject,
                timeStart: "16:00",
                timeEnd: "17:00",
                description: "Обязательная отработка перенесённых номеров",
                tasks: [TaskItem(status: .empty, carriedOver: true)]
            )
            nextBlocks.append(newBlock)
        }
        data.studyBlocks[nextDayIdx] = nextBlocks
        Haptics.warning()
        save(rescheduleNotifications: true)
        showToast("+1 обязательное задание добавлено на \(DateHelper.dayAccusative[nextDayIdx])")
    }

    // MARK: Timer & Block Time
    func toggleTimer(dayIdx: Int, blockId: String) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }) else { return }
        blocks[bIdx].timerRunning.toggle()
        data.studyBlocks[dayIdx] = blocks
        Haptics.light()
        save()
    }

    func tickTimers() {
        var changed = false
        for dayKey in data.studyBlocks.keys {
            guard var blocks = data.studyBlocks[dayKey] else { continue }
            for idx in blocks.indices where blocks[idx].timerRunning {
                blocks[idx].timerMinutes += 1
                changed = true
            }
            data.studyBlocks[dayKey] = blocks
        }
        if changed { save() }
    }

    func updateBlockTime(dayIdx: Int, blockId: String, start: String, end: String, hide: Bool) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }) else { return }
        blocks[bIdx].timeStart = start
        blocks[bIdx].timeEnd = end
        if hide {
            blocks[bIdx].postponed = true
            blocks[bIdx].timerRunning = false
        }
        data.studyBlocks[dayIdx] = blocks
        save(rescheduleNotifications: true)
        showToast(hide ? "Время изменено, блок спрятан" : "Время обновлено: \(start)–\(end)")
    }

    func restorePostponed(dayIdx: Int, blockId: String) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }) else { return }
        blocks[bIdx].postponed = false
        data.studyBlocks[dayIdx] = blocks
        Haptics.light()
        save()
    }

    // MARK: Schedule & Blocks CRUD
    func rescheduleTutor(itemId: String, newTime: String, permanent: Bool) {
        guard let idx = data.schedule.firstIndex(where: { $0.id == itemId }) else { return }
        if permanent {
            data.schedule[idx].time = newTime
            data.schedule[idx].tempTime = nil
        } else {
            data.schedule[idx].tempTime = newTime
        }
        save(rescheduleNotifications: true)
        showToast("Расписание обновлено")
    }

    func addBlock(dayIdx: Int, subject: String, start: String, end: String, count: Int, description: String) {
        var blocks = data.studyBlocks[dayIdx] ?? []
        let tasks = (0..<max(1, min(30, count))).map { _ in TaskItem() }
        let desc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        blocks.append(StudyBlock(
            subject: subject,
            timeStart: start,
            timeEnd: end,
            description: desc.isEmpty ? "Самостоятельная практика по пройденным темам" : desc,
            tasks: tasks
        ))
        data.studyBlocks[dayIdx] = blocks
        save(rescheduleNotifications: true)
    }

    func editBlock(dayIdx: Int, blockId: String, start: String, end: String, count: Int, description: String) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }) else { return }

        blocks[bIdx].timeStart = start
        blocks[bIdx].timeEnd = end
        let desc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !desc.isEmpty { blocks[bIdx].description = desc }

        let carried = blocks[bIdx].tasks.filter { $0.carriedOver }
        let normal = blocks[bIdx].tasks.filter { !$0.carriedOver }
        let minAllowed = max(1, carried.count)
        let targetCount = max(minAllowed, min(30, count))

        if targetCount > blocks[bIdx].tasks.count {
            let extra = (0..<(targetCount - blocks[bIdx].tasks.count)).map { _ in TaskItem() }
            blocks[bIdx].tasks.append(contentsOf: extra)
        } else if targetCount < blocks[bIdx].tasks.count {
            let keepNormal = max(0, targetCount - carried.count)
            blocks[bIdx].tasks = Array(normal.prefix(keepNormal)) + carried
        }

        data.studyBlocks[dayIdx] = blocks
        save(rescheduleNotifications: true)
    }

    func deleteBlock(dayIdx: Int, blockId: String) {
        guard var blocks = data.studyBlocks[dayIdx],
              let bIdx = blocks.firstIndex(where: { $0.id == blockId }) else { return }
        if blocks[bIdx].tasks.contains(where: { $0.carriedOver }) {
            showToast("Нельзя удалить блок с перенесёнными заданиями")
            return
        }
        blocks.remove(at: bIdx)
        data.studyBlocks[dayIdx] = blocks
        save(rescheduleNotifications: true)
    }

    func resetAll() {
        data = EGEStore.defaultData()
        save(rescheduleNotifications: true)
        showToast("Все данные сброшены")
    }

    // MARK: Default Template
    static func makeTasks(_ count: Int) -> [TaskItem] {
        (0..<count).map { _ in TaskItem() }
    }

    static func defaultData() -> AppData {
        let schedule: [ScheduleItem] = [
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

        let blocks: [Int: [StudyBlock]] = [
            0: [
                StudyBlock(id: "b_mon_1", subject: "russian", timeStart: "15:30", timeEnd: "16:30", description: "Самостоятельная практика + повторение прошлых тем", tasks: makeTasks(12)),
                StudyBlock(id: "b_mon_2", subject: "info", timeStart: "16:30", timeEnd: "17:30", timeNote: "(до 18:30, если не успею)", description: "Самостоятельная практика по текущей теме", tasks: makeTasks(6))
            ],
            1: [
                StudyBlock(id: "b_tue_1", subject: "russian", timeStart: "15:30", timeEnd: "16:30", description: "Самостоятельная практика + повторение прошлых тем", tasks: makeTasks(12)),
                StudyBlock(id: "b_tue_2", subject: "info", timeStart: "19:30", timeEnd: "20:30", timeNote: "(до 21:30)", description: "Закрепление пройденных тем", tasks: makeTasks(6))
            ],
            2: [
                StudyBlock(id: "b_wed_1", subject: "russian", timeStart: "15:30", timeEnd: "16:30", description: "Самостоятельная практика + повторение прошлых тем", tasks: makeTasks(12)),
                StudyBlock(id: "b_wed_2", subject: "info", timeStart: "18:30", timeEnd: "19:30", timeNote: "(до 20:30)", description: "Самостоятельная практика по текущей теме", tasks: makeTasks(6))
            ],
            3: [
                StudyBlock(id: "b_thu_1", subject: "russian", timeStart: "15:30", timeEnd: "16:30", description: "Самостоятельная практика + повторение прошлых тем", tasks: makeTasks(12)),
                StudyBlock(id: "b_thu_2", subject: "info", timeStart: "19:00", timeEnd: "20:00", description: "Самостоятельная подготовка по текущим номерам", tasks: makeTasks(6))
            ],
            4: [],
            5: [],
            6: [
                StudyBlock(id: "b_sun_1", subject: "russian", timeStart: "15:00", timeEnd: "16:00", description: "Самостоятельная практика + закрепление прошлых тем", tasks: makeTasks(12)),
                StudyBlock(id: "b_sun_2", subject: "info", timeStart: "16:30", timeEnd: "17:30", timeNote: "(до 18:30, если не успею)", description: "Самостоятельная подготовка по номерам", tasks: makeTasks(6))
            ]
        ]

        return AppData(
            theme: "dark",
            lastActiveDateISO: DateHelper.todayISO(),
            schedule: schedule,
            studyBlocks: blocks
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
        let data = text.data(using: .utf8) ?? Data()
        return FileWrapper(regularFileWithContents: data)
    }
}

// ============================================================================
// MARK: - Root TabView
// ============================================================================

struct ContentView: View {
    @EnvironmentObject var store: EGEStore
    @State private var selectedTab = 0
    private let minuteTimer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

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
            .onReceive(minuteTimer) { _ in
                store.tickTimers()
            }

            if let toast = store.toastMessage {
                Text(toast)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(Color.black.opacity(0.75), in: Capsule())
                    .shadow(radius: 10)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }
}

// ============================================================================
// MARK: - Styling Helpers
// ============================================================================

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

struct SelectedTaskRef: Identifiable {
    let id = UUID()
    let dayIdx: Int
    let blockId: String
    let task: TaskItem
}

struct TodayView: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.colorScheme) var scheme

    @State private var whyNotTask: SelectedTaskRef?
    @State private var confirmExcuseTask: SelectedTaskRef?
    @State private var editingTimeBlock: StudyBlock?
    @State private var showingAddBlock = false

    private var todayIdx: Int { DateHelper.todayDayIndex() }

    var body: some View {
        let stats = store.todayStats()
        let status = store.dayStatus(for: todayIdx)
        let rusRem = DateHelper.calcLessonsRemaining(examDateISO: store.data.exams.russian, lessonsPerWeek: 2)
        let infRem = DateHelper.calcLessonsRemaining(examDateISO: store.data.exams.info, lessonsPerWeek: 1)
        let allBlocks = store.data.studyBlocks[todayIdx] ?? []
        let activeBlocks = allBlocks.filter { !$0.postponed }
        let postponedBlocks = allBlocks.filter { $0.postponed }
        let todaySchedule = store.data.schedule.filter { $0.day == todayIdx }

        ScrollView {
            VStack(spacing: 14) {
                // 4x2 Widget Card
                TodayWidgetCard(stats: stats, rusLessons: rusRem.lessons, infLessons: infRem.lessons)

                // Multi-level Status Card
                TodayStatusCard(stats: stats, status: status, rusLessons: rusRem.lessons, infLessons: infRem.lessons)

                // Today's Schedule (clean view — no reschedule button)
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
                                Text(item.type == "school" ? "🏫" : item.type == "driving" ? "🚗" : "👨‍🏫")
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

                if activeBlocks.isEmpty && postponedBlocks.isEmpty {
                    VStack(spacing: 8) {
                        Text("📚").font(.largeTitle)
                        Text("На сегодня нет учебных блоков")
                            .font(.subheadline.weight(.semibold))
                        Text("Добавь номера по русскому, информатике или своему предмету")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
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
                    ForEach(activeBlocks) { block in
                        StudyBlockCard(
                            block: block,
                            dayIdx: todayIdx,
                            onChangeTime: { editingTimeBlock = block },
                            onSecondTapTask: { task in
                                whyNotTask = SelectedTaskRef(dayIdx: todayIdx, blockId: block.id, task: task)
                            }
                        )
                    }

                    if !postponedBlocks.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("ОТЛОЖЕНО НА СЕГОДНЯ")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 4)

                            ForEach(postponedBlocks) { block in
                                let meta = store.subjectInfo(for: block.subject)
                                let doneCount = block.tasks.filter { $0.status == .done }.count
                                Button {
                                    store.restorePostponed(dayIdx: todayIdx, blockId: block.id)
                                } label: {
                                    HStack {
                                        Circle().fill(meta.color).frame(width: 9, height: 9)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("\(meta.short) • \(block.timeStart)–\(block.timeEnd)")
                                                .font(.caption.weight(.bold))
                                                .foregroundColor(.primary)
                                            Text("Выполнено \(doneCount)/\(block.tasks.count) • Нажми, чтобы вернуть")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Text("Развернуть")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(Color(hex: "0A84FF"))
                                    }
                                    .padding(14)
                                    .iosCard()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(scheme == .dark ? Color.black : Color(hex: "F2F2F7"))
        // Sheet: Why didn't you solve?
        .sheet(item: $whyNotTask) { ref in
            WhyNotSolvedSheet(
                ref: ref,
                onFail: {
                    store.setTaskStatus(dayIdx: ref.dayIdx, blockId: ref.blockId, taskId: ref.task.id, status: .failed)
                    Haptics.warning()
                    whyNotTask = nil
                    if ref.task.carriedOver {
                        store.showToast("Серия сбилась — перенесённое задание не выполнено")
                    }
                },
                onExcuse: {
                    whyNotTask = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        confirmExcuseTask = ref
                    }
                },
                onReset: {
                    store.setTaskStatus(dayIdx: ref.dayIdx, blockId: ref.blockId, taskId: ref.task.id, status: .empty)
                    Haptics.light()
                    whyNotTask = nil
                }
            )
            .presentationDetents([.medium])
        }
        // Sheet: Excused Confirmation (+1 mandatory tomorrow)
        .sheet(item: $confirmExcuseTask) { ref in
            ExcusedConfirmSheet(
                nextDayName: DateHelper.dayAccusative[(ref.dayIdx + 1) % 7],
                onKeepNow: { confirmExcuseTask = nil },
                onConfirm: {
                    store.confirmExcusedAndCarryOver(dayIdx: ref.dayIdx, blockId: ref.blockId, taskId: ref.task.id)
                    confirmExcuseTask = nil
                }
            )
            .presentationDetents([.height(310)])
        }
        // Sheet: Exact Time Picker
        .sheet(item: $editingTimeBlock) { block in
            ChangeBlockTimeSheet(block: block) { start, end, hide in
                store.updateBlockTime(dayIdx: todayIdx, blockId: block.id, start: start, end: end, hide: hide)
                editingTimeBlock = nil
            }
            .presentationDetents([.height(360)])
        }
        // Sheet: Add Block
        .sheet(isPresented: $showingAddBlock) {
            AddBlockSheet(dayIdx: todayIdx)
        }
    }
}

struct TodayWidgetCard: View {
    let stats: EGEStore.TodayStats
    let rusLessons: Int
    let infLessons: Int

    var progress: Double {
        stats.total > 0 ? Double(stats.done) / Double(stats.total) : 0
    }

    var body: some View {
        HStack(spacing: 14) {
            // Left Column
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

            // Right Column
            VStack(alignment: .leading, spacing: 8) {
                Text("ПЛАН НА СЕГОДНЯ")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.secondary)

                VStack(spacing: 5) {
                    HStack {
                        Circle().fill(Color(hex: "34C759")).frame(width: 7, height: 7)
                        Text("Сделано").font(.caption)
                        Spacer()
                        Text("\(stats.done)").font(.caption.weight(.heavy)).foregroundColor(Color(hex: "34C759"))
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
                            .frame(width: geo.size.width * progress)
                            .animation(.easeInOut(duration: 0.3), value: progress)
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

    private var pct: Int {
        stats.total > 0 ? Int(round(Double(stats.done) / Double(stats.total) * 100.0)) : 0
    }

    private var config: (emoji: String, title: String, subtitle: String, color: Color, level: Int?, badge: String?) {
        if status == "green" {
            return ("🔥", "За сегодня всё закрыл, красавчик!", "Отдыхай и набирайся сил. Все запланированные номера на сегодня выполнены.", Color(hex: "34C759"), 4, "100%")
        }
        if status == "yellow" {
            return ("⚠️", "Уважительная причина учтена", "Серия не сброшена, но экзамену на причины всё равно. До информатики осталось \(infLessons) занятий — постарайся наверстать.", Color(hex: "FF9F0A"), nil, nil)
        }
        if status == "red" {
            return ("🛑", "Есть невыполненные задания", "Сегодня закрыто \(stats.done) из \(stats.total). Постарайся вернуться к красным квадратикам и дожать план до конца дня.", Color(hex: "FF453A"), nil, nil)
        }
        if stats.done == 0 {
            return ("📌", "План на сегодня ещё не начат", "До ЕГЭ по информатике осталось \(infLessons) занятий, по русскому — \(rusLessons). Не откладывай на потом — начни с первого номера.", Color(hex: "FF453A"), 0, "0%")
        }
        if pct < 40 {
            return ("🚀", "Начало положено!", "Уже закрыто \(stats.done) из \(stats.total). Самое сложное — начать, и ты это сделал. Продолжай в спокойном темпе.", Color(hex: "0A84FF"), 1, "\(pct)%")
        }
        if pct < 75 {
            return ("⚡", "Середина пути — отличный темп", "Сделано уже \(stats.done) из \(stats.total). Половина плана позади — не сбавляй обороты.", Color(hex: "BF5AF2"), 2, "\(pct)%")
        }
        return ("🏁", "Финишная прямая!", "Закрыто \(stats.done) из \(stats.total), осталось всего \(stats.empty). Добей до конца — и можно спокойно отдыхать.", Color(hex: "2DD4BF"), 3, "\(pct)%")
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

struct StudyBlockCard: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.colorScheme) var scheme

    let block: StudyBlock
    let dayIdx: Int
    let onChangeTime: () -> Void
    let onSecondTapTask: (TaskItem) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 6)

    var body: some View {
        let meta = store.subjectInfo(for: block.subject)
        let doneCount = block.tasks.filter { $0.status == .done }.count
        let allDone = !block.tasks.isEmpty && doneCount == block.tasks.count
        let hasCarried = block.tasks.contains { $0.carriedOver }

        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(meta.short)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(meta.color.opacity(0.18), in: Capsule())
                            .foregroundColor(meta.color)

                        Text("\(block.timeStart)–\(block.timeEnd) \(block.timeNote)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Text(block.description)
                        .font(.subheadline.weight(.bold))
                }
                Spacer()
                Text("\(doneCount)/\(block.tasks.count)")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(scheme == .dark ? Color(hex: "2C2C2E") : Color(hex: "F2F2F7"), in: RoundedRectangle(cornerRadius: 10))
            }

            // Calm Timer + Change Time
            HStack(spacing: 8) {
                Circle()
                    .fill(block.timerRunning ? Color(hex: "34C759") : Color.gray)
                    .frame(width: 8, height: 8)

                if block.timerRunning {
                    Text("Решаешь: \(block.timerMinutes) мин")
                        .font(.caption.weight(.semibold))
                } else if block.timerMinutes > 0 {
                    Text("Пауза • \(block.timerMinutes) мин")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Text("Таймер")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Button("Изменить время") {
                    onChangeTime()
                }
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                .foregroundColor(.secondary)

                Button(block.timerRunning ? "Пауза" : "Начать") {
                    store.toggleTimer(dayIdx: dayIdx, blockId: block.id)
                }
                .font(.caption.weight(.bold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    (block.timerRunning ? Color.orange : Color(hex: "0A84FF")).opacity(0.18),
                    in: RoundedRectangle(cornerRadius: 10)
                )
                .foregroundColor(block.timerRunning ? .orange : Color(hex: "0A84FF"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(scheme == .dark ? Color(hex: "2C2C2E") : Color(hex: "F2F2F7"), in: RoundedRectangle(cornerRadius: 16))

            // Squares Header + "Решил все" Toggle Button
            HStack {
                Text(hasCarried ? "С «!» — обязательные со вчера" : "Отметь решённые номера")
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
                            allDone ? Color(hex: "34C759").opacity(0.2) : Color.secondary.opacity(0.18),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .foregroundColor(allDone ? Color(hex: "34C759") : .secondary)
                }
                .buttonStyle(.plain)
            }

            // Numbered Squares Grid
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(Array(block.tasks.enumerated()), id: \.element.id) { idx, task in
                    TaskSquareView(number: idx + 1, task: task) {
                        handleSquareTap(task)
                    }
                }
            }

            Text("1 нажатие — решил • 2 нажатия — почему не решил?")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity)
        }
        .padding(16)
        .iosCard()
    }

    private func handleSquareTap(_ task: TaskItem) {
        switch task.status {
        case .empty:
            Haptics.light()
            store.setTaskStatus(dayIdx: dayIdx, blockId: block.id, taskId: task.id, status: .done)
        case .done:
            Haptics.medium()
            onSecondTapTask(task)
        case .failed, .excused:
            Haptics.light()
            store.setTaskStatus(dayIdx: dayIdx, blockId: block.id, taskId: task.id, status: .empty)
        }
    }
}

struct TaskSquareView: View {
    @Environment(\.colorScheme) var scheme
    let number: Int
    let task: TaskItem
    let onTap: () -> Void

    private var bg: Color {
        switch task.status {
        case .empty: return scheme == .dark ? Color(hex: "2C2C2E") : Color(hex: "E5E5EA")
        case .done: return Color(hex: "34C759")
        case .failed: return Color(hex: "FF453A")
        case .excused: return Color(hex: "FFD60A")
        }
    }

    private var fg: Color {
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
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .stroke(task.carriedOver ? Color.orange : Color.clear, lineWidth: 2)
                    )
                    .overlay(
                        Text("\(number)")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(fg)
                    )

                if task.carriedOver {
                    Text("!")
                        .font(.system(size: 9, weight: .black))
                        .foregroundColor(task.status == .done ? .white : .orange)
                        .padding(.top, 2)
                        .padding(.trailing, 4)
                }
            }
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: task.status)
    }
}

// ============================================================================
// MARK: - Sheets for TodayView
// ============================================================================

struct WhyNotSolvedSheet: View {
    let ref: SelectedTaskRef
    let onFail: () -> Void
    let onExcuse: () -> Void
    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if ref.task.carriedOver {
                Text("Перенесено со вчера")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.2), in: Capsule())
                    .foregroundColor(.orange)

                Text("Повторного переноса нет")
                    .font(.title3.weight(.bold))

                Text("Это задание уже переносилось по уважительной причине. Сегодня для него нет отсрочки: либо решаешь, либо не решаешь — и серия сбивается.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                Text("Почему не решил?")
                    .font(.title3.weight(.bold))

                Text("Выбери вариант ниже. Если нажал второй раз случайно — просто закрой, и квадратик сбросится в серый.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            VStack(spacing: 10) {
                Button(action: onFail) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ref.task.carriedOver ? "🔴 Не решил (серия собьётся)" : "🔴 Просто не решил")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(Color(hex: "FF453A"))
                        Text(ref.task.carriedOver ? "Второй шанс упущен, серия дней обнулится" : "Квадратик станет красным, серия собьётся")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)

                if !ref.task.carriedOver {
                    Button(action: onExcuse) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("🟡 Уважительная причина")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.orange)
                            Text("Перенесётся на завтра как обязательное задание (+1 к плану)")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                }

                Button("Закрыть и сбросить в серый", action: onReset)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 16))
                    .foregroundColor(.primary)
            }

            Spacer()
        }
        .padding(20)
    }
}

struct ExcusedConfirmSheet: View {
    let nextDayName: String
    let onKeepNow: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("⚠️").font(.largeTitle)
            Text("Завтра будет на одно задание больше")
                .font(.headline.weight(.bold))
                .multilineTextAlignment(.center)
            Text("По уважительной причине это задание принудительно добавится в план на \(nextDayName). Убрать его из плана или перенести ещё раз будет нельзя — если не решишь завтра, серия собьётся.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            VStack(spacing: 10) {
                Button("Оставить и решить сейчас", action: onKeepNow)
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color(hex: "34C759"), in: RoundedRectangle(cornerRadius: 16))
                    .foregroundColor(.white)

                Button("Подтвердить (перенести на завтра)", action: onConfirm)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 16))
                    .foregroundColor(.orange)
            }
            Spacer()
        }
        .padding(20)
    }
}

struct ChangeBlockTimeSheet: View {
    let block: StudyBlock
    let onSave: (String, String, Bool) -> Void
    @Environment(\.dismiss) var dismiss

    @State private var startDate: Date
    @State private var endDate: Date

    init(block: StudyBlock, onSave: @escaping (String, String, Bool) -> Void) {
        self.block = block
        self.onSave = onSave
        _startDate = State(initialValue: DateHelper.timeToDate(block.timeStart))
        _endDate = State(initialValue: DateHelper.timeToDate(block.timeEnd))
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Изменить время")
                .font(.title3.weight(.bold))
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 16) {
                VStack(alignment: .leading) {
                    Text("Начало").font(.caption).foregroundColor(.secondary)
                    DatePicker("", selection: $startDate, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                }
                Spacer()
                VStack(alignment: .leading) {
                    Text("Конец").font(.caption).foregroundColor(.secondary)
                    DatePicker("", selection: $endDate, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                }
            }
            .padding(14)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))

            Button("Сохранить время") {
                onSave(DateHelper.dateToTimeString(startDate), DateHelper.dateToTimeString(endDate), false)
            }
            .font(.subheadline.weight(.bold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Color(hex: "0A84FF"), in: RoundedRectangle(cornerRadius: 16))
            .foregroundColor(.white)

            Button("Сохранить и спрятать до этого времени") {
                onSave(DateHelper.dateToTimeString(startDate), DateHelper.dateToTimeString(endDate), true)
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 16))
            .foregroundColor(.primary)

            Button("Отмена") { dismiss() }
                .font(.subheadline)
                .foregroundColor(.secondary)

            Spacer()
        }
        .padding(20)
    }
}

// ============================================================================
// MARK: - Tab 2: WeekView
// ============================================================================

struct WeekView: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.colorScheme) var scheme

    @State private var selectedDay: Int = DateHelper.todayDayIndex()
    @State private var reschedulingTutor: ScheduleItem?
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
                    Text("Настрой блоки и переноси занятия")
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

                // Fixed Schedule Card
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(DateHelper.dayFull[selectedDay].uppercased()) • ЗАНЯТИЯ")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)

                    if daySchedule.isEmpty {
                        Text("Выходной от школы и автошколы")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(Array(daySchedule.enumerated()), id: \.element.id) { idx, item in
                            HStack {
                                Text(item.type == "school" ? "🏫" : item.type == "driving" ? "🚗" : "👨‍🏫")
                                    .font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.subheadline.weight(.semibold))
                                    Text("\(item.tempTime ?? item.time)\(item.note.isEmpty ? "" : " • \(item.note)")")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if item.type == "tutor" || item.type == "driving" {
                                    Button("Перенести") {
                                        reschedulingTutor = item
                                    }
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color(hex: "0A84FF").opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                                    .foregroundColor(Color(hex: "0A84FF"))
                                }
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
                        let carriedCount = block.tasks.filter { $0.carriedOver }.count
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Text(meta.short)
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 3)
                                        .background(meta.color.opacity(0.18), in: Capsule())
                                        .foregroundColor(meta.color)
                                    Text("\(block.timeStart)–\(block.timeEnd) \(block.timeNote)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Text(block.description).font(.subheadline.weight(.bold))
                                HStack(spacing: 4) {
                                    Text("Запланировано номеров: \(block.tasks.count)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    if carriedCount > 0 {
                                        Text("(перенесено: \(carriedCount) 🔒)")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(.orange)
                                    }
                                }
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
        .sheet(item: $reschedulingTutor) { item in
            RescheduleTutorSheet(item: item) { newTime, permanent in
                store.rescheduleTutor(itemId: item.id, newTime: newTime, permanent: permanent)
                reschedulingTutor = nil
            }
            .presentationDetents([.height(320)])
        }
        .sheet(isPresented: $showingAddBlock) {
            AddBlockSheet(dayIdx: selectedDay)
        }
        .sheet(item: $editingBlock) { block in
            EditBlockSheet(dayIdx: selectedDay, block: block)
        }
    }
}

struct RescheduleTutorSheet: View {
    let item: ScheduleItem
    let onSave: (String, Bool) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var timeText: String

    init(item: ScheduleItem, onSave: @escaping (String, Bool) -> Void) {
        self.item = item
        self.onSave = onSave
        _timeText = State(initialValue: item.tempTime ?? item.time)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Перенести занятие").font(.title3.weight(.bold))
            Text("\(item.title) (\(DateHelper.dayFull[item.day]))")
                .font(.caption).foregroundColor(.secondary)

            TextField("Например: 18:00–19:00", text: $timeText)
                .padding(12)
                .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))

            Button("Только на этой неделе") {
                if !timeText.isEmpty { onSave(timeText, false) }
            }
            .font(.subheadline.weight(.bold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Color(hex: "0A84FF"), in: RoundedRectangle(cornerRadius: 14))
            .foregroundColor(.white)

            Button("Изменить постоянное время") {
                if !timeText.isEmpty { onSave(timeText, true) }
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
            .foregroundColor(.primary)

            Button("Отмена") { dismiss() }
                .frame(maxWidth: .infinity)
                .font(.subheadline)
                .foregroundColor(.secondary)

            Spacer()
        }
        .padding(20)
    }
}

struct AddBlockSheet: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.dismiss) var dismiss

    let dayIdx: Int
    @State private var selectedSubject = "russian"
    @State private var customSubjectName = ""
    @State private var startDate = DateHelper.timeToDate("16:00")
    @State private var endDate = DateHelper.timeToDate("17:00")
    @State private var count = 6
    @State private var description = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Предмет") {
                    Picker("Предмет", selection: $selectedSubject) {
                        Text("Русский язык").tag("russian")
                        Text("Информатика").tag("info")
                        ForEach(Array(store.data.customSubjects.keys.sorted()), id: \.self) { key in
                            Text(store.data.customSubjects[key]?.name ?? key).tag(key)
                        }
                        Text("+ Добавить свой предмет...").tag("__custom__")
                    }

                    if selectedSubject == "__custom__" {
                        TextField("Название предмета (напр. Физика)", text: $customSubjectName)
                    }
                }

                Section("Время") {
                    DatePicker("Начало", selection: $startDate, displayedComponents: .hourAndMinute)
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                    DatePicker("Конец", selection: $endDate, displayedComponents: .hourAndMinute)
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                }

                Section("Задания") {
                    Stepper("Номеров: \(count)", value: $count, in: 1...30)
                    TextField("Описание (напр. повторение прошлых тем)", text: $description)
                }
            }
            .navigationTitle("Новый блок • \(DateHelper.dayShort[dayIdx])")
            .navigationBarTitleDisplayMode(.inline)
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

    @State private var startDate: Date
    @State private var endDate: Date
    @State private var count: Int
    @State private var description: String

    private var mandatoryCount: Int {
        block.tasks.filter { $0.carriedOver }.count
    }

    init(dayIdx: Int, block: StudyBlock) {
        self.dayIdx = dayIdx
        self.block = block
        _startDate = State(initialValue: DateHelper.timeToDate(block.timeStart))
        _endDate = State(initialValue: DateHelper.timeToDate(block.timeEnd))
        _count = State(initialValue: block.tasks.count)
        _description = State(initialValue: block.description)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Время") {
                    DatePicker("Начало", selection: $startDate, displayedComponents: .hourAndMinute)
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                    DatePicker("Конец", selection: $endDate, displayedComponents: .hourAndMinute)
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                }

                Section("Задания") {
                    Stepper("Номеров: \(count)", value: $count, in: max(1, mandatoryCount)...30)
                    if mandatoryCount > 0 {
                        Text("🔒 Обязательных перенесённых заданий: \(mandatoryCount) (их нельзя убрать)")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                    TextField("Описание", text: $description)
                }

                if mandatoryCount == 0 {
                    Section {
                        Button("Удалить блок", role: .destructive) {
                            store.deleteBlock(dayIdx: dayIdx, blockId: block.id)
                            dismiss()
                        }
                    }
                } else {
                    Section {
                        Text("Блок с перенесёнными заданиями нельзя удалить")
                            .font(.caption)
                            .foregroundColor(.secondary)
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

// ============================================================================
// MARK: - Tab 3: ProgressTabView
// ============================================================================

struct ProgressTabView: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.colorScheme) var scheme

    private let calColumns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        let stats = store.todayStats()
        let streak = store.currentStreak()
        let todayISO = DateHelper.todayISO()
        let todayStatus = store.dayStatus(for: DateHelper.todayDayIndex())
        let rusRem = DateHelper.calcLessonsRemaining(examDateISO: store.data.exams.russian, lessonsPerWeek: 2)
        let mathRem = DateHelper.calcLessonsRemaining(examDateISO: store.data.exams.math, lessonsPerWeek: 1)
        let infRem = DateHelper.calcLessonsRemaining(examDateISO: store.data.exams.info, lessonsPerWeek: 1)

        // Combine historical + today solved counts
        let allSubjectKeys = Array(Set(["russian", "info"] + Array(store.data.customSubjects.keys) + Array(stats.doneBySubject.keys)))
            .sorted { a, b in
                if a == "russian" { return true }
                if b == "russian" { return false }
                if a == "info" { return true }
                if b == "info" { return false }
                return a < b
            }

        let totalsBySubject: [(key: String, count: Int)] = allSubjectKeys.map { key in
            let count = (store.data.historicalSolved[key] ?? 0) + (stats.doneBySubject[key] ?? 0)
            return (key, count)
        }
        let totalSolved = totalsBySubject.reduce(0) { $0 + $1.count }
        let maxBar = max(10, totalsBySubject.map { $0.count }.max() ?? 10)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Прогресс").font(.largeTitle.weight(.heavy))
                    Text("Трекер привычек и решённых номеров").font(.caption).foregroundColor(.secondary)
                }

                // Top Metrics
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Серия дней").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("\(streak)").font(.largeTitle.weight(.heavy))
                            Text("🔥").font(.title3)
                        }
                        Text("Без пропусков").font(.caption2).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .iosCard()

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Всего решено").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                        Text("\(totalSolved)")
                            .font(.largeTitle.weight(.heavy))
                            .foregroundColor(Color(hex: "34C759"))
                        Text("Номеров ЕГЭ").font(.caption2).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .iosCard()
                }

                // Exam Countdown Card
                VStack(alignment: .leading, spacing: 10) {
                    Text("ДО ЕГЭ ОСТАЛОСЬ")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)

                    HStack {
                        Circle().fill(Color(hex: "0A84FF")).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Русский язык").font(.subheadline.weight(.semibold))
                            Text(DateHelper.dayMonthLabel(fromISO: store.data.exams.russian))
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text("\(rusRem.days) дн.").font(.subheadline.weight(.bold)).foregroundColor(Color(hex: "0A84FF"))
                            Text("\(rusRem.lessons) зан.").font(.caption2).foregroundColor(.secondary)
                        }
                    }

                    Divider().opacity(0.4)

                    HStack {
                        Circle().fill(Color(hex: "FF9F0A")).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Математика (профиль)").font(.subheadline.weight(.semibold))
                            Text(DateHelper.dayMonthLabel(fromISO: store.data.exams.math))
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        Text("\(mathRem.days) дн.")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(Color(hex: "FF9F0A"))
                    }

                    Divider().opacity(0.4)

                    HStack {
                        Circle().fill(Color(hex: "BF5AF2")).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Информатика").font(.subheadline.weight(.semibold))
                            Text(DateHelper.dayMonthLabel(fromISO: store.data.exams.info))
                                .font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text("\(infRem.days) дн.").font(.subheadline.weight(.bold)).foregroundColor(Color(hex: "BF5AF2"))
                            Text("\(infRem.lessons) зан.").font(.caption2).foregroundColor(.secondary)
                        }
                    }
                }
                .padding(16)
                .iosCard()

                // Current Month Calendar
                MonthCalendarCard(
                    history: store.data.calendarHistory,
                    todayISO: todayISO,
                    todayStatus: todayStatus,
                    columns: calColumns
                )

                // Subject Bars
                VStack(alignment: .leading, spacing: 12) {
                    Text("РЕШЕНО ПО ПРЕДМЕТАМ")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)

                    ForEach(totalsBySubject, id: \.key) { item in
                        let meta = store.subjectInfo(for: item.key)
                        let pct = Double(item.count) / Double(maxBar)
                        VStack(spacing: 5) {
                            HStack {
                                Text(meta.name).font(.caption.weight(.semibold))
                                Spacer()
                                Text("\(item.count)").font(.caption.weight(.bold)).foregroundColor(meta.color)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.secondary.opacity(0.2))
                                    Capsule()
                                        .fill(meta.color)
                                        .frame(width: geo.size.width * pct)
                                }
                            }
                            .frame(height: 8)
                        }
                    }
                }
                .padding(16)
                .iosCard()
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(scheme == .dark ? Color.black : Color(hex: "F2F2F7"))
    }
}

struct MonthCalendarCard: View {
    let history: [String: String]
    let todayISO: String
    let todayStatus: String
    let columns: [GridItem]

    private var monthCells: [(id: String, day: Int?, iso: String?)] {
        let cal = Calendar.current
        let now = Date()
        guard let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: now)),
              let range = cal.range(of: .day, in: .month, for: monthStart) else { return [] }

        let firstWeekday = (cal.component(.weekday, from: monthStart) + 5) % 7
        var result: [(String, Int?, String?)] = (0..<firstWeekday).map { ("empty_\($0)", nil, nil) }

        let year = cal.component(.year, from: monthStart)
        let month = cal.component(.month, from: monthStart)
        for d in range {
            let iso = String(format: "%04d-%02d-%02d", year, month, d)
            result.append((iso, d, iso))
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(DateHelper.currentMonthTitle())
                    .font(.subheadline.weight(.bold))
                Spacer()
                HStack(spacing: 8) {
                    Label("Ок", systemImage: "circle.fill").foregroundColor(Color(hex: "34C759"))
                    Label("Уваж.", systemImage: "circle.fill").foregroundColor(.orange)
                    Label("Пропуск", systemImage: "circle.fill").foregroundColor(Color(hex: "FF453A"))
                }
                .font(.system(size: 9))
                .labelStyle(.titleAndIcon)
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(DateHelper.dayShort, id: \.self) { label in
                    Text(label)
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)
                }

                ForEach(monthCells, id: \.id) { cell in
                    if let day = cell.day, let iso = cell.iso {
                        let isToday = iso == todayISO
                        let status = isToday ? todayStatus : (history[iso] ?? "none")
                        Text("\(day)")
                            .font(.caption.weight(isToday || status != "none" ? .bold : .regular))
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(cellColor(for: status), in: RoundedRectangle(cornerRadius: 10))
                            .foregroundColor(cellTextColor(for: status))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(isToday ? Color(hex: "0A84FF") : Color.clear, lineWidth: 2)
                            )
                    } else {
                        Color.clear.frame(height: 32)
                    }
                }
            }
        }
        .padding(16)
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
}

// ============================================================================
// MARK: - Tab 4: SettingsView
// ============================================================================

struct SettingsView: View {
    @EnvironmentObject var store: EGEStore
    @Environment(\.colorScheme) var scheme

    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var exportDoc = JSONBackupDocument(text: "{}")
    @State private var showingResetAlert = false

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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Настройки").font(.largeTitle.weight(.heavy))
                    Text("Тема, экзамены, уведомления и бэкап").font(.caption).foregroundColor(.secondary)
                }

                // Theme
                Toggle(isOn: darkModeBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Тёмная тема").font(.subheadline.weight(.bold))
                        Text("В стиле минималистичного iOS").font(.caption).foregroundColor(.secondary)
                    }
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
                            Text("Перед русским, информатикой и своими предметами")
                                .font(.caption2).foregroundColor(.secondary)
                        }
                    }
                    .onChange(of: store.data.notifications.prep10) { _ in store.save(rescheduleNotifications: true) }

                    Button("🔔 Тест: репетитор (за 15 мин)") {
                        NotificationManager.shared.sendTestTutorNotification()
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color(hex: "0A84FF").opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
                    .foregroundColor(Color(hex: "0A84FF"))

                    Button("📚 Тест: подготовка (за 10 мин)") {
                        let firstBlock = (store.data.studyBlocks[DateHelper.todayDayIndex()] ?? []).first
                        let subj = firstBlock.map { store.subjectInfo(for: $0.subject).name } ?? "Русский язык"
                        let range = firstBlock.map { "\($0.timeStart)–\($0.timeEnd)" } ?? "15:30–16:30"
                        NotificationManager.shared.sendTestPrepNotification(subjectName: subj, timeRange: range)
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color(hex: "34C759").opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
                    .foregroundColor(Color(hex: "34C759"))
                }
                .padding(16)
                .iosCard()

                // Backup
                VStack(alignment: .leading, spacing: 10) {
                    Text("СОХРАННОСТЬ ДАННЫХ (БЭКАП)")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.secondary)

                    Text("Сохрани файл в iCloud Drive / «Файлы», чтобы восстановить всё после переустановки приложения.")
                        .font(.caption)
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

                    Button("Сбросить все данные") {
                        showingResetAlert = true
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
        .alert("Сбросить всё к стандарту?", isPresented: $showingResetAlert) {
            Button("Отмена", role: .cancel) {}
            Button("Да, сбросить", role: .destructive) { store.resetAll() }
        } message: {
            Text("Прогресс обнулится, а расписание вернётся к начальному шаблону.")
        }
    }
}
