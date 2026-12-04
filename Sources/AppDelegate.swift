import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let networkMonitor = NetworkMonitor(sampleInterval: 1.0)
    private let systemMonitor = SystemMonitor(sampleInterval: 1.0)
    private let updateManager = UpdateManager()

    private var panel: FloatingTrafficPanel!
    private var overlayView: TrafficOverlayView!
    private var topPanel: TopProcessesPanel!
    private var updatePanel: UpdatePanel!
    private var aboutPanel: AboutPanel!

    private var statusItem: NSStatusItem!
    private var topProcessesMenuItem: NSMenuItem?
    private var rankLimitMenuItems: [ProcessRankLimit: NSMenuItem] = [:]
    private var toggleVisibilityMenuItem: NSMenuItem?
    private var lockPositionMenuItem: NSMenuItem?
    private var launchAtLoginMenuItem: NSMenuItem?
    private var layoutMenuItems: [LayoutMode: NSMenuItem] = [:]
    private var showNetworkMenuItem: NSMenuItem?
    private var showCPUMenuItem: NSMenuItem?
    private var showRAMMenuItem: NSMenuItem?
    private var checkUpdateMenuItem: NSMenuItem?
    private var viewUpdateDetailsMenuItem: NSMenuItem?
    private var autoUpdateEnabledMenuItem: NSMenuItem?
    private var updateFrequencyMenuItems: [UpdateFrequency: NSMenuItem] = [:]

    private var layoutMode: LayoutMode = WindowPositionStore.loadLayoutMode()
    private var isPositionLocked: Bool = WindowPositionStore.loadPositionLocked()
    private var metricVisibility: MetricVisibility = WindowPositionStore.loadMetricVisibility()
    private var trafficRankMode: TrafficRankMode = WindowPositionStore.loadTrafficRankMode()
    private var processRankLimit: ProcessRankLimit = WindowPositionStore.loadProcessRankLimit()

    // On-demand ranking refresh timer & outside-click monitors (only active while ranking panel is open)
    private var topRefreshTimer: Timer?
    private var quickRateTimer: Timer?
    private var lastNetBaseline: ProcessNetworkBaseline?
    private var isFetchingTopProcesses = false
    private var pendingRankRefresh = false
    private var topPanelSessionID: UInt64 = 0
    private var globalClickMonitor: Any?
    private var localEventMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure agent-style behavior so panels float over full-screen spaces without Dock icon.
        NSApp.setActivationPolicy(.accessory)
        LaunchAtLogin.syncPathIfNeeded()

        setupFloatingPanel()
        setupTopProcessesPanel()
        setupUpdatePanel()
        setupAboutPanel()
        setupStatusBarMenu()

        networkMonitor.onUpdate = { [weak self] speed in
            guard let self else { return }
            self.overlayView.update(speed: speed)
            if self.topPanel.isVisible {
                self.topPanel.updateNetworkSpeed(speed)
            }
        }
        systemMonitor.onUpdate = { [weak self] stats in
            guard let self else { return }
            self.overlayView.update(stats: stats)
            if self.topPanel.isVisible {
                self.topPanel.updateStats(stats)
            }
        }

        updateManager.onStateChange = { [weak self] state in
            guard let self else { return }
            self.updatePanel.applyState(state)
            self.refreshUpdateMenuUI(for: state)
        }
        updateManager.onReadyToInstallFromBackground = { [weak self] _ in
            guard let self else { return }
            self.updatePanel.applyState(self.updateManager.state)
            self.updatePanel.present()
        }
        updateManager.onUpdateCompleted = { [weak self] _ in
            guard let self else { return }
            self.updatePanel.applyState(self.updateManager.state)
            self.updatePanel.present()
        }

        networkMonitor.start()
        systemMonitor.start()
        updateManager.start()
        panel.orderFrontRegardless()
    }

    func applicationWillTerminate(_ notification: Notification) {
        hideTopProcessesPanel()
        updateManager.stop()
        networkMonitor.stop()
        systemMonitor.stop()
    }

    private func setupFloatingPanel() {
        overlayView = TrafficOverlayView(frame: .zero)
        overlayView.setLayoutMode(layoutMode)
        overlayView.setMetricVisibility(metricVisibility)
        overlayView.contextMenuProvider = { [weak self] in
            self?.buildMenu(includeVisibilityToggle: false) ?? NSMenu()
        }
        overlayView.onClick = { [weak self] in
            self?.toggleTopProcessesPanel()
        }
        overlayView.onDragFinished = { [weak self] origin in
            WindowPositionStore.saveOrigin(origin)
            if let self, self.topPanel.isVisible {
                self.topPanel.position(relativeTo: self.panel.frame)
            }
        }

        let fittingSize = overlayView.fittingSize
        let initialOrigin: NSPoint
        if let saved = WindowPositionStore.savedOrigin() {
            initialOrigin = WindowPositionStore.clampedOrigin(saved, for: fittingSize)
        } else {
            initialOrigin = WindowPositionStore.defaultOrigin(for: fittingSize)
        }

        let rect = NSRect(origin: initialOrigin, size: fittingSize)
        panel = FloatingTrafficPanel(contentRect: rect)
        panel.delegate = self
        panel.contentView = overlayView
        overlayView.frame = NSRect(origin: .zero, size: fittingSize)
        applyPositionLockState()
    }

    private func setupTopProcessesPanel() {
        topPanel = TopProcessesPanel()
        topPanel.setTrafficMode(trafficRankMode, notify: false)
        topPanel.setRankLimit(processRankLimit, notify: false)
        topPanel.onTrafficModeChanged = { [weak self] mode in
            guard let self else { return }
            self.trafficRankMode = mode
            WindowPositionStore.saveTrafficRankMode(mode)
        }
        topPanel.onRankLimitChanged = { [weak self] limit in
            self?.applyProcessRankLimit(limit, updatePanel: false)
        }
    }

    private func setupUpdatePanel() {
        updatePanel = UpdatePanel(currentVersion: updateManager.currentVersionString)
        updatePanel.onInstallNow = { [weak self] in
            self?.updateManager.installReadyUpdateAndRelaunch()
        }
        updatePanel.onCheckAgain = { [weak self] in
            self?.updateManager.checkForUpdates(manual: true)
        }
        updatePanel.onSkipVersion = { [weak self] version in
            self?.updateManager.skipVersion(version)
        }
        updatePanel.onOpenURL = { url in
            NSWorkspace.shared.open(url)
        }
        updatePanel.onAcknowledgeCompletion = { [weak self] in
            self?.updateManager.acknowledgeUpdateCompletion()
        }
    }

    private func setupAboutPanel() {
        aboutPanel = AboutPanel()
        aboutPanel.onCheckForUpdates = { [weak self] in
            self?.checkForUpdatesAction()
        }
    }

    private func setupStatusBarMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(
                systemSymbolName: "arrow.up.arrow.down",
                accessibilityDescription: "iMonitor"
            )
            button.toolTip = "iMonitor 实时流量与性能监测"
        }

        statusItem.menu = buildMenu(includeVisibilityToggle: true)
    }

    private func buildMenu(includeVisibilityToggle: Bool) -> NSMenu {
        let menu = NSMenu()

        let topItem = NSMenuItem(
            title: topPanel.isVisible ? "收起 CPU / 内存 / 流量排行" : "查看 CPU / 内存 / 流量排行",
            action: #selector(toggleTopProcessesAction),
            keyEquivalent: ""
        )
        topItem.target = self
        if includeVisibilityToggle {
            topProcessesMenuItem = topItem
        }
        menu.addItem(topItem)

        // Ranking Limit Submenu (前 5 名 / 前 10 名)
        let rankLimitParent = NSMenuItem(title: "排行数量", action: nil, keyEquivalent: "")
        let rankLimitSubmenu = NSMenu()
        for limit in ProcessRankLimit.allCases {
            let item = NSMenuItem(
                title: limit.displayTitle,
                action: #selector(selectRankLimitAction(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = limit.rawValue
            item.state = (limit == processRankLimit) ? .on : .off
            if includeVisibilityToggle {
                rankLimitMenuItems[limit] = item
            }
            rankLimitSubmenu.addItem(item)
        }
        rankLimitParent.submenu = rankLimitSubmenu
        menu.addItem(rankLimitParent)

        menu.addItem(.separator())

        if includeVisibilityToggle {
            let toggleItem = NSMenuItem(
                title: panel.isVisible ? "隐藏悬浮窗" : "显示悬浮窗",
                action: #selector(togglePanelVisibility),
                keyEquivalent: ""
            )
            toggleItem.target = self
            toggleVisibilityMenuItem = toggleItem
            menu.addItem(toggleItem)
        }

        let lockItem = NSMenuItem(
            title: "固定位置",
            action: #selector(togglePositionLockAction),
            keyEquivalent: ""
        )
        lockItem.target = self
        lockItem.state = isPositionLocked ? .on : .off
        if includeVisibilityToggle {
            lockPositionMenuItem = lockItem
        }
        menu.addItem(lockItem)

        let launchItem = NSMenuItem(
            title: "开机自启动",
            action: #selector(toggleLaunchAtLoginAction),
            keyEquivalent: ""
        )
        launchItem.target = self
        launchItem.state = LaunchAtLogin.isEnabled ? .on : .off
        if includeVisibilityToggle {
            launchAtLoginMenuItem = launchItem
        }
        menu.addItem(launchItem)

        // Layout Mode Submenu (单列竖排 / 双列竖排 / 单行横排)
        let layoutParent = NSMenuItem(title: "排列方式", action: nil, keyEquivalent: "")
        let layoutSubmenu = NSMenu()
        for mode in LayoutMode.allCases {
            let item = NSMenuItem(
                title: mode.displayTitle,
                action: #selector(selectLayoutModeAction(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (mode == layoutMode) ? .on : .off
            if includeVisibilityToggle {
                layoutMenuItems[mode] = item
            }
            layoutSubmenu.addItem(item)
        }
        layoutParent.submenu = layoutSubmenu
        menu.addItem(layoutParent)

        menu.addItem(.separator())

        let netItem = NSMenuItem(title: "显示网速", action: #selector(toggleShowNetworkAction), keyEquivalent: "")
        netItem.target = self
        netItem.state = metricVisibility.showNetwork ? .on : .off
        if includeVisibilityToggle { showNetworkMenuItem = netItem }
        menu.addItem(netItem)

        let cpuItem = NSMenuItem(title: "显示 CPU", action: #selector(toggleShowCPUAction), keyEquivalent: "")
        cpuItem.target = self
        cpuItem.state = metricVisibility.showCPU ? .on : .off
        if includeVisibilityToggle { showCPUMenuItem = cpuItem }
        menu.addItem(cpuItem)

        let ramItem = NSMenuItem(title: "显示内存 (RAM)", action: #selector(toggleShowRAMAction), keyEquivalent: "")
        ramItem.target = self
        ramItem.state = metricVisibility.showRAM ? .on : .off
        if includeVisibilityToggle { showRAMMenuItem = ramItem }
        menu.addItem(ramItem)

        menu.addItem(.separator())

        let resetItem = NSMenuItem(
            title: "重置悬浮窗位置",
            action: #selector(resetPositionAction),
            keyEquivalent: ""
        )
        resetItem.target = self
        menu.addItem(resetItem)

        menu.addItem(.separator())

        // Software Update Section
        let (updateTitle, updateAction) = primaryUpdateMenuTitleAndAction(for: updateManager.state)
        let updateItem = NSMenuItem(title: updateTitle, action: updateAction, keyEquivalent: "")
        updateItem.target = self
        if includeVisibilityToggle {
            checkUpdateMenuItem = updateItem
        }
        menu.addItem(updateItem)

        let detailsItem = NSMenuItem(
            title: "查看更新详情…",
            action: #selector(showUpdatePanelAction),
            keyEquivalent: ""
        )
        detailsItem.target = self
        if let ready = updateManager.state.readyRelease {
            detailsItem.title = "查看 v\(ready.displayVersion) 更新详情…"
            detailsItem.isHidden = false
        } else {
            detailsItem.isHidden = true
        }
        if includeVisibilityToggle {
            viewUpdateDetailsMenuItem = detailsItem
        }
        menu.addItem(detailsItem)

        let autoUpdateParent = NSMenuItem(title: "自动检测更新", action: nil, keyEquivalent: "")
        let autoUpdateSubmenu = NSMenu()
        let updateSettings = updateManager.settings

        let autoToggleItem = NSMenuItem(
            title: "开启自动检测更新",
            action: #selector(toggleAutoUpdateAction),
            keyEquivalent: ""
        )
        autoToggleItem.target = self
        autoToggleItem.state = updateSettings.isAutoCheckEnabled ? .on : .off
        if includeVisibilityToggle {
            autoUpdateEnabledMenuItem = autoToggleItem
        }
        autoUpdateSubmenu.addItem(autoToggleItem)
        autoUpdateSubmenu.addItem(.separator())

        for freq in UpdateFrequency.allCases {
            let item = NSMenuItem(
                title: freq.displayTitle,
                action: #selector(selectUpdateFrequencyAction(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = freq.rawValue
            item.state = (updateSettings.isAutoCheckEnabled && updateSettings.frequency == freq) ? .on : .off
            if includeVisibilityToggle {
                updateFrequencyMenuItems[freq] = item
            }
            autoUpdateSubmenu.addItem(item)
        }
        autoUpdateParent.submenu = autoUpdateSubmenu
        menu.addItem(autoUpdateParent)

        menu.addItem(.separator())

        let aboutItem = NSMenuItem(
            title: "关于 iMonitor",
            action: #selector(showAboutPanelAction),
            keyEquivalent: ""
        )
        aboutItem.target = self
        menu.addItem(aboutItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 iMonitor",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    // MARK: - Top 5 Floating Panel Lifecycle

    private func toggleTopProcessesPanel() {
        if topPanel.isVisible {
            hideTopProcessesPanel()
        } else {
            showTopProcessesPanel()
        }
    }

    private func showTopProcessesPanel() {
        topPanelSessionID &+= 1
        lastNetBaseline = nil
        isFetchingTopProcesses = false
        quickRateTimer?.invalidate()
        quickRateTimer = nil

        topPanel.updateStats(systemMonitor.stats)
        topPanel.updateNetworkSpeed(networkMonitor.speed)
        topPanel.showLoadingState()
        topPanel.position(relativeTo: panel.frame)
        topPanel.orderFrontRegardless()
        topProcessesMenuItem?.title = "收起 CPU / 内存 / 流量排行"

        refreshTopProcessesOnce()

        topRefreshTimer?.invalidate()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshTopProcessesOnce()
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        topRefreshTimer = timer

        installDismissMonitors()
    }

    private func hideTopProcessesPanel() {
        topPanelSessionID &+= 1
        topRefreshTimer?.invalidate()
        topRefreshTimer = nil
        quickRateTimer?.invalidate()
        quickRateTimer = nil
        lastNetBaseline = nil
        isFetchingTopProcesses = false
        pendingRankRefresh = false
        removeDismissMonitors()
        if topPanel?.isVisible == true {
            topPanel.orderOut(nil)
        }
        topProcessesMenuItem?.title = "查看 CPU / 内存 / 流量排行"
    }

    private func refreshTopProcessesOnce() {
        guard !isFetchingTopProcesses else {
            pendingRankRefresh = true
            return
        }
        isFetchingTopProcesses = true
        pendingRankRefresh = false
        let sessionID = topPanelSessionID
        let baseline = lastNetBaseline
        let requestedLimit = processRankLimit.rawValue

        SystemMonitor.fetchTopProcesses(limit: requestedLimit, previousNetBaseline: baseline) { [weak self] snapshot in
            Task { @MainActor in
                guard let self else { return }
                self.isFetchingTopProcesses = false
                guard self.topPanel.isVisible, self.topPanelSessionID == sessionID else { return }

                let wasMissingBaseline = (self.lastNetBaseline == nil)
                if let newBaseline = snapshot.netBaseline {
                    self.lastNetBaseline = newBaseline
                }
                self.topPanel.updateTopProcesses(snapshot)

                if self.pendingRankRefresh || self.processRankLimit.rawValue != requestedLimit {
                    self.pendingRankRefresh = false
                    self.refreshTopProcessesOnce()
                    return
                }

                // After capturing the initial nettop baseline, trigger a quick follow-up sample
                // so realtime per-process speeds populate in under a second.
                if wasMissingBaseline && !snapshot.hasNetRateSample && snapshot.netBaseline != nil {
                    self.quickRateTimer?.invalidate()
                    let quickTimer = Timer(timeInterval: 0.8, repeats: false) { [weak self] _ in
                        Task { @MainActor in
                            self?.refreshTopProcessesOnce()
                        }
                    }
                    quickTimer.tolerance = 0.05
                    RunLoop.main.add(quickTimer, forMode: .common)
                    self.quickRateTimer = quickTimer
                }
            }
        }
    }

    private func applyProcessRankLimit(_ limit: ProcessRankLimit, updatePanel: Bool) {
        let changed = (processRankLimit != limit)
        processRankLimit = limit
        WindowPositionStore.saveProcessRankLimit(limit)
        for (itemLimit, item) in rankLimitMenuItems {
            item.state = (itemLimit == limit) ? .on : .off
        }
        if updatePanel {
            topPanel.setRankLimit(limit, notify: false)
        }
        if topPanel.isVisible {
            topPanel.position(relativeTo: panel.frame)
            if changed {
                refreshTopProcessesOnce()
            }
        }
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleOutsideClickIfNeeded()
            }
        }

        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .keyDown]
        ) { [weak self] event in
            if event.type == .keyDown && event.keyCode == 53 { // Escape
                self?.hideTopProcessesPanel()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                self?.handleOutsideClickIfNeeded()
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func handleOutsideClickIfNeeded() {
        guard topPanel.isVisible else { return }
        let clickPoint = NSEvent.mouseLocation
        // Keep open if clicking inside the Top 5 panel itself or the anchor overlay (which handles its own toggle).
        if topPanel.frame.contains(clickPoint) || panel.frame.contains(clickPoint) {
            return
        }
        hideTopProcessesPanel()
    }

    // MARK: - Overlay Appearance & Settings

    private func resizePanelKeepingTopRightAnchor() {
        let oldFrame = panel.frame
        overlayView.setLayoutMode(layoutMode)
        overlayView.setMetricVisibility(metricVisibility)
        let newSize = overlayView.fittingSize

        let newOrigin = NSPoint(
            x: oldFrame.maxX - newSize.width,
            y: oldFrame.maxY - newSize.height
        )
        let clamped = WindowPositionStore.clampedOrigin(newOrigin, for: newSize)
        panel.setFrame(NSRect(origin: clamped, size: newSize), display: true)
        WindowPositionStore.saveOrigin(clamped)

        if topPanel.isVisible {
            topPanel.position(relativeTo: panel.frame)
        }
    }

    private func applyPositionLockState() {
        overlayView.isPositionLocked = isPositionLocked
        panel.isMovable = !isPositionLocked
        lockPositionMenuItem?.state = isPositionLocked ? .on : .off
    }

    private func togglePositionLock() {
        isPositionLocked.toggle()
        WindowPositionStore.savePositionLocked(isPositionLocked)
        applyPositionLockState()
    }

    private func selectLayoutMode(_ mode: LayoutMode) {
        guard layoutMode != mode else { return }
        layoutMode = mode
        WindowPositionStore.saveLayoutMode(layoutMode)
        for (itemMode, item) in layoutMenuItems {
            item.state = (itemMode == layoutMode) ? .on : .off
        }
        resizePanelKeepingTopRightAnchor()
    }

    private func updateMetricVisibility(_ mutate: (inout MetricVisibility) -> Void) {
        var next = metricVisibility
        mutate(&next)
        // Always keep at least one metric visible so the overlay cannot disappear completely.
        guard next.visibleCount > 0 else { return }
        metricVisibility = next
        WindowPositionStore.saveMetricVisibility(metricVisibility)
        showNetworkMenuItem?.state = metricVisibility.showNetwork ? .on : .off
        showCPUMenuItem?.state = metricVisibility.showCPU ? .on : .off
        showRAMMenuItem?.state = metricVisibility.showRAM ? .on : .off
        resizePanelKeepingTopRightAnchor()
    }

    private func resetPosition() {
        WindowPositionStore.clearOrigin()
        let size = panel.frame.size
        let origin = WindowPositionStore.defaultOrigin(for: size)
        panel.setFrameOrigin(origin)
        WindowPositionStore.saveOrigin(origin)
        if !panel.isVisible {
            panel.orderFrontRegardless()
            toggleVisibilityMenuItem?.title = "隐藏悬浮窗"
        }
        if topPanel.isVisible {
            topPanel.position(relativeTo: panel.frame)
        }
    }

    // MARK: - Menu Actions

    @objc private func toggleTopProcessesAction() {
        toggleTopProcessesPanel()
    }

    @objc private func selectRankLimitAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Int,
              let limit = ProcessRankLimit(rawValue: raw) else {
            return
        }
        applyProcessRankLimit(limit, updatePanel: true)
    }

    @objc private func showAboutPanelAction() {
        aboutPanel.present()
    }

    @objc private func togglePanelVisibility() {
        if panel.isVisible {
            hideTopProcessesPanel()
            panel.orderOut(nil)
            toggleVisibilityMenuItem?.title = "显示悬浮窗"
        } else {
            panel.orderFrontRegardless()
            toggleVisibilityMenuItem?.title = "隐藏悬浮窗"
        }
    }

    @objc private func togglePositionLockAction() {
        togglePositionLock()
    }

    @objc private func toggleLaunchAtLoginAction() {
        let targetState = !LaunchAtLogin.isEnabled
        _ = LaunchAtLogin.setEnabled(targetState)
        launchAtLoginMenuItem?.state = LaunchAtLogin.isEnabled ? .on : .off
    }

    @objc private func selectLayoutModeAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = LayoutMode(rawValue: raw) else {
            return
        }
        selectLayoutMode(mode)
    }

    @objc private func toggleShowNetworkAction() {
        updateMetricVisibility { $0.showNetwork.toggle() }
    }

    @objc private func toggleShowCPUAction() {
        updateMetricVisibility { $0.showCPU.toggle() }
    }

    @objc private func toggleShowRAMAction() {
        updateMetricVisibility { $0.showRAM.toggle() }
    }

    @objc private func resetPositionAction() {
        resetPosition()
    }

    @objc private func checkForUpdatesAction() {
        updatePanel.applyState(updateManager.state)
        updatePanel.present()
        updateManager.checkForUpdates(manual: true)
    }

    @objc private func restartToUpdateAction() {
        updateManager.installReadyUpdateAndRelaunch()
    }

    @objc private func showUpdatePanelAction() {
        updatePanel.applyState(updateManager.state)
        updatePanel.present()
    }

    @objc private func toggleAutoUpdateAction() {
        let next = !updateManager.settings.isAutoCheckEnabled
        updateManager.setAutoCheckEnabled(next)
        syncAutoUpdateMenuStates()
    }

    @objc private func selectUpdateFrequencyAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let freq = UpdateFrequency(rawValue: raw) else {
            return
        }
        if !updateManager.settings.isAutoCheckEnabled {
            updateManager.setAutoCheckEnabled(true)
        }
        updateManager.setFrequency(freq)
        syncAutoUpdateMenuStates()
    }

    private func primaryUpdateMenuTitleAndAction(for state: UpdateState) -> (String, Selector) {
        switch state {
        case let .readyToInstall(release, _):
            return ("重启以更新到 v\(release.displayVersion)", #selector(restartToUpdateAction))
        case let .downloading(release, progress, _, _):
            let pct = Int((progress * 100.0).rounded())
            return ("正在下载更新 v\(release.displayVersion) (\(pct)%)…", #selector(showUpdatePanelAction))
        case let .verifying(release):
            return ("正在校验更新 v\(release.displayVersion)…", #selector(showUpdatePanelAction))
        case let .installing(release):
            return ("正在安装更新 v\(release.displayVersion)…", #selector(showUpdatePanelAction))
        case .checking(isManual: true):
            return ("正在检查更新…", #selector(showUpdatePanelAction))
        case .idle, .checking(isManual: false), .upToDate, .updateCompleted, .failed:
            return ("立即检查更新…", #selector(checkForUpdatesAction))
        }
    }

    private func refreshUpdateMenuUI(for state: UpdateState) {
        let (title, action) = primaryUpdateMenuTitleAndAction(for: state)
        checkUpdateMenuItem?.title = title
        checkUpdateMenuItem?.action = action

        if let ready = state.readyRelease {
            viewUpdateDetailsMenuItem?.title = "查看 v\(ready.displayVersion) 更新详情…"
            viewUpdateDetailsMenuItem?.isHidden = false
            if let button = statusItem?.button {
                button.image = NSImage(
                    systemSymbolName: "arrow.down.circle.fill",
                    accessibilityDescription: "iMonitor 有新版本可更新"
                )
                button.toolTip = "iMonitor · 新版本 v\(ready.displayVersion) 已就绪，点击重启更新"
            }
        } else {
            viewUpdateDetailsMenuItem?.isHidden = true
            if let button = statusItem?.button {
                button.image = NSImage(
                    systemSymbolName: "arrow.up.arrow.down",
                    accessibilityDescription: "iMonitor"
                )
                button.toolTip = "iMonitor 实时流量与性能监测"
            }
        }
    }

    private func syncAutoUpdateMenuStates() {
        let settings = updateManager.settings
        autoUpdateEnabledMenuItem?.state = settings.isAutoCheckEnabled ? .on : .off
        for (freq, item) in updateFrequencyMenuItems {
            item.state = (settings.isAutoCheckEnabled && settings.frequency == freq) ? .on : .off
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        WindowPositionStore.saveOrigin(panel.frame.origin)
    }
}
