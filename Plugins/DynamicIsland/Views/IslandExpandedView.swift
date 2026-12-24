import SwiftUI

/// The open island below the menu bar: a row of tabs, then the chosen panel.
struct IslandExpandedView: View {
    let topInset: CGFloat
    let scale: CGFloat
    /// Room for a row at menu bar height. Tabs always sit below it, so nothing uses this yet.
    var barWidth: CGFloat?

    private var center: IslandCenter { .shared }
    @State private var showsMore = false

    var body: some View {
        let panels = center.availablePanels
        let selected = center.currentPanel(in: panels)

        VStack(alignment: .leading, spacing: IslandTheme.sectionSpacing) {
            IslandTabRow(panels: panels, selected: selected, showsMore: $showsMore)
                .frame(height: IslandTheme.tabRowHeight)
            // The buttons you were reaching for when it opened stay in reach.
            if let alert = alert(besides: selected) {
                ActivityCard(activity: alert)
                    .transition(.opacity)
            }
            if showsMore {
                IslandMoreGrid(panels: panels, selected: selected) { choose($0) }
                    .transition(IslandTheme.swapTransition)
            } else {
                IslandPanelContent(panel: selected)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(selected)
                    .transition(IslandTheme.swapTransition)
            }
        }
        .padding(.top, topInset + 10)
        .padding(.horizontal, IslandTheme.bodyPadding)
        .padding(.bottom, IslandTheme.bodyPadding)
        .foregroundStyle(IslandTheme.ink)
        .environment(\.colorScheme, .dark)
        .animation(IslandTheme.swap, value: selected)
        .animation(IslandTheme.swap, value: showsMore)
        .animation(IslandTheme.shift, value: center.openAlert?.id)
        // The system opening a tab (files dragged in, a question) wins over the grid.
        .onChange(of: selected) { _, _ in showsMore = false }
    }

    private func choose(_ panel: ExpandedPanel) {
        center.choosePanel(panel)
        showsMore = false
    }

    /// The short alert that was showing when the island opened, unless this tab lists it anyway.
    private func alert(besides selected: ExpandedPanel) -> IslandActivity? {
        selected == .activities ? nil : center.openAlert
    }
}

/// One panel. On its own so the type checker, and SwiftUI, only deal with one at a time.
private struct IslandPanelContent: View {
    let panel: ExpandedPanel

    var body: some View {
        switch panel {
        case .nowPlaying: MusicPanel()
        case .timers: TimersPanel()
        case .shelf: ShelfPanel()
        case .calendar: CalendarPanel()
        case .activities: ActivitiesPanel()
        case .claude: ClaudePanel()
        case .notes: NotesPanel()
        case .mirror: MirrorPanel()
        case .watch: WatchPanel()
        case .agents: AgentsPanel()
        case .menuBar: MenuBarPanel()
        }
    }
}
