import SwiftUI

struct MainView: View {
    @Bindable var navigation: WindowNavigation

    var body: some View {
        NavigationSplitView {
            // An optional binding: a List may clear its selection, which then keeps the screen.
            List(selection: Binding(get: { navigation.screen }, set: { if let new = $0 { navigation.screen = new } } as (MainScreen?) -> Void)) {
                ForEach(MainScreen.allCases) { screen in
                    Label(screen.title, systemImage: screen.symbol).tag(screen)
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 260)
            .safeAreaInset(edge: .bottom) {
                OpenSettingsButton {
                    Label("Settings", systemImage: "gearshape")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Settings (⌘,)")
                .padding(14)
            }
        } detail: {
            switch navigation.screen {
            case .focus: FocusView()
            case .tasks: TasksView(navigation: navigation)
            }
        }
        .frame(minWidth: 860, minHeight: 600)
        .onAppear(perform: activateApp)
    }
}
