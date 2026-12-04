import AppKit
import CryptoKit
import Foundation

/// Frequency for automatic background update checks.
enum UpdateFrequency: String, CaseIterable, Sendable {
    case monthly
    case yearly

    var displayTitle: String {
        switch self {
        case .monthly: return "每月一次"
        case .yearly: return "每年一次"
        }
    }

    var intervalSeconds: TimeInterval {
        switch self {
        case .monthly: return 30 * 24 * 60 * 60
        case .yearly: return 365 * 24 * 60 * 60
        }
    }
}

/// Persisted auto-update preferences and history.
struct UpdateSettings: Equatable, Sendable {
    var isAutoCheckEnabled: Bool = true
    var frequency: UpdateFrequency = .monthly
    var lastCheckDate: Date? = nil
    var skippedVersion: String? = nil
}

/// Semantic version parser and comparator (supports `v1.2.3`, `1.2`, etc.).
struct SemanticVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int

    var description: String { "\(major).\(minor).\(patch)" }

    init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    init?(parsing raw: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        if let dashIndex = cleaned.firstIndex(of: "-") {
            cleaned = String(cleaned[..<dashIndex])
        }
        if let plusIndex = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plusIndex])
        }

        let parts = cleaned.split(separator: ".")
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        guard let major = Int(parts[0]), major >= 0 else { return nil }
        let minor = parts.count >= 2 ? Int(parts[1]) : 0
        let patch = parts.count >= 3 ? Int(parts[2]) : 0
        guard let minor, minor >= 0, let patch, patch >= 0 else { return nil }

        self.major = major
        self.minor = minor
        self.patch = patch
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

/// Parsed metadata for a formal GitHub Release.
struct GitHubReleaseInfo: Equatable, Sendable {
    let tagName: String
    let version: SemanticVersion
    let title: String
    let releaseNotes: String
    let htmlURL: URL
    let assetName: String
    let downloadURL: URL
    let expectedSHA256: String?
    let assetSizeBytes: Int64

    var displayVersion: String { version.description }
}

/// Information persisted right before self-update relaunch so the new version can display a one-time completion notice.
struct UpdateCompletionNotice: Equatable, Sendable {
    let fromVersion: String
    let toVersion: String
    let releaseNotes: String
}

/// Lifecycle state of the in-app auto-updater.
enum UpdateState: Equatable, Sendable {
    case idle
    case checking(isManual: Bool)
    case upToDate(currentVersion: String)
    case downloading(release: GitHubReleaseInfo, progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case verifying(release: GitHubReleaseInfo)
    case readyToInstall(release: GitHubReleaseInfo, stagedAppURL: URL)
    case installing(release: GitHubReleaseInfo)
    case updateCompleted(UpdateCompletionNotice)
    case failed(message: String, releaseURL: URL?)

    var readyRelease: GitHubReleaseInfo? {
        if case let .readyToInstall(release, _) = self { return release }
        return nil
    }
}

enum UpdateSettingsStore {
    private static let autoEnabledKey = "UpdateAutoCheckEnabled"
    private static let frequencyKey = "UpdateCheckFrequency"
    private static let lastCheckKey = "UpdateLastCheckTimestamp"
    private static let skippedVersionKey = "UpdateSkippedVersion"
    private static let pendingFromVersionKey = "UpdatePendingFromVersion"
    private static let pendingToVersionKey = "UpdatePendingToVersion"
    private static let pendingReleaseNotesKey = "UpdatePendingReleaseNotes"

    static func load() -> UpdateSettings {
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: autoEnabledKey) as? Bool ?? true
        let freqRaw = defaults.string(forKey: frequencyKey)
        let freq = freqRaw.flatMap(UpdateFrequency.init(rawValue:)) ?? .monthly
        let lastCheck: Date?
        if defaults.object(forKey: lastCheckKey) != nil {
            lastCheck = Date(timeIntervalSince1970: defaults.double(forKey: lastCheckKey))
        } else {
            lastCheck = nil
        }
        let skipped = defaults.string(forKey: skippedVersionKey)
        return UpdateSettings(
            isAutoCheckEnabled: enabled,
            frequency: freq,
            lastCheckDate: lastCheck,
            skippedVersion: skipped
        )
    }

    static func save(_ settings: UpdateSettings) {
        let defaults = UserDefaults.standard
        defaults.set(settings.isAutoCheckEnabled, forKey: autoEnabledKey)
        defaults.set(settings.frequency.rawValue, forKey: frequencyKey)
        if let date = settings.lastCheckDate {
            defaults.set(date.timeIntervalSince1970, forKey: lastCheckKey)
        } else {
            defaults.removeObject(forKey: lastCheckKey)
        }
        if let skipped = settings.skippedVersion, !skipped.isEmpty {
            defaults.set(skipped, forKey: skippedVersionKey)
        } else {
            defaults.removeObject(forKey: skippedVersionKey)
        }
    }

    static func savePendingCompletion(_ notice: UpdateCompletionNotice) {
        let defaults = UserDefaults.standard
        defaults.set(notice.fromVersion, forKey: pendingFromVersionKey)
        defaults.set(notice.toVersion, forKey: pendingToVersionKey)
        defaults.set(notice.releaseNotes, forKey: pendingReleaseNotesKey)
        defaults.synchronize()
    }

    static func consumePendingCompletion() -> UpdateCompletionNotice? {
        let defaults = UserDefaults.standard
        defer { clearPendingCompletion() }
        guard let fromVer = defaults.string(forKey: pendingFromVersionKey),
              let toVer = defaults.string(forKey: pendingToVersionKey),
              !fromVer.isEmpty, !toVer.isEmpty else {
            return nil
        }
        let notes = defaults.string(forKey: pendingReleaseNotesKey) ?? ""
        return UpdateCompletionNotice(fromVersion: fromVer, toVersion: toVer, releaseNotes: notes)
    }

    static func clearPendingCompletion() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: pendingFromVersionKey)
        defaults.removeObject(forKey: pendingToVersionKey)
        defaults.removeObject(forKey: pendingReleaseNotesKey)
    }
}

/// Pure native self-updater backed by GitHub Releases API (`yhking-W/iMonitor`).
/// Supports scheduled background checks (monthly/yearly), silent background download + verification,
/// and atomic in-place `.app` replacement with automatic rollback and relaunch.
@MainActor
final class UpdateManager {
    nonisolated static let repoOwner = "yhking-W"
    nonisolated static let repoName = "iMonitor"
    nonisolated static let expectedBundleIdentifier = "com.local.iMonitor"
    nonisolated static let releasesPageURL = URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases")!
    nonisolated static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!

    var onStateChange: ((UpdateState) -> Void)?
    var onReadyToInstallFromBackground: ((GitHubReleaseInfo) -> Void)?
    var onUpdateCompleted: ((UpdateCompletionNotice) -> Void)?

    private(set) var settings: UpdateSettings = UpdateSettingsStore.load()
    private(set) var state: UpdateState = .idle {
        didSet {
            if oldValue != state {
                onStateChange?(state)
            }
        }
    }

    let currentVersionString: String
    let currentVersion: SemanticVersion

    private var startupTimer: Timer?
    private var completionNoticeTimer: Timer?
    private var periodicTimer: Timer?
    private var activeCheckTask: Task<Void, Never>?
    private var activeDownloadCoordinator: DownloadCoordinator?
    private var currentFlowIsManual = false

    init() {
        let raw = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
        self.currentVersionString = raw
        self.currentVersion = SemanticVersion(parsing: raw) ?? SemanticVersion(major: 1, minor: 1, patch: 0)
    }

    // MARK: - Lifecycle & Scheduling

    func start() {
        cleanupObsoleteStagedUpdates()
        checkPendingUpdateCompletion()

        // Slight startup delay keeps app launch instantaneous and avoids blocking initial rendering.
        startupTimer?.invalidate()
        let startup = Timer(timeInterval: 5.0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.checkIfDue()
            }
        }
        startup.tolerance = 1.0
        RunLoop.main.add(startup, forMode: .common)
        startupTimer = startup

        // Low-frequency 6-hour heartbeat handles Macs that stay awake for weeks without restarting.
        periodicTimer?.invalidate()
        let periodic = Timer(timeInterval: 6 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkIfDue()
            }
        }
        periodic.tolerance = 600
        RunLoop.main.add(periodic, forMode: .common)
        periodicTimer = periodic
    }

    func stop() {
        startupTimer?.invalidate()
        startupTimer = nil
        completionNoticeTimer?.invalidate()
        completionNoticeTimer = nil
        periodicTimer?.invalidate()
        periodicTimer = nil
        activeCheckTask?.cancel()
        activeCheckTask = nil
        activeDownloadCoordinator?.cancel()
        activeDownloadCoordinator = nil
    }

    func acknowledgeUpdateCompletion() {
        if case .updateCompleted = state {
            state = .idle
        }
    }

    /// Checks whether a pending completion marker was recorded before self-update relaunch
    /// and matches the newly launched version.
    nonisolated static func matchesCompletedUpdate(
        notice: UpdateCompletionNotice,
        currentVersion: SemanticVersion,
        currentVersionString: String
    ) -> Bool {
        guard currentVersionString != notice.fromVersion,
              let target = SemanticVersion(parsing: notice.toVersion) else {
            return false
        }
        return currentVersion >= target
    }

    private func checkPendingUpdateCompletion() {
        guard let pending = UpdateSettingsStore.consumePendingCompletion() else { return }
        guard Self.matchesCompletedUpdate(
            notice: pending,
            currentVersion: currentVersion,
            currentVersionString: currentVersionString
        ) else { return }

        completionNoticeTimer?.invalidate()
        let timer = Timer(timeInterval: 0.6, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.state = .updateCompleted(pending)
                self.onUpdateCompleted?(pending)
            }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        completionNoticeTimer = timer
    }

    func setAutoCheckEnabled(_ enabled: Bool) {
        guard settings.isAutoCheckEnabled != enabled else { return }
        settings.isAutoCheckEnabled = enabled
        UpdateSettingsStore.save(settings)
        if enabled {
            checkIfDue()
        }
    }

    func setFrequency(_ frequency: UpdateFrequency) {
        guard settings.frequency != frequency else { return }
        settings.frequency = frequency
        UpdateSettingsStore.save(settings)
        if settings.isAutoCheckEnabled {
            checkIfDue()
        }
    }

    func skipVersion(_ version: String) {
        settings.skippedVersion = version
        UpdateSettingsStore.save(settings)
        if case let .readyToInstall(release, _) = state, release.displayVersion == version {
            state = .idle
        }
    }

    func isCheckDue(now: Date = Date()) -> Bool {
        Self.isCheckDue(settings: settings, now: now)
    }

    nonisolated static func isCheckDue(settings: UpdateSettings, now: Date = Date()) -> Bool {
        guard settings.isAutoCheckEnabled else { return false }
        guard let lastCheck = settings.lastCheckDate else { return true }
        return now.timeIntervalSince(lastCheck) >= settings.frequency.intervalSeconds
    }

    private func checkIfDue() {
        guard isCheckDue() else { return }
        checkForUpdates(manual: false)
    }

    // MARK: - Check & Download Flow

    func checkForUpdates(manual: Bool) {
        // Avoid interrupting an active install or duplicate concurrent check/download.
        switch state {
        case .installing:
            return
        case .checking, .downloading, .verifying:
            if manual {
                currentFlowIsManual = true
            }
            return
        case let .readyToInstall(release, stagedURL):
            if manual, FileManager.default.fileExists(atPath: stagedURL.path) {
                onStateChange?(.readyToInstall(release: release, stagedAppURL: stagedURL))
                return
            }
            if !manual {
                return
            }
        case .idle, .upToDate, .updateCompleted, .failed:
            break
        }

        currentFlowIsManual = manual
        state = .checking(isManual: manual)

        let currentVer = currentVersion
        let currentVerStr = currentVersionString
        let skipped = settings.skippedVersion
        let arch = Self.currentArchitecture()

        activeCheckTask?.cancel()
        activeCheckTask = Task { [weak self] in
            do {
                let release = try await Self.fetchLatestGitHubRelease(
                    currentVersion: currentVerStr,
                    architecture: arch
                )
                guard !Task.isCancelled, let self else { return }

                // Record check timestamp upon any successful API response.
                self.settings.lastCheckDate = Date()
                UpdateSettingsStore.save(self.settings)

                guard release.version > currentVer else {
                    if self.currentFlowIsManual {
                        self.state = .upToDate(currentVersion: currentVerStr)
                    } else {
                        self.state = .idle
                    }
                    return
                }

                // Respect previously skipped version during automatic background checks only.
                if !self.currentFlowIsManual, skipped == release.displayVersion {
                    self.state = .idle
                    return
                }

                // Reuse already verified staged `.app` if present on disk.
                let cachedStagedApp = Self.stagedAppURL(for: release.displayVersion)
                if FileManager.default.fileExists(atPath: cachedStagedApp.path),
                   (try? await Self.verifyStagedApp(at: cachedStagedApp, expectedVersion: release.version)) != nil {
                    self.state = .readyToInstall(release: release, stagedAppURL: cachedStagedApp)
                    if !self.currentFlowIsManual {
                        self.onReadyToInstallFromBackground?(release)
                    }
                    return
                }

                self.startDownload(for: release)
            } catch {
                guard !Task.isCancelled, let self else { return }
                if self.currentFlowIsManual {
                    self.state = .failed(
                        message: Self.friendlyErrorMessage(error),
                        releaseURL: Self.releasesPageURL
                    )
                } else {
                    // Silent failure during scheduled background check; will retry on next heartbeat.
                    self.state = .idle
                }
            }
        }
    }

    private func startDownload(for release: GitHubReleaseInfo) {
        activeDownloadCoordinator?.cancel()
        state = .downloading(release: release, progress: 0, receivedBytes: 0, totalBytes: release.assetSizeBytes)

        let coordinator = DownloadCoordinator(
            url: release.downloadURL,
            userAgent: "iMonitor/\(currentVersionString)",
            onProgress: { [weak self] received, expectedTotal in
                Task { @MainActor in
                    guard let self else { return }
                    let total = expectedTotal > 0 ? expectedTotal : release.assetSizeBytes
                    let ratio = total > 0 ? min(max(Double(received) / Double(total), 0.0), 1.0) : 0.0
                    self.state = .downloading(
                        release: release,
                        progress: ratio,
                        receivedBytes: received,
                        totalBytes: total
                    )
                }
            },
            onFinished: { [weak self] result in
                Task { @MainActor in
                    guard let self else { return }
                    self.activeDownloadCoordinator = nil
                    switch result {
                    case let .success(tempZipURL):
                        self.verifyAndStageDownloadedZip(tempZipURL, for: release)
                    case let .failure(error):
                        if self.currentFlowIsManual {
                            self.state = .failed(
                                message: Self.friendlyErrorMessage(error),
                                releaseURL: release.htmlURL
                            )
                        } else {
                            self.state = .idle
                        }
                    }
                }
            }
        )
        activeDownloadCoordinator = coordinator
        coordinator.start()
    }

    private func verifyAndStageDownloadedZip(_ zipURL: URL, for release: GitHubReleaseInfo) {
        state = .verifying(release: release)
        Task { [weak self] in
            do {
                let stagedAppURL = try await Self.extractAndVerifyArchive(zipURL: zipURL, release: release)
                guard let self else { return }
                self.state = .readyToInstall(release: release, stagedAppURL: stagedAppURL)
                if !self.currentFlowIsManual {
                    self.onReadyToInstallFromBackground?(release)
                }
            } catch {
                try? FileManager.default.removeItem(at: zipURL)
                guard let self else { return }
                if self.currentFlowIsManual {
                    self.state = .failed(
                        message: Self.friendlyErrorMessage(error),
                        releaseURL: release.htmlURL
                    )
                } else {
                    self.state = .idle
                }
            }
        }
    }

    // MARK: - In-Place Atomic Installation & Relaunch

    func installReadyUpdateAndRelaunch() {
        guard case let .readyToInstall(release, stagedAppURL) = state else { return }

        guard FileManager.default.fileExists(atPath: stagedAppURL.path) else {
            state = .failed(message: "已下载的安装包已失效，请重新检查更新。", releaseURL: release.htmlURL)
            return
        }

        let targetAppURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard targetAppURL.pathExtension == "app" else {
            state = .failed(message: "当前未以 .app 应用包方式运行，无法原地更新。", releaseURL: release.htmlURL)
            return
        }

        state = .installing(release: release)

        let pid = ProcessInfo.processInfo.processIdentifier
        let parentDir = targetAppURL.deletingLastPathComponent()
        let isWritable = FileManager.default.isWritableFile(atPath: targetAppURL.path)
            && FileManager.default.isWritableFile(atPath: parentDir.path)

        let pendingNotice = UpdateCompletionNotice(
            fromVersion: currentVersionString,
            toVersion: release.displayVersion,
            releaseNotes: release.releaseNotes
        )

        do {
            let scriptURL = try Self.writeUpdaterScript()
            if isWritable {
                UpdateSettingsStore.savePendingCompletion(pendingNotice)
                try Self.launchDirectUpdater(
                    scriptURL: scriptURL,
                    oldPID: pid,
                    targetAppURL: targetAppURL,
                    stagedAppURL: stagedAppURL
                )
                NSApp.terminate(nil)
            } else {
                // Request administrator privileges via native macOS auth dialog off the main thread.
                Task { [weak self] in
                    let result = await Self.launchPrivilegedUpdater(
                        scriptURL: scriptURL,
                        oldPID: pid,
                        targetAppURL: targetAppURL,
                        stagedAppURL: stagedAppURL
                    )
                    guard let self else { return }
                    switch result {
                    case .success:
                        UpdateSettingsStore.savePendingCompletion(pendingNotice)
                        NSApp.terminate(nil)
                    case let .failure(error):
                        UpdateSettingsStore.clearPendingCompletion()
                        if case UpdateError.authorizationCancelled = error {
                            self.state = .readyToInstall(release: release, stagedAppURL: stagedAppURL)
                        } else {
                            self.state = .failed(
                                message: Self.friendlyErrorMessage(error),
                                releaseURL: release.htmlURL
                            )
                        }
                    }
                }
            }
        } catch {
            UpdateSettingsStore.clearPendingCompletion()
            state = .failed(
                message: Self.friendlyErrorMessage(error),
                releaseURL: release.htmlURL
            )
        }
    }

    // MARK: - GitHub API Parsing & Integrity Verification (Nonisolated, Pure & Testable)

    enum UpdateError: LocalizedError, Sendable {
        case invalidHTTPResponse(Int)
        case invalidReleasePayload
        case missingCompatibleAsset
        case sha256Mismatch(expected: String, actual: String)
        case extractionFailed
        case missingAppBundleInArchive
        case invalidBundleIdentifier(String)
        case invalidAppVersion
        case codeSignatureInvalid
        case authorizationCancelled
        case privilegedInstallFailed(String)

        var errorDescription: String? {
            switch self {
            case let .invalidHTTPResponse(code):
                return code == 403 ? "GitHub API 访问频率受限，请稍后再试。" : "检查更新失败（HTTP \(code)）。"
            case .invalidReleasePayload:
                return "无法解析 GitHub Release 版本信息。"
            case .missingCompatibleAsset:
                return "最新版本未找到适配当前芯片架构的 ZIP 安装包。"
            case .sha256Mismatch:
                return "安装包 SHA-256 完整性校验失败，已中止安装。"
            case .extractionFailed:
                return "解压更新包失败，请重试。"
            case .missingAppBundleInArchive:
                return "更新包中未找到 iMonitor.app。"
            case let .invalidBundleIdentifier(id):
                return "安装包标识不匹配（\(id)），已拒绝安装。"
            case .invalidAppVersion:
                return "安装包版本号校验失败。"
            case .codeSignatureInvalid:
                return "安装包代码签名校验失败，已拒绝安装。"
            case .authorizationCancelled:
                return "已取消管理员授权。"
            case let .privilegedInstallFailed(detail):
                return "提权安装失败：\(detail)"
            }
        }
    }

    private struct GitHubReleaseDTO: Decodable {
        struct AssetDTO: Decodable {
            let name: String
            let browser_download_url: String
            let size: Int64
            let digest: String?
        }

        let tag_name: String
        let name: String?
        let body: String?
        let html_url: String
        let draft: Bool
        let prerelease: Bool
        let assets: [AssetDTO]
    }

    nonisolated static func parseGitHubReleaseJSON(
        _ data: Data,
        architecture: String = "arm64"
    ) throws -> GitHubReleaseInfo {
        let dto: GitHubReleaseDTO
        do {
            dto = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
        } catch {
            throw UpdateError.invalidReleasePayload
        }

        guard !dto.draft, !dto.prerelease,
              let version = SemanticVersion(parsing: dto.tag_name),
              let htmlURL = URL(string: dto.html_url) else {
            throw UpdateError.invalidReleasePayload
        }

        let zipAssets = dto.assets.filter { $0.name.lowercased().hasSuffix(".zip") }
        let selectedAsset = zipAssets.first(where: { $0.name.lowercased().contains(architecture.lowercased()) })
            ?? zipAssets.first(where: { $0.name.lowercased().contains("universal") })
            ?? zipAssets.first

        guard let asset = selectedAsset,
              let downloadURL = URL(string: asset.browser_download_url) else {
            throw UpdateError.missingCompatibleAsset
        }

        let notes = (dto.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let digestSHA = parseSHA256Digest(asset.digest)
            ?? extractSHA256FromNotes(notes, assetName: asset.name)

        let title = (dto.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "iMonitor v\(version.description)"

        return GitHubReleaseInfo(
            tagName: dto.tag_name,
            version: version,
            title: title,
            releaseNotes: notes,
            htmlURL: htmlURL,
            assetName: asset.name,
            downloadURL: downloadURL,
            expectedSHA256: digestSHA,
            assetSizeBytes: asset.size
        )
    }

    nonisolated static func parseSHA256Digest(_ raw: String?) -> String? {
        guard var raw else { return nil }
        raw = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if raw.hasPrefix("sha256:") {
            raw = String(raw.dropFirst("sha256:".count))
        }
        guard raw.count == 64, raw.allSatisfy({ $0.isHexDigit }) else { return nil }
        return raw
    }

    nonisolated static func extractSHA256FromNotes(_ notes: String, assetName: String) -> String? {
        for rawLine in notes.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard line.contains(assetName) else { continue }
            // Look for any 64-character hex digest on the same line as the asset filename.
            let tokens = line.components(separatedBy: CharacterSet(charactersIn: " `:,;()[]\"'\t"))
            for token in tokens {
                let lower = token.lowercased()
                if lower.count == 64, lower.allSatisfy({ $0.isHexDigit }) {
                    return lower
                }
            }
        }
        return nil
    }

    nonisolated static func computeSHA256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 65_536)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func fetchLatestGitHubRelease(
        currentVersion: String,
        architecture: String
    ) async throws -> GitHubReleaseInfo {
        var request = URLRequest(url: latestReleaseAPIURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("iMonitor/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidReleasePayload
        }
        guard http.statusCode == 200 else {
            throw UpdateError.invalidHTTPResponse(http.statusCode)
        }
        return try parseGitHubReleaseJSON(data, architecture: architecture)
    }

    nonisolated private static func updatesCacheRoot() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent(expectedBundleIdentifier, isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
    }

    nonisolated private static func stagingDirectory(for version: String) -> URL {
        updatesCacheRoot().appendingPathComponent("v\(version)", isDirectory: true)
    }

    nonisolated private static func stagedAppURL(for version: String) -> URL {
        stagingDirectory(for: version).appendingPathComponent("iMonitor.app", isDirectory: true)
    }

    private func cleanupObsoleteStagedUpdates() {
        let root = Self.updatesCacheRoot()
        let current = currentVersion
        DispatchQueue.global(qos: .utility).async {
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil
            ) else { return }

            for item in items {
                if let ver = SemanticVersion(parsing: item.lastPathComponent), ver <= current {
                    try? FileManager.default.removeItem(at: item)
                }
            }
        }
    }

    nonisolated private static func extractAndVerifyArchive(
        zipURL: URL,
        release: GitHubReleaseInfo
    ) async throws -> URL {
        try await Task.detached(priority: .utility) {
            defer { try? FileManager.default.removeItem(at: zipURL) }

            // 1. Verify SHA-256 digest if provided by GitHub API or release notes.
            if let expected = release.expectedSHA256 {
                let actual = try computeSHA256(of: zipURL)
                guard actual.lowercased() == expected.lowercased() else {
                    throw UpdateError.sha256Mismatch(expected: expected, actual: actual)
                }
            }

            // 2. Prepare clean staging directory for this version.
            let stageDir = stagingDirectory(for: release.displayVersion)
            let fm = FileManager.default
            if fm.fileExists(atPath: stageDir.path) {
                try fm.removeItem(at: stageDir)
            }
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)

            // 3. Extract ZIP via macOS ditto (preserves resource forks, symlinks, and bundle metadata).
            let extractOK = runProcess("/usr/bin/ditto", arguments: ["-xk", zipURL.path, stageDir.path])
            guard extractOK else {
                try? fm.removeItem(at: stageDir)
                throw UpdateError.extractionFailed
            }

            // 4. Locate extracted iMonitor.app.
            let directApp = stageDir.appendingPathComponent("iMonitor.app", isDirectory: true)
            let extractedApp: URL
            if fm.fileExists(atPath: directApp.path) {
                extractedApp = directApp
            } else if let found = findAppBundle(in: stageDir) {
                try fm.moveItem(at: found, to: directApp)
                extractedApp = directApp
            } else {
                try? fm.removeItem(at: stageDir)
                throw UpdateError.missingAppBundleInArchive
            }

            // 5. Remove quarantine xattrs before verification & launch.
            _ = runProcess("/usr/bin/xattr", arguments: ["-cr", extractedApp.path])

            // 6. Verify bundle ID, version, executable, and code signature.
            do {
                try verifyStagedAppSync(at: extractedApp, expectedVersion: release.version)
            } catch {
                try? fm.removeItem(at: stageDir)
                throw error
            }

            return extractedApp
        }.value
    }

    nonisolated private static func verifyStagedApp(
        at appURL: URL,
        expectedVersion: SemanticVersion
    ) async throws {
        try await Task.detached(priority: .utility) {
            try verifyStagedAppSync(at: appURL, expectedVersion: expectedVersion)
        }.value
    }

    nonisolated private static func verifyStagedAppSync(
        at appURL: URL,
        expectedVersion: SemanticVersion
    ) throws {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            throw UpdateError.invalidAppVersion
        }

        let bundleID = plist["CFBundleIdentifier"] as? String ?? ""
        guard bundleID == expectedBundleIdentifier else {
            throw UpdateError.invalidBundleIdentifier(bundleID)
        }

        guard let shortVerStr = plist["CFBundleShortVersionString"] as? String,
              let parsedVer = SemanticVersion(parsing: shortVerStr),
              parsedVer >= expectedVersion else {
            throw UpdateError.invalidAppVersion
        }

        let execName = plist["CFBundleExecutable"] as? String ?? "iMonitor"
        let execURL = appURL.appendingPathComponent("Contents/MacOS/\(execName)")
        guard FileManager.default.isExecutableFile(atPath: execURL.path) else {
            throw UpdateError.missingAppBundleInArchive
        }

        guard runProcess("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path]) else {
            throw UpdateError.codeSignatureInvalid
        }
    }

    nonisolated private static func findAppBundle(in directory: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        for case let url as URL in enumerator {
            if url.pathExtension == "app" {
                return url
            }
        }
        return nil
    }

    // MARK: - Updater Helper Script & Launchers

    nonisolated private static func writeUpdaterScript() throws -> URL {
        let script = """
        #!/bin/sh
        set -eu

        OLD_PID="$1"
        TARGET_APP="$2"
        STAGED_APP="$3"
        BACKUP_APP="${TARGET_APP}.backup.$$"

        i=0
        while kill -0 "$OLD_PID" 2>/dev/null && [ "$i" -lt 150 ]; do
            sleep 0.1
            i=$((i + 1))
        done

        rm -rf "$BACKUP_APP"
        mv "$TARGET_APP" "$BACKUP_APP"
        if ! mv "$STAGED_APP" "$TARGET_APP"; then
            mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
            exit 1
        fi

        /usr/bin/xattr -cr "$TARGET_APP" 2>/dev/null || true
        /usr/bin/touch "$TARGET_APP" 2>/dev/null || true
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET_APP" 2>/dev/null || true

        if /usr/bin/open -n "$TARGET_APP"; then
            rm -rf "$BACKUP_APP"
        else
            rm -rf "$TARGET_APP" 2>/dev/null || true
            mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
            /usr/bin/open -n "$TARGET_APP" 2>/dev/null || true
            exit 1
        fi

        rm -rf "$(dirname "$STAGED_APP")" 2>/dev/null || true
        rm -f "$0" 2>/dev/null || true
        """

        let scriptURL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("imonitor-updater-\(UUID().uuidString).sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    nonisolated private static func launchDirectUpdater(
        scriptURL: URL,
        oldPID: Int32,
        targetAppURL: URL,
        stagedAppURL: URL
    ) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [scriptURL.path, "\(oldPID)", targetAppURL.path, stagedAppURL.path]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
    }

    nonisolated private static func launchPrivilegedUpdater(
        scriptURL: URL,
        oldPID: Int32,
        targetAppURL: URL,
        stagedAppURL: URL
    ) async -> Result<Void, Error> {
        await Task.detached(priority: .userInitiated) {
            let shellCmd = "nohup /bin/sh \(shellQuote(scriptURL.path)) \(oldPID) \(shellQuote(targetAppURL.path)) \(shellQuote(stagedAppURL.path)) >/tmp/imonitor-update.log 2>&1 </dev/null &"
            let escapedForAppleScript = shellCmd
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let appleScript = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"

            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            task.arguments = ["-e", appleScript]
            let stderrPipe = Pipe()
            task.standardOutput = FileHandle.nullDevice
            task.standardError = stderrPipe

            do {
                try task.run()
            } catch {
                return .failure(error)
            }

            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()

            if task.terminationStatus == 0 {
                return .success(())
            }

            let errText = String(data: errData, encoding: .utf8) ?? ""
            if errText.contains("-128") || errText.localizedCaseInsensitiveContains("cancel") || errText.contains("取消") {
                return .failure(UpdateError.authorizationCancelled)
            }
            return .failure(UpdateError.privilegedInstallFailed(errText.trimmingCharacters(in: .whitespacesAndNewlines)))
        }.value
    }

    nonisolated private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated private static func runProcess(_ path: String, arguments: [String]) -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch {
            return false
        }
    }

    nonisolated private static func currentArchitecture() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }

    nonisolated private static func friendlyErrorMessage(_ error: Error) -> String {
        if let updateError = error as? UpdateError, let desc = updateError.errorDescription {
            return desc
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "网络连接不可用，无法连接 GitHub。"
            case .timedOut:
                return "连接 GitHub 超时，请检查网络或代理设置。"
            default:
                return "网络请求失败：\(urlError.localizedDescription)"
            }
        }
        return error.localizedDescription
    }
}

/// Bridges `URLSessionDownloadDelegate` progress & completion callbacks safely for Swift 6 concurrency.
private final class DownloadCoordinator: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let url: URL
    private let userAgent: String
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let onFinished: @Sendable (Result<URL, Error>) -> Void

    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var didComplete = false
    private let lock = NSLock()

    init(
        url: URL,
        userAgent: String,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        onFinished: @escaping @Sendable (Result<URL, Error>) -> Void
    ) {
        self.url = url
        self.userAgent = userAgent
        self.onProgress = onProgress
        self.onFinished = onFinished
    }

    func start() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session

        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        self.downloadTask = task
        task.resume()
    }

    func cancel() {
        lock.lock()
        let alreadyDone = didComplete
        didComplete = true
        lock.unlock()
        if !alreadyDone {
            downloadTask?.cancel()
            session?.invalidateAndCancel()
        }
    }

    private func finishOnce(_ result: Result<URL, Error>) {
        lock.lock()
        guard !didComplete else {
            lock.unlock()
            return
        }
        didComplete = true
        lock.unlock()
        session?.finishTasksAndInvalidate()
        onFinished(result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
            finishOnce(.failure(UpdateManager.UpdateError.invalidHTTPResponse(http.statusCode)))
            return
        }

        // Move downloaded file out of URLSession's ephemeral temp location immediately before delegate returns.
        let preservedURL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("imonitor-download-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: preservedURL)
            finishOnce(.success(preservedURL))
        } catch {
            finishOnce(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finishOnce(.failure(error))
        }
    }
}
