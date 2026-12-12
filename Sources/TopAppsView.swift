import SwiftUI
import AppKit

/// Collapsible list of the apps and processes using the most memory, each with a quit button.
@MainActor
struct TopAppsSection: View {
    @ObservedObject var vm: HUDViewModel
    @AppStorage("showTopApps") private var expanded = true

    init(vm: HUDViewModel) {
        _vm = ObservedObject(wrappedValue: vm)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .frame(width: 10)
                    Text("Top apps by memory")
                        .font(.caption.weight(.semibold))
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                if vm.topApps.isEmpty {
                    Text("Measuring…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(vm.topApps) { entry in
                        AppMemoryRow(vm: vm, entry: entry)
                    }
                }
            }
        }
    }
}

@MainActor
struct AppMemoryRow: View {
    @ObservedObject var vm: HUDViewModel
    let entry: AppMemoryEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                AppIcon(path: entry.bundlePath)
                Text(entry.name)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if entry.isAIRuntime {
                    Text("AI")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 4)
                        .background(MemoryColors.ai.opacity(0.18), in: Capsule())
                        .foregroundStyle(MemoryColors.ai)
                        .help("Model runtime: use its model switches to free memory instead of quitting it")
                }
                if entry.pids.count > 1 {
                    Text("\(entry.pids.count) processes")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
                Spacer(minLength: 6)
                Text(Bytes.compact(entry.footprintBytes))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .help(memoryHelp)
                if entry.pids.isEmpty {
                    Spacer()
                        .frame(width: 18)
                } else if entry.isProtected {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(width: 18)
                        .help("Part of macOS, so it can't be quit from here")
                } else {
                    Button {
                        vm.pendingQuitID = vm.pendingQuitID == entry.id ? nil : entry.id
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.red.opacity(0.85))
                    }
                    .buttonStyle(.borderless)
                    .frame(width: 18)
                    .help("Quit \(entry.name)")
                }
            }

            if vm.pendingQuitID == entry.id {
                confirmation
            }

            if let message = vm.quitErrors[entry.id] {
                HStack(alignment: .top) {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Force Quit") { vm.quit(entry, force: true) }
                        .controlSize(.small)
                }
            }
        }
    }

    private var quitTitle: String { entry.bundlePath != nil ? "Quit" : "Stop" }

    private var confirmationMessage: String {
        if entry.isAIRuntime {
            return "Quitting \(entry.name) unloads every model it's running. To free one model, use its switch below."
        }
        return entry.bundlePath != nil
            ? "Quit \(entry.name)? It may ask to save first. Force Quit loses unsaved work."
            : "Stop \(entry.name)? Force Quit stops it at once."
    }

    private var memoryHelp: String {
        if entry.reportedByRuntime {
            return "Model memory reported by \(entry.name). Models are mapped into memory for the GPU, "
                + "which macOS doesn't count toward the app itself. Use the model switches to free it."
        }
        return "Memory footprint, the same figure as Activity Monitor's Memory column."
    }

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(confirmationMessage)
                .font(.caption2)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { vm.pendingQuitID = nil }
                Button("Force Quit") { vm.quit(entry, force: true) }
                Button(quitTitle) { vm.quit(entry, force: false) }
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
    }
}

@MainActor
struct AppIcon: View {
    let path: String?

    var body: some View {
        Group {
            if let path = path {
                Image(nsImage: IconCache.icon(for: path))
                    .resizable()
            } else {
                Image(systemName: "gearshape.2")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 16, height: 16)
    }
}

@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]

    static func icon(for path: String) -> NSImage {
        if let icon = cache[path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache[path] = icon
        return icon
    }
}
