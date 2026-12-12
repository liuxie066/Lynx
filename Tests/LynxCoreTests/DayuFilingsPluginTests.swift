import Foundation
import CryptoKit
import Testing
@testable import LynxCore
@testable import LynxApp

private struct DayuTestDirectory {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("lynx-dayu-test-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    func clean() { dayuMakeWritable(url); try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path); try? FileManager.default.removeItem(at: url) }
    var layout: DayuFilingsLayout { .init(dataDirectory: url) }
}
private func put(_ url: URL, _ text: String = "test") throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}
private func directory(_ url: URL, _ version: String) throws { try put(url.appendingPathComponent("version"), version) }
private func read(_ url: URL) -> String? { try? String(contentsOf: url.appendingPathComponent("version"), encoding: .utf8) }
private func manifest(_ tier: DayuFilingsTier = .light) throws -> DayuFilingsManifest {
    try JSONDecoder().decode(DayuFilingsManifest.self, from: Data("""
    {"schemaVersion":1,"protocolVersion":1,"version":"0.1.0","dayuVersion":"0.1.4","doclingVersion":\(tier == .full ? "\"2.90.0\"" : "null"),"tier":"\(tier.rawValue)","arch":"arm64","entrypoint":"bin/dayu-fins"}
    """.utf8))
}
private func statusData(_ tier: DayuFilingsTier = .light) -> Data {
    Data("""
    {"ok":true,"protocolVersion":1,"data":{"version":"0.1.0","protocolVersion":1,"dayuVersion":"0.1.4","doclingVersion":\(tier == .full ? "\"2.90.0\"" : "null"),"tier":"\(tier.rawValue)","arch":"arm64","doclingAvailable":\(tier == .full),"doclingCoreAvailable":true,"socksAvailable":true,"models":{"path":"isolated","ready":\(tier == .full),"doclingVersion":\(tier == .full ? "\"2.90.0\"" : "null"),"diskUsageBytes":0,"missingArtifacts":[]}}}
    """.utf8)
}
private func installation(_ tier: DayuFilingsTier = .light) throws -> DayuFilingsInstallation {
    struct E: Decodable { let data: DayuProbeStatus }
    return .init(manifest: try manifest(tier), status: try JSONDecoder().decode(E.self, from: statusData(tier)).data, runtimeBytes: 10)
}

@Test func dayuConfigurationCompatibilityAndPaths() throws {
    let old = Data(#"{"schemaVersion":1,"port":11111,"stocks":[],"plugins":{"futuOpenD":{}}}"#.utf8)
    let c = try JSONDecoder().decode(AppConfiguration.self, from: old)
    #expect(!c.effectivePlugins.effectiveDayuFilings.enabled)
    #expect(!String(decoding: try JSONEncoder().encode(c), as: UTF8.self).contains("dayuFilings"))
    let legacy = Data(#"{"schemaVersion":1,"port":11111,"stocks":[],"plugins":{"dayuFilings":{"enabled":true,"secUserAgent":"Synthetic PII","customBinaryPath":"/unsafe","workspacePath":"/missing/reports"}}}"#.utf8)
    let d = try JSONDecoder().decode(AppConfiguration.self, from: legacy)
    try ConfigurationFile(url: URL(fileURLWithPath: "/unused")).validate(d)
    let encoded = String(decoding: try JSONEncoder().encode(d), as: UTF8.self)
    #expect(!encoded.contains("Synthetic PII") && !encoded.contains("customBinaryPath"))
    #expect(try DayuFilingsPath.canonicalize(" ~/Reports/../Reports ").hasSuffix("/Reports"))
    for raw in ["", "/", "relative", "/a/.."] { #expect(throws: (any Error).self) { try DayuFilingsPath.canonicalize(raw) } }
}

@Test func dayuPrivateContactAtomicFailureAndClear() throws {
    let temp = try DayuTestDirectory(); defer { temp.clean() }
    let store = DayuSecContactStore(url: temp.layout.contact)
    try store.save("Jane Synthetic jane@example.org")
    let before = try Data(contentsOf: store.url)
    let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? NSNumber
    #expect(mode?.intValue == 0o600)
    for raw in ["unconfigured@example.com", "Jane\nmail@example.org", "您好", String(repeating: "x", count: 201)] {
        #expect(throws: (any Error).self) { try store.save(raw) }
        #expect(try Data(contentsOf: store.url) == before)
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: store.url.deletingLastPathComponent().path)
    #expect(throws: (any Error).self) { try store.save("Other contact other@example.org") }
    #expect(try Data(contentsOf: store.url) == before)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.url.deletingLastPathComponent().path)
    try store.clear(); try store.clear(); #expect(!store.configured)
}

@Test(arguments: [0,1,2,3,4]) func dayuPairedRecoveryAcrossCommitBoundaries(_ phase: Int) throws {
    let temp = try DayuTestDirectory(); defer { temp.clean() }
    let layout = temp.layout, txID = UUID().uuidString, fm = FileManager.default
    let store = DayuFilingsTransactionStore(layout: layout)
    let tx = DayuCommitTransaction(txID: txID, modelsOperation: .replace, runtimeHasBackup: true, modelsHasBackup: true)
    try directory(layout.current,"old"); try directory(layout.models,"old")
    try directory(store.stage(layout.runtimeRoot,txID),"new"); try directory(store.stage(layout.modelsRoot,txID),"new")
    try JSONEncoder().encode(tx).write(to: layout.transaction)
    if phase >= 1 { try fm.moveItem(at: layout.current, to: store.backup(layout.runtimeRoot,txID)) }
    if phase >= 2 { try fm.moveItem(at: layout.models, to: store.backup(layout.modelsRoot,txID)) }
    if phase >= 3 { try fm.moveItem(at: store.stage(layout.runtimeRoot,txID), to: layout.current) }
    if phase >= 4 { try fm.moveItem(at: store.stage(layout.modelsRoot,txID), to: layout.models) }
    try store.recover(); try store.recover()
    #expect(read(layout.current) == (phase == 4 ? "new" : "old"))
    #expect(read(layout.models) == read(layout.current))
    #expect(!fm.fileExists(atPath: layout.transaction.path))
}

@Test func dayuRollbackCanBeInterruptedTwice() throws {
    let temp = try DayuTestDirectory(); defer { temp.clean() }
    let layout = temp.layout, id = UUID().uuidString
    let store = DayuFilingsTransactionStore(layout: layout)
    let tx = DayuCommitTransaction(txID:id,modelsOperation:.replace,runtimeHasBackup:true,modelsHasBackup:true)
    try directory(layout.current,"new")
    try directory(store.backup(layout.runtimeRoot,id),"old")
    try directory(store.backup(layout.modelsRoot,id),"old")
    try directory(store.stage(layout.modelsRoot,id),"new")
    try JSONEncoder().encode(tx).write(to:layout.transaction)
    for stop in ["runtimeRestored","modelsRestored"] {
        #expect(throws: (any Error).self) {
            try store.rollback(tx) { name in if name == stop { throw AnalysisError.message("simulated interruption") } }
        }
        #expect(read(layout.current)=="old")
    }
    try store.recover(); try store.recover()
    #expect(read(layout.current)=="old" && read(layout.models)=="old")
}

@Test(arguments: [DayuModelsOperation.none, .reuse, .replace]) func dayuFirstInstallAndTierTransition(_ op: DayuModelsOperation) throws {
    let temp = try DayuTestDirectory(); defer { temp.clean() }
    let layout=temp.layout, id=UUID().uuidString, store=DayuFilingsTransactionStore(layout:temp.layout)
    try directory(store.stage(layout.runtimeRoot,id),"new")
    if op == .replace { try directory(store.stage(layout.modelsRoot,id),"models") }
    else { try directory(layout.models,"retained") }
    try store.commit(.init(txID:id,modelsOperation:op,runtimeHasBackup:false,modelsHasBackup:false,firstInstall:true))
    #expect(read(layout.current)=="new")
    #expect(read(layout.models)==(op == .replace ? "models" : "retained"))
    #expect(FileManager.default.fileExists(atPath:layout.pendingEnable.path))
    try DayuSecContactStore(url:layout.contact).save("Synthetic Person test@example.org")
    try directory(layout.defaultWorkspace,"financial data")
    try store.uninstall(removeModels:false)
    #expect(read(layout.models) != nil)
    #expect(DayuSecContactStore(url:layout.contact).configured)
    #expect(read(layout.defaultWorkspace)=="financial data")
}

@Test func dayuArchiveRejectsUnsafeEntries() throws {
    let base="-rw-r--r-- 0 0 0 10 Jan 1 1970 manifest.json\n-rwxr-xr-x 0 0 0 10 Jan 1 1970 bin/dayu-fins\n"
    try DayuFilingsInstaller.validateArchiveListing(base+"lrwxr-xr-x 0 0 0 0 Jan 1 1970 python/bin/python3 -> python3.12\n")
    for bad in ["-rw-r--r-- 0 0 0 1 Jan 1 1970 ../escape", "-rw-r--r-- 0 0 0 1 Jan 1 1970 /absolute", "lrwxr-xr-x 0 0 0 0 Jan 1 1970 x -> ../../escape", "hrw-r--r-- 0 0 0 0 Jan 1 1970 x link to manifest.json", "prw-r--r-- 0 0 0 0 Jan 1 1970 fifo"] {
        #expect(throws:(any Error).self) { try DayuFilingsInstaller.validateArchiveListing(base+bad) }
    }
}

@Test @MainActor func dayuPreviewFreezesAllSideEffects() throws {
    let temp=try DayuTestDirectory(); defer{temp.clean()}
    let store=AppStore(preview:true,configurationURL:temp.url.appendingPathComponent("configuration.json"))
    store.saveDayuSecContact("Synthetic Person test@example.org");store.clearDayuSecContact()
    store.dayuPageOpened();store.beginDayuProbe();store.setDayuWorkspace("/test");store.checkLatestDayuRelease();store.uninstallDayu(removeModels:true)
    #expect(store.dayuProbeTask==nil && store.dayuReleaseTask==nil && store.dayuStatsTask==nil && store.dayuOperationTask==nil)
    #expect((try FileManager.default.contentsOfDirectory(atPath:temp.url.path)).isEmpty)
}

@Test @MainActor func dayuFirstEnableRecoveryDoesNotEnableManualDisable() throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let url=temp.url.appendingPathComponent("configuration.json")
    try put(temp.layout.pendingEnable, "")
    let store=AppStore(preview:false,configurationURL:url)
    store.acceptDayuInstallation(try installation(.full),firstInstall:false)
    #expect(store.dayuFilings.enabled && store.dayuFilings.tier == .full)
    #expect(!FileManager.default.fileExists(atPath:temp.layout.pendingEnable.path))
    store.setDayuEnabled(false)
    let reopened=AppStore(preview:false,configurationURL:url)
    reopened.acceptDayuInstallation(try installation(.full),firstInstall:false)
    #expect(!reopened.dayuFilings.enabled)
}

@Test @MainActor func dayuConfigurationSaveFailureKeepsActualTierAndPendingEnable() throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let url=temp.url.appendingPathComponent("configuration.json")
    let store=AppStore(preview:false,configurationURL:url)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
    try put(temp.layout.pendingEnable, "")
    store.acceptDayuInstallation(try installation(.full),firstInstall:true)
    #expect(store.storageError != nil && store.dayuInstallState.installation?.tier == .full)
    #expect(store.effectiveDayuSkillContext?.tier == .full)
    #expect(FileManager.default.fileExists(atPath:temp.layout.pendingEnable.path))
    #expect(store.dayuAgentStatus["tier"] as? String == "full")
    try FileManager.default.removeItem(at:url)
    store.acceptDayuInstallation(try installation(.full),firstInstall:false)
    #expect(try ConfigurationFile(url:url).load().effectivePlugins.effectiveDayuFilings.enabled)
    #expect(!FileManager.default.fileExists(atPath:temp.layout.pendingEnable.path))
}

@Test @MainActor func dayuPrivacyAcrossConfigurationSnapshotsBridgeSkillsAndLogs() async throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let store=AppStore(preview:false,configurationURL:temp.url.appendingPathComponent("configuration.json"))
    let secret="Jane Synthetic jane@example.org"
    store.saveDayuSecContact(secret)
    store.acceptDayuInstallation(try installation(),firstInstall:true)
    _=store.save()
    for command in [#"{"command":"status","arguments":{}}"#,#"{"command":"settings.set","arguments":{"refreshMinutes":"30"}}"#,#"{"command":"settings.set","arguments":{"secUserAgent":"forbidden"}}"#] {
        let response=await store.agentHandle(Data(command.utf8));#expect(!String(decoding:response,as:UTF8.self).contains(secret))
    }
    let skill=AgentSkill.renderedSkillMarkdown(executablePath:"/Synthetic Lynx",dayuFilings:store.effectiveDayuSkillContext)
    #expect(!skill.contains(secret) && skill.contains("SEC_USER_AGENT_REQUIRED") && skill.contains("严禁编造") && skill.contains("意图模糊"))
    let values = dayuTestFiles(temp.url)
    for path in values where path.resolvingSymlinksInPath() != store.dayuLayout.contact.resolvingSymlinksInPath() {
        if (try? path.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true, let data=try? Data(contentsOf:path) {
            #expect(!String(decoding:data,as:UTF8.self).contains(secret))
        }
    }
}


private func dayuTestFiles(_ root: URL) -> [URL] {
    FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? []
}

@Test @MainActor func dayuOnlyManagedSkillsSyncAndRecoverPerClient() throws {
    let temp=try DayuTestDirectory(); defer{temp.clean()}
    let executable=temp.url.appendingPathComponent("Synthetic Lynx")
    let store=AppStore(preview:false,configurationURL:temp.url.appendingPathComponent("configuration.json"),dayuSkillHome:temp.url,dayuSkillExecutable:executable)
    let codex=AgentSkill.codex.folder(in:temp.url),claude=AgentSkill.claude.folder(in:temp.url)
    _=try AgentSkill.codex.install(executable:executable,targetFolder:codex)
    _=try AgentSkill.claude.install(executable:executable,targetFolder:claude)
    let base=try String(contentsOf:codex.appendingPathComponent("SKILL.md"),encoding:.utf8)
    try FileManager.default.setAttributes([.posixPermissions:0o555],ofItemAtPath:codex.path)
    store.acceptDayuInstallation(try installation(),firstInstall:true)
    #expect(store.dayuSkillSyncErrors[.codex] != nil)
    #expect(store.dayuSkillSyncErrors[.claude] == nil)
    #expect(try String(contentsOf:claude.appendingPathComponent("SKILL.md"),encoding:.utf8).contains("lynx-plugin:dayu-filings:start"))
    try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:codex.path)
    store.syncManagedAgentSkillsIfInstalled();#expect(store.dayuSkillSyncErrors.isEmpty)
    #expect(AgentSkill.codex.installationState(targetFolder:codex,executablePath:executable.path,dayuFilings:store.effectiveDayuSkillContext) == .upToDate)
    store.setDayuEnabled(false)
    #expect(try String(contentsOf:codex.appendingPathComponent("SKILL.md"),encoding:.utf8) == base)
    try FileManager.default.removeItem(at:codex)
    try put(codex.appendingPathComponent("SKILL.md"),"unmanaged content")
    try FileManager.default.removeItem(at:claude)
    store.setDayuEnabled(true)
    #expect(try String(contentsOf:codex.appendingPathComponent("SKILL.md"),encoding:.utf8)=="unmanaged content")
    #expect(!FileManager.default.fileExists(atPath:claude.path))
}

@Test @MainActor func dayuSleepCancelledProbeResumesWithoutOldDeferRace() async throws {
    let temp=try DayuTestDirectory(); defer{temp.clean()}
    let m=try manifest()
    try put(temp.layout.current.appendingPathComponent("bin/dayu-fins"),"unused executable")
    try JSONEncoder().encode(m).write(to:temp.layout.current.appendingPathComponent("manifest.json"))
    let store=AppStore(preview:false,configurationURL:temp.url.appendingPathComponent("configuration.json"))
    store.dayuRunner={ _,_,_ in try await Task.sleep(for:.seconds(30));return statusData() }
    store.beginDayuProbe()
    try await Task.sleep(for:.milliseconds(50))
    store.systemWillSleep();#expect(store.dayuInstallState.isProbing && store.dayuProbeTask == nil)
    store.dayuRunner={ _,_,_ in statusData() }
    store.systemDidWake()
    for _ in 0..<100 where store.dayuProbeTask != nil { try await Task.sleep(for:.milliseconds(10)) }
    #expect(store.dayuInstallState.installation?.tier == .light)
    #expect(store.dayuProbeTask == nil)
}

@Test @MainActor func dayuWorkspaceSwitchDoesNotTouchReportsResultsOrRefresh() throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let store=AppStore(preview:false,configurationURL:temp.url.appendingPathComponent("configuration.json"))
    try put(store.resultsURL,"preserved results")
    try directory(store.dayuLayout.defaultWorkspace,"preserved financial data")
    store.refreshing=true
    store.setDayuWorkspace(temp.url.appendingPathComponent("nonexistent").path)
    #expect(store.refreshing)
    #expect(try String(contentsOf:store.resultsURL,encoding:.utf8)=="preserved results")
    #expect(read(store.dayuLayout.defaultWorkspace)=="preserved financial data")
    #expect(!FileManager.default.fileExists(atPath:store.dayuWorkspaceURL.path))
    store.setDayuWorkspace(nil)
    #expect(read(store.dayuWorkspaceURL)=="preserved financial data")
    store.dayuStatsTask?.cancel()
}

private actor DayuRequestCounter {
    var calls=0
    func increment() { calls += 1 }
}
private func releaseManifestData(version:String="0.1.0",protocolVersion:Int=1) throws -> Data {
    let tiers=Dictionary(uniqueKeysWithValues:DayuFilingsTier.allCases.map { tier in
        (tier.rawValue,DayuReleaseAsset(fileName:"dayu-fins-\(version)-macos-arm64-\(tier.rawValue).tar.gz",sha256:String(repeating:"a",count:64),bytes:1,unpackedBytes:1,estimatedModelBytes:0,minDiskBytes:1))
    })
    return try JSONEncoder().encode(DayuReleaseManifest(schemaVersion:1,protocolVersion:protocolVersion,version:version,dayuVersion:"0.1.4",doclingVersion:"2.90.0",arch:"arm64",tiers:tiers))
}
private func githubRelease(_ version:String) -> [String:Any] {
    let names=["dayu-fins-\(version)-manifest.json","dayu-fins-\(version)-manifest.json.sha256"]+DayuFilingsTier.allCases.flatMap { ["dayu-fins-\(version)-macos-arm64-\($0.rawValue).tar.gz","dayu-fins-\(version)-macos-arm64-\($0.rawValue).tar.gz.sha256"] }
    return ["tag_name":"dayu-fins-v\(version)","draft":false,"prerelease":false,"assets":names.map { ["name":$0,"browser_download_url":"https://github.com/liuxie066/Lynx/releases/download/dayu-fins-v\(version)/\($0)"] }]
}

@Test func dayuReleasePaginationRejectsNewProtocolAndFallsBack() async throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let good=try releaseManifestData(),bad=try releaseManifestData(version:"0.2.0",protocolVersion:2)
    let first=try JSONSerialization.data(withJSONObject:[githubRelease("0.2.0")])
    let second=try JSONSerialization.data(withJSONObject:[githubRelease("0.1.0")])
    let request:DayuFilingsInstaller.Request={url in
        let data:Data
        var headers:[String:String]=[:]
        if url.host=="api.github.com" {
            if url.query?.contains("page=2")==true {data=second}
            else {data=first;headers["Link"]="<https://api.github.com/repos/liuxie066/Lynx/releases?page=2>; rel=\"next\""}
        } else {
            let raw=url.path.contains("0.2.0") ? bad:good
            if url.path.hasSuffix(".sha256") {
                let hash=SHA256.hash(data:raw).map{String(format:"%02x",$0)}.joined()
                data=Data((hash+"  "+url.deletingPathExtension().lastPathComponent+"\n").utf8)
            } else {data=raw}
        }
        return (data,HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:headers)!)
    }
    let release=try await DayuFilingsInstaller(layout:temp.layout,request:request).checkLatestRelease()
    #expect(release?.version=="0.1.0")
}

@Test @MainActor func dayuDailyPageCheckAndNoBackgroundUpgrade() async throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let domain="lynx-dayu-test-\(UUID().uuidString)"
    let defaults=UserDefaults(suiteName:domain)!
    defer{defaults.removePersistentDomain(forName:domain)}
    let counter=DayuRequestCounter()
    let store=AppStore(preview:false,configurationURL:temp.url.appendingPathComponent("configuration.json"),dayuDefaults:defaults)
    store.dayuInstallerFactory={layout in DayuFilingsInstaller(layout:layout,request:{url in
        await counter.increment(); return (Data("[]".utf8),HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil)!)
    })}
    var date=Date(timeIntervalSince1970:1_800_000_000)
    store.dayuNow={date}
    store.dayuPageOpened()
    for _ in 0..<100 where store.dayuReleaseTask != nil {try await Task.sleep(for:.milliseconds(10))}
    store.dayuPageOpened();#expect(await counter.calls==1)
    date=date.addingTimeInterval(86400);store.dayuPageOpened()
    for _ in 0..<100 where store.dayuReleaseTask != nil {try await Task.sleep(for:.milliseconds(10))}
    #expect(await counter.calls==2)
    #expect(store.dayuOperation==nil)
    store.cancelDayuForSleep()
}

private let dayuIntegrationRoot=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
@Test(.enabled(if:ProcessInfo.processInfo.environment["LYNX_DAYU_INTEGRATION"]=="1"))
func dayuActualLightFullInstallSwitchReuseAndUninstall() async throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    guard let selected=ProcessInfo.processInfo.environment["DAYU_FINS_DIST"],!selected.isEmpty else {
        throw AnalysisError.message("Set DAYU_FINS_DIST to this build output for package integration")
    }
    let dist=URL(fileURLWithPath:selected).standardizedFileURL
    let versionSource=try String(contentsOf:dayuIntegrationRoot.appendingPathComponent("dayu-fins/src/dayu_fins/__init__.py"),encoding:.utf8)
    let version=try #require(versionSource.split(separator:"\n").first(where:{$0.hasPrefix("__version__ = ")} )?.split(separator:"\"").dropFirst().first.map(String.init))
    let sourceDirectory=dayuIntegrationRoot.appendingPathComponent("dayu-fins/src/dayu_fins")
    let adapterSources=try FileManager.default.contentsOfDirectory(at:sourceDirectory,includingPropertiesForKeys:nil).filter{$0.pathExtension=="py"}
    func requireCurrentAdapter(_ package:URL) throws {
        for source in adapterSources {
            let packaged=package.appendingPathComponent("python/lib/python3.12/site-packages/dayu_fins/"+source.lastPathComponent)
            let archivedBytes=try Data(contentsOf:packaged),sourceBytes=try Data(contentsOf:source)
            try #require(archivedBytes==sourceBytes,"Selected archive must contain the current adapter")
        }
    }
    // The repaired real packages must tolerate corrupt SEC contact bytes, too.
    try FileManager.default.createDirectory(at:temp.layout.runtimeRoot,withIntermediateDirectories:true)
    try Data([0xff,0xfe]).write(to:temp.layout.contact)
    try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:temp.layout.contact.path)
    #expect(!DayuSecContactStore(url:temp.layout.contact).configured)
    let manifestURL=dist.appendingPathComponent("dayu-fins-\(version)-manifest.json")
    let manifestBytes=try Data(contentsOf:manifestURL)
    let manifestSidecar=try String(contentsOf:URL(fileURLWithPath:manifestURL.path+".sha256"),encoding:.utf8)
    let manifestSHA=String(try #require(manifestSidecar.split(whereSeparator:{$0.isWhitespace}).first))
    #expect(manifestSHA==SHA256.hash(data:manifestBytes).map{String(format:"%02x",$0)}.joined())
    let releaseManifest=try JSONDecoder().decode(DayuReleaseManifest.self,from:manifestBytes)
    try releaseManifest.validate()
    #expect(releaseManifest.version==version)
    var urls:[String:URL]=[:]
    for asset in releaseManifest.tiers.values {
        for name in [asset.fileName,asset.fileName+".sha256"] {urls[name]=URL(string:"https://github.com/liuxie066/Lynx/releases/download/dayu-fins-v\(version)/\(name)")!}
    }
    let release=DayuFilingsRelease(manifest:releaseManifest,assets:urls)
    let request:DayuFilingsInstaller.Request={url in (try Data(contentsOf:dist.appendingPathComponent(url.lastPathComponent)),HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil)!)}
    let download:DayuFilingsInstaller.Download={url,destination,progress in
        try FileManager.default.copyItem(at:dist.appendingPathComponent(url.lastPathComponent),to:destination)
        progress(1);return try DayuFilingsInstaller.sha256(destination)
    }
    let modelStageCount=DayuRequestCounter()
    let donorModels=dayuIntegrationRoot.appendingPathComponent(".build/dayu-fins-models/current")
    let runner:DayuCommandRunner={binary,args,timeout in
        if args.first == "models", args.dropFirst().first == "download" {
            #expect(args.count == 4 && args[2] == "--stage-dir")
            let destination=URL(fileURLWithPath:args[3])
            #expect(destination.lastPathComponent.hasPrefix(".staging-"))
            await modelStageCount.increment()
            // Supply the already-verified model bytes, exercising Swift staging without another network download.
            try FileManager.default.copyItem(at:donorModels,to:destination)
            return Data(#"{"ok":true,"protocolVersion":1,"data":{}}"#.utf8)
        }
        return try await DayuFilingsCLI.run(binary,args,timeout)
    }
    let installer=DayuFilingsInstaller(layout:temp.layout,runner:runner,request:request,download:download)
    let cancellation = DayuLateCancellation()
    let operation = Task { try await installer.install(release,tier:.light,firstInstall:true) { progress in
        if progress.committing { cancellation.cancel() }
    } }
    cancellation.store(operation)
    let light=try await operation.value
    try requireCurrentAdapter(temp.layout.current)
    #expect(operation.isCancelled) // Cancellation after the last check cannot undo the committed runtime.
    #expect(light.tier == .light && !light.status.doclingAvailable)
    try FileManager.default.createDirectory(at:temp.layout.modelsRoot,withIntermediateDirectories:true)
    try FileManager.default.copyItem(at:dayuIntegrationRoot.appendingPathComponent(".build/dayu-fins-models/current"),to:temp.layout.models)
    let modelsBefore=DayuWorkspaceStats.diskUsage(temp.layout.models)
    let full=try await installer.install(release,tier:.full,firstInstall:false){_ in}
    try requireCurrentAdapter(temp.layout.current)
    #expect(full.tier == .full && full.status.models.ready)
    // Run from committed current so the CLI's managed SEC fallback reads the corrupt file.
    try await DayuFilingsCLI.verify(binary:temp.layout.binary,models:temp.layout.models)
    #expect(await modelStageCount.calls == 0)
    #expect(DayuWorkspaceStats.diskUsage(temp.layout.models)==modelsBefore)
    let switched=try await installer.install(release,tier:.light,firstInstall:false){_ in}
    #expect(switched.tier == .light)
    #expect(FileManager.default.fileExists(atPath:temp.layout.models.path))
    dayuMakeWritable(temp.layout.models)
    try FileManager.default.removeItem(at:temp.layout.models)
    let fullWithStagedModels=try await installer.install(release,tier:.full,firstInstall:false){_ in}
    #expect(fullWithStagedModels.tier == .full && fullWithStagedModels.status.models.ready)
    #expect(await modelStageCount.calls == 1)
    #expect(!FileManager.default.fileExists(atPath:temp.layout.transaction.path))
    try DayuSecContactStore(url:temp.layout.contact).save("Synthetic Person test@example.org")
    try directory(temp.layout.defaultWorkspace,"preserved financial fixture")
    dayuMakeWritable(temp.layout.models)
    try DayuFilingsTransactionStore(layout:temp.layout).uninstall(removeModels:true)
    #expect(!FileManager.default.fileExists(atPath:temp.layout.current.path))
    #expect(!FileManager.default.fileExists(atPath:temp.layout.modelsRoot.path))
    #expect(DayuSecContactStore(url:temp.layout.contact).configured)
    #expect(read(temp.layout.defaultWorkspace)=="preserved financial fixture")
}

private func dayuMakeWritable(_ url: URL) {
    for path in [url] + dayuTestFiles(url) {
        if (try? path.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true { try? FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:path.path) }
    }
}

private struct DayuRecoveryScenario: Sendable {
    let op: DayuModelsOperation
    let runtimeBackup: Bool
    let modelsBackup: Bool
    static let all: [Self] = [
        .init(op:.none,runtimeBackup:false,modelsBackup:false),
        .init(op:.replace,runtimeBackup:false,modelsBackup:false),
        .init(op:.replace,runtimeBackup:true,modelsBackup:false),
        .init(op:.replace,runtimeBackup:true,modelsBackup:true),
        .init(op:.reuse,runtimeBackup:true,modelsBackup:true),
        .init(op:.none,runtimeBackup:true,modelsBackup:true)
    ]
}
@Test(arguments:DayuRecoveryScenario.all,[0,1,2,3,4])
private func dayuAllLifecycleRecoverySnapshots(_ scenario:DayuRecoveryScenario,_ phase:Int) throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let l=temp.layout,id=UUID().uuidString,store=DayuFilingsTransactionStore(layout:temp.layout),fm=FileManager.default
    try directory(store.stage(l.runtimeRoot,id),"new")
    if scenario.runtimeBackup {try directory(l.current,"old")}
    if scenario.modelsBackup {try directory(l.models,"old-models")}
    if scenario.op == .replace {try directory(store.stage(l.modelsRoot,id),"new-models")}
    let tx=DayuCommitTransaction(txID:id,modelsOperation:scenario.op,runtimeHasBackup:scenario.runtimeBackup,modelsHasBackup:scenario.modelsBackup,firstInstall:!scenario.runtimeBackup)
    try JSONEncoder().encode(tx).write(to:l.transaction)
    if phase>=1 && scenario.runtimeBackup {try fm.moveItem(at:l.current,to:store.backup(l.runtimeRoot,id))}
    if phase>=2 && scenario.modelsBackup && scenario.op == .replace {try fm.moveItem(at:l.models,to:store.backup(l.modelsRoot,id))}
    if phase>=3 {try fm.moveItem(at:store.stage(l.runtimeRoot,id),to:l.current)}
    if phase>=4 && scenario.op == .replace {try fm.moveItem(at:store.stage(l.modelsRoot,id),to:l.models)}
    let committed=phase>=3 && (scenario.op != .replace || phase>=4)
    try store.recover();try store.recover()
    #expect(read(l.current)==(committed ? "new":(scenario.runtimeBackup ? "old":nil)))
    #expect(read(l.models)==(scenario.op == .replace && committed ? "new-models":(scenario.modelsBackup ? "old-models":nil)))
    #expect(fm.fileExists(atPath:l.pendingEnable.path)==(committed && !scenario.runtimeBackup))
}

@Test(arguments:["runtimeBackup","modelsBackup","runtimeCurrent","modelsCurrent"])
func dayuCommitFailureRollsBackBothDirectories(_ failure:String) throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let l=temp.layout,id=UUID().uuidString,store=DayuFilingsTransactionStore(layout:temp.layout)
    try directory(l.current,"old");try directory(l.models,"old")
    try directory(store.stage(l.runtimeRoot,id),"new");try directory(store.stage(l.modelsRoot,id),"new")
    #expect(throws:(any Error).self) {
        try store.commit(.init(txID:id,modelsOperation:.replace,runtimeHasBackup:true,modelsHasBackup:true)) {point in
            if point==failure {throw AnalysisError.message("injected rename failure")}
        }
    }
    #expect(read(l.current)=="old" && read(l.models)=="old")
    #expect(!FileManager.default.fileExists(atPath:l.transaction.path))
}

@Test @MainActor func dayuCorruptConfigurationFreezesPluginWrites() throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let url=temp.url.appendingPathComponent("configuration.json")
    try put(url,"broken")
    let store=AppStore(preview:false,configurationURL:url)
    #expect(!store.canSave)
    let folder=AgentSkill.codex.folder(in:store.dayuSkillHome)
    let context=DayuFilingsSkillContext(binaryPath:"/isolated/bin/dayu-fins",modelsDir:"/isolated/models",secUserAgentFile:"/isolated/contact",workspacePath:"/isolated/reports",tier:.light)
    _=try AgentSkill.codex.install(executable:store.dayuSkillExecutable,targetFolder:folder,dayuFilings:context)
    let skillBefore=try Data(contentsOf:folder.appendingPathComponent("SKILL.md"))
    store.acceptDayuInstallation(try installation(),firstInstall:false)
    #expect(try Data(contentsOf:folder.appendingPathComponent("SKILL.md"))==skillBefore)
    store.saveDayuSecContact("Synthetic Person test@example.org");store.clearDayuSecContact()
    store.setDayuWorkspace(temp.url.path);store.startDayuInstall(tier:.full);store.uninstallDayu(removeModels:true)
    #expect((try FileManager.default.contentsOfDirectory(atPath:temp.url.path)).filter{$0 != "logs" && $0 != "isolated-agents"}.sorted()==["configuration.json"])
    #expect(try String(contentsOf:url,encoding:.utf8)=="broken")
}

@Test func dayuProcessCancellationAndTimeoutTerminateChildren() async throws {
    let task=Task { try await DayuFilingsCLI.run(URL(fileURLWithPath:"/bin/sleep"),["30"],60) }
    try await Task.sleep(for:.milliseconds(100));task.cancel()
    do {_=try await task.value;Issue.record("Cancelled process unexpectedly succeeded")}
    catch is CancellationError {} catch {Issue.record("Expected cancellation, got \(error)")}
    await #expect(throws:(any Error).self) { try await DayuFilingsCLI.run(URL(fileURLWithPath:"/bin/sleep"),["30"],0.05) }
}

@Test @MainActor func dayuPluginSyncClassificationAndActualTierConvergence() throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let executable=temp.url.appendingPathComponent("Lynx")
    let store=AppStore(preview:false,configurationURL:temp.url.appendingPathComponent("configuration.json"),dayuSkillHome:temp.url,dayuSkillExecutable:executable)
    var config=store.configuration.effectivePlugins;config.dayuFilings = .init(enabled:true,tier:.full);store.configuration.plugins=config
    store.acceptDayuInstallation(try installation(.light),firstInstall:false)
    #expect(store.dayuFilings.tier == .light && store.effectiveDayuSkillContext?.tier == .light)
    let folder=AgentSkill.codex.folder(in:temp.url)
    _=try AgentSkill.codex.install(executable:executable,targetFolder:folder)
    #expect(AgentSkill.codex.installationState(targetFolder:folder,executablePath:executable.path,dayuFilings:store.effectiveDayuSkillContext) == .needsUpdate(.pluginConfigChanged))
}


private final class DayuLateCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var operation: Task<DayuFilingsInstallation, Error>?
    func store(_ value: Task<DayuFilingsInstallation, Error>) { lock.lock(); operation = value; lock.unlock() }
    func cancel() { lock.lock(); operation?.cancel(); lock.unlock() }
}

@Test @MainActor func dayuExplicitInstallCanDiscoverAfterDailyAutomaticCheckWasUsed() async throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let counter=DayuRequestCounter(), downloadCounter=DayuRequestCounter()
    let metadata=try releaseManifestData()
    let release=try JSONSerialization.data(withJSONObject:[githubRelease("0.1.0")])
    let store=AppStore(preview:false,configurationURL:temp.url.appendingPathComponent("configuration.json"))
    store.dayuInstallerFactory={layout in DayuFilingsInstaller(layout:layout,request:{url in
        await counter.increment()
        let data:Data
        if url.host=="api.github.com" { data=release }
        else if url.lastPathComponent.hasSuffix("manifest.json") { data=metadata }
        else if url.lastPathComponent.contains("manifest.json.sha256") {
            data=Data((SHA256.hash(data:metadata).map{String(format:"%02x",$0)}.joined()+"  dayu-fins-0.1.0-manifest.json\n").utf8)
        } else { data=Data((String(repeating:"a",count:64)+"  "+url.deletingPathExtension().lastPathComponent+"\n").utf8) }
        return(data,HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil)!)
    },download:{_,_,_ in
        await downloadCounter.increment(); throw AnalysisError.message("Stop before any real download")
    },availableBytes:{_ in Int64.max})}
    #expect(store.dayuRelease == nil)
    store.requestDayuInstall(tier:.light)
    for _ in 0..<200 {
        if store.dayuReleaseTask == nil && store.dayuOperationTask == nil {break}
        try await Task.sleep(for:.milliseconds(10))
    }
    #expect(await counter.calls == 4)
    #expect(await downloadCounter.calls == 1)
    #expect(store.dayuRelease?.version == "0.1.0" && store.dayuOperation == nil)
    #expect(!FileManager.default.fileExists(atPath:temp.layout.current.path))
}

@Test(arguments: [true,false], ["corruptJSON","invalidUUID","runtimeBackups","modelBackups"])
func dayuExplicitUninstallEscapesBrokenRecovery(_ removeModels:Bool,_ failure:String) throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let l=temp.layout,store=DayuFilingsTransactionStore(layout:temp.layout),fm=FileManager.default
    try directory(l.runtimeRoot.appendingPathComponent(".backup-one"),"runtime1")
    try directory(l.runtimeRoot.appendingPathComponent(".backup-two"),"runtime2")
    try directory(l.runtimeRoot.appendingPathComponent(".staging-old"),"staged runtime")
    try put(l.runtimeRoot.appendingPathComponent(".download-old.tar.gz"))
    try put(l.pendingEnable)
    try put(l.runtimeRoot.appendingPathComponent("unrelated.txt"),"preserve unrelated")
    try directory(l.modelsRoot.appendingPathComponent(".backup-one"),"model1")
    try directory(l.modelsRoot.appendingPathComponent(".backup-two"),"model2")
    try directory(l.modelsRoot.appendingPathComponent(".staging-old"),"model3")
    if failure=="corruptJSON" {try put(l.transaction,"truncated {")}
    if failure=="invalidUUID" {try JSONEncoder().encode(DayuCommitTransaction(txID:"invalid",modelsOperation:.replace,runtimeHasBackup:true,modelsHasBackup:true)).write(to:l.transaction)}
    if failure=="modelBackups" {try directory(l.current,"live runtime")}
    try DayuSecContactStore(url:l.contact).save("Synthetic Person test@example.org")
    try directory(l.defaultWorkspace,"synthetic financial data")
    #expect(throws:(any Error).self) {try store.recover()}
    #expect(read(l.modelsRoot.appendingPathComponent(".backup-one"))=="model1")
    #expect(read(l.modelsRoot.appendingPathComponent(".backup-two"))=="model2")
    try store.uninstall(removeModels:removeModels)
    #expect(!fm.fileExists(atPath:l.current.path) && !fm.fileExists(atPath:l.transaction.path))
    #expect(DayuSecContactStore(url:l.contact).configured && read(l.defaultWorkspace)=="synthetic financial data")
    #expect(try String(contentsOf:l.runtimeRoot.appendingPathComponent("unrelated.txt"),encoding:.utf8)=="preserve unrelated")
    let runtimeNames=try fm.contentsOfDirectory(atPath:l.runtimeRoot.path)
    #expect(runtimeNames.sorted()==["sec-user-agent","unrelated.txt"])
    if removeModels {#expect(!fm.fileExists(atPath:l.modelsRoot.path))}
    else {
        let modelValues=try dayuTestFiles(l.modelsRoot).filter{$0.lastPathComponent=="version"}.map{try String(contentsOf:$0,encoding:.utf8)}.sorted()
        #expect(modelValues==["model1","model2","model3"])
        #expect((try fm.contentsOfDirectory(atPath:l.modelsRoot.path)).allSatisfy{$0.hasPrefix(".retained-")})
    }
    // Neither corrupt runtime markers nor retained model-side multi-backups can lock the next probe.
    try store.recover();try store.uninstall(removeModels:removeModels);try store.recover()
    #expect(!fm.fileExists(atPath:l.current.path))
}

@Test @MainActor func dayuAgentWorkspaceExistenceIsLiveDirectoryProbe() async throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let store=AppStore(preview:false,configurationURL:temp.url.appendingPathComponent("configuration.json"))
    func exists(_ store:AppStore) async throws -> Bool {
        let data=await store.agentHandle(Data(#"{"command":"status","arguments":{}}"#.utf8))
        let value=try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
        let body=try #require(value["data"] as? [String:Any])
        let plugins=try #require(body["plugins"] as? [String:Any])
        let dayu=try #require(plugins["dayuFilings"] as? [String:Any])
        return try #require(dayu["workspaceExists"] as? Bool)
    }
    #expect(try await !exists(store));#expect(store.dayuWorkspaceStats==nil && store.dayuStatsTask==nil)
    store.dayuWorkspaceStats = .init(exists:false,validDirectory:false,companyCount:0,filingCount:0,diskUsageBytes:0)
    try directory(store.dayuWorkspaceURL,"not traversed")
    #expect(try await exists(store))
    try FileManager.default.removeItem(at:store.dayuWorkspaceURL)
    try put(store.dayuWorkspaceURL,"plain file")
    #expect(try await !exists(store))
    try FileManager.default.removeItem(at:store.dayuWorkspaceURL)
    try directory(store.dayuWorkspaceURL,"existing")
    let preview=AppStore(preview:true,configurationURL:store.file.url)
    #expect(try await !exists(preview))
    #expect(store.dayuWorkspaceStats?.exists==false && store.dayuStatsTask==nil && preview.dayuStatsTask==nil)
}

@Test func dayuStreamProgressIsThrottledClampedAndFinishes() {
    var throttled=DayuDownloadProgress(),fractions:[Double?]=[]
    let total:Int64=273_482_319,start=Date(timeIntervalSince1970:1000)
    throttled.report(received:0,total:total,at:start){fractions.append($0)}
    for chunk in 1...4174 {
        throttled.report(received:Int64(chunk)*65536,total:total,at:start.addingTimeInterval(Double(chunk)*0.0001)){fractions.append($0)}
    }
    throttled.report(received:total,total:total,at:start.addingTimeInterval(0.418),finished:true){fractions.append($0)}
    #expect(fractions.count==3 && fractions.first! == 0 && fractions.last! == 1)
    #expect(fractions.compactMap{$0}.allSatisfy{(0...1).contains($0)})
    var clamps=DayuDownloadProgress(),values:[Double?]=[]
    clamps.report(received:-1,total:1,at:start){values.append($0)}
    clamps.report(received:200,total:1,at:start.addingTimeInterval(0.31)){values.append($0)}
    clamps.report(received:200,total:0,at:start.addingTimeInterval(0.62)){values.append($0)}
    clamps.report(received:200,total:0,at:start.addingTimeInterval(0.63),finished:true){values.append($0)}
    #expect(values == [0,1,nil,1])
}

@Test @MainActor func dayuManualSkillUninstallClearsOnlySuccessfulClientError() throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let store=AppStore(preview:false,configurationURL:temp.url.appendingPathComponent("configuration.json"))
    let codex=AgentSkill.codex.folder(in:store.dayuSkillHome),claude=AgentSkill.claude.folder(in:store.dayuSkillHome)
    _=try AgentSkill.codex.install(executable:store.dayuSkillExecutable,targetFolder:codex)
    try put(claude.appendingPathComponent("SKILL.md"),"unmanaged")
    store.dayuSkillSyncErrors=[.codex:"old error",.claude:"other error"]
    try store.uninstallManagedAgentSkill(.codex)
    #expect(store.dayuSkillSyncErrors[.codex]==nil && store.dayuSkillSyncErrors[.claude]=="other error")
    #expect(!FileManager.default.fileExists(atPath:codex.path))
    #expect(throws:(any Error).self) {try store.uninstallManagedAgentSkill(.claude)}
    #expect(store.dayuSkillSyncErrors[.claude]=="other error")
}

@Test func dayuExplicitUninstallReportsDirectoryReadFailureWithoutDeletingRuntime() throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let l=temp.layout,store=DayuFilingsTransactionStore(layout:temp.layout),fm=FileManager.default
    try directory(l.current,"runtime")
    try directory(l.modelsRoot.appendingPathComponent(".backup-model"),"preserved model")
    try fm.setAttributes([.posixPermissions:0o000],ofItemAtPath:l.modelsRoot.path)
    defer{try? fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:l.modelsRoot.path)}
    #expect(throws:(any Error).self) {try store.uninstall(removeModels:false)}
    #expect(read(l.current)=="runtime")
    try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:l.modelsRoot.path)
    try store.uninstall(removeModels:false);try store.recover()
    #expect(!fm.fileExists(atPath:l.current.path))
}

@Test @MainActor func astra01WorkspaceSelectionRejectsManagedOverlapAndAliases() throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let store=AppStore(preview:false,configurationURL:temp.url.appendingPathComponent("configuration.json"))
    try directory(store.dayuLayout.current,"runtime");try directory(store.dayuLayout.models,"models")
    let alias=temp.url.appendingPathComponent("model-alias")
    try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:store.dayuLayout.modelsRoot)
    for path in [store.dayuLayout.current.appendingPathComponent("reports"),store.dayuLayout.modelsRoot,alias.appendingPathComponent("reports"),temp.url] {
        store.setDayuWorkspace(path.path)
        #expect(store.dayuFilings.workspacePath==nil)
        #expect(store.dayuError != nil)
    }
    let neighbor=URL(fileURLWithPath:store.dayuLayout.runtimeRoot.path+"-reports")
    store.setDayuWorkspace(neighbor.path)
    #expect(store.dayuFilings.workspacePath==neighbor.path)
    store.cancelDayuForSleep()
}

@Test(arguments:["runtime","models"],["recover","commit","uninstall"])
func astra01LegacyWorkspaceBlocksEveryCleanup(_ area:String,_ action:String) throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let l=temp.layout,fm=FileManager.default,store=DayuFilingsTransactionStore(layout:temp.layout),id=UUID().uuidString
    try directory(l.current,"old runtime");try directory(l.models,"old models")
    let root=area=="runtime" ? l.runtimeRoot:l.modelsRoot
    let victim=(action=="recover" ? root.appendingPathComponent(".backup-legacy"):root.appendingPathComponent("current")).appendingPathComponent("reports")
    try directory(victim,"financial bytes")
    var config=AppConfiguration();var plugins=config.effectivePlugins
    plugins.dayuFilings = .init(enabled:true,workspacePath:victim.path);config.plugins=plugins
    let configURL=temp.url.appendingPathComponent("configuration.json")
    try JSONEncoder().encode(config).write(to:configURL)
    let original=try Data(contentsOf:configURL)
    try directory(store.stage(l.runtimeRoot,id),"new runtime");try directory(store.stage(l.modelsRoot,id),"new models")
    #expect(throws:(any Error).self) {
        if action=="recover" {try store.recover()}
        else if action=="commit" {try store.commit(.init(txID:id,modelsOperation:.replace,runtimeHasBackup:true,modelsHasBackup:true))}
        else {try store.uninstall(removeModels:true)}
    }
    #expect(read(victim)=="financial bytes")
    #expect(try Data(contentsOf:configURL)==original)
    #expect(!fm.fileExists(atPath:l.transaction.path))
}

private actor AstraDelayedRelease {
    var entered=false
    private var continuation:CheckedContinuation<Void,Never>?
    func wait() async {entered=true;await withCheckedContinuation{continuation=$0}}
    func release(){continuation?.resume();continuation=nil}
}
@Test @MainActor func astra04DelayedInstallDiscoveryCannotUndoUninstall() async throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let gate=AstraDelayedRelease(),downloads=DayuRequestCounter()
    let metadata=try releaseManifestData(),api=try JSONSerialization.data(withJSONObject:[githubRelease("0.1.0")])
    let store=AppStore(preview:false,configurationURL:temp.url.appendingPathComponent("configuration.json"))
    try directory(temp.layout.current,"old runtime");store.acceptDayuInstallation(try installation(),firstInstall:true)
    store.dayuInstallerFactory={layout in DayuFilingsInstaller(layout:layout,request:{url in
        let data:Data
        if url.host=="api.github.com" {await gate.wait();data=api}
        else if url.path.hasSuffix("manifest.json") {data=metadata}
        else if url.path.contains("manifest.json.sha256") {data=Data((SHA256.hash(data:metadata).map{String(format:"%02x",$0)}.joined()+"  dayu-fins-0.1.0-manifest.json\n").utf8)}
        else {data=Data((String(repeating:"a",count:64)+"  "+url.deletingPathExtension().lastPathComponent+"\n").utf8)}
        return(data,HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil)!)
    },download:{_,_,_ in await downloads.increment();throw AnalysisError.message("No actual download")},availableBytes:{_ in Int64.max})}
    store.requestDayuInstall(tier:.full,operation:.switchTier)
    for _ in 0..<100 {if await gate.entered {break};try await Task.sleep(for:.milliseconds(10))}
    let oldRequest=store.dayuReleaseTask
    store.uninstallDayu(removeModels:true)
    for _ in 0..<100 where store.dayuOperationTask != nil {try await Task.sleep(for:.milliseconds(10))}
    #expect(store.dayuInstallState == .notInstalled)
    await gate.release();await oldRequest?.value
    for _ in 0..<100 where store.dayuOperationTask != nil {try await Task.sleep(for:.milliseconds(10))}
    #expect(await downloads.calls==0)
    #expect(store.dayuInstallState == .notInstalled && !store.dayuFilings.enabled)
}

@Test @MainActor func astra06CommandLineDataIsolationSelectsIsolatedSkillHome() async throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let isolated=temp.url.appendingPathComponent("acceptance")
    let simulatedHome=temp.url.appendingPathComponent("daily-home")
    let daily=AgentSkill.codex.folder(in:simulatedHome)
    _=try AgentSkill.codex.install(executable:URL(fileURLWithPath:"/daily/Lynx"),targetFolder:daily,dayuFilings:.init(binaryPath:"/daily/dayu-fins",modelsDir:"/daily/models",secUserAgentFile:"/daily/contact",workspacePath:"/daily/reports",tier:.full))
    let original=try Data(contentsOf:daily.appendingPathComponent("SKILL.md"))
    let store=AppStore(preview:false,commandLineArguments:["Lynx","--data-directory",isolated.path],userHomeDirectory:simulatedHome)
    let expected=isolated.appendingPathComponent("isolated-agents")
    #expect(store.dayuSkillHome==expected)
    // Never exercise a pre-fix instance that still points at the real user's home.
    guard store.dayuSkillHome==expected else{return}
    store.beginDayuProbe()
    for _ in 0..<100 where store.dayuProbeTask != nil {try await Task.sleep(for:.milliseconds(10))}
    #expect(store.dayuInstallState == .notInstalled)
    #expect(!FileManager.default.fileExists(atPath:expected.path))
    #expect(try Data(contentsOf:daily.appendingPathComponent("SKILL.md"))==original)
}

@Test @MainActor func reauditF04ConflictSynchronizesManagedSkillsAndRetries() async throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let file=temp.url.appendingPathComponent("configuration.json")
    var config=AppConfiguration();var plugins=config.effectivePlugins
    plugins.dayuFilings = .init(enabled:true,workspacePath:temp.layout.current.appendingPathComponent("reports").path);config.plugins=plugins
    let original=try JSONEncoder().encode(config);try original.write(to:file)
    try directory(temp.layout.current.appendingPathComponent("reports"),"preserved source")
    let home=temp.url.appendingPathComponent("isolated-agents"),exe=URL(fileURLWithPath:"/synthetic/Lynx")
    let context=DayuFilingsSkillContext(binaryPath:temp.layout.binary.path,modelsDir:temp.layout.models.path,secUserAgentFile:temp.layout.contact.path,workspacePath:plugins.dayuFilings!.workspacePath!,tier:.full)
    for agent in AgentSkill.allCases {_=try agent.install(executable:exe,targetFolder:agent.folder(in:home),dayuFilings:context)}
    let failed=AgentSkill.claude.folder(in:home)
    try FileManager.default.setAttributes([.posixPermissions:0o555],ofItemAtPath:failed.path)
    let store=AppStore(preview:false,configurationURL:file,dayuSkillHome:home,dayuSkillExecutable:exe)
    store.beginDayuProbe()
    #expect(store.dayuAgentStatus["status"] as? String == "broken")
    #expect(store.effectiveDayuSkillContext==nil)
    #expect(try Data(contentsOf:file)==original)
    #expect(read(temp.layout.current.appendingPathComponent("reports"))=="preserved source")
    #expect(AgentSkill.codex.installationState(targetFolder:AgentSkill.codex.folder(in:home),executablePath:exe.path,dayuFilings:nil) == .upToDate)
    #expect(store.dayuSkillSyncErrors[.claude] != nil)
    try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:failed.path)
    store.syncManagedAgentSkillsIfInstalled()
    #expect(store.dayuSkillSyncErrors.isEmpty)
    for agent in AgentSkill.allCases {#expect(agent.installationState(targetFolder:agent.folder(in:home),executablePath:exe.path,dayuFilings:nil) == .upToDate)}
}

@Test(arguments:["json","port"],["healthy","absent","transaction","staging"])
@MainActor func reauditF05FrozenConfigurationOnlyProbesStableInstallation(_ bad:String,_ disk:String) async throws {
    let temp=try DayuTestDirectory();defer{temp.clean()}
    let file=temp.url.appendingPathComponent("configuration.json")
    let invalid=Data((bad=="json" ? "broken" : #"{"schemaVersion":1,"port":0,"stocks":[]}"#).utf8)
    try invalid.write(to:file)
    if disk != "absent" {
        try FileManager.default.createDirectory(at:temp.layout.current,withIntermediateDirectories:true)
        try JSONEncoder().encode(try manifest(.full)).write(to:temp.layout.current.appendingPathComponent("manifest.json"))
        try directory(temp.layout.models,"preserved models")
    }
    if disk=="transaction" {try put(temp.layout.transaction,"unresolved transaction")}
    if disk=="staging" {try directory(temp.layout.runtimeRoot.appendingPathComponent(".staging-pending"),"unresolved stage")}
    let store=AppStore(preview:false,configurationURL:file)
    let skill=AgentSkill.codex.folder(in:store.dayuSkillHome)
    _=try AgentSkill.codex.install(executable:store.dayuSkillExecutable,targetFolder:skill,dayuFilings:.init(binaryPath:"/prior/bin",modelsDir:"/prior/models",secUserAgentFile:"/prior/contact",workspacePath:"/prior/reports",tier:.light))
    let filesBefore=try Dictionary(uniqueKeysWithValues:dayuTestFiles(temp.url).filter{(try? $0.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true}.map{($0.path,try Data(contentsOf:$0))})
    let probes=DayuRequestCounter()
    store.dayuRunner={_,_,_ in await probes.increment();return statusData(.full)}
    store.beginDayuProbe()
    for _ in 0..<100 where store.dayuProbeTask != nil {try await Task.sleep(for:.milliseconds(10))}
    #expect(!store.canSave)
    if disk=="healthy" {#expect(store.dayuInstallState.installation?.tier == .full);#expect(await probes.calls==1)}
    else if disk=="absent" {#expect(store.dayuInstallState == .notInstalled);#expect(await probes.calls==0)}
    else {#expect(store.dayuAgentStatus["status"] as? String == "broken");#expect(await probes.calls==0)}
    for (path,bytes) in filesBefore {#expect(try Data(contentsOf:URL(fileURLWithPath:path))==bytes)}
    let filesAfter=try Dictionary(uniqueKeysWithValues:dayuTestFiles(temp.url).filter{(try? $0.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true}.map{($0.path,try Data(contentsOf:$0))})
    #expect(filesAfter==filesBefore)
    #expect(try Data(contentsOf:file)==invalid)
}
