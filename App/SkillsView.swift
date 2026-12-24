import AgentLoop
import SwiftUI

/// Saved skills management view.
///
/// Intentionally supports ONLY viewing (read-only details, trigger phrases, human-readable
/// step preview, and read-only Mini-DSL preview), enabling/disabling, and deleting.
/// Manual script/code editing UI is deliberately omitted by design.
struct SkillsView: View {
    @ObservedObject var store: SkillStore
    var showsDismissButton = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if showsDismissButton {
                NavigationStack {
                    content
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成", systemImage: "checkmark") { dismiss() }
                                    .accessibilityIdentifier("skills-done")
                            }
                        }
                }
            } else {
                content
            }
        }
    }

    private var content: some View {
        Group {
            if store.skills.isEmpty {
                ContentUnavailableView(
                    "暂无已保存技能",
                    systemImage: "wand.and.stars",
                    description: Text("完成一次多步任务或脚本流程后，可在主界面记录卡片一键点「存为技能」，或让 AI 自动沉淀为本地快捷技能。下次说出触发词即可零延迟本地运行。")
                )
            } else {
                List {
                    Section {
                        ForEach(store.skills) { skill in
                            NavigationLink {
                                SkillDetailView(skillID: skill.id, store: store)
                            } label: {
                                SkillRow(skill: skill) { enabled in
                                    store.setEnabled(skill.id, isEnabled: enabled)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    store.delete(skill.id)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    } footer: {
                        Text("开启技能后，说出或输入对应触发词会优先通过本地脚本引擎零延迟执行；如界面变动导致执行中断，会自动平滑切换回 AI 接管。点击条目可查看只读步骤详情，左滑可删除。")
                    }
                }
            }
        }
        .navigationTitle("技能库")
    }
}

private struct SkillRow: View {
    let skill: SavedSkill
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(skill.name)
                    .font(.headline)
                    .foregroundStyle(skill.isEnabled ? .primary : .secondary)
                Text("触发词：\(skill.triggerPhrases.joined(separator: " / "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text("已运行 \(skill.runCount) 次")
                    if let lastRun = skill.lastRunAt {
                        Text("·")
                        Text(lastRun, style: .relative)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            Toggle(
                "启用\(skill.name)",
                isOn: Binding(
                    get: { skill.isEnabled },
                    set: { onToggle($0) }
                )
            )
            .labelsHidden()
        }
        .padding(.vertical, 2)
    }
}

/// Strictly read-only skill detail view: displays trigger phrases, human-readable step preview,
/// read-only Mini-DSL preview, enable/disable toggle, and delete action.
private struct SkillDetailView: View {
    let skillID: UUID
    @ObservedObject var store: SkillStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false

    private var skill: SavedSkill? {
        store.skill(id: skillID)
    }

    var body: some View {
        Group {
            if let skill {
                let steps = ScriptEngine.describeSteps(skill.dslScript)
                Form {
                    Section("基本信息") {
                        LabeledContent("技能名称", value: skill.name)
                        Toggle(
                            "启用触发",
                            isOn: Binding(
                                get: { skill.isEnabled },
                                set: { store.setEnabled(skill.id, isEnabled: $0) }
                            )
                        )
                        LabeledContent("运行次数", value: "\(skill.runCount) 次")
                        LabeledContent("创建时间") {
                            Text(skill.createdAt, format: .dateTime.year().month().day().hour().minute())
                                .foregroundStyle(.secondary)
                        }
                        if let lastRun = skill.lastRunAt {
                            LabeledContent("最近运行") {
                                Text(lastRun, format: .dateTime.year().month().day().hour().minute())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Section {
                        ForEach(skill.triggerPhrases, id: \.self) { phrase in
                            Label(phrase, systemImage: "text.quote")
                                .foregroundStyle(.primary)
                        }
                    } header: {
                        Text("触发词")
                    } footer: {
                        Text("说出或输入以上任意触发词即可本地零延迟执行此技能。")
                    }

                    if !skill.summary.isEmpty {
                        Section("说明") {
                            Text(skill.summary)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("执行步骤预览（只读）") {
                        ForEach(Array(steps.enumerated()), id: \.offset) { index, line in
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(index + 1).")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, alignment: .trailing)
                                Text(line)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                            }
                        }
                    }

                    Section {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(skill.dslScript)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                        }
                    } header: {
                        Text("Mini-DSL 原始预览（只读）")
                    } footer: {
                        Text("技能由 AI 自动沉淀生成，仅支持查看、启用/停用或删除，不支持手工编辑脚本。")
                    }

                    Section {
                        Button("删除此技能", role: .destructive) {
                            confirmingDelete = true
                        }
                        .accessibilityIdentifier("delete-skill")
                    }
                }
                .navigationTitle(skill.name)
                .alert("删除技能「\(skill.name)」？", isPresented: $confirmingDelete) {
                    Button("删除", role: .destructive) {
                        store.delete(skill.id)
                        dismiss()
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("删除后将无法通过触发词直接执行此技能，且不可恢复。")
                }
            } else {
                ContentUnavailableView("技能已删除", systemImage: "trash")
            }
        }
    }
}
