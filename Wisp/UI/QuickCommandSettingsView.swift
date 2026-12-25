import KeyboardShortcuts
import SwiftUI

/// 常用指令：左边是列表（拖动排序、增删），右边编辑选中的那一条。
struct QuickCommandSettingsView: View {
    @ObservedObject private var store = QuickCommandStore.shared
    @State private var selection: QuickCommand.ID?
    @State private var confirmsRestore = false
    /// 删除跟「恢复默认」一样不可撤销（提问内容和快捷键一起没了），所以同样先问一句。
    @State private var pendingDelete: QuickCommand?

    var body: some View {
        HStack(spacing: 0) {
            list.frame(width: 200)
            Divider()
            if let index = store.commands.firstIndex(where: { $0.id == selection }) {
                editor($store.commands[index])
            } else {
                Text("选择或新建一条指令")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if selection == nil { selection = store.commands.first?.id } }
        .confirmationDialog("恢复默认指令？", isPresented: $confirmsRestore) {
            Button("恢复默认", role: .destructive) {
                store.restoreDefaults()
                selection = store.commands.first?.id
            }
        } message: {
            Text("自己加的和改过的指令都会被替换，它们的快捷键也会清掉。")
        }
        .confirmationDialog("删除「\(pendingDelete?.displayTitle ?? "")」？",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { command in
            Button("删除", role: .destructive) { delete(command.id) }
        } message: { _ in
            Text("提问内容和它的快捷键都会被删掉，无法撤销。")
        }
    }

    private func delete(_ id: QuickCommand.ID) {
        let index = store.commands.firstIndex { $0.id == id } ?? 0
        store.delete(id)
        selection = store.commands.indices.contains(index) ? store.commands[index].id : store.commands.last?.id
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Text("常用指令").font(.system(size: 13, weight: .semibold))
                InfoButton(message: String(localized: "指令连同当前屏幕上下文一起发送，就像你亲手输入的问题。输入框里已经写了东西时，那段文字会作为材料跟在指令后面，比如先贴一段话再点「翻译」。快捷键在任何应用里都能用：先唤起面板读取当前窗口，再执行。")
                    + "\n\n" + String(localized: "「带上对方说的话」取字幕里对方最近几秒的话一起发，用来回答会议里刚被问到的问题。这类问答放在一个不保存的对话里，关掉字幕就清空。"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            if store.loadFailed {
                // 存着的指令解不开时明说，别让用户以为被「重置」了（#48）。
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("已保存的指令读不出来，下面是默认指令。原始数据还没有被覆盖；在你点「恢复默认」之前，修改不会保存。")
                        .font(.system(size: 11))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
            List(selection: $selection) {
                ForEach(store.commands) { command in
                    Label(command.displayTitle,
                          systemImage: command.symbol)
                        .lineLimit(1)
                        .help(command.displayTitle)
                        .tag(command.id)
                }
                .onMove { store.commands.move(fromOffsets: $0, toOffset: $1) }
            }
            HStack(spacing: 2) {
                Button { selection = store.add().id } label: { Image(systemName: "plus").frame(width: 20, height: 18) }
                    .help("新建指令")
                    .accessibilityLabel("新建指令")
                Button {
                    pendingDelete = store.commands.first { $0.id == selection }
                } label: { Image(systemName: "minus").frame(width: 20, height: 18) }
                    .disabled(selection == nil)
                    .help("删除选中的指令")
                    .accessibilityLabel("删除选中的指令")
                Spacer()
                Button("恢复默认") { confirmsRestore = true }
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    private func editor(_ command: Binding<QuickCommand>) -> some View {
        Form {
            TextField("名称", text: command.title)
            Picker("回答模式", selection: command.mode) {
                Text("跟随当前模式").tag(ResponseMode?.none)
                ForEach(ResponseMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(Optional(mode))
                }
            }
            KeyboardShortcuts.Recorder("快捷键", name: command.wrappedValue.shortcutName)
                .rejectingKeysWispUses(except: command.wrappedValue.shortcutName)
            Picker("带上对方说的话", selection: Binding(
                get: { command.wrappedValue.attachedSeconds },
                set: { command.wrappedValue.transcriptSeconds = $0 })) {
                Text("不带").tag(0)
                ForEach([5, 10, 15, 20, 30], id: \.self) { Text("最近 \($0) 秒").tag($0) }
            }
            .help("取字幕里对方最近说的话，跟在问题后面。请先点面板上的字幕按钮。问答不保存。")
            Picker("截图", selection: command.includesScreenshot) {
                Text("跟随面板开关").tag(Bool?.none)
                Text("带截图").tag(Optional(true))
                Text("不带截图").tag(Optional(false))
            }
            Section {
                TextEditor(text: command.prompt)
                    .font(DS.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 150)
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.chipCorner, style: .continuous)
                            .strokeBorder(DS.hairline, lineWidth: 0.5)
                    )
                    .accessibilityLabel("提问内容")
                if !command.wrappedValue.isRunnable {
                    // 空的指令不会出现在面板和快捷键里，别让人以为它坏了。
                    Label("提问内容为空，这条指令不会出现在面板里。", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("提问内容")
            }
        }
        .formStyle(.grouped)
    }
}
