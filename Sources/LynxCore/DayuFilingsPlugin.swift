import Foundation
import CryptoKit
import Darwin

public enum DayuFilingsTier: String, Codable, CaseIterable, Sendable, Identifiable {
    case light, full
    public var id: Self { self }
    public var title: String { self == .light ? "轻量包（Light）" : "完整包（Full）" }
}

public struct DayuFilingsPluginConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var tier: DayuFilingsTier
    public var workspacePath: String?
    public init(enabled: Bool = false, tier: DayuFilingsTier = .light, workspacePath: String? = nil) {
        self.enabled = enabled; self.tier = tier; self.workspacePath = workspacePath
    }
    enum CodingKeys: CodingKey { case enabled, tier, workspacePath }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        tier = try c.decodeIfPresent(DayuFilingsTier.self, forKey: .tier) ?? .light
        workspacePath = try c.decodeIfPresent(String.self, forKey: .workspacePath)
    }
}

public enum DayuFilingsPath {
    public static func canonicalize(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard !expanded.isEmpty, expanded.hasPrefix("/"), expanded != "/" else { throw AnalysisError.message("请选择有效的绝对工作区路径") }
        let path = URL(fileURLWithPath: expanded).standardizedFileURL.path
        guard path != "/" else { throw AnalysisError.message("工作区不能是磁盘根目录") }
        return path
    }
    public static func validateWorkspace(_ workspace: URL, layout: DayuFilingsLayout) throws {
        // Foundation does not resolve symlink parents when the final child is absent.
        func resolved(_ url: URL) throws -> URL {
            let fm = FileManager.default
            var anchor = url.standardizedFileURL, suffix: [String] = [], links = Set<String>()
            while true {
                if let destination = try? fm.destinationOfSymbolicLink(atPath: anchor.path) {
                    guard links.insert(anchor.path).inserted else { throw AnalysisError.message("工作区目录别名无法解析") }
                    anchor = (destination.hasPrefix("/") ? URL(fileURLWithPath: destination) : anchor.deletingLastPathComponent().appendingPathComponent(destination)).standardizedFileURL
                } else if fm.fileExists(atPath: anchor.path) || anchor.path == "/" { break }
                else { suffix.insert(anchor.lastPathComponent, at: 0); anchor.deleteLastPathComponent() }
            }
            return suffix.reduce(anchor.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }
        }
        let actual = try resolved(workspace)
        var existing = layout.dataDirectory
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" { existing.deleteLastPathComponent() }
        let caseSensitive = (try? existing.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? true
        func components(_ url: URL) throws -> [String] {
            let path = try resolved(url).pathComponents
            return caseSensitive ? path : path.map { $0.lowercased() }
        }
        let selected = try components(actual)
        for root in [layout.runtimeRoot, layout.modelsRoot] {
            let owned = try components(root)
            if selected.starts(with: owned) || owned.starts(with: selected) {
                throw AnalysisError.message("财报工作区与受管程序/模型目录重叠。请先将财报移至外部安全目录并修正配置；已保留原配置与文件，暂停清理。")
            }
        }
    }
}

public struct DayuSecContactStore: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }
    public static func validated(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 200,
              value.unicodeScalars.allSatisfy({ (32...126).contains(Int($0.value)) }),
              !value.lowercased().contains("unconfigured@example.com") else {
            throw AnalysisError.message("请输入 200 字符以内的单行英文姓名和邮箱，不可使用占位联系信息")
        }
        return value
    }
    public func load() -> String? {
        try? Self.validated(String(contentsOf: url, encoding: .utf8))
    }
    public var configured: Bool { load() != nil }
    public func save(_ raw: String) throws {
        let value = try Self.validated(raw)
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = url.deletingLastPathComponent().appendingPathComponent(".sec-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temp) }
        guard fm.createFile(atPath: temp.path, contents: Data(value.utf8), attributes: [.posixPermissions: 0o600]) else { throw AnalysisError.message("联系信息未保存，原文件已保留") }
        guard Darwin.rename(temp.path, url.path) == 0 else { throw AnalysisError.message("联系信息未保存，原文件已保留") }
    }
    public func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

public struct DayuFilingsLayout: Sendable {
    public let dataDirectory: URL
    public init(dataDirectory: URL) { self.dataDirectory = dataDirectory }
    public var runtimeRoot: URL { dataDirectory.appendingPathComponent("plugins/dayu-filings") }
    public var modelsRoot: URL { dataDirectory.appendingPathComponent("models/dayu-filings") }
    public var current: URL { runtimeRoot.appendingPathComponent("current") }
    public var models: URL { modelsRoot.appendingPathComponent("current") }
    public var binary: URL { current.appendingPathComponent("bin/dayu-fins") }
    public var contact: URL { runtimeRoot.appendingPathComponent("sec-user-agent") }
    public var defaultWorkspace: URL { dataDirectory.appendingPathComponent("dayu-workspace") }
    public var transaction: URL { runtimeRoot.appendingPathComponent(".commit-tx.json") }
    // Survives the successful commit→configuration-save window; never re-enables an existing plugin.
    public var pendingEnable: URL { runtimeRoot.appendingPathComponent(".pending-first-enable") }
}

public struct DayuFilingsManifest: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var protocolVersion: Int
    public var version: String
    public var dayuVersion: String
    public var doclingVersion: String?
    public var tier: DayuFilingsTier
    public var arch: String
    public var entrypoint: String
    public func validate() throws {
        guard schemaVersion == 1, protocolVersion == 1, arch == "arm64", dayuVersion == "0.1.4",
              entrypoint == "bin/dayu-fins", !version.isEmpty, tier != .full || doclingVersion != nil else {
            throw AnalysisError.message("Dayu 运行包清单不兼容")
        }
    }
    public static func load(at root: URL) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: root.appendingPathComponent("manifest.json")))
        try value.validate(); return value
    }
}

public struct DayuModelStatus: Codable, Equatable, Sendable {
    public var path: String
    public var ready: Bool
    public var doclingVersion: String?
    public var diskUsageBytes: Int64
    public var missingArtifacts: [String]
}
public struct DayuProbeStatus: Codable, Equatable, Sendable {
    public var version: String
    public var protocolVersion: Int
    public var dayuVersion: String
    public var doclingVersion: String?
    public var tier: DayuFilingsTier
    public var arch: String
    public var doclingAvailable: Bool
    public var doclingCoreAvailable: Bool
    public var socksAvailable: Bool
    public var models: DayuModelStatus
}
public struct DayuFilingsInstallation: Equatable, Sendable {
    public let manifest: DayuFilingsManifest
    public let status: DayuProbeStatus
    public let runtimeBytes: Int64
    public init(manifest: DayuFilingsManifest, status: DayuProbeStatus, runtimeBytes: Int64) { self.manifest = manifest; self.status = status; self.runtimeBytes = runtimeBytes }
    public var tier: DayuFilingsTier { manifest.tier }
}
public enum DayuFilingsInstallState: Equatable, Sendable {
    case notInstalled, probing(DayuFilingsManifest?), ready(DayuFilingsInstallation), broken(String)
    public var isProbing: Bool { if case .probing = self { return true }; return false }
    public var installation: DayuFilingsInstallation? { if case .ready(let value) = self { return value }; return nil }
}
public enum DayuFilingsOperationKind: String, Sendable { case install, switchTier, update, uninstall }
public struct DayuWorkspaceStats: Equatable, Sendable {
    public var exists: Bool
    public var validDirectory: Bool
    public var companyCount: Int
    public var filingCount: Int
    public var diskUsageBytes: Int64
    public static func scan(_ url: URL) -> Self {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
        let valid = exists && isDir.boolValue && fm.isReadableFile(atPath: url.path)
        let companies = (try? fm.contentsOfDirectory(at: url.appendingPathComponent("portfolio"), includingPropertiesForKeys: [.isDirectoryKey]))?.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true } ?? []
        let filings = companies.reduce(0) { count, company in
            count + ((try? fm.contentsOfDirectory(at: company.appendingPathComponent("filings"), includingPropertiesForKeys: nil))?.filter { fm.fileExists(atPath: $0.appendingPathComponent("meta.json").path) }.count ?? 0)
        }
        return Self(exists: exists, validDirectory: valid, companyCount: companies.count, filingCount: filings, diskUsageBytes: diskUsage(url))
    }
    public static func diskUsage(_ url: URL) -> Int64 {
        guard let iterator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey], options: [.skipsPackageDescendants]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in iterator {
            if let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]), values.isRegularFile == true, values.isSymbolicLink != true { total += Int64(values.fileSize ?? 0) }
        }
        return total
    }
}

public typealias DayuCommandRunner = @Sendable (URL, [String], TimeInterval) async throws -> Data
public enum DayuFilingsCLI {
    private struct Envelope<T: Decodable>: Decodable { let ok: Bool; let protocolVersion: Int; let data: T? }
    public static func probe(binary: URL, models: URL, contact: URL, manifest: DayuFilingsManifest, timeout: TimeInterval = 5, requireModels: Bool = true, runner: DayuCommandRunner = run) async throws -> DayuProbeStatus {
        // Probes inspect the runtime/models only; real workspace statistics are requested by the page.
        let workspace = contact.deletingLastPathComponent().appendingPathComponent(".probe-workspace")
        let data = try await runner(binary, ["status", "--workspace", workspace.path, "--models-dir", models.path, "--sec-user-agent-file", contact.path], timeout)
        let response = try JSONDecoder().decode(Envelope<DayuProbeStatus>.self, from: data)
        guard response.ok, response.protocolVersion == 1, let status = response.data,
              status.protocolVersion == 1, status.version == manifest.version, status.tier == manifest.tier,
              status.arch == "arm64", status.dayuVersion == manifest.dayuVersion, status.doclingCoreAvailable, status.socksAvailable,
              status.doclingAvailable == (manifest.tier == .full), status.doclingVersion == manifest.doclingVersion else { throw AnalysisError.message("Dayu 运行包探测失败") }
        if requireModels && manifest.tier == .full {
            guard status.models.ready, status.models.doclingVersion == manifest.doclingVersion else { throw AnalysisError.message("PDF 模型缺失或版本不匹配，请重新安装完整包") }
        }
        return status
    }
    public static func verify(binary: URL, models: URL, runner: DayuCommandRunner = run) async throws {
        let data = try await runner(binary, ["models", "verify", "--models-dir", models.path], 300)
        struct Result: Decodable { let verified: Bool }
        let response = try JSONDecoder().decode(Envelope<Result>.self, from: data)
        guard response.ok, response.protocolVersion == 1, response.data?.verified == true else { throw AnalysisError.message("PDF 模型离线验证失败") }
    }
    public static func run(_ executable: URL, _ arguments: [String], _ timeout: TimeInterval) async throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lynx-dayu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("stdout")
        FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = executable; process.arguments = arguments
        process.standardOutput = handle; process.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "SEC_USER_AGENT"); env.removeValue(forKey: "SEC_USER_AGENT_FILE")
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        process.environment = env
        try Task.checkCancellation()
        try process.run()
        let started = Date()
        do {
            while process.isRunning {
                try Task.checkCancellation()
                guard Date().timeIntervalSince(started) < timeout else { throw AnalysisError.message("Dayu 操作超时") }
                try await Task.sleep(for: .milliseconds(40))
            }
            try Task.checkCancellation()
        } catch {
            if process.isRunning { process.terminate() }
            try? await Task.sleep(for: .milliseconds(200))
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            throw error
        }
        guard process.terminationStatus == 0 else { throw AnalysisError.message("Dayu 子进程失败（退出码 \(process.terminationStatus)）") }
        let size = (try output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= 20 * 1024 * 1024 else { throw AnalysisError.message("Dayu 输出超过上限") }
        return try Data(contentsOf: output)
    }
}

public enum DayuModelsOperation: String, Codable, Sendable { case none, reuse, replace }
public struct DayuCommitTransaction: Codable, Sendable {
    public let txID: String
    public let modelsOperation: DayuModelsOperation
    public let runtimeHasBackup: Bool
    public let modelsHasBackup: Bool
    public let firstInstall: Bool
    public init(txID: String, modelsOperation: DayuModelsOperation, runtimeHasBackup: Bool, modelsHasBackup: Bool, firstInstall: Bool = false) {
        self.txID = txID; self.modelsOperation = modelsOperation; self.runtimeHasBackup = runtimeHasBackup; self.modelsHasBackup = modelsHasBackup; self.firstInstall = firstInstall
    }
}

// One installer owns both directories. Rollback restores staging presence before moving old backups back.
public struct DayuFilingsTransactionStore: Sendable {
    public let layout: DayuFilingsLayout
    public let workspace: URL?
    public init(layout: DayuFilingsLayout, workspace: URL? = nil) { self.layout = layout; self.workspace = workspace }
    public func validateWorkspaceOwnership() throws {
        try DayuFilingsPath.validateWorkspace(workspace ?? layout.defaultWorkspace, layout: layout)
        let file = ConfigurationFile(url: layout.dataDirectory.appendingPathComponent("configuration.json"))
        if FileManager.default.fileExists(atPath: file.url.path) {
            let config = try file.load()
            if let raw = config.plugins?.dayuFilings?.workspacePath {
                try DayuFilingsPath.validateWorkspace(URL(fileURLWithPath: try DayuFilingsPath.canonicalize(raw)), layout: layout)
            }
        }
    }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    private func remove(_ url: URL) throws { if exists(url) { try FileManager.default.removeItem(at: url) } }
    public func stage(_ root: URL, _ id: String) -> URL { root.appendingPathComponent(".staging-\(id)") }
    public func backup(_ root: URL, _ id: String) -> URL { root.appendingPathComponent(".backup-\(id)") }
    public func commit(_ tx: DayuCommitTransaction, checkpoint: (String) throws -> Void = { _ in }) throws {
        try validateWorkspaceOwnership()
        try FileManager.default.createDirectory(at: layout.runtimeRoot, withIntermediateDirectories: true)
        try JSONEncoder().encode(tx).write(to: layout.transaction, options: .atomic)
        // Marker is durable before any rename; first-enable marker precedes successful commit cleanup.
        try checkpoint("marker")
        do {
            if tx.runtimeHasBackup { try FileManager.default.moveItem(at: layout.current, to: backup(layout.runtimeRoot, tx.txID)) }
            try checkpoint("runtimeBackup")
            if tx.modelsOperation == .replace && tx.modelsHasBackup { try FileManager.default.moveItem(at: layout.models, to: backup(layout.modelsRoot, tx.txID)) }
            try checkpoint("modelsBackup")
            try FileManager.default.moveItem(at: stage(layout.runtimeRoot, tx.txID), to: layout.current)
            try checkpoint("runtimeCurrent")
            if tx.modelsOperation == .replace { try FileManager.default.moveItem(at: stage(layout.modelsRoot, tx.txID), to: layout.models) }
            try checkpoint("modelsCurrent")
        } catch {
            try rollback(tx)
            throw error
        }
        try finish(tx)
    }
    private func finish(_ tx: DayuCommitTransaction) throws {
        if tx.firstInstall { try Data().write(to: layout.pendingEnable, options: .atomic) }
        try remove(layout.transaction)
        try? remove(backup(layout.runtimeRoot, tx.txID))
        if tx.modelsOperation == .replace { try? remove(backup(layout.modelsRoot, tx.txID)) }
    }
    public func rollback(_ tx: DayuCommitTransaction, checkpoint: (String) throws -> Void = { _ in }) throws {
        try validateWorkspaceOwnership()
        for (root, current, hasBackup) in [(layout.runtimeRoot, layout.current, tx.runtimeHasBackup), (layout.modelsRoot, layout.models, tx.modelsHasBackup)] {
            if root == layout.modelsRoot && tx.modelsOperation != .replace { continue }
            let staging = stage(root, tx.txID), old = backup(root, tx.txID)
            if !exists(staging) && exists(current) && (!hasBackup || exists(old)) { try FileManager.default.moveItem(at: current, to: staging) }
            if hasBackup && exists(old) && !exists(current) { try FileManager.default.moveItem(at: old, to: current) }
            try checkpoint(root == layout.runtimeRoot ? "runtimeRestored" : "modelsRestored")
        }
        try remove(layout.transaction)
        try remove(stage(layout.runtimeRoot, tx.txID)); try remove(stage(layout.modelsRoot, tx.txID))
        try remove(backup(layout.runtimeRoot, tx.txID)); try remove(backup(layout.modelsRoot, tx.txID))
    }
    public func recover() throws {
        try validateWorkspaceOwnership()
        if exists(layout.transaction) {
            let tx = try JSONDecoder().decode(DayuCommitTransaction.self, from: Data(contentsOf: layout.transaction))
            guard UUID(uuidString: tx.txID) != nil else { throw AnalysisError.message("Dayu 事务标记损坏，已保留现场") }
            let newRuntime = !exists(stage(layout.runtimeRoot, tx.txID)) && exists(layout.current)
            let newModels = tx.modelsOperation != .replace || (!exists(stage(layout.modelsRoot, tx.txID)) && exists(layout.models))
            if newRuntime && newModels { try finish(tx) } else { try rollback(tx) }
        }
        for (root, current) in [(layout.runtimeRoot, layout.current), (layout.modelsRoot, layout.models)] {
            let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            let backups = items.filter { $0.lastPathComponent.hasPrefix(".backup-") }
            if !exists(current), backups.count > 1 { throw AnalysisError.message("Dayu 存在多份待恢复备份，已保留现场") }
            if !exists(current), backups.count == 1 { try FileManager.default.moveItem(at: backups[0], to: current) }
            for item in items where item.lastPathComponent.hasPrefix(".staging-") || item.lastPathComponent.hasPrefix(".backup-") || (root == layout.runtimeRoot && item.lastPathComponent.hasPrefix(".download-") && item.pathExtension == "gz") { try remove(item) }
        }
    }
    // Read-only inspection is permitted even when configuration ownership cannot
    // be established. Pending recovery still requires the full write guards.
    public func requiresRecovery() throws -> Bool {
        if exists(layout.transaction) { return true }
        for root in [layout.runtimeRoot, layout.modelsRoot] where exists(root) {
            let items = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            if items.contains(where: { item in
                let name = item.lastPathComponent
                return name.hasPrefix(".staging-") || name.hasPrefix(".backup-") || (root == layout.runtimeRoot && name.hasPrefix(".download-") && item.pathExtension == "gz")
            }) { return true }
        }
        return false
    }
    public func acknowledgeFirstEnable() throws { try validateWorkspaceOwnership(); try remove(layout.pendingEnable) }
    public func uninstall(removeModels: Bool) throws {
        try validateWorkspaceOwnership()
        // Explicit uninstall is the escape hatch for corrupt/ambiguous recovery evidence.
        // Unchecked models are retained byte-for-byte; quarantine only the pending names
        // that would otherwise block a later recover(), without choosing a backup to activate.
        let fm = FileManager.default
        func contents(_ root: URL) throws -> [URL] {
            guard exists(root) else { return [] }
            return try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        }
        if !removeModels {
            let pending = try contents(layout.modelsRoot)
                .filter { $0.lastPathComponent.hasPrefix(".backup-") || $0.lastPathComponent.hasPrefix(".staging-") }
            if !pending.isEmpty {
                let retained = layout.modelsRoot.appendingPathComponent(".retained-\(UUID().uuidString)")
                try fm.createDirectory(at: retained, withIntermediateDirectories: true)
                for item in pending { try fm.moveItem(at: item, to: retained.appendingPathComponent(item.lastPathComponent)) }
            }
        }
        let items = try contents(layout.runtimeRoot)
        for item in items {
            let name = item.lastPathComponent
            if ["current", ".commit-tx.json", ".pending-first-enable"].contains(name)
                || name.hasPrefix(".staging-") || name.hasPrefix(".backup-")
                || (name.hasPrefix(".download-") && name.hasSuffix(".tar.gz")) { try remove(item) }
        }
        if removeModels {
            try remove(layout.modelsRoot)
            let parent = layout.modelsRoot.deletingLastPathComponent()
            if (try? FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty) == true { try? FileManager.default.removeItem(at: parent) }
        }
    }
}

public struct DayuReleaseAsset: Codable, Equatable, Sendable {
    public var fileName: String
    public var sha256: String
    public var bytes: Int64
    public var unpackedBytes: Int64
    public var estimatedModelBytes: Int64
    public var minDiskBytes: Int64
}
public struct DayuReleaseManifest: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var protocolVersion: Int
    public var version: String
    public var dayuVersion: String
    public var doclingVersion: String?
    public var arch: String
    public var tiers: [String: DayuReleaseAsset]
    public func validate() throws {
        guard schemaVersion == 1, protocolVersion == 1, arch == "arm64", dayuVersion == "0.1.4",
              version.split(separator: ".").count == 3, version.split(separator: ".").allSatisfy({ Int($0) != nil }) else { throw AnalysisError.message("Dayu 发布协议不兼容") }
        for tier in DayuFilingsTier.allCases {
            guard let asset = tiers[tier.rawValue], asset.fileName == "dayu-fins-\(version)-macos-arm64-\(tier.rawValue).tar.gz",
                  asset.sha256.count == 64, asset.sha256.allSatisfy({ $0.isHexDigit }), asset.bytes > 0, asset.unpackedBytes > 0,
                  asset.minDiskBytes > 0, asset.estimatedModelBytes >= 0 else { throw AnalysisError.message("Dayu 发布资产不完整") }
        }
    }
}
public struct DayuFilingsRelease: Equatable, Sendable {
    public let manifest: DayuReleaseManifest
    public let assets: [String: URL]
    public var version: String { manifest.version }
    public init(manifest: DayuReleaseManifest, assets: [String: URL]) { self.manifest = manifest; self.assets = assets }
}
public struct DayuInstallProgress: Equatable, Sendable {
    public var step: Int
    public var total: Int
    public var detail: String
    public var fraction: Double?
    public var committing: Bool
    public init(step: Int, total: Int, detail: String, fraction: Double? = nil, committing: Bool = false) {
        self.step = step; self.total = total; self.detail = detail; self.fraction = fraction; self.committing = committing
    }
}

struct DayuDownloadProgress {
    private var lastReport: Date?
    mutating func report(received: Int64, total: Int64, at now: Date = Date(), finished: Bool = false, send: (Double?) -> Void) {
        guard finished || lastReport == nil || now.timeIntervalSince(lastReport!) >= 0.3 else { return }
        lastReport = now
        send(finished ? 1 : (total > 0 ? min(1, max(0, Double(received) / Double(total))) : nil))
    }
}

public struct DayuFilingsInstaller: Sendable {
    public typealias Request = @Sendable (URL) async throws -> (Data, HTTPURLResponse)
    public typealias Download = @Sendable (URL, URL, @escaping @Sendable (Double?) -> Void) async throws -> String
    public let layout: DayuFilingsLayout
    public var workspace: URL?
    public var runner: DayuCommandRunner
    public var request: Request
    public var download: Download
    public var availableBytes: @Sendable (URL) throws -> Int64
    public init(layout: DayuFilingsLayout, runner: @escaping DayuCommandRunner = DayuFilingsCLI.run,
                request: @escaping Request = fetch, download: @escaping Download = fetchArchive,
                availableBytes: @escaping @Sendable (URL) throws -> Int64 = freeBytes) {
        self.layout = layout; self.runner = runner; self.request = request; self.download = download; self.availableBytes = availableBytes
    }
    public static func freeBytes(_ url: URL) throws -> Int64 {
        var path = url
        while !FileManager.default.fileExists(atPath: path.path), path.path != "/" { path.deleteLastPathComponent() }
        return (try FileManager.default.attributesOfFileSystem(forPath: path.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    }
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url.map(AppUpdater.isAllowedOfficialDownloadURL) == true ? request : nil)
        }
    }
    public static func fetch(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        guard AppUpdater.isAllowedOfficialDownloadURL(url) else { throw AnalysisError.message("非官方 Dayu 下载来源") }
        var request = URLRequest(url: url); request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request, delegate: RedirectGuard())
        guard let http = response as? HTTPURLResponse, http.url.map(AppUpdater.isAllowedOfficialDownloadURL) == true else { throw AnalysisError.message("Dayu 服务响应无效") }
        return (data, http)
    }
    public static func fetchArchive(_ url: URL, _ destination: URL, _ progress: @escaping @Sendable (Double?) -> Void) async throws -> String {
        guard AppUpdater.isAllowedOfficialDownloadURL(url) else { throw AnalysisError.message("非官方 Dayu 下载来源") }
        let session = URLSession(configuration: .ephemeral, delegate: RedirectGuard(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url.map(AppUpdater.isAllowedOfficialDownloadURL) == true else { throw AnalysisError.message("Dayu 下载失败") }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var buffer = Data(), count: Int64 = 0
        var hash = SHA256()
        var reporting = DayuDownloadProgress()
        reporting.report(received: 0, total: response.expectedContentLength, send: progress)
        for try await byte in stream {
            buffer.append(byte)
            if buffer.count >= 65536 {
                try Task.checkCancellation(); hash.update(data: buffer); try output.write(contentsOf: buffer)
                count += Int64(buffer.count); buffer.removeAll(keepingCapacity: true)
                reporting.report(received: count, total: response.expectedContentLength, send: progress)
            }
        }
        hash.update(data: buffer); try output.write(contentsOf: buffer)
        count += Int64(buffer.count)
        reporting.report(received: count, total: response.expectedContentLength, finished: true, send: progress)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    public static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 65536), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    public static func checksum(_ data: Data, fileName: String) throws -> String {
        let tokens = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard tokens.count == 2, tokens[1] == Substring(fileName), tokens[0].count == 64, tokens[0].allSatisfy({ $0.isHexDigit }) else { throw AnalysisError.message("Dayu 校验文件无效") }
        return tokens[0].lowercased()
    }
    public func checkLatestRelease() async throws -> DayuFilingsRelease? {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        struct Release: Decodable { let tag_name: String; let draft: Bool; let prerelease: Bool; let assets: [Asset] }
        var url: URL? = URL(string: "https://api.github.com/repos/liuxie066/Lynx/releases?per_page=100")
        var releases: [Release] = []
        for _ in 0..<5 {
            guard let current = url, AppUpdater.isAllowedOfficialDownloadURL(current), current.host == "api.github.com" else { break }
            let (data, http) = try await request(current)
            if http.statusCode == 403 { throw AnalysisError.message("GitHub 请求受限，请稍后手动检查更新") }
            guard http.statusCode == 200, data.count <= 8 * 1024 * 1024 else { throw AnalysisError.message("Dayu 发布检查失败") }
            releases += try JSONDecoder().decode([Release].self, from: data).prefix(100)
            url = nil
            for link in (http.value(forHTTPHeaderField: "Link") ?? "").split(separator: ",") where link.contains("rel=\"next\"") {
                if let start = link.firstIndex(of: "<"), let end = link.firstIndex(of: ">"), start < end { url = URL(string: String(link[link.index(after: start)..<end])) }
            }
        }
        let candidates = releases.filter { !$0.draft && !$0.prerelease && $0.tag_name.hasPrefix("dayu-fins-v") }.sorted {
            AppUpdater.isNewerVersion(String($0.tag_name.dropFirst(11)), than: String($1.tag_name.dropFirst(11)))
        }
        for release in candidates {
            try Task.checkCancellation()
            let ver = String(release.tag_name.dropFirst(11))
            let name = "dayu-fins-\(ver)-manifest.json"
            guard let asset = release.assets.first(where: { $0.name == name }), let sha = release.assets.first(where: { $0.name == name + ".sha256" }) else { continue }
            do {
                let (data, http) = try await request(asset.browser_download_url)
                let (shaData, shaHTTP) = try await request(sha.browser_download_url)
                guard http.statusCode == 200, shaHTTP.statusCode == 200, data.count < 2048, shaData.count < 512 else { continue }
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard try Self.checksum(shaData, fileName: name) == digest else { continue }
                let manifest = try JSONDecoder().decode(DayuReleaseManifest.self, from: data)
                try manifest.validate()
                guard manifest.version == ver else { continue }
                let assets = Dictionary(release.assets.map { ($0.name, $0.browser_download_url) }, uniquingKeysWith: { a, _ in a })
                guard manifest.tiers.values.allSatisfy({ assets[$0.fileName].map(AppUpdater.isAllowedOfficialDownloadURL) == true && assets[$0.fileName + ".sha256"].map(AppUpdater.isAllowedOfficialDownloadURL) == true }) else { continue }
                return DayuFilingsRelease(manifest: manifest, assets: assets)
            } catch is CancellationError { throw CancellationError() } catch { continue }
        }
        return nil
    }
    public static func validateArchiveListing(_ text: String) throws {
        var names: [String] = []
        func safe(_ path: String, base: [String] = []) -> Bool {
            guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else { return false }
            var components = base
            for item in path.split(separator: "/") {
                if item == ".." { guard !components.isEmpty else { return false }; components.removeLast() }
                else if item != "." { components.append(String(item)) }
            }
            return !components.isEmpty
        }
        for line in text.split(separator: "\n") {
            let parts = line.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 9, let kind = parts[0].first, ["-", "d", "l"].contains(String(kind)) else { throw AnalysisError.message("运行包包含不安全的归档条目") }
            let entry = String(parts[8])
            let pair = entry.components(separatedBy: " -> ")
            let name = pair[0]
            guard !name.split(separator: "/").contains(".."), safe(name), !entry.contains(" link to ") else { throw AnalysisError.message("运行包路径越界") }
            if kind == "l" {
                guard pair.count == 2, safe(pair[1], base: Array(name.split(separator: "/").dropLast()).map(String.init)) else { throw AnalysisError.message("运行包符号链接越界") }
            } else { guard pair.count == 1 else { throw AnalysisError.message("运行包归档条目无效") } }
            names.append(name)
        }
        guard names.contains("manifest.json"), names.contains("bin/dayu-fins") else { throw AnalysisError.message("运行包缺少入口或清单") }
    }
    public func install(_ release: DayuFilingsRelease, tier: DayuFilingsTier, firstInstall: Bool,
                        progress: @escaping @Sendable (DayuInstallProgress) -> Void) async throws -> DayuFilingsInstallation {
        try release.manifest.validate()
        guard let asset = release.manifest.tiers[tier.rawValue], let url = release.assets[asset.fileName], let shaURL = release.assets[asset.fileName + ".sha256"],
              AppUpdater.isAllowedOfficialDownloadURL(url), AppUpdater.isAllowedOfficialDownloadURL(shaURL) else { throw AnalysisError.message("Dayu 发布资产缺失") }
        let fm = FileManager.default, txID = UUID().uuidString
        let store = DayuFilingsTransactionStore(layout: layout, workspace: workspace)
        try store.validateWorkspaceOwnership()
        let stage = store.stage(layout.runtimeRoot, txID), modelsStage = store.stage(layout.modelsRoot, txID)
        let total = tier == .full ? 5 : 4
        try fm.createDirectory(at: layout.runtimeRoot, withIntermediateDirectories: true)
        guard try availableBytes(layout.runtimeRoot) >= max(asset.minDiskBytes, tier == .full ? 4_500_000_000 : 1_200_000_000) else { throw AnalysisError.message("磁盘空间不足") }
        let archive = layout.runtimeRoot.appendingPathComponent(".download-\(txID).tar.gz")
        defer { try? fm.removeItem(at: archive) }
        do {
            progress(.init(step: 1, total: total, detail: "验证来源与磁盘空间"))
            let (shaData, shaHTTP) = try await request(shaURL)
            guard shaHTTP.statusCode == 200, shaData.count < 512, try Self.checksum(shaData, fileName: asset.fileName) == asset.sha256.lowercased() else { throw AnalysisError.message("发布清单与校验文件不一致") }
            progress(.init(step: 2, total: total, detail: "下载运行包"))
            let downloadedHash = try await download(url, archive) { fraction in progress(.init(step: 2, total: total, detail: "下载运行包", fraction: fraction)) }
            try Task.checkCancellation()
            let archiveBytes = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard Int64(archiveBytes) == asset.bytes, downloadedHash == asset.sha256.lowercased() else { throw AnalysisError.message("Dayu 运行包 SHA-256 校验失败") }
            progress(.init(step: 3, total: total, detail: "安全解压与运行包检查"))
            let listing = try await runner(URL(fileURLWithPath: "/usr/bin/tar"), ["-tvzf", archive.path], 120)
            try Self.validateArchiveListing(String(decoding: listing, as: UTF8.self))
            try fm.createDirectory(at: stage, withIntermediateDirectories: true)
            _ = try await runner(URL(fileURLWithPath: "/usr/bin/tar"), ["--no-same-owner", "-xzf", archive.path, "-C", stage.path], 180)
            let manifest = try DayuFilingsManifest.load(at: stage)
            guard manifest.tier == tier, manifest.version == release.version, manifest.doclingVersion == (tier == .full ? release.manifest.doclingVersion : nil) else { throw AnalysisError.message("下载的运行包档位或版本不匹配") }
            let binary = stage.appendingPathComponent("bin/dayu-fins")
            var status = try await DayuFilingsCLI.probe(binary: binary, models: layout.models, contact: layout.contact, manifest: manifest, timeout: 10, requireModels: false, runner: runner)
            var operation: DayuModelsOperation = .none
            if tier == .full {
                progress(.init(step: 4, total: total, detail: "PDF 模型与独立进程离线验证"))
                var reused = false
                if let data = try? Data(contentsOf: layout.models.appendingPathComponent("models-manifest.json")),
                   let model = try? JSONSerialization.jsonObject(with: data) as? [String: Any], model["doclingVersion"] as? String == manifest.doclingVersion {
                    do { try await DayuFilingsCLI.verify(binary: binary, models: layout.models, runner: runner); reused = true }
                    catch is CancellationError { throw CancellationError() } catch { reused = false }
                }
                if reused { operation = .reuse }
                else {
                    try fm.createDirectory(at: layout.modelsRoot, withIntermediateDirectories: true)
                    _ = try await runner(binary, ["models", "download", "--stage-dir", modelsStage.path], 3600)
                    try await DayuFilingsCLI.verify(binary: binary, models: modelsStage, runner: runner)
                    operation = .replace
                }
                status = try await DayuFilingsCLI.probe(binary: binary, models: operation == .reuse ? layout.models : modelsStage, contact: layout.contact, manifest: manifest, timeout: 10, runner: runner)
            }
            status.models.path = layout.models.path
            let installation = DayuFilingsInstallation(manifest: manifest, status: status, runtimeBytes: DayuWorkspaceStats.diskUsage(stage))
            try Task.checkCancellation() // Last cancellation point. No awaits after the transaction marker.
            progress(.init(step: total, total: total, detail: "提交运行包与模型", committing: true))
            let tx = DayuCommitTransaction(txID: txID, modelsOperation: operation,
                runtimeHasBackup: fm.fileExists(atPath: layout.current.path), modelsHasBackup: fm.fileExists(atPath: layout.models.path), firstInstall: firstInstall)
            try store.commit(tx)
            return installation
        } catch {
            // A failed recovery marker is preserved for deterministic next-start repair.
            if !fm.fileExists(atPath: layout.transaction.path), (try? store.validateWorkspaceOwnership()) != nil {
                try? fm.removeItem(at: stage); try? fm.removeItem(at: modelsStage)
            }
            throw error
        }
    }
}
