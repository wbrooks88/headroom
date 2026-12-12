import SwiftUI

@main
struct HeadroomApp: App {
    @StateObject private var vm = HUDViewModel()

    var body: some Scene {
        MenuBarExtra {
            HUDView(vm: vm)
        } label: {
            MenuBarLabel(vm: vm)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menu bar item: pressure symbol, memory used of total, and how many models are loaded.
@MainActor
struct MenuBarLabel: View {
    @ObservedObject var vm: HUDViewModel

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: vm.menuBarSymbol)
            Text(vm.menuBarText)
                .monospacedDigit()
        }
    }
}
