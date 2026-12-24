// App.swift: the window. A rename only ever happens in `approve()` and `undo()`,
// and those are only called by their buttons.
import SwiftUI
import AppKit

@main
struct NameFixerApp: App {
    @StateObject private var model = Model()
    var body: some Scene {
        WindowGroup("Name Fixer") {
            ContentView().environmentObject(model).frame(minWidth: 860, minHeight: 540)
        }
    }
}

struct Change { let item: Item; let newName: String; var solved: [Item] = [] }

/// Finder shows ":" on disk as "/".
func finderName(_ s: String) -> String { s.replacingOccurrences(of: ":", with: "/") }

@MainActor
final class Model: ObservableObject {
    @Published var root: String?
    @Published var pending: [Item] = []
    @Published var skipped: [Item] = []
    @Published var history: [Change] = []
    @Published var selection: UUID? {
        didSet { if selection != oldValue { draft = current?.proposed ?? "" } }
    }
    /// The new name in the text box, and why it cannot be used (nil when it is fine).
    @Published var draft = "" {
        didSet { why = current.flatMap { problem(with: draft, for: $0, options: scanned, root: root) } }
    }
    @Published var why: String?
    @Published var summary = ""
    @Published var unreadable: [String] = []
    @Published var scanning = false
    @Published var counted = 0
    @Published var error: String?
    @Published var undoElsewhere: Change?   // waiting for a yes, because it is in another folder
    @Published var options = Options()      // what the next scan will use
    @Published var scanned = Options()      // what the current results were made with
    @Published var packages = 0
    @Published var cooling = false      // brief pause so a double-click cannot approve two items

    let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/NameFixer.log")

    var current: Item? { pending.first { $0.id == selection } }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan"
        panel.message = "Choose a folder to check. Scanning only reads names."
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        if panel.runModal() == .OK, let url = panel.url {
            root = url.path
            startScan()
        }
    }

    func startScan() {
        guard let root, !scanning else { return }
        scanning = true
        counted = 0
        pending = []; skipped = []; selection = nil; summary = ""; unreadable = []; error = nil
        let model = self
        scanned = options
        let options = options
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> ScanResult in
                var last = 0
                return scan(root, options: options, progress: { n in
                    if n - last >= 1000 {
                        last = n
                        Task { @MainActor in model.counted = n }
                    }
                })
            }.value
            pending = result.items
            packages = result.packages
            unreadable = result.unreadable
            selection = pending.first?.id
            summary = "\(result.files.formatted()) files and \(result.folders.formatted()) folders checked. Longest path \(result.longest) of \(options.limit(isFolder: false).formatted())"
            scanning = false
        }
    }

    private func advance(from index: Int) {
        selection = pending.isEmpty ? nil : pending[min(index, pending.count - 1)].id
    }

    private func pause() {
        cooling = true
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            cooling = false
        }
    }

    func skip() {
        guard let index = pending.firstIndex(where: { $0.id == selection }) else { return }
        skipped.append(pending.remove(at: index))
        advance(from: index)
        pause()
    }

    func bringBackSkipped() {
        pending.append(contentsOf: skipped)
        skipped = []
        if current == nil { selection = pending.first?.id }
    }

    /// Renames the one item on screen. Called only by the Approve button.
    func approve(newName: String) {
        guard !cooling, let index = pending.firstIndex(where: { $0.id == selection }) else { return }
        let item = pending[index]
        if let why = problem(with: newName, for: item, options: scanned, root: root) { error = why; return }
        do {
            try renameItem(parent: item.parent, from: item.name, to: newName)
        } catch {
            self.error = "Not renamed: \((error as? RenameError)?.message ?? error.localizedDescription)"
            return
        }
        pending.remove(at: index)
        var change = Change(item: item, newName: newName)
        if item.isFolder {
            moveChildren(from: item.path, to: item.parent + "/" + newName)
            change.solved = pending.filter(nowFits)
            pending.removeAll(where: nowFits)
        }
        history.append(change)
        log("RENAMED", item.parent, item.name, newName)
        advance(from: min(index, max(pending.count - 1, 0)))
        pause()
    }

    /// True when a long path has been solved by shortening a folder above it.
    private func nowFits(_ item: Item) -> Bool {
        guard let root, item.issues == [.path] else { return false }
        return scanned.excess(relativePath(item.path, root: root), isFolder: item.isFolder) <= 0
    }

    var canGoUp: Bool { current.map { $0.issues.contains(.path) && $0.parent != root } ?? false }

    /// Puts the folder above on screen so it can be shortened instead. Does not rename anything.
    func showFolderAbove() {
        guard canGoUp, let item = current, let slash = item.parent.lastIndex(of: "/") else { return }
        if let known = pending.first(where: { $0.path == item.parent }) { selection = known.id; return }
        let name = String(item.parent[item.parent.index(after: slash)...])
        let inside = pending.filter { $0.issues.contains(.path) && ($0.parent + "/").hasPrefix(item.parent + "/") }.count
        let folder = Item(parent: String(item.parent[..<slash]), name: name, isFolder: true, issues: [.path],
                          note: "Shortening this folder shortens every path inside it. Paths inside that are too long: \(inside).", proposed: name)
        let index = pending.firstIndex { $0.id == item.id } ?? 0
        pending.insert(folder, at: index)
        selection = folder.id
    }

    /// True when a rename was made outside the folder on screen, before another one was chosen.
    private func isElsewhere(_ change: Change) -> Bool { root.map { !isInside(change.item.parent, $0) } ?? false }

    /// Reverses the most recent rename. Called only by the Undo buttons.
    /// One that was made in another folder is described first.
    func undo(evenElsewhere: Bool = false) {
        guard !cooling, !scanning, let last = history.last else { return }
        let elsewhere = isElsewhere(last)
        if elsewhere && !evenElsewhere { undoElsewhere = last; return }
        do {
            try renameItem(parent: last.item.parent, from: last.newName, to: last.item.name)
        } catch {
            self.error = "Could not undo: \((error as? RenameError)?.message ?? error.localizedDescription)"
            return
        }
        history.removeLast()
        log("UNDONE", last.item.parent, last.newName, last.item.name)
        pause()
        if elsewhere {                  // it doesn't belong in the list on screen
            let old = last.item.parent + "/" + last.newName
            // The folder on screen may be inside the one that just got its old name back.
            if last.item.isFolder, let root, isInside(root, old) {
                moveChildren(from: old, to: last.item.path)
                self.root = last.item.path + root.dropFirst(old.count)
            }
            return
        }
        pending.append(contentsOf: last.solved)
        if last.item.isFolder { moveChildren(from: last.item.parent + "/" + last.newName, to: last.item.path) }
        pending.insert(last.item, at: 0)
        selection = last.item.id
    }

    private func moveChildren(from old: String, to new: String) {
        updateParents(&pending, from: old, to: new)
        updateParents(&skipped, from: old, to: new)
    }

    private func log(_ action: String, _ parent: String, _ from: String, _ to: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))\t\(action)\t\(parent)\t\(from)\t\(to)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: logURL)
        }
    }

    func location(_ item: Item) -> String {
        guard let root, item.parent.hasPrefix(root) else { return finderName(item.parent) }
        let rest = item.parent.dropFirst(root.count).drop { $0 == "/" }
        return rest.isEmpty ? "Top of the chosen folder" : finderName(String(rest))
    }
}

struct ContentView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            optionsBar
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .alert("Nothing was changed", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }

    private var toolbar: some View {
        HStack {
            Button("Choose Folder\u{2026}") { model.chooseFolder() }.disabled(model.scanning)
            Button("Scan Again") { model.startScan() }.disabled(model.root == nil || model.scanning)
            Text(model.root ?? "").foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Undo Last Rename") { model.undo() }.disabled(model.history.isEmpty || model.cooling || model.scanning)
                .alert("Undo a rename in another folder?",
                       isPresented: Binding(get: { model.undoElsewhere != nil }, set: { if !$0 { model.undoElsewhere = nil } }),
                       presenting: model.undoElsewhere) { _ in
                    Button("Undo Rename") { model.undo(evenElsewhere: true) }
                    Button("Cancel", role: .cancel) { }
                } message: { change in
                    Text("\u{201C}\(finderName(change.newName))\u{201D} will be called \u{201C}\(finderName(change.item.name))\u{201D} again, in \(finderName(change.item.parent)).")
                }
        }
        .padding(12)
    }

    private var optionsBar: some View {
        HStack {
            Toggle("Check Windows rules too", isOn: $model.options.windows)
            Text("Folder on the new drive (optional):").padding(.leading, 12)
            TextField("e.g. Music", text: $model.options.destination).textFieldStyle(.roundedBorder).frame(width: 160)
            if model.root != nil && model.options != model.scanned {
                Text("Click Scan Again to apply").foregroundColor(.orange)
            }
            Spacer()
        }
        .font(.callout)
        .disabled(model.scanning)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var content: some View {
        if model.scanning {
            VStack(spacing: 12) {
                ProgressView()
                Text("Reading names\u{2026} \(model.counted.formatted()) so far")
            }
        } else if model.root == nil {
            VStack(spacing: 8) {
                Text("Choose a folder or drive to check").font(.title2)
                Text("Scanning only reads names. Each rename waits for you to click Approve.").foregroundColor(.secondary)
            }
        } else if model.pending.isEmpty {
            VStack(spacing: 8) {
                Text(model.skipped.isEmpty ? "No problem names left" : "Only skipped items are left").font(.title2)
                Text("Click Scan Again to confirm against the drive.").foregroundColor(.secondary)
            }
        } else {
            HSplitView {
                List(selection: $model.selection) {
                    ForEach(model.pending) { item in
                        HStack {
                            Image(systemName: item.isFolder ? "folder" : "doc")
                            Text(finderName(item.name)).lineLimit(1).truncationMode(.middle)
                        }
                        .tag(item.id)
                    }
                }
                .frame(minWidth: 260, idealWidth: 320)
                Group {
                    if let item = model.current {
                        DetailView(item: item).id(item.id)
                    } else {
                        Text("Select an item").foregroundColor(.secondary)
                    }
                }
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 16) {
            Text("\(model.pending.count) to review")
            Text("\(model.history.count) renamed")
            Text("\(model.skipped.count) skipped")
            if !model.skipped.isEmpty { Button("Bring Back Skipped") { model.bringBackSkipped() }.controlSize(.small) }
            Spacer()
            if model.packages > 0 { Text("\(model.packages) apps or libraries not opened").foregroundColor(.secondary) }
            if !model.unreadable.isEmpty {
                Text("\(model.unreadable.count) folders could not be read")
                    .foregroundColor(.red).help(model.unreadable.joined(separator: "\n"))
            }
            Text(model.summary).foregroundColor(.secondary)
        }
        .font(.callout)
        .padding(10)
    }
}

struct DetailView: View {
    @EnvironmentObject var model: Model
    let item: Item

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.isFolder ? "Folder" : "File").font(.headline)
                ForEach(item.issues, id: \.self) { Text($0.rawValue).foregroundColor(.orange) }
                if let note = item.note { Text(note).fixedSize(horizontal: false, vertical: true) }
            }
            field("Location", model.location(item))
            // Brackets make trailing spaces visible.
            field("Current name", "[" + finderName(item.name) + "]")
            VStack(alignment: .leading, spacing: 4) {
                Text("New name (you can edit this)").font(.callout).foregroundColor(.secondary)
                TextField("New name", text: $model.draft).textFieldStyle(.roundedBorder)
                Text(model.why ?? " ").font(.callout).foregroundColor(.red)
            }
            HStack {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                }
                if model.canGoUp { Button("Shorten Folder Above Instead\u{2026}") { model.showFolderAbove() } }
                Spacer()
                Button("Skip") { model.skip() }.disabled(model.cooling)
                Button("Approve Rename") { model.approve(newName: model.draft) }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.why != nil || model.cooling)
            }
            Spacer()
        }
        .padding(20)
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout).foregroundColor(.secondary)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
