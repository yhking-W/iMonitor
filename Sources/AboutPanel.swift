import AppKit
import QuartzCore

/// Frosted-glass "About iMonitor" panel showing version, build, developer info, and quick links.
@MainActor
final class AboutPanel: NSPanel {
    static let repositoryURL = URL(string: "https://github.com/yhking-W/iMonitor")!
    static let developerName = "yhking"

    var onCheckForUpdates: (() -> Void)?

    private let panelWidth: CGFloat = 336
    private let panelHeight: CGFloat = 296

    private static let accentBlue = NSColor(srgbRed: 0.35, green: 0.78, blue: 0.98, alpha: 1.0)
    private static let accentGreen = NSColor(srgbRed: 0.25, green: 0.88, blue: 0.45, alpha: 1.0)
    private static let mutedColor = NSColor(white: 1.0, alpha: 0.58)

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 336, height: 296),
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
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    func present() {
        if !isVisible {
            centerOnActiveScreen()
        }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    private func setupUI() {
        let effectView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight))
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.appearance = NSAppearance(named: .darkAqua)
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1
        effectView.layer?.borderColor = NSColor(white: 1.0, alpha: 0.16).cgColor

        let info = Bundle.main.infoDictionary ?? [:]
        let shortVersion = info["CFBundleShortVersionString"] as? String ?? "1.2.0"
        let buildNumber = info["CFBundleVersion"] as? String ?? "1"

        // App icon
        let iconView = NSImageView()
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 60),
            iconView.heightAnchor.constraint(equalToConstant: 60)
        ])

        // App name
        let nameLabel = NSTextField(labelWithString: "iMonitor")
        nameLabel.font = NSFont.systemFont(ofSize: 18, weight: .bold)
        nameLabel.textColor = .white
        nameLabel.alignment = .center

        // Version badge pill
        let versionPill = NSView()
        versionPill.wantsLayer = true
        versionPill.layer?.backgroundColor = Self.accentGreen.withAlphaComponent(0.16).cgColor
        versionPill.layer?.cornerRadius = 6
        versionPill.layer?.borderWidth = 0.5
        versionPill.layer?.borderColor = Self.accentGreen.withAlphaComponent(0.32).cgColor
        versionPill.translatesAutoresizingMaskIntoConstraints = false

        let versionLabel = NSTextField(labelWithString: "v\(shortVersion) (Build \(buildNumber))")
        versionLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        versionLabel.textColor = Self.accentGreen
        versionLabel.translatesAutoresizingMaskIntoConstraints = false
        versionPill.addSubview(versionLabel)
        NSLayoutConstraint.activate([
            versionLabel.leadingAnchor.constraint(equalTo: versionPill.leadingAnchor, constant: 8),
            versionLabel.trailingAnchor.constraint(equalTo: versionPill.trailingAnchor, constant: -8),
            versionLabel.topAnchor.constraint(equalTo: versionPill.topAnchor, constant: 2.5),
            versionLabel.bottomAnchor.constraint(equalTo: versionPill.bottomAnchor, constant: -2.5)
        ])

        // Tagline
        let taglineLabel = NSTextField(labelWithString: "轻量级原生 macOS 实时流量、CPU 与内存监测工具")
        taglineLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        taglineLabel.textColor = NSColor(white: 0.88, alpha: 0.86)
        taglineLabel.alignment = .center

        // Developer & project info card
        let infoCard = NSView()
        infoCard.wantsLayer = true
        infoCard.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.06).cgColor
        infoCard.layer?.cornerRadius = 8
        infoCard.layer?.borderWidth = 0.5
        infoCard.layer?.borderColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        infoCard.translatesAutoresizingMaskIntoConstraints = false

        let infoStack = NSStackView(views: [
            makeInfoRow(label: "开发者", value: Self.developerName),
            makeInfoRow(label: "运行环境", value: "macOS · \(Self.architectureLabel())"),
            makeInfoRow(label: "开源仓库", value: "yhking-W/iMonitor")
        ])
        infoStack.orientation = .vertical
        infoStack.alignment = .leading
        infoStack.spacing = 6
        infoStack.translatesAutoresizingMaskIntoConstraints = false
        infoCard.addSubview(infoStack)
        NSLayoutConstraint.activate([
            infoStack.leadingAnchor.constraint(equalTo: infoCard.leadingAnchor, constant: 12),
            infoStack.trailingAnchor.constraint(equalTo: infoCard.trailingAnchor, constant: -12),
            infoStack.topAnchor.constraint(equalTo: infoCard.topAnchor, constant: 9),
            infoStack.bottomAnchor.constraint(equalTo: infoCard.bottomAnchor, constant: -9)
        ])
        for sub in infoStack.arrangedSubviews {
            sub.widthAnchor.constraint(equalTo: infoStack.widthAnchor).isActive = true
        }

        // Action buttons
        let repoButton = NSButton(title: "GitHub 仓库", target: self, action: #selector(openGitHubAction))
        repoButton.bezelStyle = .rounded
        repoButton.controlSize = .regular

        let checkUpdateButton = NSButton(title: "检查更新", target: self, action: #selector(checkUpdateAction))
        checkUpdateButton.bezelStyle = .rounded
        checkUpdateButton.controlSize = .regular
        checkUpdateButton.bezelColor = Self.accentBlue

        let buttonRow = NSStackView(views: [repoButton, checkUpdateButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 10

        let rootStack = NSStackView(views: [iconView, nameLabel, versionPill, taglineLabel, infoCard, buttonRow])
        rootStack.orientation = .vertical
        rootStack.alignment = .centerX
        rootStack.spacing = 7
        rootStack.setCustomSpacing(4, after: nameLabel)
        rootStack.setCustomSpacing(8, after: versionPill)
        rootStack.setCustomSpacing(10, after: taglineLabel)
        rootStack.setCustomSpacing(12, after: infoCard)
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        effectView.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 18),
            rootStack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -18),
            rootStack.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 24),
            rootStack.bottomAnchor.constraint(equalTo: effectView.bottomAnchor, constant: -16),
            infoCard.widthAnchor.constraint(equalTo: rootStack.widthAnchor)
        ])

        contentView = effectView
    }

    private func makeInfoRow(label: String, value: String) -> NSView {
        let keyField = NSTextField(labelWithString: label)
        keyField.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        keyField.textColor = Self.mutedColor
        keyField.setContentHuggingPriority(.required, for: .horizontal)

        let valField = NSTextField(labelWithString: value)
        valField.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        valField.textColor = NSColor(white: 0.95, alpha: 0.96)
        valField.alignment = .right
        valField.setContentHuggingPriority(.init(1), for: .horizontal)

        let row = NSStackView(views: [keyField, valField])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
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

    private static func architectureLabel() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        let arch = withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
        if arch == "arm64" {
            return "Apple Silicon (arm64)"
        }
        return arch
    }

    @objc private func openGitHubAction() {
        NSWorkspace.shared.open(Self.repositoryURL)
    }

    @objc private func checkUpdateAction() {
        close()
        onCheckForUpdates?()
    }
}
