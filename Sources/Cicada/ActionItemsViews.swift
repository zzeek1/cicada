import AppKit
import SwiftUI

struct ActionItemsTabButton: View {
    @ObservedObject var engine: ActionListEngine
    let id: String
    let active: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        let _ = engine.revision
        let count = engine.list(id)?.items.count ?? 0
        Button(action: action) {
            HStack(spacing: 5) {
                Text("待办").font(.system(size: 13, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? Palette.ink : Palette.secondary)
                if count > 0 {
                    Text("\(count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Palette.secondary)
                }
            }
            .fixedSize()
            .padding(.bottom, 6)
            .overlay(alignment: .bottom) { Rectangle().fill(active ? Palette.ink : .clear).frame(height: 2) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

struct ActionItemsTools: View {
    @ObservedObject var engine: ActionListEngine
    let session: Session
    @State private var copied = false
    @State private var copyEpoch = 0

    var body: some View {
        let _ = engine.revision
        if let list = engine.list(session.id), engine.states[session.id] != .working {
            HStack(spacing: 16) {
                if !list.items.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ActionList.wecomText(list, session), forType: .string)
                        copyEpoch += 1
                        let epoch = copyEpoch
                        copied = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.8))
                            if copyEpoch == epoch { copied = false }
                        }
                    } label: {
                        Text(copied ? L("已复制") : L("复制发群"))
                            .font(.system(size: 13, weight: copied ? .medium : .regular))
                            .foregroundStyle(copied ? Palette.ok : Palette.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L("复制为适合发到企微群的纯文本"))
                }
                Button { engine.generate(session.id) } label: {
                    Text("重新生成").font(.system(size: 13)).foregroundStyle(Palette.secondary)
                }
                .buttonStyle(.plain)
                .help(L("用现在的文字记录重新整理待办"))
            }
        }
    }
}

struct ActionItemsView: View {
    @ObservedObject var engine: ActionListEngine
    let session: Session
    let header: AnyView
    let onJump: (Double) -> Void

    @State private var editingID: String?
    @State private var adding = false
    @State private var hovered: String?
    @State private var draftTask = ""
    @State private var draftOwner = ""
    @State private var shownOwner = ""
    @State private var draftDue = ""
    @State private var draftDetail = ""
    @FocusState private var focused: Bool

    var body: some View {
        let _ = engine.revision
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header.padding(.bottom, 16)
                content
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 40).padding(.vertical, 36)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: session.id) { _, _ in cancelEdit() }
    }

    @ViewBuilder
    private var content: some View {
        let state = engine.states[session.id]
        if state == .working {
            HStack(spacing: 10) {
                Spinner()
                HStack(spacing: 0) { Text("正在整理待办"); AnimatedDots() }
                    .font(.system(size: 15, weight: .bold))
            }
            .padding(.top, 8)
        } else if let rawList = engine.list(session.id) {
            let resolved = rawList.resolved(with: SpeakerLabels.names(session))
            if rawList.covered != session.lines.count && !session.lines.isEmpty {
                notice(L("文字记录有变化，待办可能不全"))
            }
            if state == .failed {
                notice(L("重新生成没有成功，下面是上一版"))
            }
            if resolved.items.isEmpty && !adding {
                VStack(alignment: .leading, spacing: 12) {
                    Text("这场会议没有整理出待办").font(.system(size: 13)).foregroundStyle(Palette.secondary)
                    Button(L("添加待办")) { startAdding() }
                        .disabled(session.endedAt == nil)
                }
                .padding(.top, 8)
            } else {
                if !resolved.items.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(resolved.items.enumerated()), id: \.element.id) { i, item in
                            let raw = rawList.items.first { $0.id == item.id } ?? item
                            if i > 0 {
                                Rectangle().fill(MainWindowView.hairline).frame(height: 1)
                            }
                            if editingID == item.id {
                                editor(existing: raw, shown: item)
                                    .padding(.horizontal, 18).padding(.vertical, 14)
                            } else {
                                itemRow(index: i + 1, item: item, raw: raw)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Palette.raised))
                }
                if adding {
                    editor(existing: nil, shown: nil)
                        .padding(.horizontal, 18).padding(.vertical, 14)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Palette.raised))
                        .padding(.top, resolved.items.isEmpty ? 0 : 12)
                } else {
                    Button { startAdding() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                            Text("添加待办").font(.system(size: 13))
                        }
                        .foregroundStyle(Palette.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 14)
                    .disabled(session.endedAt == nil)
                }
            }
        } else if adding {
            editor(existing: nil, shown: nil)
                .padding(.horizontal, 18).padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 14).fill(Palette.raised))
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(state == .noKey ? L("待办需要 AI 服务，先在设置里填好 key")
                     : state == .failed ? L("待办没有整理成功")
                     : L("从文字记录里整理出后续要做的事、负责人和时间节点，方便直接复制到企微群"))
                    .font(.system(size: 13)).foregroundStyle(Palette.secondary)
                HStack(spacing: 12) {
                    Button(state == .failed ? L("重试") : L("整理待办")) { engine.generate(session.id) }
                        .disabled(session.endedAt == nil)
                    Button(L("手动添加")) { startAdding() }
                        .buttonStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondary)
                        .disabled(session.endedAt == nil)
                }
            }
            .padding(.top, 8)
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Palette.secondary).padding(.bottom, 12)
    }

    private func itemRow(index: Int, item: ActionItem, raw: ActionItem) -> some View {
        let ownerText = ActionList.displayOwner(item.owner)
        let assigned = ownerText != nil
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(index)")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Palette.link)
                .frame(width: 20, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(Highlight.facts(item.task))
                    .font(.system(size: 15, weight: .medium))
                    .lineSpacing(4)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: "person").font(.system(size: 10))
                        Text(ownerText ?? L("待定")).font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(assigned ? Palette.ink : Palette.tertiary)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(assigned ? Color.white : Palette.fill))
                    .overlay(Capsule().stroke(assigned ? Palette.line : .clear, lineWidth: 1))
                    if let due = item.due, !due.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "clock").font(.system(size: 10))
                            Text(due).font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(Palette.accentInk)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Palette.accentPale))
                    }
                }
                if let detail = item.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 13))
                        .lineSpacing(3)
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { startEditing(raw: raw, shown: item) }
            HStack(spacing: 6) {
                if let t = item.t {
                    TimeLink(text: NotesEngine.clock(t), t: t, onJump: onJump)
                }
                Image(systemName: "pencil")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.tertiary)
                    .opacity(hovered == item.id ? 1 : 0)
                    .onTapGesture { startEditing(raw: raw, shown: item) }
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .onHover { hovered = $0 ? item.id : (hovered == item.id ? nil : hovered) }
        .help(L("点一下修改"))
    }

    private func editor(existing: ActionItem?, shown: ActionItem?) -> some View {
        let trimmedTask = draftTask.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 8) {
            TextField(L("待办内容"), text: $draftTask, axis: .vertical)
                .textFieldStyle(.plain).focusEffectDisabled()
                .font(.system(size: 15)).lineLimit(1...4)
                .focused($focused)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(focused ? Palette.accent : Palette.line, lineWidth: focused ? 1.5 : 1))
            HStack(spacing: 8) {
                TextField(L("负责人"), text: $draftOwner)
                    .textFieldStyle(.plain).focusEffectDisabled()
                    .font(.system(size: 12))
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.line, lineWidth: 1))
                TextField(L("时间节点（可选）"), text: $draftDue)
                    .textFieldStyle(.plain).focusEffectDisabled()
                    .font(.system(size: 12))
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Palette.line, lineWidth: 1))
            }
            TextField(L("补充说明（可选）"), text: $draftDetail, axis: .vertical)
                .textFieldStyle(.plain).focusEffectDisabled()
                .font(.system(size: 13)).lineLimit(1...3)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.line, lineWidth: 1))
            HStack(spacing: 14) {
                if let existing {
                    Button(L("删除这条")) {
                        engine.delete(session.id, itemID: existing.id)
                        cancelEdit()
                    }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.accentInk)
                }
                Spacer()
                Button(L("取消")) { cancelEdit() }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                Button(L("保存")) { commitEdit(existing: existing, shown: shown) }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(trimmedTask.isEmpty ? Palette.tertiary : Palette.accentInk)
                    .disabled(trimmedTask.isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.top, 2)
        }
        .onExitCommand { cancelEdit() }
    }

    private func startEditing(raw: ActionItem, shown: ActionItem) {
        adding = false
        editingID = raw.id
        draftTask = shown.task
        shownOwner = ActionList.displayOwner(shown.owner) ?? ""
        draftOwner = shownOwner
        draftDue = raw.due ?? ""
        draftDetail = shown.detail ?? ""
        hovered = nil
        DispatchQueue.main.async { focused = true }
    }

    private func startAdding() {
        editingID = nil
        adding = true
        draftTask = ""
        shownOwner = ""
        draftOwner = ""
        draftDue = ""
        draftDetail = ""
        hovered = nil
        DispatchQueue.main.async { focused = true }
    }

    private func cancelEdit() {
        editingID = nil
        adding = false
    }

    private func commitEdit(existing: ActionItem?, shown: ActionItem?) {
        let taskTrimmed = draftTask.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !taskTrimmed.isEmpty else { return }
        let ownerTrimmed = draftOwner.trimmingCharacters(in: .whitespacesAndNewlines)
        let dueTrimmed = draftDue.trimmingCharacters(in: .whitespacesAndNewlines)
        let detailTrimmed = draftDetail.trimmingCharacters(in: .whitespacesAndNewlines)

        let resolvedTask = (shown != nil && taskTrimmed == shown?.task) ? (existing?.task ?? taskTrimmed) : taskTrimmed
        let resolvedOwner: String?
        if let existing, draftOwner == shownOwner {
            resolvedOwner = existing.owner
        } else {
            resolvedOwner = ownerTrimmed.isEmpty ? nil : ownerTrimmed
        }
        let resolvedDetail: String?
        if let existing, let shown, detailTrimmed == (shown.detail ?? "") {
            resolvedDetail = existing.detail
        } else {
            resolvedDetail = detailTrimmed.isEmpty ? nil : detailTrimmed
        }

        if let existing {
            let updated = ActionItem(
                id: existing.id,
                task: resolvedTask,
                owner: resolvedOwner,
                due: dueTrimmed.isEmpty ? nil : dueTrimmed,
                detail: resolvedDetail,
                t: existing.t
            )
            engine.update(session.id, item: updated)
        } else {
            let created = ActionItem(
                task: resolvedTask,
                owner: resolvedOwner,
                due: dueTrimmed.isEmpty ? nil : dueTrimmed,
                detail: resolvedDetail
            )
            engine.add(session.id, item: created)
        }
        cancelEdit()
    }
}
