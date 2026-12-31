import BackgroundTasks
import Foundation
import Observation
import UserNotifications

enum WorkspacePilotRepeatSchedule: String, Codable, CaseIterable, Identifiable, Sendable {
    case once
    case daily
    case weekdays
    case weekly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .once: return "只執行一次"
        case .daily: return "每日"
        case .weekdays: return "工作日（一至五）"
        case .weekly: return "每週"
        }
    }
}

struct WorkspacePilotScheduledTask: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var title: String
    var prompt: String
    var repeatRule: WorkspacePilotRepeatSchedule
    var hour: Int
    var minute: Int
    /// Calendar weekday (1 = Sunday ... 7 = Saturday), used when `repeatRule == .weekly`.
    var weekday: Int
    var enabled: Bool
    var createdAt: Date
    var nextFireDate: Date?
    var lastRunAt: Date?
    var lastSummary: String?

    init(
        id: UUID = UUID(),
        title: String,
        prompt: String,
        repeatRule: WorkspacePilotRepeatSchedule = .daily,
        hour: Int = 9,
        minute: Int = 0,
        weekday: Int = 2,
        enabled: Bool = true,
        createdAt: Date = Date(),
        nextFireDate: Date? = nil,
        lastRunAt: Date? = nil,
        lastSummary: String? = nil
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.repeatRule = repeatRule
        self.hour = max(0, min(23, hour))
        self.minute = max(0, min(59, minute))
        self.weekday = max(1, min(7, weekday))
        self.enabled = enabled
        self.createdAt = createdAt
        self.nextFireDate = nextFireDate ?? Self.computeNextFireDate(
            repeatRule: repeatRule,
            hour: max(0, min(23, hour)),
            minute: max(0, min(59, minute)),
            weekday: max(1, min(7, weekday)),
            from: createdAt
        )
        self.lastRunAt = lastRunAt
        self.lastSummary = lastSummary
    }

    var formattedTime: String {
        String(format: "%02d:%02d", hour, minute)
    }

    var ruleDescription: String {
        switch repeatRule {
        case .once:
            return "一次 · \(formattedTime)"
        case .daily:
            return "每日 \(formattedTime)"
        case .weekdays:
            return "工作日 \(formattedTime)"
        case .weekly:
            let names = ["", "週日", "週一", "週二", "週三", "週四", "週五", "週六"]
            let day = names.indices.contains(weekday) ? names[weekday] : "週一"
            return "每\(day) \(formattedTime)"
        }
    }

    static func computeNextFireDate(
        repeatRule: WorkspacePilotRepeatSchedule,
        hour: Int,
        minute: Int,
        weekday: Int,
        from reference: Date,
        calendar: Calendar = .current
    ) -> Date? {
        var components = DateComponents()
        components.hour = max(0, min(23, hour))
        components.minute = max(0, min(59, minute))
        components.second = 0

        switch repeatRule {
        case .once, .daily:
            return calendar.nextDate(after: reference, matching: components, matchingPolicy: .nextTime)
        case .weekly:
            components.weekday = max(1, min(7, weekday))
            return calendar.nextDate(after: reference, matching: components, matchingPolicy: .nextTime)
        case .weekdays:
            var cursor = reference
            for _ in 0..<10 {
                guard let candidate = calendar.nextDate(after: cursor, matching: components, matchingPolicy: .nextTime) else {
                    return nil
                }
                let wd = calendar.component(.weekday, from: candidate)
                if (2...6).contains(wd) {
                    return candidate
                }
                cursor = candidate
            }
            return nil
        }
    }
}

/// Pure on-device scheduled tasks store (zero server dependency).
/// Persists tasks locally, registers exact UNUserNotificationCenter reminders,
/// schedules BGAppRefreshTask checks, and reports due tasks when returning to foreground.
@MainActor
@Observable
final class LocalScheduleStore {
    static let bgTaskIdentifier = "com.workspacepilot.app.scheduleRefresh"
    static let notificationPrefix = "workspace_pilot.schedule."
    nonisolated static let userInfoTaskIDKey = "schedule_task_id"

    private(set) var tasks: [WorkspacePilotScheduledTask] = []
    private let fileURL: URL
    private let syncSystemNotifications: Bool
    private var bgRegistered = false

    init(fileURL: URL? = nil, syncSystemNotifications: Bool = true) {
        self.syncSystemNotifications = syncSystemNotifications
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            let dir = base.appendingPathComponent("WorkspacePilot", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.fileURL = dir.appendingPathComponent("schedules.json")
        }
        load()
        seedDefaultWeeklyRetrospectionIfNeeded()
    }

    private func seedDefaultWeeklyRetrospectionIfNeeded() {
        guard syncSystemNotifications else { return }
        let seededKey = "workspace_pilot.schedule.weeklyRetroSeeded"
        guard !UserDefaults.standard.bool(forKey: seededKey) else { return }
        UserDefaults.standard.set(true, forKey: seededKey)
        guard !tasks.contains(where: { $0.title.contains("長期記憶復盤") }) else { return }
        createTask(
            title: "每週長期記憶復盤",
            prompt: "請檢視本機項目交接摘要與最近重要偏好，將值得長期保留的規則整理並調用 `long_term_memory_update` 寫入長期記憶（嚴禁寫入任何金鑰或私隱憑據）。",
            repeatRule: .weekly,
            hour: 20,
            minute: 0,
            weekday: 1
        )
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            tasks = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([WorkspacePilotScheduledTask].self, from: data) {
            tasks = decoded.sorted { ($0.nextFireDate ?? .distantFuture) < ($1.nextFireDate ?? .distantFuture) }
        }
    }

    private func persist() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(tasks) {
            try? data.write(to: fileURL, options: [.atomic])
        }
    }

    @discardableResult
    func createTask(
        title: String,
        prompt: String,
        repeatRule: WorkspacePilotRepeatSchedule,
        hour: Int,
        minute: Int,
        weekday: Int = 2,
        now: Date = Date()
    ) -> WorkspacePilotScheduledTask {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = WorkspacePilotScheduledTask(
            title: cleanTitle.isEmpty ? "定時任務" : cleanTitle,
            prompt: cleanPrompt,
            repeatRule: repeatRule,
            hour: hour,
            minute: minute,
            weekday: weekday,
            enabled: true,
            createdAt: now,
            nextFireDate: WorkspacePilotScheduledTask.computeNextFireDate(
                repeatRule: repeatRule, hour: hour, minute: minute, weekday: weekday, from: now
            )
        )
        tasks.append(task)
        sortTasks()
        persist()
        syncNotification(for: task)
        scheduleBackgroundRefreshIfNeeded()
        return task
    }

    func updateTask(_ updated: WorkspacePilotScheduledTask, now: Date = Date()) {
        guard let idx = tasks.firstIndex(where: { $0.id == updated.id }) else { return }
        var item = updated
        if item.enabled {
            item.nextFireDate = WorkspacePilotScheduledTask.computeNextFireDate(
                repeatRule: item.repeatRule, hour: item.hour, minute: item.minute, weekday: item.weekday, from: now
            )
        } else {
            item.nextFireDate = nil
        }
        tasks[idx] = item
        sortTasks()
        persist()
        syncNotification(for: item)
        scheduleBackgroundRefreshIfNeeded()
    }

    @discardableResult
    func toggleTask(id: UUID, enabled: Bool? = nil, now: Date = Date()) -> WorkspacePilotScheduledTask? {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        let next = enabled ?? !tasks[idx].enabled
        tasks[idx].enabled = next
        tasks[idx].nextFireDate = next
            ? WorkspacePilotScheduledTask.computeNextFireDate(
                repeatRule: tasks[idx].repeatRule,
                hour: tasks[idx].hour,
                minute: tasks[idx].minute,
                weekday: tasks[idx].weekday,
                from: now
            )
            : nil
        let result = tasks[idx]
        sortTasks()
        persist()
        syncNotification(for: result)
        scheduleBackgroundRefreshIfNeeded()
        return result
    }

    @discardableResult
    func deleteTask(id: UUID) -> Bool {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return false }
        tasks.remove(at: idx)
        persist()
        removeNotification(for: id)
        scheduleBackgroundRefreshIfNeeded()
        return true
    }

    func dueTasks(now: Date = Date()) -> [WorkspacePilotScheduledTask] {
        tasks.filter { task in
            guard task.enabled, let next = task.nextFireDate else { return false }
            return next <= now
        }
    }

    func markExecuted(id: UUID, summary: String, now: Date = Date()) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].lastRunAt = now
        let trimmed = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        tasks[idx].lastSummary = trimmed.isEmpty ? nil : String(trimmed.prefix(160))
        if tasks[idx].repeatRule == .once {
            tasks[idx].enabled = false
            tasks[idx].nextFireDate = nil
            removeNotification(for: id)
        } else {
            tasks[idx].nextFireDate = WorkspacePilotScheduledTask.computeNextFireDate(
                repeatRule: tasks[idx].repeatRule,
                hour: tasks[idx].hour,
                minute: tasks[idx].minute,
                weekday: tasks[idx].weekday,
                from: now
            )
            syncNotification(for: tasks[idx])
        }
        sortTasks()
        persist()
        scheduleBackgroundRefreshIfNeeded()
    }

    func registerBackgroundTaskIfNeeded(onRefresh: @escaping @MainActor () async -> Bool) {
        guard syncSystemNotifications, !bgRegistered else { return }
        bgRegistered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.bgTaskIdentifier, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let completionState = BGCompletionLatch(task: refresh)
            let work = Task { @MainActor in
                let ok = await onRefresh()
                self.scheduleBackgroundRefreshIfNeeded()
                completionState.complete(success: ok && !Task.isCancelled)
            }
            refresh.expirationHandler = {
                work.cancel()
                completionState.complete(success: false)
            }
        }
        scheduleBackgroundRefreshIfNeeded()
    }

    private final class BGCompletionLatch: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private let task: BGAppRefreshTask
        init(task: BGAppRefreshTask) { self.task = task }
        func complete(success: Bool) {
            lock.lock()
            let shouldComplete = !finished
            finished = true
            lock.unlock()
            if shouldComplete {
                task.setTaskCompleted(success: success)
            }
        }
    }

    func scheduleBackgroundRefreshIfNeeded() {
        guard syncSystemNotifications, bgRegistered else { return }
        guard let earliest = tasks.filter(\.enabled).compactMap(\.nextFireDate).min() else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.bgTaskIdentifier)
            return
        }
        let req = BGAppRefreshTaskRequest(identifier: Self.bgTaskIdentifier)
        req.earliestBeginDate = max(earliest, Date().addingTimeInterval(60))
        try? BGTaskScheduler.shared.submit(req)
    }

    func resyncAllNotifications(enabled: Bool = true) {
        guard syncSystemNotifications else { return }
        let center = UNUserNotificationCenter.current()
        for task in tasks {
            if enabled && task.enabled {
                syncNotification(for: task)
            } else {
                center.removePendingNotificationRequests(withIdentifiers: notificationIDs(for: task.id))
            }
        }
        if enabled {
            scheduleBackgroundRefreshIfNeeded()
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.bgTaskIdentifier)
        }
    }

    private func sortTasks() {
        tasks.sort { lhs, rhs in
            if lhs.enabled != rhs.enabled { return lhs.enabled && !rhs.enabled }
            return (lhs.nextFireDate ?? .distantFuture) < (rhs.nextFireDate ?? .distantFuture)
        }
    }

    private func notificationIDs(for id: UUID) -> [String] {
        var ids = ["\(Self.notificationPrefix)\(id.uuidString)"]
        for wd in 2...6 {
            ids.append("\(Self.notificationPrefix)\(id.uuidString).w\(wd)")
        }
        return ids
    }

    private func removeNotification(for id: UUID) {
        guard syncSystemNotifications else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: notificationIDs(for: id))
    }

    private func syncNotification(for task: WorkspacePilotScheduledTask) {
        guard syncSystemNotifications else { return }
        let center = UNUserNotificationCenter.current()
        removeNotification(for: task.id)
        guard task.enabled else { return }

        let content = UNMutableNotificationContent()
        content.title = "定時任務：\(task.title)"
        content.body = task.prompt.isEmpty ? "點擊開啟 Workspace Pilot 立即執行此任務。" : String(task.prompt.prefix(100))
        content.sound = .default
        content.userInfo = [Self.userInfoTaskIDKey: task.id.uuidString]

        switch task.repeatRule {
        case .once:
            guard let fire = task.nextFireDate else { return }
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            center.add(UNNotificationRequest(identifier: "\(Self.notificationPrefix)\(task.id.uuidString)", content: content, trigger: trigger))
        case .daily:
            var comps = DateComponents()
            comps.hour = task.hour
            comps.minute = task.minute
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            center.add(UNNotificationRequest(identifier: "\(Self.notificationPrefix)\(task.id.uuidString)", content: content, trigger: trigger))
        case .weekly:
            var comps = DateComponents()
            comps.weekday = task.weekday
            comps.hour = task.hour
            comps.minute = task.minute
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            center.add(UNNotificationRequest(identifier: "\(Self.notificationPrefix)\(task.id.uuidString)", content: content, trigger: trigger))
        case .weekdays:
            for wd in 2...6 {
                var comps = DateComponents()
                comps.weekday = wd
                comps.hour = task.hour
                comps.minute = task.minute
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
                center.add(UNNotificationRequest(identifier: "\(Self.notificationPrefix)\(task.id.uuidString).w\(wd)", content: content, trigger: trigger))
            }
        }
    }
}
