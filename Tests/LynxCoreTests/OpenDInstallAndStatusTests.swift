import Foundation
import Darwin
import Testing
@testable import LynxCore
@testable import LynxApp

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value
    init(_ initial: Value) { self.storage = initial }
    func withValue<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
    var value: Value { withValue { $0 } }
}

private final class AsyncSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard !signaled else { return [] }
            signaled = true
            let current = waiters
            waiters.removeAll()
            return current
        }
        for waiter in toResume { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let immediate: Bool = lock.withLock {
                if signaled { return true }
                waiters.append(cont)
                return false
            }
            if immediate { cont.resume() }
        }
    }
}

private func makeSyntheticBundle(
    at appURL: URL,
    bundleID: String?,
    executable: String?,
    shortVersion: String?,
    bundleVersion: String? = "0",
    createExecutable: Bool = true,
    executablePermissions: Int = 0o755,
    extraMarkerInContents: String? = nil
) throws {
    let fm = FileManager.default
    let contents = appURL.appendingPathComponent("Contents", isDirectory: true)
    let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
    try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
    var plist: [String: Any] = [:]
    if let bundleID { plist["CFBundleIdentifier"] = bundleID }
    if let executable { plist["CFBundleExecutable"] = executable }
    if let shortVersion { plist["CFBundleShortVersionString"] = shortVersion }
    if let bundleVersion { plist["CFBundleVersion"] = bundleVersion }
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    if createExecutable, let executable, !executable.contains("/"), !executable.contains("..") {
        let execURL = macOS.appendingPathComponent(executable)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: execURL)
        try fm.setAttributes([.posixPermissions: executablePermissions], ofItemAtPath: execURL.path)
    }
    if let extraMarkerInContents {
        try Data(extraMarkerInContents.utf8).write(to: contents.appendingPathComponent("marker.txt"))
    }
}

/// Maps fake `.dmg` files to local staging directories so installer discovery/mount logic runs deterministically offline.
private func makeMockDMGDependencies(
    dmgMap: [String: URL],
    failingDMGs: Set<String> = [],
    failUnmountMountNames: Set<String> = [],
    isTargetRunning: (@Sendable (URL) async -> Bool)? = nil,
    beforeSwap: (@Sendable (URL, URL) async throws -> Void)? = nil,
    beforePostVerify: (@Sendable (URL) -> Void)? = nil,
    exchangeOverride: (@Sendable (URL, URL) -> Int32)? = nil,
    renameExclusiveOverride: (@Sendable (URL, URL) -> Int32)? = nil,
    mountedLog: LockedBox<[URL]>? = nil,
    unmountedLog: LockedBox<[URL]>? = nil
) -> OpenDInstaller.InstallDependencies {
    var deps = OpenDInstaller.InstallDependencies.live(isTargetRunning: isTargetRunning)
    deps.mountDMG = { dmgURL, mountDir, _ in
        try Task.checkCancellation()
        let key = dmgURL.lastPathComponent
        if failingDMGs.contains(key) {
            throw AnalysisError.message("模拟镜像挂载失败：\(key)")
        }
        guard let sourceDir = dmgMap[key] else {
            throw AnalysisError.message("未配置模拟镜像：\(key)")
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: mountDir.path) {
            try fm.removeItem(at: mountDir)
        }
        try fm.copyItem(at: sourceDir, to: mountDir)
        mountedLog?.withValue { $0.append(mountDir) }
    }
    deps.unmountDMG = { mountDir, _ in
        if failUnmountMountNames.contains(mountDir.lastPathComponent) {
            return false
        }
        unmountedLog?.withValue { $0.append(mountDir) }
        try? FileManager.default.removeItem(at: mountDir)
        return true
    }
    deps.verifyCodeSignature = { _, _, _ in }
    deps.copyBundle = { src, dst, _ in
        try Task.checkCancellation()
        try FileManager.default.copyItem(at: src, to: dst)
    }
    if let exchangeOverride { deps.exchangeAtomic = exchangeOverride }
    if let renameExclusiveOverride { deps.renameExclusive = renameExclusiveOverride }
    deps.beforeSwap = beforeSwap
    deps.beforePostVerify = beforePostVerify
    return deps
}

// MARK: - P0: Discovery, Mount Fail-Closed, Strict ShortVersion & Bundle-Root Containment

@Test func openDInstallerSelectsGUIDMGOverDualDirCLIIndependentOfOrder() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dual-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    for order in ["cli-first", "gui-first"] {
        let caseRoot = root.appendingPathComponent(order, isDirectory: true)
        let archiveDir = caseRoot.appendingPathComponent("archive", isDirectory: true)
        let cliDir = archiveDir.appendingPathComponent(order == "cli-first" ? "aaa_Futu_OpenD_10.12.7208_Mac" : "zzz_Futu_OpenD_10.12.7208_Mac", isDirectory: true)
        let guiDir = archiveDir.appendingPathComponent(order == "cli-first" ? "zzz_Futu_OpenD-GUI_10.12.7208_Mac" : "aaa_Futu_OpenD-GUI_10.12.7208_Mac", isDirectory: true)
        try fm.createDirectory(at: cliDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: guiDir, withIntermediateDirectories: true)

        // CLI 6.8 + sibling XML + fixrun.sh (must NOT be copied or executed).
        try makeSyntheticBundle(
            at: cliDir.appendingPathComponent("FutuOpenD.app", isDirectory: true),
            bundleID: "cn.futu.FutuOpenDGUI",
            executable: "FutuOpenD",
            shortVersion: "6.8"
        )
        try Data("<config/>".utf8).write(to: cliDir.appendingPathComponent("FutuOpenD.xml"))
        let fixrunMarker = caseRoot.appendingPathComponent("fixrun-ran")
        try Data("#!/bin/sh\ntouch '\(fixrunMarker.path)'\n".utf8).write(to: cliDir.appendingPathComponent("fixrun.sh"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cliDir.appendingPathComponent("fixrun.sh").path)

        // GUI DMG with Applications -> /Applications symlink trap + real GUI 10.12.7208.
        let dmgName = "Futu_OpenD-GUI_10.12.7208_Mac.dmg"
        try Data("fake-dmg".utf8).write(to: guiDir.appendingPathComponent(dmgName))
        let dmgContent = caseRoot.appendingPathComponent("dmg-content", isDirectory: true)
        try fm.createDirectory(at: dmgContent, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: dmgContent.appendingPathComponent("Applications"), withDestinationURL: URL(fileURLWithPath: "/Applications"))
        try makeSyntheticBundle(
            at: dmgContent.appendingPathComponent("Futu_OpenD.app", isDirectory: true),
            bundleID: "cn.futu.FutuOpenDGUI",
            executable: "Futu_OpenD",
            shortVersion: "10.12.7208",
            bundleVersion: "0"
        )

        let destDir = caseRoot.appendingPathComponent("Applications", isDirectory: true)
        let logs = LockedBox<[String]>([])
        let deps = makeMockDMGDependencies(dmgMap: [dmgName: dmgContent])

        let installed = try await OpenDInstaller.installFromLocalArchive(
            archiveURL: archiveDir,
            expectedVersion: "10.12.7208",
            destinationDirectory: destDir,
            dependencies: deps,
            onProgress: { _ in },
            onLog: { line in logs.withValue { $0.append(line) } }
        )

        #expect(installed.product == .futu)
        #expect(installed.variant == .gui)
        #expect(installed.executableName == "Futu_OpenD")
        #expect(installed.version == "10.12.7208")
        #expect(!fm.fileExists(atPath: destDir.appendingPathComponent("FutuOpenD.xml").path))
        #expect(!fm.fileExists(atPath: fixrunMarker.path))
        let finalLog = try #require(logs.value.last)
        #expect(finalLog.contains(dmgName))
        #expect(finalLog.contains("Futu_OpenD"))
        #expect(finalLog.contains("10.12.7208"))
        #expect(finalLog.contains(installed.path))
    }
}

@Test func openDInstallerEnforcesStageADMGUniquenessFailClosedMountAndFallbacks() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-stagea-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    // Helper: create an existing target 10.11.7108 to verify rejections never mutate it.
    func seedOldTarget(in dir: URL) throws -> URL {
        let target = dir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(
            at: target,
            bundleID: "cn.futu.FutuOpenDGUI",
            executable: "Futu_OpenD",
            shortVersion: "10.11.7108",
            extraMarkerInContents: "old-install"
        )
        return target
    }

    // 1. Two differently named DMGs both containing valid 10.12.7208 GUI -> MUST reject as ambiguous.
    do {
        let c = root.appendingPathComponent("ambiguous", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        let old = try seedOldTarget(in: dest)
        try Data("1".utf8).write(to: arch.appendingPathComponent("Futu_OpenD-GUI_10.12.7208.dmg"))
        try Data("2".utf8).write(to: arch.appendingPathComponent("Disk.dmg"))
        let vol1 = c.appendingPathComponent("v1", isDirectory: true)
        let vol2 = c.appendingPathComponent("v2", isDirectory: true)
        try makeSyntheticBundle(at: vol1.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        try makeSyntheticBundle(at: vol2.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let deps = makeMockDMGDependencies(dmgMap: ["Futu_OpenD-GUI_10.12.7208.dmg": vol1, "Disk.dmg": vol2])
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected ambiguity error")
        } catch {
            #expect(error.localizedDescription.contains("多个"))
            #expect(OpenDInstallation.inspect(appPath: old.path)?.version == "10.11.7108")
        }
    }

    // 2. Empty GUI-named DMG + plain Disk.dmg with unique valid GUI -> selects Disk.dmg.
    do {
        let c = root.appendingPathComponent("empty-gui-plus-disk", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: arch.appendingPathComponent("Futu_OpenD-GUI_10.12.7208.dmg"))
        try Data("2".utf8).write(to: arch.appendingPathComponent("Disk.dmg"))
        let emptyVol = c.appendingPathComponent("empty", isDirectory: true)
        let diskVol = c.appendingPathComponent("disk", isDirectory: true)
        try fm.createDirectory(at: emptyVol, withIntermediateDirectories: true)
        try makeSyntheticBundle(at: diskVol.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let deps = makeMockDMGDependencies(dmgMap: ["Futu_OpenD-GUI_10.12.7208.dmg": emptyVol, "Disk.dmg": diskVol])
        let installed = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
        #expect(installed.version == "10.12.7208")
    }

    // 3. Same-stage 1 right + 1 wrong version DMG -> selects unique matching version.
    do {
        let c = root.appendingPathComponent("one-right-one-wrong", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: arch.appendingPathComponent("a.dmg"))
        try Data("2".utf8).write(to: arch.appendingPathComponent("b.dmg"))
        let wrongVol = c.appendingPathComponent("wrong", isDirectory: true)
        let rightVol = c.appendingPathComponent("right", isDirectory: true)
        try makeSyntheticBundle(at: wrongVol.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108")
        try makeSyntheticBundle(at: rightVol.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let deps = makeMockDMGDependencies(dmgMap: ["a.dmg": wrongVol, "b.dmg": rightVol])
        let installed = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
        #expect(installed.version == "10.12.7208")
    }

    // 4. Mount failure (1 valid DMG + 1 failing DMG) -> MUST abort naming failed DMG, never pick the other!
    do {
        let c = root.appendingPathComponent("mount-fail-pair", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        let old = try seedOldTarget(in: dest)
        try Data("1".utf8).write(to: arch.appendingPathComponent("Futu_OpenD-GUI_10.12.7208.dmg"))
        try Data("2".utf8).write(to: arch.appendingPathComponent("Second.dmg"))
        let vol1 = c.appendingPathComponent("v1", isDirectory: true)
        try makeSyntheticBundle(at: vol1.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let unmounted = LockedBox<[URL]>([])
        let deps = makeMockDMGDependencies(dmgMap: ["Futu_OpenD-GUI_10.12.7208.dmg": vol1], failingDMGs: ["Second.dmg"], unmountedLog: unmounted)
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected mount failure abort")
        } catch {
            #expect(error.localizedDescription.contains("Second.dmg"))
            #expect(OpenDInstallation.inspect(appPath: old.path)?.version == "10.11.7108")
            #expect(!unmounted.value.isEmpty)
        }
    }

    // 5. Mount failure DMG + bare valid GUI .app -> MUST abort, never fall back to Stage B!
    do {
        let c = root.appendingPathComponent("mount-fail-plus-bare", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: arch.appendingPathComponent("Broken.dmg"))
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let deps = makeMockDMGDependencies(dmgMap: [:], failingDMGs: ["Broken.dmg"])
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected mount failure without Stage B fallback")
        } catch {
            #expect(error.localizedDescription.contains("Broken.dmg"))
            #expect(!fm.fileExists(atPath: dest.appendingPathComponent("Futu_OpenD.app").path))
        }
    }

    // 6. Cleanly mounted empty DMG + bare valid GUI .app -> falls back to Stage B and installs cleanly.
    do {
        let c = root.appendingPathComponent("empty-dmg-plus-bare", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: arch.appendingPathComponent("Empty.dmg"))
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let emptyVol = c.appendingPathComponent("empty", isDirectory: true)
        try fm.createDirectory(at: emptyVol, withIntermediateDirectories: true)
        let deps = makeMockDMGDependencies(dmgMap: ["Empty.dmg": emptyVol])
        let installed = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
        #expect(installed.version == "10.12.7208")
    }

    // 7. Wrong-version DMG + bare valid GUI .app -> rejects version mismatch without Stage B fallback.
    do {
        let c = root.appendingPathComponent("wrong-dmg-plus-bare", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: arch.appendingPathComponent("Old.dmg"))
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let wrongVol = c.appendingPathComponent("wrong", isDirectory: true)
        try makeSyntheticBundle(at: wrongVol.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.10.5000")
        let deps = makeMockDMGDependencies(dmgMap: ["Old.dmg": wrongVol])
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected version mismatch rejection")
        } catch {
            #expect(error.localizedDescription.contains("10.10.5000"))
        }
    }

    // 8. CLI-only and renamed CLI (Futu_OpenD.app with FutuOpenD exec 6.8) -> rejected with observed values.
    for bundleName in ["FutuOpenD.app", "Futu_OpenD.app"] {
        let c = root.appendingPathComponent("cli-\(bundleName)", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        let old = try seedOldTarget(in: dest)
        try makeSyntheticBundle(at: arch.appendingPathComponent(bundleName), bundleID: "cn.futu.FutuOpenDGUI", executable: "FutuOpenD", shortVersion: "6.8")
        let deps = makeMockDMGDependencies(dmgMap: [:])
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected CLI-only rejection")
        } catch {
            #expect(error.localizedDescription.contains("FutuOpenD"))
            #expect(error.localizedDescription.contains("6.8"))
            #expect(OpenDInstallation.inspect(appPath: old.path)?.version == "10.11.7108")
        }
    }
}

@Test func openDInspectionRejectsBundleEscapeSymlinksAndNonExecutable() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-escape-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    let outsideBin = root.appendingPathComponent("outside/bin", isDirectory: true)
    try fm.createDirectory(at: outsideBin, withIntermediateDirectories: true)
    let outsideExec = outsideBin.appendingPathComponent("Futu_OpenD")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: outsideExec)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outsideExec.path)

    // 1. Contents symlink pointing outside .app.
    let escapeContentsApp = root.appendingPathComponent("EscapeContents.app", isDirectory: true)
    let outsideContents = root.appendingPathComponent("outside/Contents", isDirectory: true)
    try fm.createDirectory(at: outsideContents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    let outPlist = try PropertyListSerialization.data(fromPropertyList: [
        "CFBundleIdentifier": "cn.futu.FutuOpenDGUI",
        "CFBundleExecutable": "Futu_OpenD",
        "CFBundleShortVersionString": "10.12.7208"
    ], format: .xml, options: 0)
    try outPlist.write(to: outsideContents.appendingPathComponent("Info.plist"))
    try fm.copyItem(at: outsideExec, to: outsideContents.appendingPathComponent("MacOS/Futu_OpenD"))
    try fm.createDirectory(at: escapeContentsApp, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: escapeContentsApp.appendingPathComponent("Contents"), withDestinationURL: outsideContents)
    #expect(OpenDInstallation.inspect(appPath: escapeContentsApp.path) == nil)

    // 2. Contents/MacOS symlink pointing to /outside/bin.
    let escapeMacOSApp = root.appendingPathComponent("EscapeMacOS.app", isDirectory: true)
    try fm.createDirectory(at: escapeMacOSApp.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try outPlist.write(to: escapeMacOSApp.appendingPathComponent("Contents/Info.plist"))
    try fm.createSymbolicLink(at: escapeMacOSApp.appendingPathComponent("Contents/MacOS"), withDestinationURL: outsideBin)
    #expect(OpenDInstallation.inspect(appPath: escapeMacOSApp.path) == nil)

    // 3. Final executable symlink pointing outside .app.
    let escapeExecApp = root.appendingPathComponent("EscapeExec.app", isDirectory: true)
    try makeSyntheticBundle(at: escapeExecApp, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208", createExecutable: false)
    try fm.createSymbolicLink(at: escapeExecApp.appendingPathComponent("Contents/MacOS/Futu_OpenD"), withDestinationURL: outsideExec)
    #expect(OpenDInstallation.inspect(appPath: escapeExecApp.path) == nil)

    // 4. Sibling prefix Contents/MacOS_evil traversal.
    let siblingApp = root.appendingPathComponent("Sibling.app", isDirectory: true)
    try makeSyntheticBundle(at: siblingApp, bundleID: "cn.futu.FutuOpenDGUI", executable: "../MacOS_evil/Futu_OpenD", shortVersion: "10.12.7208", createExecutable: false)
    let macOSEvil = siblingApp.appendingPathComponent("Contents/MacOS_evil", isDirectory: true)
    try fm.createDirectory(at: macOSEvil, withIntermediateDirectories: true)
    try fm.copyItem(at: outsideExec, to: macOSEvil.appendingPathComponent("Futu_OpenD"))
    #expect(OpenDInstallation.inspect(appPath: siblingApp.path) == nil)

    // 5. Non-executable binary (0644).
    let nonExecApp = root.appendingPathComponent("NonExec.app", isDirectory: true)
    try makeSyntheticBundle(at: nonExecApp, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208", executablePermissions: 0o644)
    #expect(OpenDInstallation.inspect(appPath: nonExecApp.path) == nil)
}

@Test func openDInstallerPostVerifyRejectsMissingShortVersionWithoutCrashAndRollsBack() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-f10-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }

    for bundleVersion in ["0", "10.12.7208"] {
        // Test BOTH existing target rollback and first-install undo.
        for hasExisting in [true, false] {
            let c = root.appendingPathComponent("bv-\(bundleVersion)-\(hasExisting)", isDirectory: true)
            let arch = c.appendingPathComponent("arch", isDirectory: true)
            let dest = c.appendingPathComponent("dest", isDirectory: true)
            try fm.createDirectory(at: arch, withIntermediateDirectories: true)
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
            let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
            if hasExisting {
                try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108", extraMarkerInContents: "old")
            }

            let deps = makeMockDMGDependencies(
                dmgMap: [:],
                beforePostVerify: { installedURL in
                    let plist: [String: Any] = [
                        "CFBundleIdentifier": "cn.futu.FutuOpenDGUI",
                        "CFBundleExecutable": "Futu_OpenD",
                        "CFBundleVersion": bundleVersion
                    ]
                    if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                        try? data.write(to: installedURL.appendingPathComponent("Contents/Info.plist"))
                    }
                }
            )

            do {
                _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
                Issue.record("Expected missing CFBundleShortVersionString rejection")
            } catch let err as OpenDInstallError {
                if hasExisting {
                    #expect(err == .replacementFailed(reason: "落盘复核失败：缺少 CFBundleShortVersionString（CFBundleVersion=\(bundleVersion)）", rolledBack: true))
                    #expect(OpenDInstallation.inspect(appPath: target.path)?.version == "10.11.7108")
                } else {
                    #expect(err == .replacementFailed(reason: "落盘复核失败：缺少 CFBundleShortVersionString（CFBundleVersion=\(bundleVersion)）", rolledBack: false))
                    #expect(!fm.fileExists(atPath: target.path))
                }
            }
        }
    }
}

// MARK: - P0: Pre-Check Locked Branch, Atomic Swap, Concurrency, Backup Preservation & Running Guard

@Test func openDInstallerProtectsConcurrentInstallerOnFirstInstallAndUpgradeAndPreservesBackupOnRollbackFailure() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-f02-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }

    // 1. First install (absent at pre-check), concurrent B appears during ditto -> RENAME_EXCL fails EEXIST, B untouched.
    do {
        let c = root.appendingPathComponent("first-occupied", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let deps = makeMockDMGDependencies(
            dmgMap: [:],
            beforeSwap: { _, target in
                try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.9999", extraMarkerInContents: "concurrent-B")
            }
        )
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected targetOccupied")
        } catch let err as OpenDInstallError {
            #expect(err == .targetOccupied(path: dest.appendingPathComponent("Futu_OpenD.app").path))
            let marker = try String(contentsOf: dest.appendingPathComponent("Futu_OpenD.app/Contents/marker.txt"), encoding: .utf8)
            #expect(marker == "concurrent-B")
        }
    }

    // 2. Existing A replaced by B during ditto -> identity mismatch aborts, B untouched.
    do {
        let c = root.appendingPathComponent("upgrade-changed", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108", extraMarkerInContents: "old-A")
        let deps = makeMockDMGDependencies(
            dmgMap: [:],
            beforeSwap: { _, targetURL in
                try FileManager.default.removeItem(at: targetURL)
                try makeSyntheticBundle(at: targetURL, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.8888", extraMarkerInContents: "new-B")
            }
        )
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected targetChanged")
        } catch let err as OpenDInstallError {
            if case .targetChanged = err { } else { Issue.record("Unexpected error \(err)") }
            let marker = try String(contentsOf: target.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
            #expect(marker == "new-B")
        }
    }

    // 3. Existing A vanishes during ditto -> aborts without falling back to RENAME_EXCL.
    do {
        let c = root.appendingPathComponent("upgrade-vanished", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108")
        let deps = makeMockDMGDependencies(
            dmgMap: [:],
            beforeSwap: { _, targetURL in try FileManager.default.removeItem(at: targetURL) }
        )
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected targetChanged on vanish")
        } catch let err as OpenDInstallError {
            if case .targetChanged = err { } else { Issue.record("Unexpected error \(err)") }
            #expect(!fm.fileExists(atPath: target.path))
        }
    }

    // 4. Rollback failure preserves backup OUTSIDE workDir and reports exact backupPath.
    do {
        let c = root.appendingPathComponent("rollback-fail", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        let work = c.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108", extraMarkerInContents: "precious-old")

        let swapCalls = LockedBox(0)
        let deps = makeMockDMGDependencies(
            dmgMap: [:],
            beforePostVerify: { installedURL in
                try? Data("corrupt".utf8).write(to: installedURL.appendingPathComponent("Contents/Info.plist"))
            },
            exchangeOverride: { src, dst in
                let call = swapCalls.withValue { $0 += 1; return $0 }
                if call == 1 {
                    return Darwin.renamex_np(src.path, dst.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
                }
                return EACCES
            }
        )
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, workDirectory: work, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected rollbackFailed")
        } catch let err as OpenDInstallError {
            if case let .rollbackFailed(_, backupPath, preservedKind) = err {
                #expect(preservedKind == .originalBackup)
                #expect(err.localizedDescription.contains("原有 OpenD 备份"))
                #expect(!fm.fileExists(atPath: work.path)) // workDir was cleaned
                #expect(fm.fileExists(atPath: backupPath)) // backup survived outside workDir!
                let marker = try String(contentsOf: URL(fileURLWithPath: backupPath).appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
                #expect(marker == "precious-old")
            } else {
                Issue.record("Expected rollbackFailed, got \(err)")
            }
        }
    }

    // 5. Secondary running check right before swap intercepts an app started during ditto.
    do {
        let c = root.appendingPathComponent("running-before-swap", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108")
        let runningChecks = LockedBox(0)
        let deps = makeMockDMGDependencies(
            dmgMap: [:],
            isTargetRunning: { _ in
                runningChecks.withValue { $0 += 1; return $0 >= 2 }
            }
        )
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected targetRunning on second check")
        } catch let err as OpenDInstallError {
            #expect(err == .targetRunning(path: target.path))
            #expect(OpenDInstallation.inspect(appPath: target.path)?.version == "10.11.7108")
        }
    }

    // 6. Unmount failure preserves mounted directory (does NOT rm -rf an active mountpoint).
    do {
        let c = root.appendingPathComponent("unmount-fail", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        let work = c.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: arch.appendingPathComponent("Futu_OpenD-GUI_10.12.7208.dmg"))
        let vol = c.appendingPathComponent("vol", isDirectory: true)
        try makeSyntheticBundle(at: vol.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let deps = makeMockDMGDependencies(dmgMap: ["Futu_OpenD-GUI_10.12.7208.dmg": vol], failUnmountMountNames: ["dmg-0"])
        let installed = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, workDirectory: work, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
        #expect(installed.version == "10.12.7208")
        #expect(fm.fileExists(atPath: work.appendingPathComponent("mounts/dmg-0").path))
    }
}

// MARK: - P0/F01/F11: AppStore Late Cancel vs Early Cancel & Ordered FIFO Logs (Isolated, Synchronized)

@Test @MainActor func appStoreInstallHandlesEarlyCancelLateCancelSuccessAndLateCancelRollbackFailure() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-f01-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let release = OpenDReleaseInfo(version: "10.12.7208", downloadURL: URL(string: "https://softwaredownload.futunn.com/Futu_OpenD_10.12.7208_Mac.tar.gz")!)

    func makeIsolatedStore(configURL: URL) -> AppStore {
        let store = AppStore(preview: false, configurationURL: configURL)
        store.openDInstallSearchPaths = []
        store.refreshOpenDInstallation()
        store.openDLatestRelease = release
        return store
    }

    // 1. Early cancel synchronized on stage entry -> silent cancellation, ordered FIFO logs, no openDInstallError.
    do {
        let store = makeIsolatedStore(configURL: root.appendingPathComponent("c1/config.json"))
        let enteredDownload = LockedBox<CheckedContinuation<Void, Never>?>(nil)
        let enteredFlag = LockedBox(false)
        store.installOpenDRunner = { _, _, _, onLog in
            onLog("[2/4] 开始下载")
            onLog("[2/4] 下载中 50%")
            let cont = enteredDownload.withValue { c -> CheckedContinuation<Void, Never>? in
                enteredFlag.withValue { $0 = true }
                let taken = c; c = nil; return taken
            }
            cont?.resume()
            try await Task.sleep(for: .seconds(5))
            throw CancellationError()
        }
        store.startOpenDInstall()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if enteredFlag.value {
                cont.resume()
            } else {
                enteredDownload.withValue { $0 = cont }
            }
        }
        store.cancelOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.openDInstallError == nil)
        #expect(store.openDInstallLogs == ["[2/4] 开始下载", "[2/4] 下载中 50%", "安装已取消"])
    }

    // 2. Late cancel after critical section entry -> real disk success wins, FIFO order intact, persisted config reloaded.
    do {
        let dir = root.appendingPathComponent("c2", isDirectory: true)
        let cfgURL = dir.appendingPathComponent("config.json")
        let installedApp = dir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: installedApp, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let store = makeIsolatedStore(configURL: cfgURL)
        let enteredCritical = LockedBox<CheckedContinuation<Void, Never>?>(nil)
        let enteredFlag = LockedBox(false)
        store.installOpenDRunner = { _, _, _, onLog in
            onLog("[4/4] 进入替换临界区")
            let cont = enteredCritical.withValue { c -> CheckedContinuation<Void, Never>? in
                enteredFlag.withValue { $0 = true }
                let taken = c; c = nil; return taken
            }
            cont?.resume()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            onLog("[4/4] 安装完成：源=Futu_OpenD-GUI.dmg，可执行文件=Futu_OpenD，目标=\(installedApp.path)，实测版本=10.12.7208 ✓")
            return try #require(OpenDInstallation.inspect(appPath: installedApp.path))
        }
        store.startOpenDInstall()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if enteredFlag.value {
                cont.resume()
            } else {
                enteredCritical.withValue { $0 = cont }
            }
        }
        store.cancelOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.openDInstallError == nil)
        #expect(store.futuPlugin.customAppPath == installedApp.path)
        let reloaded = try ConfigurationFile(url: cfgURL).load()
        #expect(reloaded.effectivePlugins.futuOpenD.customAppPath == installedApp.path)
        #expect(store.openDInstallation?.version == "10.12.7208")
        #expect(store.openDInstallLogs.count == 3)
        #expect(store.openDInstallLogs[0] == "[4/4] 进入替换临界区")
        #expect(store.openDInstallLogs[1].contains("实测版本=10.12.7208"))
        #expect(store.openDInstallLogs[2].contains("10.12.7208"))
        #expect(store.openDInstallLogs[2].contains("已忽略替换后的晚取消"))
    }

    // 3. Late cancel + rollbackFailed -> NEVER swallowed as cancel; error & final log report backupPath.
    do {
        let dir = root.appendingPathComponent("c3", isDirectory: true)
        let store = makeIsolatedStore(configURL: dir.appendingPathComponent("config.json"))
        let backupPath = "/Applications/.Futu_OpenD.backup-test.app"
        let enteredRollback = LockedBox<CheckedContinuation<Void, Never>?>(nil)
        let enteredFlag = LockedBox(false)
        store.installOpenDRunner = { _, _, _, onLog in
            onLog("[4/4] 开始回滚")
            let cont = enteredRollback.withValue { c -> CheckedContinuation<Void, Never>? in
                enteredFlag.withValue { $0 = true }
                let taken = c; c = nil; return taken
            }
            cont?.resume()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            throw OpenDInstallError.rollbackFailed(reason: "落盘复核失败", backupPath: backupPath)
        }
        store.startOpenDInstall()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if enteredFlag.value {
                cont.resume()
            } else {
                enteredRollback.withValue { $0 = cont }
            }
        }
        store.cancelOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.openDInstallError?.contains(backupPath) == true)
        #expect(store.openDInstallLogs.first == "[4/4] 开始回滚")
        #expect(store.openDInstallLogs.last?.contains(backupPath) == true)
        #expect(store.openDInstallLogs.last != "安装已取消")
    }
}

// MARK: - P1: Identity, Product Isolation, Manual & Historical CLI Guardrails (F04, F05, F11, F13)

@Test @MainActor func openDIdentityRejectsUnrelatedAppsAndManualCLISelectionPreservesOriginalPath() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-f04-f11-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let validFutu = root.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: validFutu, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")

    let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("config.json"))
    store.setCustomOpenDAppPath(validFutu.path)
    #expect(store.futuPlugin.customAppPath == validFutu.path)
    #expect(store.openDInstallError == nil)

    // Negatives with real executables: Future, renamed Calculator (OpenD.app), OpenDoor, MoomooDesktop, Safari.
    let negatives: [(String, String, String)] = [
        ("Future.app", "com.example.future", "Future"),
        ("OpenD.app", "com.apple.calculator", "Calculator"),
        ("OpenDoor.app", "com.example.opendoor", "OpenDoor"),
        ("MoomooDesktop.app", "com.moomoo.MoomooDesktop", "MoomooDesktop"),
        ("Safari.app", "com.apple.Safari", "Safari")
    ]
    for (name, bid, exec) in negatives {
        let app = root.appendingPathComponent("neg/\(name)", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: bid, executable: exec, shortVersion: "1.0")
        #expect(OpenDInstallation.inspect(appPath: app.path) == nil, "Expected nil for \(name) (\(bid))")
        store.setCustomOpenDAppPath(app.path)
        #expect(store.futuPlugin.customAppPath == validFutu.path)
        #expect(store.openDInstallError != nil)
    }

    // Manual CLI rejection (F11): Futu CLI (original & renamed) + evidenced moomoo CLI.
    let futuCLI = root.appendingPathComponent("cli1/FutuOpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: futuCLI, bundleID: "cn.futu.FutuOpenDGUI", executable: "FutuOpenD", shortVersion: "6.8")
    let renamedFutuCLI = root.appendingPathComponent("cli2/Futu_OpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: renamedFutuCLI, bundleID: "cn.futu.FutuOpenDGUI", executable: "FutuOpenD", shortVersion: "6.8")
    let moomooCLIDir = root.appendingPathComponent("cli3", isDirectory: true)
    let moomooCLI = moomooCLIDir.appendingPathComponent("moomooOpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: moomooCLI, bundleID: "com.moomoo.MoomooOpenDGUI", executable: "moomooOpenD", shortVersion: "6.8")
    try Data("<xml/>".utf8).write(to: moomooCLIDir.appendingPathComponent("moomooOpenD.xml"))

    for cli in [futuCLI, renamedFutuCLI, moomooCLI] {
        #expect(OpenDInstallation.inspect(appPath: cli.path)?.isCLI == true)
        store.setCustomOpenDAppPath(cli.path)
        #expect(store.futuPlugin.customAppPath == validFutu.path)
        let persisted = try ConfigurationFile(url: root.appendingPathComponent("config.json")).load()
        #expect(persisted.effectivePlugins.futuOpenD.customAppPath == validFutu.path)
        #expect(store.openDInstallError?.contains("命令行版") == true)
    }

    // Positives (F04 + F05): moomoo GUI & bundle-ID-only unknown moomoo positive.
    let moomooGUI = root.appendingPathComponent("pos/moomoo_OpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: moomooGUI, bundleID: "com.moomoo.MoomooOpenDGUI", executable: "moomoo_OpenD", shortVersion: "9.0.1")
    let moomooInspected = try #require(OpenDInstallation.inspect(appPath: moomooGUI.path))
    #expect(moomooInspected.product == .moomoo && moomooInspected.variant == .gui)

    let moomooUnknown = root.appendingPathComponent("pos/MoomooCustom.app", isDirectory: true)
    try makeSyntheticBundle(at: moomooUnknown, bundleID: "com.moomoo.MoomooOpenDGUI", executable: "MoomooLauncher", shortVersion: nil, bundleVersion: "0")
    let unknownInspected = try #require(OpenDInstallation.inspect(appPath: moomooUnknown.path))
    #expect(unknownInspected.product == .moomoo && unknownInspected.variant == .unknown && unknownInspected.version == nil)

    // Product isolation (F05): low-version & nil-version moomoo never enter Futu auto-update.
    store.openDLatestRelease = OpenDReleaseInfo(version: "10.12.7208", downloadURL: URL(string: "https://softwaredownload.futunn.com/Futu_OpenD_10.12.7208_Mac.tar.gz")!)
    for moomooApp in [moomooGUI, moomooUnknown] {
        store.setCustomOpenDAppPath(moomooApp.path)
        #expect(store.futuPlugin.customAppPath == moomooApp.path)
        #expect(!store.openDUpdateAvailable)
        #expect(!store.canCompareFutuRelease)
        #expect(!store.canStartFutuOpenDInstall)
        let futuInstallCalled = LockedBox(false)
        store.installOpenDRunner = { _, _, _, _ in
            futuInstallCalled.withValue { $0 = true }
            return moomooInspected
        }
        store.startOpenDInstall()
        #expect(!futuInstallCalled.value)
        #expect(!store.installingOpenD)
        #expect(store.futuPlugin.customAppPath == moomooApp.path)
    }
}

@Test @MainActor func historicalFutuAndMoomooCLIRouteToProductSpecificRepairActions() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-f13-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    // 1. Pre-seeded old config pointing to historical misinstalled Futu CLI 6.8.
    do {
        let futuCLI = root.appendingPathComponent("futu/Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: futuCLI, bundleID: "cn.futu.FutuOpenDGUI", executable: "FutuOpenD", shortVersion: "6.8")
        let cfgURL = root.appendingPathComponent("futu/config.json")
        var cfg = AppConfiguration()
        cfg.plugins = BrokerPluginsConfiguration(futuOpenD: FutuOpenDPluginConfig(enabled: true, port: 11111, customAppPath: futuCLI.path))
        try ConfigurationFile(url: cfgURL).save(cfg)

        let store = AppStore(preview: false, configurationURL: cfgURL)
        #expect(store.openDInstallation?.product == .futu)
        #expect(store.openDInstallation?.isCLI == true)
        #expect(store.openDInstallation?.needsFutuGUIReinstall == true)
        #expect(store.canStartFutuOpenDInstall == true)
        #expect(PluginsPage.visualState(for: store) == .misinstalledCLI)
        #expect(PluginsPage.portStatus(for: store, onboarding: true).text == "需重装图形版")
        #expect(LynxMenu.shouldShowOpenDFaultBanner(for: store) == true)
        #expect(LynxMenu.alertAction(for: store) == .reinstallFutuGUI)

        // Port handshake fact preserved independently if another service answers on 11111.
        store.lastHandshake = Date()
        #expect(PluginsPage.visualState(for: store) == .misinstalledCLI)
        #expect(PluginsPage.portStatus(for: store, onboarding: false).text == "已连接")
        store.lastHandshake = nil

        var launchCalls = 0
        store.openApplication = { _, cb in launchCalls += 1; cb(nil) }
        store.launchOpenDApp()
        #expect(launchCalls == 0)
        #expect(store.openDInstallError?.contains("命令行版") == true)
    }

    // 2. Pre-seeded old config pointing to evidenced historical moomoo CLI.
    do {
        let moomooDir = root.appendingPathComponent("moomoo", isDirectory: true)
        let moomooCLI = moomooDir.appendingPathComponent("moomooOpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: moomooCLI, bundleID: "com.moomoo.MoomooOpenDGUI", executable: "moomooOpenD", shortVersion: "6.8")
        try Data("<xml/>".utf8).write(to: moomooDir.appendingPathComponent("moomooOpenD.xml"))
        let cfgURL = moomooDir.appendingPathComponent("config.json")
        var cfg = AppConfiguration()
        cfg.plugins = BrokerPluginsConfiguration(futuOpenD: FutuOpenDPluginConfig(enabled: true, port: 11111, customAppPath: moomooCLI.path))
        try ConfigurationFile(url: cfgURL).save(cfg)

        let store = AppStore(preview: false, configurationURL: cfgURL)
        #expect(store.openDInstallation?.product == .moomoo)
        #expect(store.openDInstallation?.isCLI == true)
        #expect(store.openDInstallation?.needsFutuGUIReinstall == false)
        #expect(store.canStartFutuOpenDInstall == false)
        #expect(PluginsPage.visualState(for: store) == .misinstalledCLI)
        #expect(PluginsPage.portStatus(for: store, onboarding: true).text == "需改选图形版")
        #expect(LynxMenu.shouldShowOpenDFaultBanner(for: store) == true)
        #expect(LynxMenu.alertAction(for: store) == .openDataSources)

        var launchCalls = 0
        let installCalls = LockedBox(0)
        store.openApplication = { _, cb in launchCalls += 1; cb(nil) }
        store.installOpenDRunner = { _, _, _, _ in installCalls.withValue { $0 += 1 }; throw CancellationError() }
        store.launchOpenDApp()
        store.startOpenDInstall()
        #expect(launchCalls == 0)
        #expect(installCalls.value == 0)
        #expect(store.futuPlugin.customAppPath == moomooCLI.path)

        // Switching to valid moomoo GUI recovers out of .misinstalledCLI.
        let moomooGUI = moomooDir.appendingPathComponent("moomoo_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: moomooGUI, bundleID: "com.moomoo.MoomooOpenDGUI", executable: "moomoo_OpenD", shortVersion: "10.12.7208")
        store.setCustomOpenDAppPath(moomooGUI.path)
        #expect(store.openDInstallation?.isGUI == true)
        #expect(PluginsPage.visualState(for: store) == .waitingLogin)
    }
}

// MARK: - P1: Path Running State, Launch Grace Tokens, Heartbeat Priority & Dual-Market Disconnect (F06, F07, F12)

@Test @MainActor func openDRunningStateGraceTokensAndHeartbeatPriorityWorkEndToEnd() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-f06-f12-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let appA = root.appendingPathComponent("A/Futu_OpenD.app", isDirectory: true)
    let appB = root.appendingPathComponent("B/Futu_OpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: appA, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
    try makeSyntheticBundle(at: appB, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")

    let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("config.json"))
    var pref = store.preferences
    pref.connectionNotifications = true
    store.setPreferences(pref)
    var sentNotifications: [String] = []
    store.notificationSink = { title, _, _ in sentNotifications.append(title) }

    // Same Bundle ID running at B does NOT mark A as running!
    store.runningApplicationsProvider = {
        [RunningOpenDApp(bundleIdentifier: "cn.futu.FutuOpenDGUI", bundleURL: appB, executableURL: appB.appendingPathComponent("Contents/MacOS/Futu_OpenD"), isTerminated: false)]
    }
    store.setCustomOpenDAppPath(appA.path)
    #expect(store.openDRunning == false)

    // Launch A at t0 with delayed error callback; switch to B at t+5s -> B reports portNotReady, A's late error is discarded!
    let t0 = Date(timeIntervalSince1970: 1_900_000_000)
    var testNow = t0
    store.openDInstallSearchPaths = []
    store.nowProvider = { testNow }
    var capturedCallbackA: (@Sendable (Error?) -> Void)?
    store.openApplication = { _, cb in capturedCallbackA = cb }
    store.launchOpenDApp(now: t0)
    #expect(store.isWithinLaunchGrace(now: t0.addingTimeInterval(5)))

    store.setCustomOpenDAppPath(appB.path)
    #expect(store.openDRunning == true)
    #expect(!store.isWithinLaunchGrace(now: t0.addingTimeInterval(5)))
    let diagB = store.classifyConnectionFailure(error: OpenDError.transport(ECONNREFUSED), fallbackMessage: "", port: 11111, now: t0.addingTimeInterval(5))
    #expect(diagB.refusedContext == .portNotReady)

    // Fire A's late failure callback: MUST be discarded and NOT set B's openDInstallError!
    capturedCallbackA?(AnalysisError.message("A 启动失败"))
    try await Task.sleep(for: .milliseconds(25))
    #expect(store.openDInstallError == nil)

    // F12: Fresh launch of B (process already visible openDRunning == true, never connected, no fault):
    // - At t+5s heartbeat ECONNREFUSED -> .starting, NO red fault, NO notification!
    // - At t+16s heartbeat ECONNREFUSED -> .portNotReady, red fault + 1 notification!
    store.openApplication = { _, cb in cb(nil) }
    testNow = t0
    store.launchOpenDApp(now: t0)
    try await Task.sleep(for: .milliseconds(20))
    store.probeOpenD = { _ in throw OpenDError.transport(ECONNREFUSED) }

    testNow = t0.addingTimeInterval(5)
    store.probeConnectionInBackground(minInterval: 0, now: testNow)
    while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.connectionFault == nil)
    #expect(store.openDWaitPhase == .starting)
    #expect(store.connectionMessage == "OpenD 启动中 · 正在等待端口就绪")
    #expect(PluginsPage.onboardingHint(for: store).contains("正在启动"))
    #expect(sentNotifications.isEmpty)

    testNow = t0.addingTimeInterval(16)
    store.probeConnectionInBackground(minInterval: 0, now: testNow)
    while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.connectionFault != nil)
    #expect(store.openDWaitPhase == .none)
    #expect(store.connectionFault?.contains("未监听") == true)
    #expect(sentNotifications.count == 1)

    // Manual checkConnection() cancelled while fault is active -> preserves fault, message, and notification dedup!
    store.probeOpenD = { _ in
        try await Task.sleep(for: .seconds(5))
        return ProbeReport(checkedAt: t0.addingTimeInterval(17), serverVersion: 1012)
    }
    let faultBeforeCancel = store.connectionFault
    testNow = t0.addingTimeInterval(17)
    store.checkConnection(now: testNow)
    #expect(store.checking == true)
    store.cancelCheck()
    #expect(store.checking == false)
    #expect(store.connectionFault == faultBeforeCancel)
    #expect(store.connectionMessage == faultBeforeCancel)

    // Re-probing disconnect before recovery MUST NOT re-notify (notification dedup preserved after cancelCheck!).
    store.probeOpenD = { _ in throw OpenDError.transport(ECONNREFUSED) }
    testNow = t0.addingTimeInterval(18)
    store.probeConnectionInBackground(minInterval: 0, now: testNow)
    while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
    #expect(sentNotifications.count == 1)

    // Handshake succeeds at t+20s (clears fault & invalidates grace), then drops at t+22s -> real disconnect fault!
    store.probeOpenD = { _ in ProbeReport(checkedAt: t0.addingTimeInterval(20), serverVersion: 1012) }
    testNow = t0.addingTimeInterval(20)
    store.probeConnectionInBackground(minInterval: 0, now: testNow)
    while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.isOpenDConnected)
    #expect(store.connectionFault == nil)
    #expect(!store.isWithinLaunchGrace(now: testNow))

    // Launch again, handshake at +3s invalidates grace, drop at +6s -> real disconnect!
    testNow = t0.addingTimeInterval(30)
    store.launchOpenDApp(now: testNow)
    testNow = t0.addingTimeInterval(33)
    store.probeConnectionInBackground(minInterval: 0, now: testNow)
    while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
    #expect(!store.isWithinLaunchGrace(now: t0.addingTimeInterval(34)))
    store.probeOpenD = { _ in throw OpenDError.transport(ECONNREFUSED) }
    testNow = t0.addingTimeInterval(36)
    store.probeConnectionInBackground(minInterval: 0, now: testNow)
    while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.connectionFault != nil)
    #expect(sentNotifications.count == 2)
}

@Test @MainActor func dualMarketScheduledRefreshPreservesDisconnectFaultDedupsNotificationAndHandlesGrace() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-f07-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let app = root.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")

    let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("config.json"))
    store.completeOnboarding(selectedIDs: ["us.NVDA", "hk.00700"])
    var pref = store.preferences
    pref.refreshMinutes = 10
    pref.connectionNotifications = true
    store.setPreferences(pref)
    store.setCustomOpenDAppPath(app.path)
    store.runningApplicationsProvider = { [] }

    var notifications: [String] = []
    store.notificationSink = { title, _, _ in notifications.append(title) }

    // 1. Never connected + not running + dual-market scheduled refresh -> both stale, NO red fault, 0 notifications.
    let t0 = Date(timeIntervalSince1970: 1_900_000_000)
    var clock = t0
    store.openDInstallSearchPaths = []
    store.nowProvider = { clock }
    store.scan = { _, _, _ in throw OpenDError.transport(ECONNREFUSED) }
    store.refresh(manual: false, now: t0)
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.record(.us).stale == true)
    #expect(store.record(.hk).stale == true)
    #expect(store.connectionFault == nil)
    #expect(notifications.isEmpty)

    // 2. Launch grace (t+5s, running) + scheduled refresh -> both stale, .starting, NO red fault, 0 notifications.
    store.runningApplicationsProvider = {
        [RunningOpenDApp(bundleIdentifier: "cn.futu.FutuOpenDGUI", bundleURL: app, executableURL: app.appendingPathComponent("Contents/MacOS/Futu_OpenD"), isTerminated: false)]
    }
    store.openApplication = { _, cb in cb(nil) }
    clock = t0.addingTimeInterval(700)
    store.launchOpenDApp(now: clock)
    clock = t0.addingTimeInterval(705)
    store.refresh(manual: false, now: clock)
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.record(.us).stale == true)
    #expect(store.record(.hk).stale == true)
    #expect(store.connectionFault == nil)
    #expect(store.connectionMessage == "OpenD 启动中 · 正在等待端口就绪")
    #expect(notifications.isEmpty)

    // 3. Previously connected -> OpenD exits -> dual-market scheduled refresh both ECONNREFUSED:
    //    BOTH markets stale, 2nd market preserves global connectionFault, notification sent ONCE!
    store.runningApplicationsProvider = { [] }
    store.lastHandshake = t0.addingTimeInterval(1400)
    store.connectionFault = nil
    clock = t0.addingTimeInterval(1500)
    store.refresh(manual: false, now: clock)
    while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.record(.us).stale == true)
    #expect(store.record(.hk).stale == true)
    #expect(store.connectionFault != nil)
    #expect(notifications.count == 1)
    #expect(!PluginsPage.onboardingHint(for: store).contains("登录状态"))

    // 4. Subsequent successful handshake recovers & clears connectionFault.
    clock = t0.addingTimeInterval(1600)
    store.probeOpenD = { _ in ProbeReport(checkedAt: t0.addingTimeInterval(1600), serverVersion: 1012) }
    store.probeConnectionInBackground(minInterval: 0, now: clock)
    while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.isOpenDConnected)
    #expect(store.connectionFault == nil)

    // 5. MarketResult transient connectionFailureError does not alter JSON persistence keys.
    var result = MarketResult(market: .us, startedAt: t0, completedAt: t0, stocks: [])
    result.connectionFailure = "refused"
    result.connectionFailureError = .transport(ECONNREFUSED)
    let encoded = try JSONEncoder().encode(result)
    let obj = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(Set(obj.keys) == ["market", "startedAt", "completedAt", "stocks", "connectionFailure"])
    let decoded = try JSONDecoder().decode(MarketResult.self, from: encoded)
    #expect(decoded == result)
    #expect(decoded.connectionFailureError == nil)
}

@Test @MainActor func versionRefreshSyncsExternalReplacementAndLaunchFailureIsSurfaced() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-sync-launch-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let app = root.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108")
    let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("config.json"))
    store.setCustomOpenDAppPath(app.path)
    #expect(store.openDInstallation?.version == "10.11.7108")

    // External replacement on disk -> clicking version refresh syncs local installation immediately.
    try fm.removeItem(at: app)
    try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
    store.checkLatestOpenDReleaseRunner = {
        OpenDReleaseInfo(version: "10.12.7208", downloadURL: URL(string: "https://softwaredownload.futunn.com/Futu_OpenD_10.12.7208_Mac.tar.gz")!)
    }
    store.checkLatestOpenDRelease()
    #expect(store.openDInstallation?.version == "10.12.7208")

    // Launch failure is surfaced in openDInstallError and invalidates launch grace.
    let t0 = Date(timeIntervalSince1970: 1_900_000_000)
    store.nowProvider = { t0 }
    store.openApplication = { _, cb in cb(AnalysisError.message("权限被拒绝")) }
    store.launchOpenDApp(now: t0)
    try await Task.sleep(for: .milliseconds(25))
    #expect(store.openDInstallError?.contains("权限被拒绝") == true)
    #expect(!store.isWithinLaunchGrace(now: t0.addingTimeInterval(1)))
}


// MARK: - DeepReview Regression Tests (F01 - F10 + Residual Risk)

@Test @MainActor func openDInstallerPreCheckRejectsNonFutuTargetAtDestinationDirectory() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dr-f01-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let arch = root.appendingPathComponent("arch", isDirectory: true)
    try fm.createDirectory(at: arch, withIntermediateDirectories: true)
    try makeSyntheticBundle(
        at: arch.appendingPathComponent("Futu_OpenD.app", isDirectory: true),
        bundleID: "cn.futu.FutuOpenDGUI",
        executable: "Futu_OpenD",
        shortVersion: "10.12.7208"
    )

    // 1. Renamed moomoo GUI at destination/Futu_OpenD.app -> Core rejects overwrite, marker intact.
    do {
        let dest = root.appendingPathComponent("dest-moomoo", isDirectory: true)
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(
            at: target,
            bundleID: "com.moomoo.MoomooOpenDGUI",
            executable: "moomoo_OpenD",
            shortVersion: "9.0.1",
            extraMarkerInContents: "moomoo-marker"
        )
        let deps = makeMockDMGDependencies(dmgMap: [:])
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(
                archiveURL: arch,
                expectedVersion: "10.12.7208",
                destinationDirectory: dest,
                dependencies: deps,
                onProgress: { _ in },
                onLog: { _ in }
            )
            Issue.record("Expected Core to reject overwriting renamed moomoo at destination")
        } catch let err as OpenDInstallError {
            if case .targetChanged = err { } else { Issue.record("Unexpected error: \(err)") }
            let marker = try String(contentsOf: target.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
            #expect(marker == "moomoo-marker")
            #expect(OpenDInstallation.inspect(appPath: target.path)?.product == .moomoo)
        }
    }

    // 2. Plain non-app directory named Futu_OpenD.app at destination -> Core rejects overwrite, marker intact.
    do {
        let dest = root.appendingPathComponent("dest-plain", isDirectory: true)
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("plain-dir-marker".utf8).write(to: target.appendingPathComponent("marker.txt"))
        let deps = makeMockDMGDependencies(dmgMap: [:])
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(
                archiveURL: arch,
                expectedVersion: "10.12.7208",
                destinationDirectory: dest,
                dependencies: deps,
                onProgress: { _ in },
                onLog: { _ in }
            )
            Issue.record("Expected Core to reject overwriting unrecognized directory at destination")
        } catch let err as OpenDInstallError {
            if case .targetChanged = err { } else { Issue.record("Unexpected error: \(err)") }
            let marker = try String(contentsOf: target.appendingPathComponent("marker.txt"), encoding: .utf8)
            #expect(marker == "plain-dir-marker")
        }
    }

    // 3. Verified Futu CLI 6.8 at destination/Futu_OpenD.app -> Core ALLOWS upgrade to GUI 10.12.7208.
    do {
        let dest = root.appendingPathComponent("dest-cli", isDirectory: true)
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(
            at: target,
            bundleID: "cn.futu.FutuOpenDGUI",
            executable: "FutuOpenD",
            shortVersion: "6.8",
            extraMarkerInContents: "cli-old"
        )
        let deps = makeMockDMGDependencies(dmgMap: [:])
        let installed = try await OpenDInstaller.installFromLocalArchive(
            archiveURL: arch,
            expectedVersion: "10.12.7208",
            destinationDirectory: dest,
            dependencies: deps,
            onProgress: { _ in },
            onLog: { _ in }
        )
        #expect(installed.product == .futu && installed.variant == .gui && installed.version == "10.12.7208")
    }

    // 4. End-to-end Store custom Futu GUI path vs renamed moomoo at default destination -> Store fails cleanly & moomoo survives.
    do {
        let customDir = root.appendingPathComponent("custom-src", isDirectory: true)
        let customFutu = customDir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: customFutu, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108")
        let defaultDest = root.appendingPathComponent("default-dest", isDirectory: true)
        let destMoomoo = defaultDest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(
            at: destMoomoo,
            bundleID: "com.moomoo.MoomooOpenDGUI",
            executable: "moomoo_OpenD",
            shortVersion: "9.0.1",
            extraMarkerInContents: "default-dest-moomoo"
        )
        let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("store-f01/config.json"))
        store.openDInstallSearchPaths = []
        store.setCustomOpenDAppPath(customFutu.path)
        store.openDLatestRelease = OpenDReleaseInfo(version: "10.12.7208", downloadURL: URL(string: "https://softwaredownload.futunn.com/Futu_OpenD_10.12.7208_Mac.tar.gz")!)
        store.installOpenDRunner = { release, isRunning, onProgress, onLog in
            let deps = makeMockDMGDependencies(dmgMap: [:], isTargetRunning: isRunning)
            return try await OpenDInstaller.installFromLocalArchive(
                archiveURL: arch,
                expectedVersion: release.version,
                destinationDirectory: defaultDest,
                dependencies: deps,
                onProgress: onProgress,
                onLog: onLog
            )
        }
        store.startOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.openDInstallError != nil)
        #expect(store.futuPlugin.customAppPath == customFutu.path)
        let marker = try String(contentsOf: destMoomoo.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
        #expect(marker == "default-dest-moomoo")
    }
}

@Test func openDInstallerOwnershipGuardsProtectSwapPostCodesignAndRollbackTakeover() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dr-f02-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let arch = root.appendingPathComponent("arch", isDirectory: true)
    try fm.createDirectory(at: arch, withIntermediateDirectories: true)
    try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")

    // 1. lstat -> SWAP takeover: target A swapped out for concurrent B right before SWAP -> B is restored, never deleted!
    do {
        let c = root.appendingPathComponent("swap-takeover", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108", extraMarkerInContents: "old-A")

        let calls = LockedBox(0)
        let deps = makeMockDMGDependencies(
            dmgMap: [:],
            exchangeOverride: { src, dst in
                let n = calls.withValue { $0 += 1; return $0 }
                if n == 1 {
                    try? FileManager.default.removeItem(at: dst)
                    try? makeSyntheticBundle(at: dst, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "11.0.1", extraMarkerInContents: "concurrent-B")
                }
                return Darwin.renamex_np(src.path, dst.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
            }
        )
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected targetChanged after lstat->SWAP takeover")
        } catch let err as OpenDInstallError {
            if case .targetChanged = err { } else { Issue.record("Unexpected error: \(err)") }
            let marker = try String(contentsOf: target.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
            #expect(marker == "concurrent-B")
            #expect(OpenDInstallation.inspect(appPath: target.path)?.version == "11.0.1")
        }
    }

    // 2. Post-codesign takeover on existing target: B replaces target during post codesign -> fails, A's backup preserved, B untouched!
    do {
        let c = root.appendingPathComponent("post-codesign-existing", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108", extraMarkerInContents: "old-A")

        var deps = makeMockDMGDependencies(dmgMap: [:])
        deps.verifyCodeSignature = { bundleURL, checkCancel, _ in
            if !checkCancel {
                try FileManager.default.removeItem(at: bundleURL)
                try makeSyntheticBundle(at: bundleURL, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "11.0.2", extraMarkerInContents: "concurrent-11")
            }
        }
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected rollbackFailed when target taken over during post codesign")
        } catch let err as OpenDInstallError {
            if case let .rollbackFailed(_, backupPath, preservedKind) = err {
                #expect(preservedKind == .originalBackup)
                #expect(err.localizedDescription.contains("原有 OpenD 备份"))
                let targetMarker = try String(contentsOf: target.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
                #expect(targetMarker == "concurrent-11")
                let backupMarker = try String(contentsOf: URL(fileURLWithPath: backupPath).appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
                #expect(backupMarker == "old-A")
            } else {
                Issue.record("Expected rollbackFailed, got \(err)")
            }
        }
    }

    // 3. Post-codesign takeover on first install (.absent): B replaces target during post codesign -> fails, B NOT deleted!
    do {
        let c = root.appendingPathComponent("post-codesign-absent", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)

        var deps = makeMockDMGDependencies(dmgMap: [:])
        deps.verifyCodeSignature = { bundleURL, checkCancel, _ in
            if !checkCancel {
                try FileManager.default.removeItem(at: bundleURL)
                try makeSyntheticBundle(at: bundleURL, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "11.0.3", extraMarkerInContents: "concurrent-first")
            }
        }
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected replacementFailed on first-install post-codesign takeover")
        } catch let err as OpenDInstallError {
            if case .replacementFailed(_, let rolledBack) = err {
                #expect(!rolledBack)
            } else {
                Issue.record("Expected replacementFailed, got \(err)")
            }
            let targetMarker = try String(contentsOf: target.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
            #expect(targetMarker == "concurrent-first")
        }
    }

    // 4. Rollback SWAP swaps out concurrent B instead of stagedIdentity -> stops cleanup, preserves B at backupPath!
    do {
        let c = root.appendingPathComponent("rollback-swaps-out-B", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108", extraMarkerInContents: "old-A")

        let calls = LockedBox(0)
        var deps = makeMockDMGDependencies(
            dmgMap: [:],
            exchangeOverride: { src, dst in
                let n = calls.withValue { $0 += 1; return $0 }
                if n == 2 {
                    // During rollback SWAP(backupURL, targetApp), concurrent B slips onto targetApp right before syscall.
                    try? FileManager.default.removeItem(at: dst)
                    try? makeSyntheticBundle(at: dst, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "11.0.4", extraMarkerInContents: "concurrent-rb-B")
                }
                return Darwin.renamex_np(src.path, dst.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
            }
        )
        deps.verifyCodeSignature = { _, checkCancel, _ in
            if !checkCancel {
                throw AnalysisError.message("模拟落盘验签失败")
            }
        }
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected rollbackFailed preserving swapped-out B")
        } catch let err as OpenDInstallError {
            if case let .rollbackFailed(_, backupPath, preservedKind) = err {
                #expect(preservedKind == .concurrentOrUnknown)
                #expect(!err.localizedDescription.contains("原有 OpenD 备份"))
                #expect(err.localizedDescription.contains("并发或身份未知副本"))
                let targetMarker = try String(contentsOf: target.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
                #expect(targetMarker == "old-A")
                let preservedMarker = try String(contentsOf: URL(fileURLWithPath: backupPath).appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
                #expect(preservedMarker == "concurrent-rb-B")
            } else {
                Issue.record("Expected rollbackFailed, got \(err)")
            }
        }
    }
}

@Test @MainActor func appStoreLaunchAndInstallReprobeOnDiskBeforeExternalAction() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dr-f03-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    // 1. GUI replaced externally on disk with CLI -> launchOpenDApp reprobes, refreshes state, makes 0 openApplication calls.
    do {
        let app = root.appendingPathComponent("case1/Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("case1/config.json"))
        store.openDInstallSearchPaths = []
        store.setCustomOpenDAppPath(app.path)
        #expect(store.openDInstallation?.isGUI == true)

        try fm.removeItem(at: app)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "FutuOpenD", shortVersion: "6.8")

        var launchCalls = 0
        store.openApplication = { _, cb in launchCalls += 1; cb(nil) }
        store.launchOpenDApp()
        #expect(launchCalls == 0)
        #expect(store.openDInstallation?.isCLI == true)
        #expect(store.openDInstallError?.contains("命令行版") == true)
    }

    // 2. Futu GUI replaced externally on disk with moomoo GUI -> startOpenDInstall & launchOpenDApp both abort without external actions.
    do {
        let app = root.appendingPathComponent("case2/Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108")
        let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("case2/config.json"))
        store.openDInstallSearchPaths = []
        store.setCustomOpenDAppPath(app.path)
        store.openDLatestRelease = OpenDReleaseInfo(version: "10.12.7208", downloadURL: URL(string: "https://softwaredownload.futunn.com/Futu_OpenD_10.12.7208_Mac.tar.gz")!)
        #expect(store.canStartFutuOpenDInstall == true)

        try fm.removeItem(at: app)
        try makeSyntheticBundle(at: app, bundleID: "com.moomoo.MoomooOpenDGUI", executable: "moomoo_OpenD", shortVersion: "9.0.1")

        let installCalls = LockedBox(0)
        store.installOpenDRunner = { _, _, _, _ in
            installCalls.withValue { $0 += 1 }
            throw CancellationError()
        }
        store.startOpenDInstall()
        #expect(installCalls.value == 0)
        #expect(!store.installingOpenD)
        #expect(store.openDInstallation?.product == .moomoo)
        #expect(store.canStartFutuOpenDInstall == false)
        #expect(store.openDInstallError != nil)
    }

    // 3. Futu GUI replaced externally on disk with moomoo GUI before launchOpenDApp -> aborts & refreshes before launching.
    do {
        let app = root.appendingPathComponent("case3/Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("case3/config.json"))
        store.openDInstallSearchPaths = []
        store.setCustomOpenDAppPath(app.path)

        try fm.removeItem(at: app)
        try makeSyntheticBundle(at: app, bundleID: "com.moomoo.MoomooOpenDGUI", executable: "moomoo_OpenD", shortVersion: "9.0.1")

        var launchCalls = 0
        store.openApplication = { _, cb in launchCalls += 1; cb(nil) }
        store.launchOpenDApp()
        #expect(launchCalls == 0)
        #expect(store.openDInstallation?.product == .moomoo)
        #expect(store.openDInstallError?.contains("已变更") == true)
    }
}

@Test func openDInstallerScansHiddenCandidatesAndFailsOnUnreadableSubdir() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dr-f04-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    // 1. Hidden .Broken.dmg alongside valid bare GUI -> Stage A discovers .Broken.dmg and aborts without falling back to Stage B.
    do {
        let c = root.appendingPathComponent("hidden-broken-dmg", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("bad".utf8).write(to: arch.appendingPathComponent(".Broken.dmg"))
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let deps = makeMockDMGDependencies(dmgMap: [:], failingDMGs: [".Broken.dmg"])
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected hidden .Broken.dmg to abort installation")
        } catch {
            #expect(error.localizedDescription.contains(".Broken.dmg"))
            #expect(!fm.fileExists(atPath: dest.appendingPathComponent("Futu_OpenD.app").path))
        }
    }

    // 2. Hidden second valid GUI bundle inside DMG -> rejected as ambiguous.
    do {
        let c = root.appendingPathComponent("hidden-second-app", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("dmg".utf8).write(to: arch.appendingPathComponent("Futu_OpenD-GUI_10.12.7208.dmg"))
        let vol = c.appendingPathComponent("vol", isDirectory: true)
        try makeSyntheticBundle(at: vol.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        try makeSyntheticBundle(at: vol.appendingPathComponent(".Hidden_Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let deps = makeMockDMGDependencies(dmgMap: ["Futu_OpenD-GUI_10.12.7208.dmg": vol])
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected ambiguity error with hidden second GUI bundle")
        } catch {
            #expect(error.localizedDescription.contains("多个"))
        }
    }

    // 3. Unreadable subdirectory inside archive -> explicit scan error instead of silent skip.
    do {
        let c = root.appendingPathComponent("unreadable-subdir", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        let lockedDir = arch.appendingPathComponent("locked", isDirectory: true)
        try fm.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedDir.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path) }
        // Only assert when not running as root (root bypasses chmod 000).
        if geteuid() != 0 {
            let deps = makeMockDMGDependencies(dmgMap: [:])
            do {
                _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
                Issue.record("Expected unreadable subdirectory error")
            } catch {
                #expect(error.localizedDescription.contains("无法扫描") || error.localizedDescription.contains("locked"))
            }
        }
    }
}

@Test func openDInspectionRejectsFIFOsAndAcceptsInBundleSymlinkRejectingSiblingPrefix() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dr-f05-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    // 1. 0755 FIFO at Contents/MacOS/Futu_OpenD -> MUST be rejected (nil).
    do {
        let app = root.appendingPathComponent("ExecFIFO.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208", createExecutable: false)
        let fifoPath = app.appendingPathComponent("Contents/MacOS/Futu_OpenD").path
        #expect(Darwin.mkfifo(fifoPath, 0o755) == 0)
        #expect(fm.isExecutableFile(atPath: fifoPath))
        #expect(OpenDInstallation.inspect(appPath: app.path) == nil)
    }

    // 2. FIFO at Contents/Info.plist -> MUST be rejected immediately without hanging on read.
    do {
        let app = root.appendingPathComponent("PlistFIFO.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let plistURL = app.appendingPathComponent("Contents/Info.plist")
        try fm.removeItem(at: plistURL)
        #expect(Darwin.mkfifo(plistURL.path, 0o644) == 0)
        #expect(OpenDInstallation.inspect(appPath: app.path) == nil)
    }

    // 3. Valid in-bundle symlink inside Contents/MacOS pointing to a regular executable file inside Contents/MacOS -> ACCEPTED.
    do {
        let app = root.appendingPathComponent("ValidSymlink.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208", createExecutable: false)
        let realBin = app.appendingPathComponent("Contents/MacOS/real_futu_opend")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: realBin)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: realBin.path)
        try fm.createSymbolicLink(at: app.appendingPathComponent("Contents/MacOS/Futu_OpenD"), withDestinationURL: realBin)
        let inspected = try #require(OpenDInstallation.inspect(appPath: app.path))
        #expect(inspected.product == .futu && inspected.variant == .gui && inspected.version == "10.12.7208")
    }

    // 4. Legal executable name symlink inside Contents/MacOS pointing to sibling Contents/MacOS_evil/Futu_OpenD -> REJECTED by component prefix check.
    do {
        let app = root.appendingPathComponent("SiblingSymlink.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208", createExecutable: false)
        let evilDir = app.appendingPathComponent("Contents/MacOS_evil", isDirectory: true)
        try fm.createDirectory(at: evilDir, withIntermediateDirectories: true)
        let evilBin = evilDir.appendingPathComponent("Futu_OpenD")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: evilBin)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: evilBin.path)
        try fm.createSymbolicLink(at: app.appendingPathComponent("Contents/MacOS/Futu_OpenD"), withDestinationURL: evilBin)
        #expect(OpenDInstallation.inspect(appPath: app.path) == nil)
    }
}

@Test @MainActor func appStoreManualCheckCancelPreservesStateWithoutOverwritingResetOrRecovery() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dr-f06-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let app = root.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
    let t0 = Date(timeIntervalSince1970: 1_900_000_000)

    func makeFaultedStore(name: String) async throws -> (AppStore, LockedBox<[String]>) {
        let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("\(name)/config.json"))
        store.openDInstallSearchPaths = []
        store.setCustomOpenDAppPath(app.path)
        store.runningApplicationsProvider = {
            [RunningOpenDApp(bundleIdentifier: "cn.futu.FutuOpenDGUI", bundleURL: app, executableURL: app.appendingPathComponent("Contents/MacOS/Futu_OpenD"), isTerminated: false)]
        }
        var pref = store.preferences
        pref.refreshMinutes = 10
        pref.connectionNotifications = true
        store.setPreferences(pref)
        let notes = LockedBox<[String]>([])
        store.notificationSink = { title, _, _ in notes.withValue { $0.append(title) } }
        store.probeOpenD = { _ in throw OpenDError.transport(ECONNREFUSED) }
        store.probeConnectionInBackground(minInterval: 0, now: t0)
        while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.connectionFault != nil)
        #expect(notes.value.count == 1)
        return (store, notes)
    }

    // 1. Ordinary cancel keeps prior fault, message, and notification dedup; after recovery, next disconnect notifies again.
    do {
        let (store, notes) = try await makeFaultedStore(name: "ordinary")
        let faultBefore = store.connectionFault
        let messageBefore = store.connectionMessage
        store.probeOpenD = { _ in
            try await Task.sleep(for: .seconds(5))
            return ProbeReport(checkedAt: t0, serverVersion: 1012)
        }
        store.checkConnection(now: t0.addingTimeInterval(5))
        #expect(store.checking == true)
        #expect(store.connectionFault == faultBefore)
        #expect(store.connectionMessage == messageBefore)
        store.cancelCheck()
        #expect(store.checking == false)
        #expect(store.connectionFault == faultBefore)
        #expect(store.connectionMessage == messageBefore)

        // Next disconnect before recovery is deduped.
        store.probeOpenD = { _ in throw OpenDError.transport(ECONNREFUSED) }
        store.probeConnectionInBackground(minInterval: 0, now: t0.addingTimeInterval(10))
        while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
        #expect(notes.value.count == 1)

        // Recover then disconnect -> notifies again (count == 2).
        store.probeOpenD = { _ in ProbeReport(checkedAt: t0.addingTimeInterval(15), serverVersion: 1012) }
        store.probeConnectionInBackground(minInterval: 0, now: t0.addingTimeInterval(15))
        while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.connectionFault == nil)
        store.probeOpenD = { _ in throw OpenDError.transport(ECONNREFUSED) }
        store.probeConnectionInBackground(minInterval: 0, now: t0.addingTimeInterval(20))
        while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
        #expect(notes.value.count == 2)
    }

    // 2. Port change during manual check -> cancels check, keeps clean new-port state (NO stale 11111 fault restored).
    do {
        let (store, _) = try await makeFaultedStore(name: "port-change")
        store.probeOpenD = { _ in
            try await Task.sleep(for: .seconds(5))
            return ProbeReport(checkedAt: t0, serverVersion: 1012)
        }
        store.checkConnection(now: t0.addingTimeInterval(5))
        #expect(store.checking == true)
        store.portText = "22222"
        store.commitPortEditing()
        #expect(store.checking == false)
        #expect(store.configuration.port == 22222)
        #expect(store.connectionFault == nil)
        #expect(store.connectionMessage == "端口已更改，尚未检查")
    }

    // 3. Plugin disable during manual check -> cancels check, keeps disabled state (NO stale fault).
    do {
        let (store, _) = try await makeFaultedStore(name: "disable")
        store.probeOpenD = { _ in
            try await Task.sleep(for: .seconds(5))
            return ProbeReport(checkedAt: t0, serverVersion: 1012)
        }
        store.checkConnection(now: t0.addingTimeInterval(5))
        #expect(store.checking == true)
        store.setFutuPluginEnabled(false)
        #expect(store.checking == false)
        #expect(store.connectionFault == nil)
        #expect(store.connectionMessage == "富途 / moomoo 插件已停用")
    }

    // 4. Concurrent coverage account handshake succeeds during manual check, then cancelCheck() -> keeps connected state!
    do {
        let (store, _) = try await makeFaultedStore(name: "concurrent-recovery")
        store.listRealAccounts = { _ in [OpenDAccountSummary(accID: 1001, accType: 1, markets: [.us], maskedLabel: "实盘", hasAssets: true)] }
        store.probeOpenD = { _ in
            try await Task.sleep(for: .seconds(5))
            return ProbeReport(checkedAt: t0, serverVersion: 1012)
        }
        store.checkConnection(now: t0.addingTimeInterval(5))
        #expect(store.checking == true)
        store.setCheckAccountCoverage(true)
        while store.checkingCoverageAccounts { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.isOpenDConnected)
        #expect(store.connectionFault == nil)
        store.cancelCheck()
        #expect(store.isOpenDConnected)
        #expect(store.connectionFault == nil)
    }
}

@Test @MainActor func appStoreStaleRefreshFailureAfterDisablePortChangeOrNewerRoundIsIgnored() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dr-f07-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let app = root.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
    let t0 = Date(timeIntervalSince1970: 1_900_000_000)

    func makeStore(name: String) -> (AppStore, LockedBox<[String]>) {
        let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("\(name)/config.json"))
        store.openDInstallSearchPaths = []
        store.completeOnboarding(selectedIDs: ["us.NVDA"])
        store.setCustomOpenDAppPath(app.path)
        var pref = store.preferences
        pref.refreshMinutes = 10
        pref.connectionNotifications = true
        store.setPreferences(pref)
        let notes = LockedBox<[String]>([])
        store.notificationSink = { title, _, _ in notes.withValue { $0.append(title) } }
        return (store, notes)
    }

    // 1. Stale refresh throws ECONNREFUSED after plugin disabled -> ignored completely (explicitly awaits stale refreshTask.value).
    do {
        let (store, notes) = makeStore(name: "disable")
        let entered = AsyncSignal()
        let releaseThrow = AsyncSignal()
        store.scan = { _, _, _ in
            entered.signal()
            await releaseThrow.wait()
            throw OpenDError.transport(ECONNREFUSED)
        }
        store.refresh(manual: true, now: t0)
        await entered.wait()
        let staleTask = try #require(store.refreshTask)
        store.setFutuPluginEnabled(false)
        releaseThrow.signal()
        await staleTask.value
        #expect(store.connectionFault == nil)
        #expect(store.connectionMessage == "富途 / moomoo 插件已停用")
        #expect(notes.value.isEmpty)
    }

    // 2. Stale refresh throws ECONNREFUSED after port change -> ignored completely (explicitly awaits stale refreshTask.value).
    do {
        let (store, notes) = makeStore(name: "port")
        let entered = AsyncSignal()
        let releaseThrow = AsyncSignal()
        store.scan = { _, _, _ in
            entered.signal()
            await releaseThrow.wait()
            throw OpenDError.transport(ECONNREFUSED)
        }
        store.refresh(manual: true, now: t0)
        await entered.wait()
        let staleTask = try #require(store.refreshTask)
        store.portText = "22222"
        store.commitPortEditing()
        releaseThrow.signal()
        await staleTask.value
        #expect(store.connectionFault == nil)
        #expect(store.connectionMessage == "端口已更改，尚未检查")
        #expect(notes.value.isEmpty)
    }

    // 3. Round 1 stale throw arrives after Round 2 already succeeded -> Round 2 state preserved (explicitly awaits round-1 refreshTask.value).
    do {
        let (store, notes) = makeStore(name: "interleaved")
        let callNum = LockedBox(0)
        let r1Entered = AsyncSignal()
        let r1Release = AsyncSignal()
        store.scan = { _, market, _ in
            let n = callNum.withValue { $0 += 1; return $0 }
            if n == 1 {
                r1Entered.signal()
                await r1Release.wait()
                throw OpenDError.transport(ECONNREFUSED)
            }
            return .result(MarketResult(market: market, startedAt: t0, completedAt: t0, stocks: []))
        }
        store.refresh(manual: true, now: t0)
        await r1Entered.wait()
        let round1Task = try #require(store.refreshTask)
        store.invalidate(.us)
        store.refresh(manual: true, now: t0.addingTimeInterval(1))
        let round2Task = try #require(store.refreshTask)
        await round2Task.value
        #expect(store.isOpenDConnected)
        #expect(store.connectionFault == nil)

        r1Release.signal()
        await round1Task.value
        #expect(store.isOpenDConnected)
        #expect(store.connectionFault == nil)
        #expect(store.record(.us).stale == false)
        #expect(notes.value.isEmpty)
    }
}

@Test @MainActor func appStoreDisconnectHistoryPreservedConsistentlyAcrossCheckHeartbeatAndScanWithinGrace() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dr-f08-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let app = root.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
    let t0 = Date(timeIntervalSince1970: 1_900_000_000)

    func makeConnectedAndLaunchedStore(name: String) -> (AppStore, LockedBox<[String]>) {
        let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("\(name)/config.json"))
        store.openDInstallSearchPaths = []
        store.completeOnboarding(selectedIDs: ["us.NVDA"])
        store.setCustomOpenDAppPath(app.path)
        store.nowProvider = { t0.addingTimeInterval(5) }
        store.runningApplicationsProvider = {
            [RunningOpenDApp(bundleIdentifier: "cn.futu.FutuOpenDGUI", bundleURL: app, executableURL: app.appendingPathComponent("Contents/MacOS/Futu_OpenD"), isTerminated: false)]
        }
        var pref = store.preferences
        pref.refreshMinutes = 10
        pref.connectionNotifications = true
        store.setPreferences(pref)
        let notes = LockedBox<[String]>([])
        store.notificationSink = { title, _, _ in notes.withValue { $0.append(title) } }
        store.lastHandshake = t0.addingTimeInterval(-30)
        store.connectionFault = nil
        store.openApplication = { _, cb in cb(nil) }
        store.launchOpenDApp(now: t0)
        return (store, notes)
    }

    // 1. Manual checkConnection at t+5s -> preserves disconnect fault (does NOT downgrade to .starting) & heartbeat notifies once.
    do {
        let (store, notes) = makeConnectedAndLaunchedStore(name: "check")
        store.probeOpenD = { _ in throw OpenDError.transport(ECONNREFUSED) }
        store.checkConnection(now: t0.addingTimeInterval(5))
        while store.checking { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.connectionFault != nil)
        #expect(store.openDWaitPhase == .none)
        #expect(store.connectionMessage != "OpenD 启动中 · 正在等待端口就绪")

        // Follow-up heartbeats keep fault and dedup notification to 1.
        store.probeConnectionInBackground(minInterval: 0, now: t0.addingTimeInterval(8))
        while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
        store.probeConnectionInBackground(minInterval: 0, now: t0.addingTimeInterval(10))
        while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.connectionFault != nil)
        #expect(notes.value.count == 1)
    }

    // 2. Heartbeat at t+5s -> preserves disconnect fault & notifies once.
    do {
        let (store, notes) = makeConnectedAndLaunchedStore(name: "heartbeat")
        store.probeOpenD = { _ in throw OpenDError.transport(ECONNREFUSED) }
        store.probeConnectionInBackground(minInterval: 0, now: t0.addingTimeInterval(5))
        while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.connectionFault != nil)
        #expect(store.openDWaitPhase == .none)
        #expect(notes.value.count == 1)

        store.probeConnectionInBackground(minInterval: 0, now: t0.addingTimeInterval(9))
        while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
        #expect(notes.value.count == 1)
    }

    // 3. Scheduled scan at t+5s -> preserves disconnect fault & notifies once.
    do {
        let (store, notes) = makeConnectedAndLaunchedStore(name: "scan")
        let scanCalls = LockedBox(0)
        store.scan = { _, _, _ in
            scanCalls.withValue { $0 += 1 }
            throw OpenDError.transport(ECONNREFUSED)
        }
        store.refresh(manual: false, now: t0.addingTimeInterval(5))
        while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
        #expect(scanCalls.value == 1)
        #expect(store.connectionFault != nil)
        #expect(store.openDWaitPhase == .none)
        #expect(notes.value.count == 1)

        store.probeOpenD = { _ in throw OpenDError.transport(ECONNREFUSED) }
        store.probeConnectionInBackground(minInterval: 0, now: t0.addingTimeInterval(9))
        while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
        #expect(notes.value.count == 1)
    }
}

@Test @MainActor func appStoreWaitPhaseInvalidatesAcrossPathSwitchExternalBounceExpiryAndSamePathSecondGen() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dr-f09-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let appA = root.appendingPathComponent("A/Futu_OpenD.app", isDirectory: true)
    let appB = root.appendingPathComponent("B/Futu_OpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: appA, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
    try makeSyntheticBundle(at: appB, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")

    let t0 = Date(timeIntervalSince1970: 1_900_000_000)
    var clock = t0

    let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("config.json"))
    store.openDInstallSearchPaths = []
    store.nowProvider = { clock }
    store.runningApplicationsProvider = { [] }
    store.setCustomOpenDAppPath(appA.path)

    // 1. Launch A -> t+5s probe puts store into .starting; switching to unlaunched B clears waitPhase & UI hints immediately.
    store.openApplication = { _, cb in cb(nil) }
    store.launchOpenDApp(now: t0)
    clock = t0.addingTimeInterval(5)
    store.probeOpenD = { _ in throw OpenDError.transport(ECONNREFUSED) }
    store.probeConnectionInBackground(minInterval: 0, now: clock)
    while store.isProbingInBackground { try await Task.sleep(for: .milliseconds(5)) }
    #expect(store.openDWaitPhase == .starting)
    #expect(PluginsPage.portStatus(for: store, onboarding: false).text == "启动中")
    #expect(PluginsPage.onboardingHint(for: store).contains("正在启动"))

    store.setCustomOpenDAppPath(appB.path)
    #expect(store.openDWaitPhase == .none)
    #expect(PluginsPage.portStatus(for: store, onboarding: false).text != "启动中")
    #expect(!PluginsPage.onboardingHint(for: store).contains("正在启动"))

    // 2. Natural expiry after 15s clears openDWaitPhase and display text without waiting for another poll.
    clock = t0.addingTimeInterval(100)
    store.launchOpenDApp(now: clock)
    clock = t0.addingTimeInterval(105)
    #expect(store.openDWaitPhase == .starting)
    clock = t0.addingTimeInterval(120)
    #expect(store.openDWaitPhase == .none)
    #expect(store.openDStatusDisplay.text != "OpenD 启动中 · 正在等待端口就绪")

    // 3. Same-path 2nd-generation launch voids 1st-generation late error callback.
    var cbGen1: (@Sendable (Error?) -> Void)?
    var cbGen2: (@Sendable (Error?) -> Void)?
    var genCount = 0
    store.openApplication = { _, cb in
        genCount += 1
        if genCount == 1 { cbGen1 = cb } else { cbGen2 = cb }
    }
    clock = t0.addingTimeInterval(200)
    store.launchOpenDApp(now: clock)
    clock = t0.addingTimeInterval(201)
    store.launchOpenDApp(now: clock)
    cbGen1?(AnalysisError.message("第一代失败"))
    try await Task.sleep(for: .milliseconds(25))
    #expect(store.openDInstallError == nil)
    #expect(store.openDWaitPhase == .starting)
    cbGen2?(nil)
    try await Task.sleep(for: .milliseconds(25))
    #expect(store.openDInstallError == nil)

    // 4. External A -> B -> A via search path reprobe voids A's old launch token so late error callback is ignored!
    let storeExt = AppStore(preview: false, configurationURL: root.appendingPathComponent("ext/config.json"))
    storeExt.nowProvider = { clock }
    storeExt.openDInstallSearchPaths = [appA.path]
    storeExt.refreshOpenDInstallation()
    var cbExtA: (@Sendable (Error?) -> Void)?
    storeExt.openApplication = { _, cb in cbExtA = cb }
    storeExt.launchOpenDApp(now: clock)
    #expect(storeExt.openDWaitPhase == .starting)

    storeExt.openDInstallSearchPaths = [appB.path]
    storeExt.refreshOpenDInstallation()
    #expect(storeExt.openDWaitPhase == .none)

    storeExt.openDInstallSearchPaths = [appA.path]
    storeExt.refreshOpenDInstallation()
    #expect(storeExt.openDWaitPhase == .none)

    cbExtA?(AnalysisError.message("A 旧回调"))
    try await Task.sleep(for: .milliseconds(25))
    #expect(storeExt.openDInstallError == nil)
}

@Test @MainActor func appStoreInstallFinalLogUnifiesObservedVersionSaveErrorsUnmountWarningAndLateCancel() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dr-f10-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let release = OpenDReleaseInfo(version: "10.12.7208", downloadURL: URL(string: "https://softwaredownload.futunn.com/Futu_OpenD_10.12.7208_Mac.tar.gz")!)

    // 1. Normal success: final log has observed version & path, no caveats.
    do {
        let dir = root.appendingPathComponent("normal", isDirectory: true)
        let app = dir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("config.json"))
        store.openDInstallSearchPaths = []
        store.refreshOpenDInstallation()
        store.openDLatestRelease = release
        store.installOpenDRunner = { _, _, _, onLog in
            onLog("[4/4] 安装完成：源=Futu_OpenD.app，可执行文件=Futu_OpenD，目标=\(app.path)，实测版本=10.12.7208 ✓")
            return try #require(OpenDInstallation.inspect(appPath: app.path))
        }
        store.startOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        let last = try #require(store.openDInstallLogs.last)
        #expect(last.contains("10.12.7208"))
        #expect(last.contains(app.path))
        #expect(!last.contains("注意："))
    }

    // 2. Damaged config (!canSave) save failure -> final log keeps observed version AND damaged-config reason.
    do {
        let dir = root.appendingPathComponent("damaged-cfg", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfgURL = dir.appendingPathComponent("config.json")
        try Data("{not valid json".utf8).write(to: cfgURL)
        let app = dir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let store = AppStore(preview: false, configurationURL: cfgURL)
        #expect(!store.canSave)
        store.openDInstallSearchPaths = []
        store.refreshOpenDInstallation()
        store.openDLatestRelease = release
        store.installOpenDRunner = { _, _, _, _ in try #require(OpenDInstallation.inspect(appPath: app.path)) }
        store.startOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        let last = try #require(store.openDInstallLogs.last)
        #expect(last.contains("10.12.7208"))
        #expect(last.contains("配置受损坏保护未写入路径"))
    }

    // 3. Ordinary I/O save failure (canSave == true, but config.json becomes a directory before save) -> distinct I/O reason!
    do {
        let dir = root.appendingPathComponent("io-save-fail", isDirectory: true)
        let cfgURL = dir.appendingPathComponent("config.json")
        let app = dir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let store = AppStore(preview: false, configurationURL: cfgURL)
        #expect(store.canSave)
        store.openDInstallSearchPaths = []
        store.refreshOpenDInstallation()
        store.openDLatestRelease = release
        try fm.createDirectory(at: cfgURL, withIntermediateDirectories: true)
        store.installOpenDRunner = { _, _, _, _ in try #require(OpenDInstallation.inspect(appPath: app.path)) }
        store.startOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        let last = try #require(store.openDInstallLogs.last)
        #expect(last.contains("10.12.7208"))
        #expect(last.contains("配置写入失败"))
        #expect(!last.contains("配置受损坏保护"))
    }

    // 4. Persistent unmount failure via real installFromLocalArchiveOutcome -> typed remainingMountedPaths drives final summary!
    do {
        let dir = root.appendingPathComponent("unmount-persist", isDirectory: true)
        let arch = dir.appendingPathComponent("arch", isDirectory: true)
        let dest = dir.appendingPathComponent("dest", isDirectory: true)
        let work = dir.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: arch.appendingPathComponent("Futu_OpenD-GUI_10.12.7208.dmg"))
        let vol = dir.appendingPathComponent("vol", isDirectory: true)
        try makeSyntheticBundle(at: vol.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")

        let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("config.json"))
        store.openDInstallSearchPaths = []
        store.refreshOpenDInstallation()
        store.openDLatestRelease = release
        store.installOpenDOutcomeRunner = { rel, isRunning, onProgress, onLog in
            let deps = makeMockDMGDependencies(dmgMap: ["Futu_OpenD-GUI_10.12.7208.dmg": vol], failUnmountMountNames: ["dmg-0"], isTargetRunning: isRunning)
            return try await OpenDInstaller.installFromLocalArchiveOutcome(
                archiveURL: arch,
                expectedVersion: rel.version,
                destinationDirectory: dest,
                workDirectory: work,
                dependencies: deps,
                onProgress: onProgress,
                onLog: onLog
            )
        }
        store.startOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        let last = try #require(store.openDInstallLogs.last)
        #expect(last.contains("10.12.7208"))
        #expect(last.contains("部分镜像卸载失败"))
        #expect(fm.fileExists(atPath: work.appendingPathComponent("mounts/dmg-0").path))
    }

    // 5. Transient unmount failure that succeeds on final retry -> workDir cleaned & final log has NO unmount warning!
    do {
        let dir = root.appendingPathComponent("unmount-retry-ok", isDirectory: true)
        let arch = dir.appendingPathComponent("arch", isDirectory: true)
        let dest = dir.appendingPathComponent("dest", isDirectory: true)
        let work = dir.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: arch.appendingPathComponent("Futu_OpenD-GUI_10.12.7208.dmg"))
        let vol = dir.appendingPathComponent("vol", isDirectory: true)
        try makeSyntheticBundle(at: vol.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")

        let unmountAttempts = LockedBox(0)
        let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("config.json"))
        store.openDInstallSearchPaths = []
        store.refreshOpenDInstallation()
        store.openDLatestRelease = release
        store.installOpenDOutcomeRunner = { rel, isRunning, onProgress, onLog in
            var deps = makeMockDMGDependencies(dmgMap: ["Futu_OpenD-GUI_10.12.7208.dmg": vol], isTargetRunning: isRunning)
            deps.unmountDMG = { mountDir, _ in
                let n = unmountAttempts.withValue { $0 += 1; return $0 }
                if n == 1 { return false }
                try? FileManager.default.removeItem(at: mountDir)
                return true
            }
            return try await OpenDInstaller.installFromLocalArchiveOutcome(
                archiveURL: arch,
                expectedVersion: rel.version,
                destinationDirectory: dest,
                workDirectory: work,
                dependencies: deps,
                onProgress: onProgress,
                onLog: onLog
            )
        }
        store.startOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        let last = try #require(store.openDInstallLogs.last)
        #expect(last.contains("10.12.7208"))
        #expect(!last.contains("部分镜像卸载失败"))
        #expect(!fm.fileExists(atPath: work.path))
    }

    // 6. Bare bundle literally named "部分镜像卸载失败.app" (no DMG mounts) -> NEVER triggers false unmount warning!
    do {
        let dir = root.appendingPathComponent("tricky-bundle-name", isDirectory: true)
        let arch = dir.appendingPathComponent("arch", isDirectory: true)
        let dest = dir.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try makeSyntheticBundle(
            at: arch.appendingPathComponent("部分镜像卸载失败.app", isDirectory: true),
            bundleID: "cn.futu.FutuOpenDGUI",
            executable: "Futu_OpenD",
            shortVersion: "10.12.7208"
        )
        let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("config.json"))
        store.openDInstallSearchPaths = []
        store.refreshOpenDInstallation()
        store.openDLatestRelease = release
        store.installOpenDOutcomeRunner = { rel, isRunning, onProgress, onLog in
            let deps = makeMockDMGDependencies(dmgMap: [:], isTargetRunning: isRunning)
            return try await OpenDInstaller.installFromLocalArchiveOutcome(
                archiveURL: arch,
                expectedVersion: rel.version,
                destinationDirectory: dest,
                dependencies: deps,
                onProgress: onProgress,
                onLog: onLog
            )
        }
        store.startOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.openDInstallLogs.contains { $0.contains("部分镜像卸载失败.app") })
        let last = try #require(store.openDInstallLogs.last)
        #expect(last.contains("10.12.7208"))
        #expect(!last.contains("部分镜像卸载失败"))
        #expect(!last.contains("注意："))
    }

    // 7. Combined typed remainingMountedPaths + save failure + late cancel + nil observed version -> NEVER substitutes release.version!
    do {
        let dir = root.appendingPathComponent("combined-nil-version", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfgURL = dir.appendingPathComponent("config.json")
        try Data("{broken".utf8).write(to: cfgURL)
        let store = AppStore(preview: false, configurationURL: cfgURL)
        store.openDInstallSearchPaths = []
        store.refreshOpenDInstallation()
        store.openDLatestRelease = release

        let entered = AsyncSignal()
        store.installOpenDOutcomeRunner = { _, _, _, onLog in
            entered.signal()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            onLog("[4/4] 安装完成：目标=/tmp/Futu_OpenD.app ✓")
            return OpenDInstallOutcome(
                installation: OpenDInstallation(
                    path: "/tmp/Futu_OpenD.app",
                    version: nil,
                    bundleIdentifier: "cn.futu.FutuOpenDGUI",
                    executableName: "Futu_OpenD",
                    product: .futu,
                    variant: .gui
                ),
                remainingMountedPaths: ["/tmp/mounts/dmg-0"]
            )
        }
        store.startOpenDInstall()
        await entered.wait()
        store.cancelOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        let last = try #require(store.openDInstallLogs.last)
        #expect(last.contains("未知"))
        #expect(!last.contains(release.version))
        #expect(last.contains("部分镜像卸载失败"))
        #expect(last.contains("配置受损坏保护"))
        #expect(last.contains("已忽略替换后的晚取消"))
    }
}

@Test @MainActor func openDInstallerAndStoreResidualRiskEdgeCases() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-dr-residual-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    // 1. Attach succeeds right as task is cancelled -> mountpoint still registered & detached on unwind!
    do {
        let c = root.appendingPathComponent("attach-cancel", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: arch.appendingPathComponent("Futu_OpenD-GUI_10.12.7208.dmg"))
        let vol = c.appendingPathComponent("vol", isDirectory: true)
        try makeSyntheticBundle(at: vol.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")

        let mounted = LockedBox<[URL]>([])
        let unmounted = LockedBox<[URL]>([])
        let taskBox = LockedBox<Task<OpenDInstallation, Error>?>(nil)
        var deps = makeMockDMGDependencies(dmgMap: ["Futu_OpenD-GUI_10.12.7208.dmg": vol], mountedLog: mounted, unmountedLog: unmounted)
        deps.mountDMG = { _, mountDir, _ in
            let localFM = FileManager.default
            if localFM.fileExists(atPath: mountDir.path) {
                try localFM.removeItem(at: mountDir)
            }
            try localFM.copyItem(at: vol, to: mountDir)
            mounted.withValue { $0.append(mountDir) }
            // Cancel right as mount succeeds, before mountDMG returns!
            taskBox.value?.cancel()
        }
        let task = Task<OpenDInstallation, Error> {
            try await OpenDInstaller.installFromLocalArchive(
                archiveURL: arch,
                expectedVersion: "10.12.7208",
                destinationDirectory: dest,
                dependencies: deps,
                onProgress: { _ in },
                onLog: { _ in }
            )
        }
        taskBox.withValue { $0 = task }
        do {
            _ = try await task.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            #expect(mounted.value.count == 1)
            #expect(unmounted.value == mounted.value)
        }
    }

    // 2. SWAP syscall returns EACCES -> fails cleanly, does NOT fall back to RENAME_EXCL, old target untouched.
    do {
        let c = root.appendingPathComponent("swap-eacces", isDirectory: true)
        let arch = c.appendingPathComponent("arch", isDirectory: true)
        let dest = c.appendingPathComponent("dest", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108", extraMarkerInContents: "keep-old")
        let exclCalls = LockedBox(0)
        let deps = makeMockDMGDependencies(
            dmgMap: [:],
            exchangeOverride: { _, _ in EACCES },
            renameExclusiveOverride: { _, _ in exclCalls.withValue { $0 += 1 }; return 0 }
        )
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(archiveURL: arch, expectedVersion: "10.12.7208", destinationDirectory: dest, dependencies: deps, onProgress: { _ in }, onLog: { _ in })
            Issue.record("Expected replacementFailed on SWAP EACCES")
        } catch let err as OpenDInstallError {
            if case .replacementFailed(_, let rolledBack) = err { #expect(!rolledBack) } else { Issue.record("Unexpected error: \(err)") }
            #expect(exclCalls.value == 0)
            let marker = try String(contentsOf: target.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
            #expect(marker == "keep-old")
        }
    }

    // 3. 16-second scheduled scan with openDRunning == true (never connected) + typed MarketResult.connectionFailureError + dual-market lastAttempt!
    do {
        let app = root.appendingPathComponent("scan16/Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("scan16/config.json"))
        store.openDInstallSearchPaths = []
        store.completeOnboarding(selectedIDs: ["us.NVDA", "hk.00700"])
        store.setCustomOpenDAppPath(app.path)
        var pref = store.preferences
        pref.refreshMinutes = 10
        pref.connectionNotifications = true
        store.setPreferences(pref)
        store.runningApplicationsProvider = {
            [RunningOpenDApp(bundleIdentifier: "cn.futu.FutuOpenDGUI", bundleURL: app, executableURL: app.appendingPathComponent("Contents/MacOS/Futu_OpenD"), isTerminated: false)]
        }
        let notes = LockedBox<[String]>([])
        store.notificationSink = { title, _, _ in notes.withValue { $0.append(title) } }

        let t0 = Date(timeIntervalSince1970: 1_900_000_000)
        var clock = t0
        store.nowProvider = { clock }
        store.openApplication = { _, cb in cb(nil) }
        store.launchOpenDApp(now: t0)

        let scanCalls = LockedBox(0)
        store.scan = { _, market, _ in
            scanCalls.withValue { $0 += 1 }
            var res = MarketResult(market: market, startedAt: t0, completedAt: t0, stocks: [])
            res.connectionFailure = "refused"
            res.connectionFailureError = .transport(ECONNREFUSED)
            return .result(res)
        }

        // At t+5s -> typed connectionFailureError classifies as .starting (no fault, 0 notifications), both markets attempted.
        clock = t0.addingTimeInterval(5)
        store.refresh(manual: false, now: clock)
        while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
        #expect(scanCalls.value == 2)
        #expect(store.record(.us).lastAttempt == clock)
        #expect(store.record(.hk).lastAttempt == clock)
        #expect(store.connectionFault == nil)
        #expect(store.openDWaitPhase == .starting)
        #expect(notes.value.isEmpty)

        // At t+16s (past grace, openDRunning == true) -> .portNotReady + red fault + 1 deduped notification!
        clock = t0.addingTimeInterval(16 + 700)
        store.launchOpenDApp(now: t0.addingTimeInterval(700))
        store.refresh(manual: false, now: clock)
        while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.connectionFault != nil)
        #expect(store.connectionFault?.contains("未监听") == true)
        #expect(notes.value.count == 1)
    }

    // 4. Legacy 5-key MarketResult JSON fixture decodes cleanly with nil connectionFailureError.
    do {
        let legacyJSON = #"{"market":"us","startedAt":0,"completedAt":0,"stocks":[],"connectionFailure":"legacy refused"}"#
        let decoded = try JSONDecoder().decode(MarketResult.self, from: Data(legacyJSON.utf8))
        #expect(decoded.market == .us)
        #expect(decoded.connectionFailure == "legacy refused")
        #expect(decoded.connectionFailureError == nil)
    }
}


// MARK: - Re-Review Closure Regression Tests (F01, F02, F03, F09)

@Test func openDInstallerRejectsTargetReplacementDuringFirstRunningCheckWithZeroSwaps() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-rereview-f01-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let arch = root.appendingPathComponent("arch", isDirectory: true)
    try fm.createDirectory(at: arch, withIntermediateDirectories: true)
    try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")

    // Test BOTH running-check outcomes (false and true): identity change MUST take precedence and throw .targetChanged with 0 swaps!
    for runningResult in [false, true] {
        let caseRoot = root.appendingPathComponent("running-\(runningResult)", isDirectory: true)
        let dest = caseRoot.appendingPathComponent("dest", isDirectory: true)
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108", extraMarkerInContents: "futu-A")

        let runningCalls = LockedBox(0)
        let exchangeCalls = LockedBox(0)
        let deps = makeMockDMGDependencies(
            dmgMap: [:],
            isTargetRunning: { targetURL in
                let n = runningCalls.withValue { $0 += 1; return $0 }
                if n == 1 {
                    let localFM = FileManager.default
                    let movedA = caseRoot.appendingPathComponent("moved-A.app", isDirectory: true)
                    try? localFM.moveItem(at: targetURL, to: movedA)
                    try? makeSyntheticBundle(
                        at: targetURL,
                        bundleID: "com.moomoo.MoomooOpenDGUI",
                        executable: "moomoo_OpenD",
                        shortVersion: "9.0.1",
                        extraMarkerInContents: "moomoo-B-during-running-check-\(runningResult)"
                    )
                }
                return runningResult
            },
            exchangeOverride: { src, dst in
                exchangeCalls.withValue { $0 += 1 }
                return Darwin.renamex_np(src.path, dst.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
            }
        )

        do {
            _ = try await OpenDInstaller.installFromLocalArchive(
                archiveURL: arch,
                expectedVersion: "10.12.7208",
                destinationDirectory: dest,
                dependencies: deps,
                onProgress: { _ in },
                onLog: { _ in }
            )
            Issue.record("Expected targetChanged when target was replaced during first isTargetRunning check (runningResult=\(runningResult))")
        } catch let err as OpenDInstallError {
            if case .targetChanged = err { } else { Issue.record("Expected targetChanged, got \(err)") }
            #expect(exchangeCalls.value == 0)
            #expect(OpenDInstallation.inspect(appPath: target.path)?.product == .moomoo)
            let marker = try String(contentsOf: target.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
            #expect(marker == "moomoo-B-during-running-check-\(runningResult)")
        }
    }

    // Same-identity running target still throws .targetRunning cleanly with 0 swaps.
    do {
        let caseRoot = root.appendingPathComponent("same-id-running", isDirectory: true)
        let dest = caseRoot.appendingPathComponent("dest", isDirectory: true)
        let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108", extraMarkerInContents: "running-A")
        let exchangeCalls = LockedBox(0)
        let deps = makeMockDMGDependencies(
            dmgMap: [:],
            isTargetRunning: { _ in true },
            exchangeOverride: { src, dst in
                exchangeCalls.withValue { $0 += 1 }
                return Darwin.renamex_np(src.path, dst.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
            }
        )
        do {
            _ = try await OpenDInstaller.installFromLocalArchive(
                archiveURL: arch,
                expectedVersion: "10.12.7208",
                destinationDirectory: dest,
                dependencies: deps,
                onProgress: { _ in },
                onLog: { _ in }
            )
            Issue.record("Expected targetRunning for unchanged running Futu GUI")
        } catch let err as OpenDInstallError {
            #expect(err == .targetRunning(path: target.path))
            #expect(exchangeCalls.value == 0)
        }
    }
}

@Test func openDInstallerAbortsRollbackBeforeSwapWhenBackupSlotWasReplacedDuringPostCodesign() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-rereview-f02-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let arch = root.appendingPathComponent("arch", isDirectory: true)
    let dest = root.appendingPathComponent("dest", isDirectory: true)
    let target = dest.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
    try fm.createDirectory(at: arch, withIntermediateDirectories: true)
    try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208", extraMarkerInContents: "staged-new")
    try makeSyntheticBundle(at: target, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108", extraMarkerInContents: "orig-A")

    let swapCalls = LockedBox(0)
    var deps = makeMockDMGDependencies(
        dmgMap: [:],
        exchangeOverride: { src, dst in
            swapCalls.withValue { $0 += 1 }
            return Darwin.renamex_np(src.path, dst.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
        }
    )
    deps.verifyCodeSignature = { bundleURL, checkCancel, _ in
        if !checkCancel {
            // Find the backup slot in dest and replace original A with foreign moomoo B, then fail post codesign.
            let localFM = FileManager.default
            let parent = bundleURL.deletingLastPathComponent()
            let entries = (try? localFM.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? []
            if let backupSlot = entries.first(where: { $0.lastPathComponent.hasPrefix(".Futu_OpenD.backup-") }) {
                let movedA = root.appendingPathComponent("side-A.app", isDirectory: true)
                try localFM.moveItem(at: backupSlot, to: movedA)
                try makeSyntheticBundle(
                    at: backupSlot,
                    bundleID: "com.moomoo.MoomooOpenDGUI",
                    executable: "moomoo_OpenD",
                    shortVersion: "9.0.1",
                    extraMarkerInContents: "foreign-B-in-backup-slot"
                )
            }
            throw AnalysisError.message("模拟落盘验签失败")
        }
    }

    do {
        _ = try await OpenDInstaller.installFromLocalArchive(
            archiveURL: arch,
            expectedVersion: "10.12.7208",
            destinationDirectory: dest,
            dependencies: deps,
            onProgress: { _ in },
            onLog: { _ in }
        )
        Issue.record("Expected rollbackFailed when backup slot identity changed")
    } catch let err as OpenDInstallError {
        if case let .rollbackFailed(_, backupPath, preservedKind) = err {
            #expect(swapCalls.value == 1) // ONLY initial swap ran; rollback swap was aborted before touching target!
            #expect(preservedKind == .concurrentOrUnknown)
            #expect(!err.localizedDescription.contains("原有 OpenD 备份"))
            #expect(err.localizedDescription.contains("并发或身份未知副本"))
            #expect(err.localizedDescription.contains(backupPath))
            // Foreign moomoo B was NEVER swapped into Futu_OpenD.app and remains preserved at backupPath!
            #expect(OpenDInstallation.inspect(appPath: target.path)?.product == .futu)
            let preservedMarker = try String(contentsOf: URL(fileURLWithPath: backupPath).appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
            #expect(preservedMarker == "foreign-B-in-backup-slot")
        } else {
            Issue.record("Expected rollbackFailed, got \(err)")
        }
    }
}

@Test @MainActor func appStoreInstallBlocksExternalHigherVersionDowngradeAndPresenceTransitions() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-rereview-f03-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let release1012 = OpenDReleaseInfo(version: "10.12.7208", downloadURL: URL(string: "https://softwaredownload.futunn.com/Futu_OpenD_10.12.7208_Mac.tar.gz")!)

    // 1. Same-path external upgrade 10.11 -> 11.0 before clicking update -> 0 install calls, state refreshed, never downgraded!
    do {
        let dir = root.appendingPathComponent("upgrade-11", isDirectory: true)
        let app = dir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108")
        let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("config.json"))
        store.openDInstallSearchPaths = []
        store.setCustomOpenDAppPath(app.path)
        store.openDLatestRelease = release1012
        #expect(store.openDUpdateAvailable == true)
        #expect(store.canStartFutuOpenDInstall == true)

        try fm.removeItem(at: app)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "11.0.1", extraMarkerInContents: "newer-11")

        let installCalls = LockedBox(0)
        store.installOpenDOutcomeRunner = { _, _, _, _ in
            installCalls.withValue { $0 += 1 }
            throw CancellationError()
        }
        store.startOpenDInstall()
        #expect(installCalls.value == 0)
        #expect(!store.installingOpenD)
        #expect(store.openDInstallation?.version == "11.0.1")
        #expect(store.openDUpdateAvailable == false)
        #expect(store.canStartFutuOpenDInstall == false)
        #expect(store.openDInstallError != nil)
        let marker = try String(contentsOf: app.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
        #expect(marker == "newer-11")
    }

    // 2. Installed 11.0.1 with uncached release (nil) -> fetchLatest returns 10.12.7208 -> aborts before installOpenDOutcomeRunner!
    do {
        let dir = root.appendingPathComponent("uncached-downgrade", isDirectory: true)
        let app = dir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "11.0.1")
        let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("config.json"))
        store.openDInstallSearchPaths = []
        store.setCustomOpenDAppPath(app.path)
        store.openDLatestRelease = nil
        store.checkLatestOpenDReleaseRunner = { release1012 }
        let installCalls = LockedBox(0)
        store.installOpenDOutcomeRunner = { _, _, _, _ in
            installCalls.withValue { $0 += 1 }
            throw CancellationError()
        }
        store.startOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        #expect(installCalls.value == 0)
        #expect(store.openDInstallError?.contains("降级") == true)
    }

    // 3. External nil -> installed AND installed -> nil transitions before startOpenDInstall -> 0 external calls & state refreshed!
    do {
        let dir = root.appendingPathComponent("nil-to-installed", isDirectory: true)
        let app = dir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("config.json"))
        store.openDInstallSearchPaths = [app.path]
        store.refreshOpenDInstallation()
        store.openDLatestRelease = release1012
        #expect(store.openDInstallation == nil)

        try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        let installCalls = LockedBox(0)
        store.installOpenDOutcomeRunner = { _, _, _, _ in installCalls.withValue { $0 += 1 }; throw CancellationError() }
        store.startOpenDInstall()
        #expect(installCalls.value == 0)
        #expect(!store.installingOpenD)
        #expect(store.openDInstallation?.version == "10.12.7208")

        // Now externally delete app (installed -> nil) and call startOpenDInstall -> refreshes to nil with 0 external calls.
        try fm.removeItem(at: app)
        store.startOpenDInstall()
        #expect(installCalls.value == 0)
        #expect(!store.installingOpenD)
        #expect(store.openDInstallation == nil)
    }

    // 4. Custom path has 10.11 while actual destination dir already has 11.0 -> Core blocks downgrade with 0 swaps & config preserved!
    do {
        let dir = root.appendingPathComponent("custom-1011-dest-110", isDirectory: true)
        let arch = dir.appendingPathComponent("arch", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")

        let customApp = dir.appendingPathComponent("custom/Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: customApp, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108")
        let destDir = dir.appendingPathComponent("dest", isDirectory: true)
        let destApp = destDir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: destApp, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "11.0.0", extraMarkerInContents: "dest-11-keep")

        let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("config.json"))
        store.openDInstallSearchPaths = []
        store.setCustomOpenDAppPath(customApp.path)
        store.openDLatestRelease = release1012
        #expect(store.openDUpdateAvailable == true)

        let swapCalls = LockedBox(0)
        store.installOpenDOutcomeRunner = { rel, isRunning, onProgress, onLog in
            let deps = makeMockDMGDependencies(
                dmgMap: [:],
                isTargetRunning: isRunning,
                exchangeOverride: { src, dst in
                    swapCalls.withValue { $0 += 1 }
                    return Darwin.renamex_np(src.path, dst.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
                }
            )
            return try await OpenDInstaller.installFromLocalArchiveOutcome(
                archiveURL: arch,
                expectedVersion: rel.version,
                destinationDirectory: destDir,
                dependencies: deps,
                onProgress: onProgress,
                onLog: onLog
            )
        }
        store.startOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        #expect(swapCalls.value == 0)
        #expect(store.openDInstallError?.contains("降级") == true)
        #expect(store.futuPlugin.customAppPath == customApp.path)
        let marker = try String(contentsOf: destApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
        #expect(marker == "dest-11-keep")
        #expect(OpenDInstallation.inspect(appPath: destApp.path)?.version == "11.0.0")
    }

    // 5. Same directory upgraded 10.11 -> 11.0 AFTER Store entry check (during download) -> Core blocks downgrade with 0 swaps!
    do {
        let dir = root.appendingPathComponent("download-upgrade-110", isDirectory: true)
        let arch = dir.appendingPathComponent("arch", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")

        let destDir = dir.appendingPathComponent("dest", isDirectory: true)
        let destApp = destDir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try makeSyntheticBundle(at: destApp, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.11.7108", extraMarkerInContents: "old-1011")

        let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("config.json"))
        store.openDInstallSearchPaths = []
        store.setCustomOpenDAppPath(destApp.path)
        store.openDLatestRelease = release1012

        let swapCalls = LockedBox(0)
        store.installOpenDOutcomeRunner = { rel, isRunning, onProgress, onLog in
            // Simulate external upgrade to 11.0 completing during download before Core pre-check runs.
            let localFM = FileManager.default
            try localFM.removeItem(at: destApp)
            try makeSyntheticBundle(at: destApp, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "11.0.0", extraMarkerInContents: "upgraded-11-during-dl")
            let deps = makeMockDMGDependencies(
                dmgMap: [:],
                isTargetRunning: isRunning,
                exchangeOverride: { src, dst in
                    swapCalls.withValue { $0 += 1 }
                    return Darwin.renamex_np(src.path, dst.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
                }
            )
            return try await OpenDInstaller.installFromLocalArchiveOutcome(
                archiveURL: arch,
                expectedVersion: rel.version,
                destinationDirectory: destDir,
                dependencies: deps,
                onProgress: onProgress,
                onLog: onLog
            )
        }
        store.startOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        #expect(swapCalls.value == 0)
        #expect(store.openDInstallError?.contains("降级") == true)
        let marker = try String(contentsOf: destApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
        #expect(marker == "upgraded-11-during-dl")
    }

    // 6. Version normalization for v/V prefix: v11.0 & V11.0 are NOT treated as older than 10.12.7208 in either Store or Core!
    do {
        #expect(!OpenDInstaller.isNewer(remote: "10.12.7208", than: "v11.0"))
        #expect(!OpenDInstaller.isNewer(remote: "10.12.7208", than: "V11.0"))
        #expect(!OpenDInstaller.isNewer(remote: "v10.12.7208", than: "10.12.7208"))
        #expect(OpenDInstaller.isNewer(remote: "10.12.7208", than: "v10.11.7108"))

        let dir = root.appendingPathComponent("v-prefix", isDirectory: true)
        let arch = dir.appendingPathComponent("arch", isDirectory: true)
        let destDir = dir.appendingPathComponent("dest", isDirectory: true)
        let destApp = destDir.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
        try fm.createDirectory(at: arch, withIntermediateDirectories: true)
        try makeSyntheticBundle(at: arch.appendingPathComponent("Futu_OpenD.app"), bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
        try makeSyntheticBundle(at: destApp, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "v11.0", extraMarkerInContents: "v11-keep")

        let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("config.json"))
        store.openDInstallSearchPaths = []
        store.setCustomOpenDAppPath(destApp.path)
        store.openDLatestRelease = release1012
        #expect(store.openDUpdateAvailable == false)
        #expect(store.canStartFutuOpenDInstall == false)

        let swapCalls = LockedBox(0)
        let deps = makeMockDMGDependencies(
            dmgMap: [:],
            exchangeOverride: { src, dst in
                swapCalls.withValue { $0 += 1 }
                return Darwin.renamex_np(src.path, dst.path, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
            }
        )
        do {
            _ = try await OpenDInstaller.installFromLocalArchiveOutcome(
                archiveURL: arch,
                expectedVersion: "10.12.7208",
                destinationDirectory: destDir,
                dependencies: deps,
                onProgress: { _ in },
                onLog: { _ in }
            )
            Issue.record("Expected Core to reject downgrading v11.0 to 10.12.7208")
        } catch let err as OpenDInstallError {
            if case .targetChanged = err { } else { Issue.record("Unexpected error: \(err)") }
            #expect(swapCalls.value == 0)
            let marker = try String(contentsOf: destApp.appendingPathComponent("Contents/marker.txt"), encoding: .utf8)
            #expect(marker == "v11-keep")
        }
    }

    // 7. First install (nil, uncached release): moomoo GUI appears during fetchLatest() -> aborts with 0 install calls & retains moomoo!
    do {
        let dir = root.appendingPathComponent("nil-to-moomoo-during-fetch", isDirectory: true)
        let moomooApp = dir.appendingPathComponent("moomoo_OpenD.app", isDirectory: true)
        let store = AppStore(preview: false, configurationURL: dir.appendingPathComponent("config.json"))
        store.openDInstallSearchPaths = [moomooApp.path]
        store.refreshOpenDInstallation()
        store.openDLatestRelease = nil
        #expect(store.openDInstallation == nil)

        store.checkLatestOpenDReleaseRunner = {
            try makeSyntheticBundle(
                at: moomooApp,
                bundleID: "com.moomoo.MoomooOpenDGUI",
                executable: "moomoo_OpenD",
                shortVersion: "9.0.1",
                extraMarkerInContents: "moomoo-during-fetch"
            )
            return release1012
        }
        let installCalls = LockedBox(0)
        store.installOpenDOutcomeRunner = { _, _, _, _ in
            installCalls.withValue { $0 += 1 }
            throw CancellationError()
        }
        store.startOpenDInstall()
        while store.installingOpenD { try await Task.sleep(for: .milliseconds(5)) }
        #expect(installCalls.value == 0)
        #expect(store.openDInstallation?.product == .moomoo)
        #expect(store.futuPlugin.customAppPath == nil)
        #expect(store.openDInstallError?.contains("非富途") == true)
    }
}

@Test @MainActor func appStoreCrossBoundaryFailureExpiryConsistencyAndExpiredCallbackDiscard() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("lynx-rereview-f09-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    let app = root.appendingPathComponent("Futu_OpenD.app", isDirectory: true)
    try makeSyntheticBundle(at: app, bundleID: "cn.futu.FutuOpenDGUI", executable: "Futu_OpenD", shortVersion: "10.12.7208")
    let t0 = Date(timeIntervalSince1970: 1_900_000_000)

    func agentConnectionStatus(for store: AppStore) async throws -> String {
        let req = try JSONEncoder().encode(AgentRequest(command: "status", arguments: [:]))
        let resp = await store.agentHandle(req)
        let obj = try #require(try JSONSerialization.jsonObject(with: resp) as? [String: Any])
        let data = try #require(obj["data"] as? [String: Any])
        return try #require(data["connection"] as? String)
    }

    // 1. Delayed cross-boundary scan: started at t+14s, fails at t+16s with openDRunning == true -> real portNotReady fault!
    do {
        var clock = t0
        let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("cross/config.json"))
        store.openDInstallSearchPaths = []
        store.completeOnboarding(selectedIDs: ["us.NVDA"])
        store.setCustomOpenDAppPath(app.path)
        var pref = store.preferences
        pref.refreshMinutes = 10
        pref.connectionNotifications = true
        store.setPreferences(pref)
        store.nowProvider = { clock }
        store.runningApplicationsProvider = {
            [RunningOpenDApp(bundleIdentifier: "cn.futu.FutuOpenDGUI", bundleURL: app, executableURL: app.appendingPathComponent("Contents/MacOS/Futu_OpenD"), isTerminated: false)]
        }
        let notes = LockedBox<[String]>([])
        store.notificationSink = { title, _, _ in notes.withValue { $0.append(title) } }

        store.openApplication = { _, cb in cb(nil) }
        store.launchOpenDApp(now: t0)

        clock = t0.addingTimeInterval(14)
        let clockBox = LockedBox(t0.addingTimeInterval(14))
        store.nowProvider = { clockBox.value }
        store.scan = { _, _, _ in
            // Advance clock across the 15s grace boundary while scan is in flight!
            clockBox.withValue { $0 = t0.addingTimeInterval(16) }
            throw OpenDError.transport(ECONNREFUSED)
        }
        store.refresh(manual: false, now: t0.addingTimeInterval(14))
        while store.refreshing { try await Task.sleep(for: .milliseconds(5)) }

        #expect(store.record(.us).lastAttempt == t0.addingTimeInterval(14))
        #expect(store.openDWaitPhase == .none)
        #expect(store.connectionFault != nil)
        #expect(store.connectionFault?.contains("未监听") == true)
        #expect(store.openDStatusDisplay.tone == .error)
        #expect(store.openDStatusDisplay.text == store.connectionFault)
        #expect(store.record(.us).message == store.connectionFault)
        #expect(try await agentConnectionStatus(for: store) == store.connectionFault)
        #expect(notes.value.count == 1)
    }

    // 2. Natural expiry without a new probe -> UI & Agent both show "尚未检查 OpenD" (neither "启动中" nor guessing "未运行"),
    //    AND a late launch error callback arriving at t+16s is discarded without writing openDInstallError!
    do {
        let clockBox = LockedBox(t0)
        let store = AppStore(preview: false, configurationURL: root.appendingPathComponent("expire/config.json"))
        store.openDInstallSearchPaths = []
        store.setCustomOpenDAppPath(app.path)
        store.nowProvider = { clockBox.value }
        store.runningApplicationsProvider = {
            [RunningOpenDApp(bundleIdentifier: "cn.futu.FutuOpenDGUI", bundleURL: app, executableURL: app.appendingPathComponent("Contents/MacOS/Futu_OpenD"), isTerminated: false)]
        }

        var capturedLaunchCallback: (@Sendable (Error?) -> Void)?
        store.openApplication = { _, cb in capturedLaunchCallback = cb }
        store.launchOpenDApp(now: t0)

        clockBox.withValue { $0 = t0.addingTimeInterval(5) }
        store.probeOpenD = { _ in throw OpenDError.transport(ECONNREFUSED) }
        store.checkConnection(now: t0.addingTimeInterval(5))
        while store.checking { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.openDWaitPhase == .starting)
        #expect(store.openDStatusDisplay.text == "OpenD 启动中 · 正在等待端口就绪")
        #expect(try await agentConnectionStatus(for: store) == "OpenD 启动中 · 正在等待端口就绪")

        // Advance clock naturally past 15s grace without any new probe.
        clockBox.withValue { $0 = t0.addingTimeInterval(16) }
        #expect(store.openDWaitPhase == .none)
        #expect(store.effectiveOpenDConnectionMessage == "尚未检查 OpenD")
        #expect(store.openDStatusDisplay.text == "尚未检查 OpenD")
        #expect(!store.openDStatusDisplay.text.contains("未运行"))
        #expect(try await agentConnectionStatus(for: store) == "尚未检查 OpenD")

        // Late launch failure callback arrives at t+16s -> MUST be discarded!
        capturedLaunchCallback?(AnalysisError.message("过期启动错误"))
        try await Task.sleep(for: .milliseconds(25))
        #expect(store.openDInstallError == nil)
    }
}
