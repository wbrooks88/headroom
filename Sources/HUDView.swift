import SwiftUI
import AppKit

@MainActor
struct HUDView: View {
    @ObservedObject var vm: HUDViewModel
    @State private var showingSettings = false

    init(vm: HUDViewModel) {
        _vm = ObservedObject(wrappedValue: vm)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            if showingSettings {
                SettingsView(vm: vm) { showingSettings = false }
            } else {
                MemorySection(vm: vm)
                Divider()
                TopAppsSection(vm: vm)
                Divider()
                Picker("Runtime", selection: $vm.selectedFilter) {
                    Text("All").tag(AIBackend?.none)
                    ForEach(AIBackend.allCases) { backend in
                        Text(backend.rawValue).tag(AIBackend?.some(backend))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                modelList
                Divider()
                footer
            }
        }
        .padding(14)
        .frame(width: 380)
        .onAppear { vm.panelVisible = true }
        .onDisappear { vm.panelVisible = false }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "cpu")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Headroom").font(.headline)
                Text(vm.computerName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await vm.refresh(rescanCache: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh now")

            Button {
                showingSettings.toggle()
            } label: {
                Image(systemName: showingSettings ? "xmark.circle" : "gearshape")
            }
            .buttonStyle(.borderless)
            .help(showingSettings ? "Close settings" : "Settings")
        }
    }

    // MARK: Model list

    private var modelList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if vm.filteredModels.isEmpty && (vm.selectedFilter != nil || vm.otherProcesses.isEmpty) {
                    VStack(spacing: 4) {
                        Text("No models found.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("Start Ollama, LM Studio's server or an MLX model, or check the ports in Settings.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }

                if !vm.loadedModels.isEmpty {
                    SectionLabel(title: "Loaded")
                    ForEach(vm.loadedModels) { model in
                        ModelRow(vm: vm, model: model)
                    }
                }

                if !vm.installedModels.isEmpty {
                    SectionLabel(title: "Installed")
                    ForEach(vm.installedModels) { model in
                        ModelRow(vm: vm, model: model)
                    }
                }

                if vm.selectedFilter == nil && !vm.otherProcesses.isEmpty {
                    SectionLabel(title: "Other processes")
                    ForEach(vm.otherProcesses) { process in
                        ProcessRow(process: process)
                    }
                }
            }
            .padding(.trailing, 4)
        }
        .frame(height: listHeight)
    }

    /// A ScrollView in a menu bar window has no natural height, so size it from its contents.
    private var listHeight: CGFloat {
        let showOthers = vm.selectedFilter == nil && !vm.otherProcesses.isEmpty
        let rows = vm.loadedModels.count + vm.installedModels.count + (showOthers ? vm.otherProcesses.count : 0)
        let headers = [!vm.loadedModels.isEmpty, !vm.installedModels.isEmpty, showOthers].filter { $0 }.count
        let extras = (vm.fitWarning != nil ? 70 : 0) + vm.errors.count * 30
        let estimate = CGFloat(rows * 42 + headers * 24 + extras + 8)
        return min(380, max(80, estimate))
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            ForEach(AIBackend.allCases) { backend in
                StatusDot(backend: backend, status: vm.status[backend] ?? .unknown)
            }
            Spacer()
            Button("Unload All") {
                vm.unloadAll()
            }
            .controlSize(.small)
            .disabled(vm.loadedCount == 0)

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.borderless)
            .help("Quit Headroom")
        }
    }
}

// MARK: - Memory

@MainActor
struct MemorySection: View {
    @ObservedObject var vm: HUDViewModel

    var body: some View {
        let memory = vm.memory
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.1f GB", Bytes.gbValue(memory.usedBytes)))
                    .font(.title2.bold().monospacedDigit())
                Text(String(format: "used of %.0f GB", Bytes.gbValue(memory.totalBytes)))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                if vm.isSwapping {
                    SwapBadge(rateBytes: vm.swapRateBytes, swapUsedBytes: memory.swapUsedBytes)
                }
                PressureBadge(pressure: memory.pressure)
            }

            MemoryBar(
                memory: memory,
                aiBytes: vm.aiShareBytes,
                appsBytes: vm.appsShareBytes,
                macOSBytes: vm.macOSShareBytes
            )
            .frame(height: 12)
            .padding(.vertical, 3)
            .help(activityMonitorHelp(memory))

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), alignment: .leading),
                    GridItem(.flexible(), alignment: .leading),
                    GridItem(.flexible(), alignment: .leading),
                ],
                alignment: .leading,
                spacing: 4
            ) {
                LegendItem(color: MemoryColors.yourApps, title: "Your apps", bytes: vm.appsShareBytes)
                LegendItem(color: MemoryColors.macOS, title: "macOS", bytes: vm.macOSShareBytes)
                LegendItem(color: MemoryColors.ai, title: "AI models", bytes: vm.aiShareBytes)
                LegendItem(color: MemoryColors.cached, title: "Cached", bytes: memory.cachedBytes)
                LegendItem(color: MemoryColors.free, title: "Free", bytes: memory.freeBytes)
            }

            HStack {
                Text("Room for next model: \(Bytes.amount(vm.headroomBytes))")
                Spacer()
                if memory.swapUsedBytes > 0 {
                    Text("Swap used: \(Bytes.amount(memory.swapUsedBytes))")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(headroomHelp(memory))
        }
    }

    private func activityMonitorHelp(_ memory: MemorySnapshot) -> String {
        "Your apps and AI models are measured process by process; macOS is the rest of Memory Used "
            + "(kernel, system services, graphics). Activity Monitor's categories: App Memory \(Bytes.amount(memory.appBytes)), "
            + "Wired \(Bytes.amount(memory.wiredBytes)), Compressed \(Bytes.amount(memory.compressedBytes))."
    }

    private func headroomHelp(_ memory: MemorySnapshot) -> String {
        let ceiling = memory.gpuCeilingBytes > 0 ? Bytes.amount(memory.gpuCeilingBytes) : "unknown"
        let raised = memory.gpuLimitOverridden ? " (raised with iogpu.wired_limit_mb)" : ""
        return "GPU memory limit \(ceiling)\(raised), minus memory held by models, "
            + "and never more than free plus cached memory minus the \(AppSettings.current.reserveGB) GB kept for macOS."
    }
}

enum MemoryColors {
    static let yourApps = Color.purple
    static let macOS = Color.teal
    static let ai = Color.blue
    static let cached = Color.gray.opacity(0.5)
    static let free = Color.secondary.opacity(0.15)
}

/// Stacked bar of who holds memory (AI models, your apps, macOS), then cached and free, with a tick at the GPU limit.
struct MemoryBar: View {
    let memory: MemorySnapshot
    let aiBytes: Int64
    let appsBytes: Int64
    let macOSBytes: Int64

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let segments: [(Color, Int64)] = [
                (MemoryColors.ai, aiBytes),
                (MemoryColors.yourApps, appsBytes),
                (MemoryColors.macOS, macOSBytes),
                (MemoryColors.cached, memory.cachedBytes),
            ]
            let filled = segments.reduce(Int64(0)) { $0 + max(0, $1.1) }
            let scale = Double(max(memory.totalBytes, filled, 1))

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(MemoryColors.free)
                HStack(spacing: 0) {
                    ForEach(segments.indices, id: \.self) { index in
                        segments[index].0
                            .frame(width: width * CGFloat(Double(max(0, segments[index].1)) / scale))
                    }
                }
                .frame(width: width, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 4))

                if memory.gpuCeilingBytes > 0 {
                    Rectangle()
                        .fill(Color.primary)
                        .frame(width: 2, height: geo.size.height + 6)
                        .offset(x: min(width - 2, width * CGFloat(Double(memory.gpuCeilingBytes) / scale)))
                        .help("GPU memory limit: \(Bytes.amount(memory.gpuCeilingBytes))")
                }
            }
        }
    }
}

struct LegendItem: View {
    let color: Color
    let title: String
    let bytes: Int64

    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(color)
                .frame(width: 8, height: 8)
            Text(title)
                .foregroundStyle(.secondary)
            Text(Bytes.amount(bytes))
                .monospacedDigit()
        }
        .font(.caption2)
        .lineLimit(1)
    }
}

/// Shown while pages are moving between memory and disk.
struct SwapBadge: View {
    let rateBytes: Int64
    let swapUsedBytes: Int64

    var body: some View {
        Text("Swapping \(Bytes.rate(rateBytes))")
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.18), in: Capsule())
            .foregroundStyle(Color.orange)
            .fixedSize()
            .help("Memory is being written to or read from disk right now, which slows apps and models. "
                + "Swap in use: \(Bytes.amount(swapUsedBytes)).")
    }
}

struct PressureBadge: View {
    let pressure: MemoryPressure

    private var color: Color {
        switch pressure {
        case .normal: return .green
        case .warning: return .yellow
        case .critical: return .red
        case .unknown: return .gray
        }
    }

    var body: some View {
        Text(pressure.label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
            .help("Memory pressure, as macOS reports it")
    }
}

// MARK: - Rows

struct SectionLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

@MainActor
struct ModelRow: View {
    @ObservedObject var vm: HUDViewModel
    let model: LocalAIModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Circle()
                    .fill(model.isLoaded ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(model.displayName)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        BackendBadge(backend: model.backend)
                    }
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .help(model.name)

                Spacer(minLength: 8)

                if vm.busy.contains(model.id) {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Toggle("Loaded", isOn: loadedBinding)
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .controlSize(.small)
                }
            }

            if let warning = vm.fitWarning, warning.modelID == model.id {
                fitWarningView(warning)
            }

            if let error = vm.errors[model.id] {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Built from local copies so the closures don't capture the view.
    private var loadedBinding: Binding<Bool> {
        let vm = self.vm
        let model = self.model
        return Binding(
            get: { model.isLoaded },
            set: { newValue in
                Task { @MainActor in vm.toggle(model, to: newValue) }
            }
        )
    }

    private func fitWarningView(_ warning: FitWarning) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(fitMessage(warning), systemImage: "exclamationmark.triangle.fill")
            .font(.caption2)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { vm.cancelFitWarning() }
                Button("Load anyway") { vm.toggle(model, to: true, force: true) }
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(Color.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
    }

    private func fitMessage(_ warning: FitWarning) -> String {
        var parts: [String] = []
        if warning.tooBig {
            parts.append("Needs about \(Bytes.amount(warning.neededBytes)), but only about \(Bytes.amount(warning.roomBytes)) is free.")
        }
        if warning.swapping {
            parts.append("Your Mac has been swapping to disk in the last 30 seconds.")
        }
        parts.append(warning.tooBig ? "Loading may push it into heavy swapping." : "Loading another model will likely make it worse.")
        return parts.joined(separator: " ")
    }

    private var subtitle: String {
        if model.isLoaded {
            var parts = ["\(Bytes.gb(model.memoryBytes)) in memory"]
            if let expires = model.expiresAt {
                parts.append(countdown(to: expires))
            }
            if model.instanceIDs.count > 1 {
                parts.append("\(model.instanceIDs.count) instances")
            }
            return parts.joined(separator: " · ")
        }
        return model.diskBytes > 0 ? "\(Bytes.gb(model.diskBytes)) on disk" : "Not loaded"
    }

    private func countdown(to date: Date) -> String {
        let seconds = date.timeIntervalSinceNow
        if seconds > 86_400 * 365 { return "stays loaded" }
        if seconds <= 0 { return "unloading" }
        if seconds < 90 { return "unloads in \(Int(seconds)) s" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 120 { return "unloads in \(minutes) min" }
        return "unloads in \(minutes / 60) h"
    }
}

struct ProcessRow: View {
    let process: AIProcess

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.blue.opacity(0.6))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(process.label)
                    .font(.subheadline.weight(.medium))
                Text("\(Bytes.gb(process.footprintBytes)) in memory · read-only")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .help("Process \(process.pid). It has no load or unload API, so the HUD shows its memory only.")
    }
}

struct BackendBadge: View {
    let backend: AIBackend

    var body: some View {
        Text(backend.rawValue)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.secondary.opacity(0.12), in: Capsule())
            .foregroundStyle(.secondary)
            .fixedSize()
    }
}

struct StatusDot: View {
    let backend: AIBackend
    let status: BackendStatus

    private var color: Color {
        switch status {
        case .online: return .green
        case .problem: return .orange
        case .offline, .unknown: return Color.secondary.opacity(0.4)
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(backend.rawValue)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .help("\(backend.rawValue): \(status.detail)")
    }
}
