import Foundation
import CryptoKit

public enum AutoUpdateWindow: String, Codable, CaseIterable, Sendable, Identifiable {
    case anytime = "anytime"
    case h00_02 = "00-02", h01_03 = "01-03", h02_04 = "02-04", h03_05 = "03-05"
    case h04_06 = "04-06", h05_07 = "05-07", h06_08 = "06-08", h07_09 = "07-09"
    case h08_10 = "08-10", h09_11 = "09-11", h10_12 = "10-12", h11_13 = "11-13"
    case h12_14 = "12-14", h13_15 = "13-15", h14_16 = "14-16", h15_17 = "15-17"
    case h16_18 = "16-18", h17_19 = "17-19", h18_20 = "18-20", h19_21 = "19-21"
    case h20_22 = "20-22", h21_23 = "21-23", h22_24 = "22-24"

    public var id: Self { self }

    public var startHour: Int? {
        guard self != .anytime else { return nil }
        return Int(rawValue.prefix(2))
    }

    public var title: String {
        guard let start = startHour else { return "不限时段（空闲时更新）" }
        let end = start + 2
        return String(format: "每天 %02d:00-%02d:00", start, end)
    }

    public func contains(date: Date, timeZone: TimeZone = .current) -> Bool {
        guard let start = startHour else { return true }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = calendar.component(.hour, from: date)
        return hour >= start && hour < start + 2
    }
}

public struct AppReleaseInfo: Equatable, Sendable {
    public let version: String
    public let tagName: String
    public let dmgURL: URL
    public let sha256URL: URL
    public let dmgFileName: String
    public let expectedBytes: Int64?
    public let htmlURL: URL
    public let releaseNotes: String?

    public init(
        version: String,
        tagName: String,
        dmgURL: URL,
        sha256URL: URL,
        dmgFileName: String,
        expectedBytes: Int64? = nil,
        htmlURL: URL,
        releaseNotes: String? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.dmgURL = dmgURL
        self.sha256URL = sha256URL
        self.dmgFileName = dmgFileName
        self.expectedBytes = expectedBytes
        self.htmlURL = htmlURL
        self.releaseNotes = releaseNotes
    }
}

public struct AppUpdateDiscovery: Sendable {
    public let release: AppReleaseInfo?
    public let apiBlockedUntil: Date?

    public init(release: AppReleaseInfo?, apiBlockedUntil: Date?) {
        self.release = release
        self.apiBlockedUntil = apiBlockedUntil
    }
}

public struct AppUpdateDiscoveryError: LocalizedError, Sendable {
    public let message: String
    public let apiBlockedUntil: Date?

    public init(message: String, apiBlockedUntil: Date?) {
        self.message = message
        self.apiBlockedUntil = apiBlockedUntil
    }

    public var errorDescription: String? { message }
}

public struct StagedAppUpdate: Equatable, Sendable {
    public let release: AppReleaseInfo
    public let stagedAppURL: URL
    public let verifiedSHA256: String
    public let downloadedAt: Date

    public init(release: AppReleaseInfo, stagedAppURL: URL, verifiedSHA256: String, downloadedAt: Date = Date()) {
        self.release = release
        self.stagedAppURL = stagedAppURL
        self.verifiedSHA256 = verifiedSHA256
        self.downloadedAt = downloadedAt
    }
}

public enum AppUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case available(AppReleaseInfo)
    case downloading(release: AppReleaseInfo, fraction: Double?, detail: String)
    case readyToInstall(StagedAppUpdate)
    case installing(version: String)
    case failed(String)
}

public enum AutoUpdatePolicy {
    public static let requiredIdleSeconds: TimeInterval = 10 * 60

    public static func shouldAutoInstall(
        enabled: Bool,
        preview: Bool,
        canSave: Bool,
        hasStagedUpdate: Bool,
        idleSeconds: TimeInterval,
        hasActiveTasks: Bool,
        window: AutoUpdateWindow,
        installTargetEligible: Bool,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> Bool {
        guard enabled, !preview, canSave, hasStagedUpdate, !hasActiveTasks, installTargetEligible else {
            return false
        }
        guard idleSeconds.isFinite, idleSeconds >= requiredIdleSeconds else {
            return false
        }
        return window.contains(date: now, timeZone: timeZone)
    }
}

public enum AppUpdater {
    public static let expectedBundleIdentifier = "io.github.liuxie066.Lynx"
    public static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/liuxie066/Lynx/releases/latest")!
    public static let releasesPageURL = URL(string: "https://github.com/liuxie066/Lynx/releases")!

    public static func isAllowedOfficialDownloadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return host == "github.com" || host == "api.github.com" || host.hasSuffix(".githubusercontent.com")
    }

    public static func normalizedVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    public static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        let cleanCandidate = normalizedVersion(candidate)
        let cleanCurrent = normalizedVersion(current)
        // Only promote stable numeric versions (reject prerelease suffixes like -rc.1 as auto-update targets).
        guard !cleanCandidate.contains("-"), !cleanCandidate.isEmpty else { return false }
        let currentBase = cleanCurrent.split(separator: "-", maxSplits: 1).first.map(String.init) ?? cleanCurrent
        let candidateParts = cleanCandidate.split(separator: ".").compactMap { Int($0) }
        let currentParts = currentBase.split(separator: ".").compactMap { Int($0) }
        guard !candidateParts.isEmpty, candidateParts.count == cleanCandidate.split(separator: ".").count,
              !currentParts.isEmpty else {
            return false
        }
        let maxCount = max(candidateParts.count, currentParts.count)
        for index in 0..<maxCount {
            let lhs = index < candidateParts.count ? candidateParts[index] : 0
            let rhs = index < currentParts.count ? currentParts[index] : 0
            if lhs != rhs { return lhs > rhs }
        }
        // Same numeric base: a stable release is newer than a prerelease of the same base (e.g. 0.1.0 > 0.1.0-rc.1).
        return cleanCurrent.contains("-")
    }

    public static func parseLatestReleaseJSON(_ data: Data) throws -> AppReleaseInfo {
        struct GitHubAsset: Decodable {
            let name: String
            let browser_download_url: String
            let size: Int64?
        }
        struct GitHubRelease: Decodable {
            let tag_name: String
            let draft: Bool?
            let prerelease: Bool?
            let html_url: String?
            let body: String?
            let assets: [GitHubAsset]?
        }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard release.draft != true, release.prerelease != true else {
            throw AnalysisError.message("最新 Release 为草稿或预发布版本，暂不自动升级")
        }
        let version = normalizedVersion(release.tag_name)
        guard isStableReleaseVersion(version) else {
            throw AnalysisError.message("无法解析官方版本号：\(release.tag_name)")
        }
        let assets = release.assets ?? []
        let expectedDMG = "Lynx-\(version)-arm64.dmg"
        let dmgAsset = assets.first(where: { $0.name == expectedDMG })
        guard let dmgAsset, let dmgURL = URL(string: dmgAsset.browser_download_url), isAllowedOfficialDownloadURL(dmgURL) else {
            throw AnalysisError.message("官方 Release 缺少 arm64 DMG 安装包")
        }
        let shaName = dmgAsset.name + ".sha256"
        guard let shaAsset = assets.first(where: { $0.name == shaName }),
              let shaURL = URL(string: shaAsset.browser_download_url),
              isAllowedOfficialDownloadURL(shaURL) else {
            throw AnalysisError.message("官方 Release 缺少 SHA-256 校验文件，已拒绝安装")
        }
        let htmlURL = release.html_url.flatMap(URL.init(string:)) ?? releasesPageURL
        return AppReleaseInfo(
            version: version,
            tagName: release.tag_name,
            dmgURL: dmgURL,
            sha256URL: shaURL,
            dmgFileName: dmgAsset.name,
            expectedBytes: dmgAsset.size,
            htmlURL: htmlURL,
            releaseNotes: release.body
        )
    }

    public static func parseSHA256Sidecar(_ text: String, expectedFileName: String) throws -> String {
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let digest = String(parts[0]).lowercased()
            let filePart = String(parts[1]).trimmingCharacters(in: .whitespaces)
            let cleanedFile = filePart.hasPrefix("*") ? String(filePart.dropFirst()) : filePart
            guard digest.count == 64, digest.allSatisfy({ $0.isHexDigit }) else { continue }
            let baseName = URL(fileURLWithPath: cleanedFile).lastPathComponent
            guard baseName == expectedFileName else {
                throw AnalysisError.message("SHA-256 校验文件名不匹配（预期 \(expectedFileName)，实际 \(baseName)）")
            }
            return digest
        }
        throw AnalysisError.message("无法解析官方 SHA-256 校验文件")
    }

    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 256 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func validateInstallTarget(bundleURL: URL) throws {
        let resolved = bundleURL.resolvingSymlinksInPath()
        guard resolved.pathExtension == "app" else {
            throw AnalysisError.message("当前进程未以 .app 安装包运行，不支持自动替换升级")
        }
        let path = resolved.path
        if path.contains("/.build/") || path.contains("/DerivedData/") || path.contains("/build/Xcode/") || path.hasSuffix("/build/Lynx.app") {
            throw AnalysisError.message("开发构建目录不支持自动升级，请先安装至「应用程序」目录")
        }
        if let values = try? resolved.resourceValues(forKeys: [.volumeIsReadOnlyKey]), values.volumeIsReadOnly == true {
            throw AnalysisError.message("当前从只读磁盘镜像运行，请先将 Lynx 拖入「应用程序」后再升级")
        }
        let parent = resolved.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw AnalysisError.message("当前安装目录不可写（\(parent.path)），请将 Lynx 移至「应用程序」后重试")
        }
    }

    public static func checkLatestRelease(currentVersion: String) async throws -> AppReleaseInfo? {
        try await discoverLatestRelease(currentVersion: currentVersion, apiBlockedUntil: nil, now: Date()).release
    }

    public static func discoverLatestRelease(
        currentVersion: String, apiBlockedUntil: Date?, now: Date
    ) async throws -> AppUpdateDiscovery {
        try await discoverLatestRelease(
            currentVersion: currentVersion, apiBlockedUntil: apiBlockedUntil, now: now, responseTime: Date.init
        ) { request in
            try await URLSession.shared.data(for: request, delegate: ReleaseDiscoveryRedirectDelegate())
        }
    }

    private final class ReleaseDiscoveryRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    static func discoverLatestRelease(
        currentVersion: String,
        apiBlockedUntil: Date?,
        now: Date,
        responseTime: () -> Date,
        request: (URLRequest) async throws -> (Data, URLResponse)
    ) async throws -> AppUpdateDiscovery {
        var blockedUntil = apiBlockedUntil.flatMap { $0 > now ? $0 : nil }
        var apiFailure: String?
        do {
            try Task.checkCancellation()
            let current = normalizedVersion(currentVersion)
            guard let base = current.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).first,
                  isStableReleaseVersion(String(base)) else {
                throw AnalysisError.message("无法解析当前版本号：\(currentVersion)")
            }

            if blockedUntil == nil {
                var apiRequest = URLRequest(url: latestReleaseAPIURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
                apiRequest.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                apiRequest.setValue("Lynx/\(currentVersion)", forHTTPHeaderField: "User-Agent")

                do {
                    let (data, response) = try await request(apiRequest)
                    try Task.checkCancellation()
                    guard let http = response as? HTTPURLResponse else {
                        throw AnalysisError.message("检查更新失败（GitHub 未返回 HTTP 响应）")
                    }
                    let receivedAt = responseTime()
                    switch http.statusCode {
                    case 200...299:
                        let release = try parseLatestReleaseJSON(data)
                        return AppUpdateDiscovery(
                            release: isNewerVersion(release.version, than: currentVersion) ? release : nil,
                            apiBlockedUntil: nil
                        )
                    case let status where status == 429 || (status == 403 && isRateLimited(http, data: data, now: receivedAt)):
                        blockedUntil = rateLimitDeadline(http, now: receivedAt)
                    case 500...599:
                        break
                    default:
                        throw AnalysisError.message("检查更新失败（GitHub HTTP \(http.statusCode)）")
                    }
                    apiFailure = "GitHub API HTTP \(http.statusCode)"
                } catch let error as URLError where isConnectivityError(error) {
                    apiFailure = error.localizedDescription
                }
            }

            try Task.checkCancellation()
            let latestURL = releasesPageURL.appendingPathComponent("latest")
            var fallbackRequest = URLRequest(url: latestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            fallbackRequest.httpMethod = "HEAD"
            let (_, response) = try await request(fallbackRequest)
            try Task.checkCancellation()
            let release = try releaseFromLatestRedirect(response)
            return AppUpdateDiscovery(
                release: isNewerVersion(release.version, than: currentVersion) ? release : nil,
                apiBlockedUntil: blockedUntil
            )
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw error
            }
            let message = apiFailure.map { "\($0)；备用更新检查失败：\(error.localizedDescription)" }
                ?? error.localizedDescription
            throw AppUpdateDiscoveryError(message: message, apiBlockedUntil: blockedUntil)
        }
    }

    private static func isStableReleaseVersion(_ version: String) -> Bool {
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        return components.count == 3 && components.allSatisfy { component in
            !component.isEmpty && (component.count == 1 || component.first != "0")
                && component.utf8.allSatisfy { (48...57).contains($0) } && Int(component) != nil
        }
    }

    private static func isConnectivityError(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .dnsLookupFailed, .notConnectedToInternet, .internationalRoamingOff,
             .callIsActive, .dataNotAllowed, .resourceUnavailable:
            return true
        default:
            return false
        }
    }

    private static func isRateLimited(_ response: HTTPURLResponse, data: Data, now: Date) -> Bool {
        if retryAfterDeadline(response, now: now) != nil
            || response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" {
            return true
        }
        struct GitHubError: Decodable { let message: String }
        let message = (try? JSONDecoder().decode(GitHubError.self, from: data))?.message.lowercased() ?? ""
        return message.hasPrefix("api rate limit exceeded") || message.hasPrefix("you have exceeded a secondary rate limit")
    }

    private static func retryAfterDeadline(_ response: HTTPURLResponse, now: Date) -> Date? {
        guard let retryAfter = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces) else {
            return nil
        }
        if let seconds = Int(retryAfter), seconds >= 0 {
            return now.addingTimeInterval(TimeInterval(seconds))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: retryAfter)
    }

    private static func rateLimitDeadline(_ response: HTTPURLResponse, now: Date) -> Date {
        var deadlines = [retryAfterDeadline(response, now: now)].compactMap { $0 }
        let remaining = response.value(forHTTPHeaderField: "X-RateLimit-Remaining").flatMap(Int.init)
        // The reset header describes the primary quota window.
        if (remaining ?? 0) == 0,
           let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset"), let seconds = Int(reset) {
            deadlines.append(Date(timeIntervalSince1970: TimeInterval(seconds)))
        }
        return deadlines.filter { $0 > now }.max() ?? now.addingTimeInterval(60)
    }

    private static func releaseFromLatestRedirect(_ response: URLResponse) throws -> AppReleaseInfo {
        let tagPrefix = releasesPageURL.absoluteString + "/tag/v"
        guard let http = response as? HTTPURLResponse,
              [301, 302, 303, 307, 308].contains(http.statusCode),
              let location = http.value(forHTTPHeaderField: "Location"),
              location.hasPrefix(tagPrefix) else {
            throw AnalysisError.message("备用更新地址未重定向到 Lynx 官方 Release")
        }
        let version = String(location.dropFirst(tagPrefix.count))
        guard isStableReleaseVersion(version), let htmlURL = URL(string: location) else {
            throw AnalysisError.message("备用更新地址包含无效的 Release 版本")
        }

        let tag = "v" + version
        let assetDirectory = releasesPageURL.appendingPathComponent("download").appendingPathComponent(tag)
        let dmgName = "Lynx-\(version)-arm64.dmg"
        return AppReleaseInfo(
            version: version, tagName: tag,
            dmgURL: assetDirectory.appendingPathComponent(dmgName),
            sha256URL: assetDirectory.appendingPathComponent(dmgName + ".sha256"),
            dmgFileName: dmgName, htmlURL: htmlURL
        )
    }

    static func validateDownloadResponse(_ response: URLResponse, fileName: String) throws {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard !(200...299).contains(http.statusCode) else { return }
        let message = "下载 \(fileName) 失败（HTTP \(http.statusCode)）"
        if [408, 429].contains(http.statusCode) || (500...599).contains(http.statusCode) {
            throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: message])
        }
        throw AnalysisError.message(message)
    }

    public static func downloadAndStage(
        release: AppReleaseInfo,
        stagingRoot: URL,
        onProgress: @escaping @Sendable (Double?, String) -> Void
    ) async throws -> StagedAppUpdate {
        guard isAllowedOfficialDownloadURL(release.dmgURL), isAllowedOfficialDownloadURL(release.sha256URL) else {
            throw AnalysisError.message("拒绝非官方来源的更新地址")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let workDir = stagingRoot.appendingPathComponent("work-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        onProgress(0.04, "校验官方 SHA-256 清单…")
        var shaReq = URLRequest(url: release.sha256URL)
        shaReq.timeoutInterval = 20
        let (shaData, shaResp) = try await URLSession.shared.data(for: shaReq)
        try validateDownloadResponse(shaResp, fileName: release.dmgFileName + ".sha256")
        guard let shaText = String(data: shaData, encoding: .utf8) else {
            throw AnalysisError.message("下载官方 SHA-256 校验文件失败")
        }
        let expectedDigest = try parseSHA256Sidecar(shaText, expectedFileName: release.dmgFileName)

        let dmgPath = workDir.appendingPathComponent(release.dmgFileName)
        onProgress(0.08, "开始下载 \(release.dmgFileName)…")
        let (bytesStream, dmgResp) = try await URLSession.shared.bytes(from: release.dmgURL)
        try validateDownloadResponse(dmgResp, fileName: release.dmgFileName)
        let totalBytes = dmgResp.expectedContentLength > 0 ? dmgResp.expectedContentLength : (release.expectedBytes ?? 0)
        fm.createFile(atPath: dmgPath.path, contents: nil)
        let handle = try FileHandle(forWritingTo: dmgPath)
        defer { try? handle.close() }

        var hasher = SHA256()
        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var downloaded: Int64 = 0
        var lastUI = Date.distantPast
        for try await byte in bytesStream {
            buffer.append(byte)
            if buffer.count >= 65_536 {
                try Task.checkCancellation()
                hasher.update(data: buffer)
                try handle.write(contentsOf: buffer)
                downloaded += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                let now = Date()
                if now.timeIntervalSince(lastUI) >= 0.3 {
                    lastUI = now
                    let mb = Double(downloaded) / 1_048_576
                    let totalMB = totalBytes > 0 ? Double(totalBytes) / 1_048_576 : 0
                    let frac = totalBytes > 0 ? min(0.80, 0.08 + 0.72 * Double(downloaded) / Double(totalBytes)) : nil
                    let detail = totalBytes > 0
                        ? String(format: "正在下载 v%@ · %.1f / %.1f MB", release.version, mb, totalMB)
                        : String(format: "正在下载 v%@ · %.1f MB", release.version, mb)
                    onProgress(frac, detail)
                }
            }
        }
        if !buffer.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: buffer)
            try handle.write(contentsOf: buffer)
            downloaded += Int64(buffer.count)
        }
        try handle.close()

        let actualDigest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard actualDigest == expectedDigest else {
            throw AnalysisError.message("安装包 SHA-256 校验失败，已中止升级")
        }

        try Task.checkCancellation()
        onProgress(0.85, "挂载镜像并校验代码签名…")
        let mountDir = workDir.appendingPathComponent("mount", isDirectory: true)
        try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
        var mounted = false
        defer {
            if mounted {
                _ = try? runProcess("/usr/bin/hdiutil", ["detach", mountDir.path, "-quiet"])
            }
        }
        _ = try runProcess("/usr/bin/hdiutil", ["attach", dmgPath.path, "-nobrowse", "-readonly", "-mountpoint", mountDir.path])
        mounted = true

        let mountedApp = mountDir.appendingPathComponent("Lynx.app", isDirectory: true)
        guard fm.fileExists(atPath: mountedApp.path) else {
            throw AnalysisError.message("更新镜像中未找到 Lynx.app")
        }
        try verifyAppBundle(mountedApp, expectedVersion: release.version)

        let finalDir = stagingRoot.appendingPathComponent("staged-\(release.version)", isDirectory: true)
        if fm.fileExists(atPath: finalDir.path) { try fm.removeItem(at: finalDir) }
        try fm.createDirectory(at: finalDir, withIntermediateDirectories: true)
        let stagedApp = finalDir.appendingPathComponent("Lynx.app", isDirectory: true)

        onProgress(0.94, "准备升级包…")
        _ = try runProcess("/usr/bin/ditto", [mountedApp.path, stagedApp.path])
        try verifyAppBundle(stagedApp, expectedVersion: release.version)
        onProgress(1.0, "v\(release.version) 已就绪，待重启完成升级")

        return StagedAppUpdate(
            release: release,
            stagedAppURL: stagedApp,
            verifiedSHA256: actualDigest,
            downloadedAt: Date()
        )
    }

    public static func verifyAppBundle(_ appURL: URL, expectedVersion: String) throws {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw AnalysisError.message("更新包 Info.plist 无法读取")
        }
        let bundleID = plist["CFBundleIdentifier"] as? String
        guard bundleID == expectedBundleIdentifier else {
            throw AnalysisError.message("更新包 Bundle ID 不匹配，已拒绝安装")
        }
        let shortVersion = normalizedVersion((plist["CFBundleShortVersionString"] as? String) ?? "")
        guard shortVersion == normalizedVersion(expectedVersion) else {
            throw AnalysisError.message("更新包版本号不匹配（预期 \(expectedVersion)，实际 \(shortVersion)）")
        }
        _ = try runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", appURL.path])
        let execName = (plist["CFBundleExecutable"] as? String) ?? "Lynx"
        let execPath = appURL.appendingPathComponent("Contents/MacOS/\(execName)").path
        let archs = try runProcess("/usr/bin/lipo", ["-archs", execPath])
        guard archs.split(whereSeparator: \.isWhitespace).contains("arm64") else {
            throw AnalysisError.message("更新包架构不包含 arm64，已拒绝安装")
        }
    }

    public static func dataDirectoryOverride(from commandLineArguments: [String] = CommandLine.arguments) -> String? {
        guard let index = commandLineArguments.firstIndex(of: "--data-directory"),
              index + 1 < commandLineArguments.count else {
            return nil
        }
        let raw = commandLineArguments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL.path
    }

    public static func relaunchArguments(from commandLineArguments: [String] = CommandLine.arguments) -> [String] {
        guard let directory = dataDirectoryOverride(from: commandLineArguments) else { return [] }
        return ["--data-directory", directory]
    }

    public static func relaunchShellInvocation(
        stagedAppURL: URL,
        targetAppURL: URL,
        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        relaunchArguments: [String] = AppUpdater.relaunchArguments()
    ) -> [String] {
        // Detached POSIX shell helper using positional arguments only (no string interpolation into shell code).
        // Waits for Lynx to exit, atomically swaps target with backup/rollback, and relaunches Lynx without touching OpenD.
        let script = """
        pid="$1"
        staged="$2"
        target="$3"
        shift 3
        backup="${target}.lynx-backup-${pid}"
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 150 ]; do
          sleep 0.1
          i=$((i + 1))
        done
        if kill -0 "$pid" 2>/dev/null; then
          exit 1
        fi
        if [ -e "$target" ]; then
          /bin/mv "$target" "$backup" || exit 1
        fi
        if /bin/mv "$staged" "$target"; then
          /bin/rm -rf "$backup"
          if [ "$#" -gt 0 ]; then
            /usr/bin/open -n "$target" --args "$@"
          else
            /usr/bin/open -n "$target"
          fi
        else
          if [ -e "$backup" ]; then
            /bin/mv "$backup" "$target"
          fi
          exit 1
        fi
        """
        return ["-c", script, "lynx-updater", String(currentPID), stagedAppURL.path, targetAppURL.path] + relaunchArguments
    }

    public static func scheduleReplaceAndRelaunch(
        stagedAppURL: URL,
        targetAppURL: URL,
        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        relaunchArguments: [String] = AppUpdater.relaunchArguments()
    ) throws {
        try validateInstallTarget(bundleURL: targetAppURL)
        guard FileManager.default.fileExists(atPath: stagedAppURL.path) else {
            throw AnalysisError.message("待安装的更新包不存在，请重新检查更新")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = relaunchShellInvocation(
            stagedAppURL: stagedAppURL,
            targetAppURL: targetAppURL,
            currentPID: currentPID,
            relaunchArguments: relaunchArguments
        )
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    @discardableResult
    private static func runProcess(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let outText = String(data: outData, encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw AnalysisError.message(errText.isEmpty ? "\(URL(fileURLWithPath: executable).lastPathComponent) 执行失败（退出码 \(process.terminationStatus)）" : errText)
        }
        return outText
    }
}
