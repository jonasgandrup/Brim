import Foundation
import Security
import CryptoKit

/// Never replace a development build, another app, or a copy running from a disk image.
enum UpdateInstaller {
    static let installed = URL(fileURLWithPath: "/Applications/Brim.app", isDirectory: true)
    enum Failure: Error { case unsupported, invalid, cannotInstall }
    static let supported: Bool = {
        guard Bundle.main.bundleURL.path == installed.path else { return false }
        return (try? publisher()) != nil
    }()
    private static func publisher() throws -> SecRequirement {
        guard Bundle.main.bundleURL.path == installed.path else { throw Failure.unsupported }
        var current: SecStaticCode?
        var developerID: SecRequirement?
        var requirement: SecRequirement?
        let rule = #"anchor apple generic and identifier "dk.jonasgandrup.Sense" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"#
        guard SecStaticCodeCreateWithPath(installed as CFURL, [], &current) == errSecSuccess, let current,
              SecRequirementCreateWithString(rule as CFString, [], &developerID) == errSecSuccess, let developerID,
              SecStaticCodeCheckValidity(current, [], developerID) == errSecSuccess,
              SecCodeCopyDesignatedRequirement(current, [], &requirement) == errSecSuccess, let requirement else { throw Failure.unsupported }
        return requirement
    }

    private static func run(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.invalid }
    }
    static func verify(_ file: URL, digest: String) throws {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count <= 100_000_000, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest else { throw Failure.invalid }
    }

    /// The disk image must pass Gatekeeper before mounting. Check the copied bundle again
    /// against this app's designated requirement (including its developer team) and Gatekeeper.
    static func install(_ release: BrimRelease) async throws {
        let requirement = try publisher()
        guard let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              try BrimRelease.components(current).lexicographicallyPrecedes(BrimRelease.components(release.version)) else { throw Failure.invalid }
        let files = FileManager.default
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
        let mount = folder.appendingPathComponent("volume")
        let image = folder.appendingPathComponent(release.fileName)
        let candidate = folder.appendingPathComponent("Brim.app")
        let original = try installed.resourceValues(forKeys: [.fileResourceIdentifierKey, .isSymbolicLinkKey])
        guard original.isSymbolicLink == false, let identity = original.fileResourceIdentifier else { throw Failure.invalid }
        var mounted = false
        defer {
            if mounted, (try? run("/usr/bin/hdiutil", ["detach", mount.path])) != nil { mounted = false }
            if !mounted { try? files.removeItem(at: folder) }
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (temporary, response) = try await session.download(from: release.download)
        guard response.url?.scheme == "https", (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.invalid }
        try files.moveItem(at: temporary, to: image)
        try verify(image, digest: release.digest)
        try run("/usr/sbin/spctl", ["--assess", "--type", "open", "--context", "context:primary-signature", image.path])
        try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path])
        mounted = true
        let source = mount.appendingPathComponent("Brim.app")
        guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw Failure.invalid }
        try files.copyItem(at: source, to: candidate)
        try run("/usr/bin/hdiutil", ["detach", mount.path])
        mounted = false
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(candidate as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement) == errSecSuccess,
              let info = Bundle(url: candidate)?.infoDictionary,
              info["CFBundleShortVersionString"] as? String == release.version,
              info["CFBundleIdentifier"] as? String == "dk.jonasgandrup.Sense",
              let minimum = info["LSMinimumSystemVersion"] as? String,
              ProcessInfo.processInfo.operatingSystemVersionStringForUpdate.compare(minimum, options: .numeric) != .orderedAscending else { throw Failure.invalid }
        try run("/usr/sbin/spctl", ["--assess", "--type", "execute", candidate.path])
        try Task.checkCancellation()
        guard let now = try installed.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
              identity.isEqual(now) else { throw Failure.invalid }
        try swap(candidate, installed)
    }

    /// Same-volume atomic exchange. A failed operation leaves the running bundle in place.
    static func swap(_ a: URL, _ b: URL) throws {
        guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.cannotInstall }
    }
}

private extension ProcessInfo {
    var operatingSystemVersionStringForUpdate: String {
        let v = operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}
