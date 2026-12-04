import AppKit
import QuartzCore

/// Frosted-glass in-app software update window matching iMonitor's dark HUD aesthetic.
@MainActor
final class UpdatePanel: NSPanel {
    var onInstallNow: (() -> Void)?
    var onCheckAgain: (() -> Void)?
    var onSkipVersion: ((String) -> Void)?
    var onOpenURL: ((URL) -> Void)?
    var onAcknowledgeCompletion: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "iMonitor 软件更新")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let progressBar = NSProgressIndicator()

    private let notesContainer = NSView()
    private let notesScrollView = NSScrollView()
    private let notesTextView = NSTextView()
    private var notesHeightConstraint: NSLayoutConstraint!

    private let leftAuxButton = NSButton(title: "", target: nil, action: nil)
    private let secondaryButton = NSButton(title: "关闭", target: nil, action: nil)
    private let primaryButton = NSButton(title: "立即重启更新", target: nil, action: nil)

    private var currentVersionString: String = "1.1.0"
    private var currentState: UpdateState = .idle
    private var auxURL: URL?
    private var skipTargetVersion: String?

    private let panelWidth: CGFloat = 388
    private let compactHeight: CGFloat = 186
    private let expandedHeight: CGFloat = 344

    private static let accentGreen = NSColor(srgbRed: 0.25, green: 0.88, blue: 0.45, alpha: 1.0)
    private static let accentBlue = NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0)
    private static let warnOrange = NSColor(srgbRed: 1.0, green: 0.58, blue: 0.28, alpha: 1.0)
    private static let mutedColor = NSColor(white: 1.0, alpha: 0.58)

    init(currentVersion: String) {
        self.currentVersionString = currentVersion
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 388, height: 186),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        appearance = NSAppearance(named: .darkAqua)

        setupUI()
        applyState(.idle)
    }

    override func cancelOperation(_ sender: Any?) {
        if case .updateCompleted = currentState {
            onAcknowledgeCompletion?()
        }
        close()
    }

    func present() {
        if !isVisible {
            centerOnActiveScreen()
        }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    func applyState(_ state: UpdateState) {
        currentState = state
        auxURL = nil
        skipTargetVersion = nil

        switch state {
        case .idle:
            titleLabel.stringValue = "iMonitor 软件更新"
            subtitleLabel.stringValue = "当前版本 v\(currentVersionString)"
            subtitleLabel.textColor = Self.mutedColor
            statusLabel.stringValue = "点击下方按钮检查 GitHub 最新正式版本。"
            statusLabel.textColor = NSColor(white: 0.90, alpha: 0.92)
            hideProgress()
            setNotesVisible(false, text: "")
            configureButtons(
                leftAux: nil,
                secondary: "关闭",
                primary: "立即检查",
                primaryAction: #selector(handleCheckAgain),
                primaryAccent: Self.accentBlue
            )

        case .checking:
            titleLabel.stringValue = "正在检查更新…"
            subtitleLabel.stringValue = "当前版本 v\(currentVersionString)"
            subtitleLabel.textColor = Self.mutedColor
            statusLabel.stringValue = "正在连接 GitHub Releases 获取最新版本信息…"
            statusLabel.textColor = NSColor(white: 0.90, alpha: 0.92)
            showIndeterminateProgress()
            setNotesVisible(false, text: "")
            configureButtons(
                leftAux: nil,
                secondary: "隐藏到后台",
                primary: nil,
                primaryAction: nil,
                primaryAccent: Self.accentBlue
            )

        case let .upToDate(current):
            titleLabel.stringValue = "已是最新版本"
            subtitleLabel.stringValue = "当前版本 v\(current)"
            subtitleLabel.textColor = Self.accentGreen
            statusLabel.stringValue = "当前安装的 iMonitor v\(current) 已是最新正式版本，无需更新。"
            statusLabel.textColor = NSColor(white: 0.90, alpha: 0.92)
            hideProgress()
            setNotesVisible(false, text: "")
            configureButtons(
                leftAux: nil,
                secondary: "关闭",
                primary: "重新检查",
                primaryAction: #selector(handleCheckAgain),
                primaryAccent: Self.accentBlue
            )

        case let .downloading(release, progress, received, total):
            titleLabel.stringValue = "正在下载 iMonitor v\(release.displayVersion)"
            subtitleLabel.stringValue = "v\(currentVersionString) → v\(release.displayVersion)"
            subtitleLabel.textColor = Self.accentGreen
            let pct = Int((progress * 100.0).rounded())
            if total > 0 {
                let recStr = Self.formatByteCount(received)
                let totStr = Self.formatByteCount(total)
                statusLabel.stringValue = "正在下载更新包：\(recStr) / \(totStr)（\(pct)%）"
            } else {
                statusLabel.stringValue = "正在下载更新包（\(Self.formatByteCount(received))）…"
            }
            statusLabel.textColor = NSColor(white: 0.92, alpha: 0.95)
            showDeterminateProgress(progress)
            setNotesVisible(true, text: Self.formattedNotes(for: release))
            configureButtons(
                leftAux: nil,
                secondary: "后台下载",
                primary: nil,
                primaryAction: nil,
                primaryAccent: Self.accentGreen
            )

        case let .verifying(release):
            titleLabel.stringValue = "正在校验安装包…"
            subtitleLabel.stringValue = "v\(currentVersionString) → v\(release.displayVersion)"
            subtitleLabel.textColor = Self.accentGreen
            statusLabel.stringValue = "正在执行 SHA-256 完整性校验、解压及签名验证…"
            statusLabel.textColor = NSColor(white: 0.92, alpha: 0.95)
            showIndeterminateProgress()
            setNotesVisible(true, text: Self.formattedNotes(for: release))
            configureButtons(
                leftAux: nil,
                secondary: "隐藏到后台",
                primary: nil,
                primaryAction: nil,
                primaryAccent: Self.accentGreen
            )

        case let .readyToInstall(release, _):
            titleLabel.stringValue = "新版本 v\(release.displayVersion) 已就绪"
            subtitleLabel.stringValue = "v\(currentVersionString) → v\(release.displayVersion) · 已校验通过"
            subtitleLabel.textColor = Self.accentGreen
            statusLabel.stringValue = "安装包已在后台下载并校验完毕，点击下方按钮即可原地替换并自动重启。"
            statusLabel.textColor = NSColor(white: 0.94, alpha: 0.96)
            hideProgress()
            setNotesVisible(true, text: Self.formattedNotes(for: release))
            skipTargetVersion = release.displayVersion
            configureButtons(
                leftAux: "跳过此版本",
                secondary: "稍后提醒",
                primary: "立即重启更新",
                primaryAction: #selector(handleInstallNow),
                primaryAccent: Self.accentGreen
            )

        case let .installing(release):
            titleLabel.stringValue = "正在安装 v\(release.displayVersion)…"
            subtitleLabel.stringValue = "即将自动重启 iMonitor"
            subtitleLabel.textColor = Self.accentGreen
            statusLabel.stringValue = "正在准备原子替换应用包，如有管理员权限提示请完成授权…"
            statusLabel.textColor = NSColor(white: 0.92, alpha: 0.95)
            showIndeterminateProgress()
            setNotesVisible(true, text: Self.formattedNotes(for: release))
            configureButtons(
                leftAux: nil,
                secondary: nil,
                primary: nil,
                primaryAction: nil,
                primaryAccent: Self.accentGreen
            )

        case let .updateCompleted(notice):
            titleLabel.stringValue = "iMonitor 已更新至 v\(notice.toVersion)"
            subtitleLabel.stringValue = "v\(notice.fromVersion) → v\(notice.toVersion) · 更新完成"
            subtitleLabel.textColor = Self.accentGreen
            statusLabel.stringValue = "新版本已自动安装并启动完成，以下是本次更新内容："
            statusLabel.textColor = NSColor(white: 0.94, alpha: 0.96)
            hideProgress()
            let trimmedNotes = notice.releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayNotes = trimmedNotes.isEmpty ? "已成功更新至 iMonitor v\(notice.toVersion)。" : trimmedNotes
            setNotesVisible(true, text: displayNotes)
            configureButtons(
                leftAux: nil,
                secondary: nil,
                primary: "知道了",
                primaryAction: #selector(handleAcknowledgeCompletion),
                primaryAccent: Self.accentGreen
            )

        case let .failed(message, releaseURL):
            titleLabel.stringValue = "检查更新未完成"
            subtitleLabel.stringValue = "当前版本 v\(currentVersionString)"
            subtitleLabel.textColor = Self.warnOrange
            statusLabel.stringValue = message
            statusLabel.textColor = Self.warnOrange
            hideProgress()
            setNotesVisible(false, text: "")
            auxURL = releaseURL
            configureButtons(
                leftAux: releaseURL != nil ? "打开发布页" : nil,
                secondary: "关闭",
                primary: "重试",
                primaryAction: #selector(handleCheckAgain),
                primaryAccent: Self.accentBlue
            )
        }
    }

    // MARK: - UI Setup

    private func setupUI() {
        let effectView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: compactHeight))
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.appearance = NSAppearance(named: .darkAqua)
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1
        effectView.layer?.borderColor = NSColor(white: 1.0, alpha: 0.16).cgColor

        // Header
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 42),
            iconView.heightAnchor.constraint(equalToConstant: 42)
        ])

        titleLabel.font = NSFont.systemFont(ofSize: 14.5, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        subtitleLabel.textColor = Self.mutedColor
        subtitleLabel.lineBreakMode = .byTruncatingTail

        let titleStack = NSStackView(views: [titleLabel, subtitleLabel])
        titleStack.orientation = .vertical
        titleStack.alignment = .leading
        titleStack.spacing = 3

        let headerStack = NSStackView(views: [iconView, titleStack])
        headerStack.orientation = .horizontal
        headerStack.alignment = .centerY
        headerStack.spacing = 12
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        // Status + Progress
        statusLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        statusLabel.textColor = NSColor(white: 0.92, alpha: 0.94)
        statusLabel.maximumNumberOfLines = 3
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        progressBar.style = .bar
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.controlSize = .small
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.isHidden = true

        // Release notes scrollable card
        notesContainer.wantsLayer = true
        notesContainer.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.06).cgColor
        notesContainer.layer?.cornerRadius = 8
        notesContainer.layer?.borderWidth = 0.5
        notesContainer.layer?.borderColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        notesContainer.translatesAutoresizingMaskIntoConstraints = false
        notesHeightConstraint = notesContainer.heightAnchor.constraint(equalToConstant: 0)
        notesHeightConstraint.isActive = true

        notesScrollView.drawsBackground = false
        notesScrollView.hasVerticalScroller = true
        notesScrollView.autohidesScrollers = true
        notesScrollView.borderType = .noBorder
        notesScrollView.translatesAutoresizingMaskIntoConstraints = false

        notesTextView.isEditable = false
        notesTextView.isSelectable = true
        notesTextView.drawsBackground = false
        notesTextView.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        notesTextView.textColor = NSColor(white: 0.90, alpha: 0.92)
        notesTextView.textContainerInset = NSSize(width: 8, height: 8)
        notesTextView.isVerticallyResizable = true
        notesTextView.isHorizontallyResizable = false
        notesTextView.autoresizingMask = [.width]
        notesTextView.textContainer?.widthTracksTextView = true

        notesScrollView.documentView = notesTextView
        notesContainer.addSubview(notesScrollView)
        NSLayoutConstraint.activate([
            notesScrollView.leadingAnchor.constraint(equalTo: notesContainer.leadingAnchor),
            notesScrollView.trailingAnchor.constraint(equalTo: notesContainer.trailingAnchor),
            notesScrollView.topAnchor.constraint(equalTo: notesContainer.topAnchor),
            notesScrollView.bottomAnchor.constraint(equalTo: notesContainer.bottomAnchor)
        ])

        // Buttons row
        leftAuxButton.bezelStyle = .rounded
        leftAuxButton.controlSize = .regular
        leftAuxButton.isBordered = false
        leftAuxButton.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        leftAuxButton.contentTintColor = Self.mutedColor
        leftAuxButton.target = self
        leftAuxButton.action = #selector(handleLeftAux)

        secondaryButton.bezelStyle = .rounded
        secondaryButton.controlSize = .regular
        secondaryButton.target = self
        secondaryButton.action = #selector(handleSecondary)

        primaryButton.bezelStyle = .rounded
        primaryButton.controlSize = .regular
        primaryButton.target = self
        primaryButton.keyEquivalent = "\r"

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)

        let buttonRow = NSStackView(views: [leftAuxButton, spacer, secondaryButton, primaryButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 8
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        let rootStack = NSStackView(views: [headerStack, statusLabel, progressBar, notesContainer, buttonRow])
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        effectView.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 18),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -18),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 28),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -16),

            headerStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            progressBar.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            notesContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            buttonRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        ])

        contentView = effectView
    }

    private func showIndeterminateProgress() {
        progressBar.isHidden = false
        progressBar.isIndeterminate = true
        progressBar.startAnimation(nil)
    }

    private func showDeterminateProgress(_ value: Double) {
        progressBar.isHidden = false
        progressBar.stopAnimation(nil)
        progressBar.isIndeterminate = false
        progressBar.doubleValue = min(max(value, 0.0), 1.0)
    }

    private func hideProgress() {
        progressBar.stopAnimation(nil)
        progressBar.isHidden = true
    }

    private func setNotesVisible(_ visible: Bool, text: String) {
        notesContainer.isHidden = !visible
        notesHeightConstraint.constant = visible ? 148 : 0
        if visible {
            notesTextView.string = text
            notesTextView.scrollToBeginningOfDocument(nil)
        }
        updateWindowHeight(visible ? expandedHeight : compactHeight)
    }

    private func updateWindowHeight(_ targetHeight: CGFloat) {
        guard abs(frame.height - targetHeight) > 0.5 else { return }
        var nextFrame = frame
        let delta = targetHeight - frame.height
        nextFrame.size.width = panelWidth
        nextFrame.size.height = targetHeight
        nextFrame.origin.y -= delta
        setFrame(nextFrame, display: true, animate: isVisible)
    }

    private func configureButtons(
        leftAux: String?,
        secondary: String?,
        primary: String?,
        primaryAction: Selector?,
        primaryAccent: NSColor
    ) {
        if let leftAux {
            leftAuxButton.title = leftAux
            leftAuxButton.attributedTitle = NSAttributedString(
                string: leftAux,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .regular),
                    .foregroundColor: Self.mutedColor
                ]
            )
            leftAuxButton.isHidden = false
        } else {
            leftAuxButton.isHidden = true
        }

        if let secondary {
            secondaryButton.title = secondary
            secondaryButton.isHidden = false
        } else {
            secondaryButton.isHidden = true
        }

        if let primary, let primaryAction {
            primaryButton.title = primary
            primaryButton.action = primaryAction
            primaryButton.bezelColor = primaryAccent
            primaryButton.isHidden = false
        } else {
            primaryButton.isHidden = true
        }
    }

    private func centerOnActiveScreen() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: visible.midX - frame.width / 2,
            y: visible.midY - frame.height / 2 + 40
        )
        setFrameOrigin(origin)
    }

    private static func formattedNotes(for release: GitHubReleaseInfo) -> String {
        if release.releaseNotes.isEmpty {
            return "发布版本：\(release.title)\n暂无详细更新说明。"
        }
        return release.releaseNotes
    }

    private static func formatByteCount(_ bytes: Int64) -> String {
        let mb = Double(max(0, bytes)) / (1024.0 * 1024.0)
        if mb < 1.0 {
            let kb = Double(max(0, bytes)) / 1024.0
            return String(format: "%.0f KB", kb)
        }
        return String(format: "%.1f MB", mb)
    }

    // MARK: - Actions

    @objc private func handleInstallNow() {
        onInstallNow?()
    }

    @objc private func handleCheckAgain() {
        onCheckAgain?()
    }

    @objc private func handleSecondary() {
        if case .updateCompleted = currentState {
            onAcknowledgeCompletion?()
        }
        close()
    }

    @objc private func handleAcknowledgeCompletion() {
        onAcknowledgeCompletion?()
        close()
    }

    @objc private func handleLeftAux() {
        if let version = skipTargetVersion {
            onSkipVersion?(version)
            close()
        } else if let url = auxURL {
            onOpenURL?(url)
        }
    }
}
