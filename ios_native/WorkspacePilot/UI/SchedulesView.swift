import SwiftUI

struct SchedulesView: View {
    @Bindable var controller: AppController
    var isPushed: Bool = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var editingTask: WorkspacePilotScheduledTask?
    @State private var showingEditor = false
    @State private var pendingDeleteTask: WorkspacePilotScheduledTask?

    private var palette: WorkspacePilotPalette {
        WorkspacePilotPalette.resolve(colorScheme: colorScheme, contrast: contrast)
    }

    var body: some View {
        if isPushed {
            listBody
        } else {
            NavigationStack {
                listBody
            }
        }
    }

    private var listBody: some View {
        List {
                if controller.scheduleStore.tasks.isEmpty {
                    Section {
                        VStack(spacing: 12) {
                            Image(systemName: "calendar.badge.clock")
                                .font(.system(size: 36, weight: .light))
                                .foregroundStyle(palette.secondaryText)
                            Text("暫無定時任務")
                                .font(.headline)
                                .foregroundStyle(palette.primaryText)
                            Text("純端側本機排程，免伺服器依賴。到點發出系統提醒，點擊或回到前台即可自動執行。亦可直接用自然語言對 Workspace Pilot 說「每日 9 點整理市場摘要」。")
                                .font(.footnote)
                                .foregroundStyle(palette.secondaryText)
                                .multilineTextAlignment(.center)
                            Button("新增定時任務") {
                                editingTask = nil
                                showingEditor = true
                            }
                            .foregroundStyle(palette.accentForeground)
                            .workspacePilotGlassButtonStyle(prominent: true, tint: palette.accent)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }
                    .listRowBackground(palette.secondarySurface)
                } else {
                    Section {
                        ForEach(controller.scheduleStore.tasks) { task in
                            taskRow(task)
                                .listRowBackground(palette.secondarySurface)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("刪除", role: .destructive) {
                                        pendingDeleteTask = task
                                    }
                                }
                        }
                    } footer: {
                        Text("受 iOS 系統省電機制限制，背景無法長時常駐推理；本機通知會準點提醒，點擊通知或開啟 App 時會自動執行到期任務。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
            .listSectionSpacing(22)
            .scrollContentBackground(.hidden)
            .workspacePilotScrollEdgeGlass(.all)
            .contentMargins(.bottom, 36, for: .scrollContent)
            .background(palette.background)
            .navigationTitle("定時任務")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isPushed {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("完成") { dismiss() }
                            .foregroundStyle(palette.primaryText)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editingTask = nil
                        showingEditor = true
                    } label: {
                        Image(systemName: "plus")
                            .fontWeight(.semibold)
                    }
                    .foregroundStyle(palette.primaryText)
                    .accessibilityLabel("新增定時任務")
                }
            }
            .sheet(isPresented: $showingEditor) {
                ScheduleEditorSheet(
                    existing: editingTask,
                    palette: palette
                ) { title, prompt, rule, hour, minute, weekday in
                    if var existing = editingTask {
                        existing.title = title
                        existing.prompt = prompt
                        existing.repeatRule = rule
                        existing.hour = hour
                        existing.minute = minute
                        existing.weekday = weekday
                        controller.scheduleStore.updateTask(existing)
                    } else {
                        Task { @MainActor in
                            await controller.requestNotificationPermissionIfNeeded()
                            controller.scheduleStore.createTask(
                                title: title,
                                prompt: prompt,
                                repeatRule: rule,
                                hour: hour,
                                minute: minute,
                                weekday: weekday
                            )
                        }
                    }
                }
                .preferredColorScheme(controller.appearanceMode.colorScheme)
            }
            .alert(
                "刪除定時任務？",
                isPresented: Binding(
                    get: { pendingDeleteTask != nil },
                    set: { if !$0 { pendingDeleteTask = nil } }
                ),
                presenting: pendingDeleteTask
            ) { task in
                Button("刪除任務", role: .destructive) {
                    controller.scheduleStore.deleteTask(id: task.id)
                    pendingDeleteTask = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeleteTask = nil
                }
            } message: { task in
                Text("確定要刪除「\(task.title)」嗎？已排程的本機提醒將一併移除。")
            }
    }

    private func taskRow(_ task: WorkspacePilotScheduledTask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                    Text(task.ruleDescription)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { task.enabled },
                    set: { next in
                        WorkspacePilotHaptics.shared.tap()
                        controller.scheduleStore.toggleTask(id: task.id, enabled: next)
                    }
                ))
                .labelsHidden()
                .tint(.green)
            }

            if !task.prompt.isEmpty {
                Text(task.prompt)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(2)
            }

            HStack(spacing: 12) {
                Button("立即執行") {
                    controller.schedulesPresented = false
                    controller.isSettingsPresented = false
                    if !isPushed { dismiss() }
                    controller.runScheduledTask(task)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .workspacePilotGlassButtonStyle(prominent: false)
                .controlSize(.small)

                Button("編輯") {
                    editingTask = task
                    showingEditor = true
                }
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
                .buttonStyle(.plain)

                Spacer()

                if let last = task.lastRunAt {
                    Text("上次：\(last.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct ScheduleEditorSheet: View {
    let existing: WorkspacePilotScheduledTask?
    let palette: WorkspacePilotPalette
    let onSave: (String, String, WorkspacePilotRepeatSchedule, Int, Int, Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var prompt: String
    @State private var repeatRule: WorkspacePilotRepeatSchedule
    @State private var pickedTime: Date
    @State private var weekday: Int

    init(
        existing: WorkspacePilotScheduledTask?,
        palette: WorkspacePilotPalette,
        onSave: @escaping (String, String, WorkspacePilotRepeatSchedule, Int, Int, Int) -> Void
    ) {
        self.existing = existing
        self.palette = palette
        self.onSave = onSave
        _title = State(initialValue: existing?.title ?? "")
        _prompt = State(initialValue: existing?.prompt ?? "")
        _repeatRule = State(initialValue: existing?.repeatRule ?? .daily)
        _weekday = State(initialValue: existing?.weekday ?? 2)

        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = existing?.hour ?? 9
        comps.minute = existing?.minute ?? 0
        _pickedTime = State(initialValue: Calendar.current.date(from: comps) ?? Date())
    }

    private let weekdayOptions: [(Int, String)] = [
        (2, "週一"), (3, "週二"), (4, "週三"), (5, "週四"), (6, "週五"), (7, "週六"), (1, "週日"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("基本資訊") {
                    TextField("任務名稱（例如：晨間市場摘要）", text: $title)
                    TextField("執行指令（到點後傳送給 Workspace Pilot）", text: $prompt, axis: .vertical)
                        .lineLimit(3...6)
                }
                .listRowBackground(palette.elevatedCard)

                Section("排程設定") {
                    Picker("重複頻率", selection: $repeatRule) {
                        ForEach(WorkspacePilotRepeatSchedule.allCases) { rule in
                            Text(rule.label).tag(rule)
                        }
                    }
                    DatePicker("提醒時間", selection: $pickedTime, displayedComponents: .hourAndMinute)
                    if repeatRule == .weekly {
                        Picker("星期", selection: $weekday) {
                            ForEach(weekdayOptions, id: \.0) { item in
                                Text(item.1).tag(item.0)
                            }
                        }
                    }
                }
                .listRowBackground(palette.elevatedCard)
            }
            .scrollContentBackground(.hidden)
            .workspacePilotScrollEdgeGlass(.all)
            .background(palette.background)
            .navigationTitle(existing == nil ? "新增定時任務" : "編輯定時任務")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(palette.secondaryText)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("儲存") {
                        let comps = Calendar.current.dateComponents([.hour, .minute], from: pickedTime)
                        onSave(
                            title.trimmingCharacters(in: .whitespacesAndNewlines),
                            prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                            repeatRule,
                            comps.hour ?? 9,
                            comps.minute ?? 0,
                            weekday
                        )
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(palette.primaryText)
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
