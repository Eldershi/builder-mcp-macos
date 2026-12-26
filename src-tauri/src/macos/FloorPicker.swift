import SwiftUI
import WebKit

struct FloorPickerSheet: View {
    @ObservedObject var model: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var blocks = [PaletteItem]()
    @State private var selected: String?
    @State private var pattern: FloorPattern
    @State private var patternID: String
    @State private var history = [FloorPattern]()
    @State private var painting = false
    @State private var previousCell: Int?
    @State private var hover: Int?
    @State private var preview: FloorTile?
    @State private var previewRevision = -1
    @State private var failure = ""
    @State private var loading = true
    @FocusState private var searching: Bool
    private let original: String?
    private let board: CGFloat = 264

    init(model: StudioModel) {
        self.model = model
        let id = model.sheet?.info.text("editFloor")
        let tile = model.environment.tiles.first { $0.custom && $0.id == id }
        original = tile?.id
        let key = tile.flatMap { $0.id.hasPrefix("floor:") ? $0.id : nil }
        _patternID = State(initialValue: key ?? "floor:" + UUID().uuidString)
        let match = [model.state.text("block"), model.state.text("brush")].first { $0.contains(":") }
        let initial = tile?.pattern ?? FloorPattern(match ?? "minecraft:cobblestone")
        _pattern = State(initialValue: initial)
        _selected = State(initialValue: initial.cells.first)
    }

    private struct PreviewKey: Equatable {
        let revision: Int
        let pattern: FloorPattern
    }
    private var validPreview: FloorTile? {
        previewRevision == model.revision && preview?.pattern == pattern ? preview : nil
    }
    private var side: Binding<Int> {
        Binding(get: { pattern.side }, set: { width in
            replace(pattern.resized(to: width))
            if width == 1 { selected = pattern.cells.first }
        })
    }
    private var brush: Binding<String?> {
        Binding(get: { selected }, set: { value in
            guard let value else { return }
            selected = value
            if pattern.side == 1 { replace(FloorPattern(value)) }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(original == nil ? "添加地板" : "编辑地板").font(.system(size: 14, weight: .semibold))
            HStack(alignment: .top, spacing: 22) {
                VStack(spacing: 10) {
                    searchField
                    library
                }.frame(width: 290)
                VStack(spacing: 10) {
                    HStack {
                        Text("重复单元").fontWeight(.semibold)
                        Spacer()
                        PanelMenu(label: "重复单元", choices: FloorPattern.sides.map { ($0, "\($0) × \($0)") },
                                  value: side).fixedSize()
                    }.frame(height: 30)
                    editor
                    tools
                }.frame(width: board)
            }.frame(height: board + 80)
            HStack {
                if !failure.isEmpty {
                    Text(failure).foregroundStyle(.secondary).lineLimit(2).help(failure)
                } else if validPreview == nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(original == nil ? "使用地板" : "完成") {
                    guard let tile = validPreview else { return }
                    model.environment.use(tile, replacing: original)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(validPreview == nil)
            }.frame(height: 32)
        }
        .font(.system(size: 13)).buttonBorderShape(.capsule).padding(22)
        .onAppear { searching = true }
        .task(id: String(model.revision) + "/" + query) { await search() }
        .task(id: PreviewKey(revision: model.revision, pattern: pattern)) {
            await updatePreview(pattern, revision: model.revision)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索方块名称或 ID", text: $query)
                .textFieldStyle(.plain).focused($searching)
                .onSubmit {
                    if !loading, !query.isEmpty, let item = blocks.first {
                        brush.wrappedValue = item.id
                        searching = false
                    }
                }
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清除搜索")
            }
        }.padding(.horizontal, 11).frame(height: 30).background(.quaternary, in: Capsule())
    }

    private var library: some View {
        ScrollViewReader { proxy in
            List(blocks, selection: brush) { item in
                HStack(spacing: 8) {
                    ArtView(item.id, model).id(String(model.revision) + item.id)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).lineLimit(1)
                        Text(item.id).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }.padding(.vertical, 2).tag(item.id)
            }
            .listStyle(.inset).scrollContentBackground(.hidden)
            .overlay {
                if blocks.isEmpty {
                    if loading { ProgressView().controlSize(.small) }
                    else { Text("没有匹配的方块").foregroundStyle(.secondary) }
                }
            }
            .onChange(of: loading) { _, busy in
                if !busy, let selected, blocks.contains(where: { $0.id == selected }) {
                    proxy.scrollTo(selected, anchor: .center)
                }
            }
        }
    }

    private func index(at point: CGPoint) -> Int? {
        guard point.x >= 0, point.y >= 0, point.x < board, point.y < board else { return nil }
        let cell = board / CGFloat(pattern.side)
        return Int(point.y / cell) * pattern.side + Int(point.x / cell)
    }

    private func pendingCell(_ index: Int) -> Bool {
        guard let source = preview?.pattern, source.side == pattern.side else { return false }
        return source.cells[index] != pattern.cells[index]
    }

    private var editor: some View {
        let width = board / CGFloat(pattern.side)
        return ZStack(alignment: .topLeading) {
            Color.primary.opacity(0.065)
            if let image = preview?.image, preview?.pattern?.side == pattern.side {
                Image(nsImage: image).resizable().interpolation(.none)
                    .frame(width: board, height: board).accessibilityHidden(true)
            }
            ForEach(pattern.cells.indices, id: \.self) { i in
                let x = i % pattern.side, z = i / pattern.side
                Color.white.opacity(hover == i ? 0.28 : pendingCell(i) ? 0.12 : 0)
                    .frame(width: width, height: width)
                    .overlay {
                        if !failure.isEmpty && pendingCell(i) {
                            ZStack {
                                Color(nsColor: .windowBackgroundColor)
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .overlay(alignment: .leading) { if x > 0 { Color.black.opacity(0.32).frame(width: 1) } }
                    .overlay(alignment: .top) { if z > 0 { Color.black.opacity(0.32).frame(height: 1) } }
                    .offset(x: CGFloat(x) * width, y: CGFloat(z) * width)
                    .accessibilityElement()
                    .accessibilityLabel("第 \(z + 1) 行第 \(x + 1) 列，\(pattern.cells[i])")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { paint(i); endStroke() }
            }
        }
        .frame(width: board, height: board)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hover = index(at: point)
            case .ended: hover = nil
            }
        }
        .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
            if let i = index(at: gesture.location) { paint(i) }
            else { previousCell = nil }
        }.onEnded { _ in endStroke() })
    }

    private var tools: some View {
        HStack(spacing: 12) {
            if let selected {
                ArtView(selected, model).id(String(model.revision) + selected)
                    .frame(width: 26, height: 26).help(selected)
            }
            Button("填满") {
                if let selected { replace(FloorPattern(selected, side: pattern.side)) }
            }.disabled(selected == nil || pattern.cells.allSatisfy { $0 == selected })
            Spacer()
            Button {
                var next = pattern
                next.rotate()
                replace(next)
            } label: { Image(systemName: "rotate.right") }
                .help("顺时针旋转图案").accessibilityLabel("顺时针旋转图案").disabled(pattern.side == 1)
            Button {
                if let last = history.popLast() {
                    pattern = last
                    if last.side == 1 { selected = last.cells.first }
                }
            } label: { Image(systemName: "arrow.uturn.backward") }
                .help("撤销").accessibilityLabel("撤销").disabled(history.isEmpty)
        }.frame(height: 30)
    }

    private func replace(_ next: FloorPattern) {
        guard next != pattern else { return }
        if history.count >= 64 { history.removeFirst() }
        history.append(pattern)
        pattern = next
    }
    private func endStroke() {
        previousCell = nil
        painting = false
    }
    private func paint(_ i: Int) {
        guard let selected, i != previousCell else { return }
        var next = pattern
        next.paint(i, with: selected, from: previousCell)
        previousCell = i
        guard next != pattern else { return }
        if painting { pattern = next } else { replace(next); painting = true }
    }
    private func updatePreview(_ recipe: FloorPattern, revision: Int) async {
        failure = ""
        if validPreview != nil { return }
        do {
            try await Task.sleep(for: .milliseconds(35))
            let id = recipe.side == 1 ? recipe.cells[0] : patternID
            let tile = try await model.environment.resolve(id, recipe: recipe)
            try Task.checkCancellation()
            if recipe == pattern && revision == model.revision {
                preview = tile
                previewRevision = revision
            }
        } catch {
            guard !Task.isCancelled, recipe == pattern, revision == model.revision else { return }
            failure = error.localizedDescription
        }
    }
    private func search() async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            if !query.isEmpty { try await Task.sleep(for: .milliseconds(110)) }
            let reply = try await model.web?.callAsyncJavaScript("return window.builderFloorBlocks(query)",
                arguments: ["query": query.trimmingCharacters(in: .whitespacesAndNewlines)],
                in: nil, contentWorld: .page)
            try Task.checkCancellation()
            blocks = (reply as? [Payload] ?? []).map {
                PaletteItem(id: $0.text("id"), name: $0.text("name"), favorite: false)
            }
        } catch {
            if !Task.isCancelled { blocks = [] }
        }
    }
}
