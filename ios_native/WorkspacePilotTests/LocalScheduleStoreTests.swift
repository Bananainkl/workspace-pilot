import Foundation
import Testing
@testable import WorkspacePilot

@MainActor
struct LocalScheduleStoreTests {
    @Test func createTogglePersistAndDeleteTask() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-pilot-sched-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("schedules.json")

        let store = LocalScheduleStore(fileURL: file, syncSystemNotifications: false)
        let created = store.createTask(
            title: "晨間新聞摘要",
            prompt: "總結今日香港重點財經新聞",
            repeatRule: .daily,
            hour: 9,
            minute: 30
        )
        #expect(store.tasks.count == 1)
        #expect(created.enabled == true)
        #expect(created.formattedTime == "09:30")

        // Reload from disk verifies persistence round-trip
        let reloaded = LocalScheduleStore(fileURL: file, syncSystemNotifications: false)
        #expect(reloaded.tasks.count == 1)
        #expect(reloaded.tasks.first?.title == "晨間新聞摘要")

        let toggled = reloaded.toggleTask(id: created.id)
        #expect(toggled?.enabled == false)
        #expect(toggled?.nextFireDate == nil)

        #expect(reloaded.deleteTask(id: created.id) == true)
        #expect(reloaded.tasks.isEmpty)
    }

    @Test func nextFireDateAndDueDetection() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        // Saturday 2026-12-26 10:00 HK time
        let saturday = cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 10, minute: 0))!
        let nextWeekday = WorkspacePilotScheduledTask.computeNextFireDate(
            repeatRule: .weekdays, hour: 9, minute: 0, weekday: 2, from: saturday, calendar: cal
        )
        #expect(nextWeekday != nil)
        #expect(cal.component(.weekday, from: nextWeekday!) == 2) // Monday

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-pilot-sched-due-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalScheduleStore(fileURL: dir.appendingPathComponent("schedules.json"), syncSystemNotifications: false)
        let task = store.createTask(
            title: "一次性提醒",
            prompt: "檢查續保名單",
            repeatRule: .once,
            hour: 10,
            minute: 15,
            now: saturday
        )
        let after = saturday.addingTimeInterval(3600)
        #expect(store.dueTasks(now: after).map(\.id) == [task.id])
        store.markExecuted(id: task.id, summary: "已完成", now: after)
        #expect(store.tasks.first?.enabled == false)
        #expect(store.tasks.first?.lastSummary == "已完成")
    }

    @Test func nativeToolsSchemaIncludesScheduleTools() {
        let names = OpenAIRelayClient.nativeToolsSchema.compactMap {
            ($0["function"] as? [String: Any])?["name"] as? String
        }
        #expect(names.contains("schedule_list"))
        #expect(names.contains("schedule_create"))
        #expect(names.contains("schedule_toggle"))
        #expect(names.contains("schedule_delete"))
    }
}
