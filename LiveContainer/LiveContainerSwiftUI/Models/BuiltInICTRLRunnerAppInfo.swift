//
//  BuiltInICTRLRunnerAppInfo.swift
//  LiveContainer
//
//  The iCTRL runner (github.com/OpenMinis/iCTRL) shipped inside this build, in
//  Frameworks/iCTRLRunnerApp.framework. LCBootstrap runs it like the built-in
//  SideStore; see LiveContainer/Tweaks/ICTRLRunnerSupport.m for how the
//  runner bundle is assembled before launch.
//

import UIKit
import UserNotifications

final class BuiltInICTRLRunnerAppInfo : LCAppInfo {
    static let shared = BuiltInICTRLRunnerAppInfo()

    /// Value of the "selected" default that makes LCBootstrap start the runner.
    static let launchName = "builtinICTRLRunner"
    /// Folder name LiveContainer tracks the runner's container under
    /// (data lives in Documents/iCTRLRunner). Must match LCAppInfo.plist.
    static let containerFolderName = "5D0C7E2A-1C7A-4B1E-9C3A-1C7A0000C7A1"

    private override init() {
        super.init(bundlePath: Bundle.main.bundleURL.appendingPathComponent("Frameworks/iCTRLRunnerApp.framework").path)
    }

    override func displayName() -> String! {
        return "iCTRL Runner"
    }

    /// iCTRL's server version (stamped into the runner's Info.plist by CI).
    var serverVersion: String {
        let infoPlist = NSDictionary(contentsOfFile: bundlePath() + "/Info.plist")
        return infoPlist?["ICTRLServerVersion"] as? String ?? version() ?? "?"
    }

    /// iCTRL source commit this build was made from, if CI recorded it.
    var sourceCommit: String? {
        let infoPlist = NSDictionary(contentsOfFile: bundlePath() + "/Info.plist")
        return infoPlist?["ICTRLSourceCommit"] as? String
    }

    override func iconIsDarkIcon(_ isDarkIcon: Bool) -> UIImage! {
        if isDarkIcon {
            if let cachedIconDark {
                return cachedIconDark
            }
        } else {
            if let cachedIcon {
                return cachedIcon
            }
        }
        guard let iconCacheUrl = ensureAndGetIconCacheFolder() else {
            return nil
        }

        let cachedIconURL = iconCacheUrl.appendingPathComponent(isDarkIcon ? "LCAppIconDark.png" : "LCAppIconLight.png")

        var ans: UIImage? = nil
        if FileManager.default.fileExists(atPath: cachedIconURL.path) {
            ans = UIImage(contentsOfFile: cachedIconURL.path)
        }
        if let ans {
            return ans
        }

        ans = UIImage.generateIcon(forBundleURL: URL(fileURLWithPath: bundlePath()), style: isDarkIcon ? .Dark : .Light, hasBorder: true)
        if let ans {
            saveCGImage(ans.cgImage, cachedIconURL)
        }

        if isDarkIcon {
            cachedIconDark = ans
        } else {
            cachedIcon = ans
        }
        return ans
    }

    // The bundle is part of the signed app and read-only, so nothing is written to its LCAppInfo.plist.
    override var lastLaunched: Date! {
        get {
            return nil
        }
        set {
        }
    }

    private func ensureAndGetIconCacheFolder() -> URL? {
        let directory = LCPath.docPath
            .appendingPathComponent("iCTRLRunner/Library/Caches", isDirectory: true)
            .appendingPathComponent("BuiltInICTRLRunnerIconCache", isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                return nil
            }
        }
        return directory
    }
}

extension LCUtils {
    /// XCTest.framework only exists while a Developer Disk Image is mounted, and
    /// the runner cannot start without it. Same probe as iCTRL's DeveloperDiskImage.swift.
    static func isDeveloperDiskImageMounted() -> Bool {
        let frameworkPaths = [
            "/private/preboot/Cryptexes/OS/System/Developer/Library/Frameworks/XCTest.framework",
            "/System/Developer/Library/Frameworks/XCTest.framework",
            "/Developer/Library/Frameworks/XCTest.framework",
        ]
        return frameworkPaths.contains { FileManager.default.fileExists(atPath: $0) }
    }

    /// Developer Mode is on but the image is gone (a reboot unmounts it), as opposed to never set up.
    static func hasDeveloperDirectory() -> Bool {
        return ["/private/preboot/Cryptexes/OS/System/Developer", "/System/Developer", "/Developer"]
            .contains { FileManager.default.fileExists(atPath: $0) }
    }

    /// Relaunches LiveContainer into the built-in iCTRL runner. The runner always
    /// runs in LiveContainer's own process (never multitask): it has to keep
    /// running in the background while it drives other apps.
    static func openICTRLRunner(delegate: LCAppModelDelegate? = nil, urlStr: String? = nil) async throws {
        await askForNotificationsBeforeRunner()
        let runnerApp = LCAppModel(appInfo: BuiltInICTRLRunnerAppInfo.shared, delegate: delegate)
        try await runnerApp.runApp(multitask: false,
                                   containerFolderName: BuiltInICTRLRunnerAppInfo.containerFolderName,
                                   bundleIdOverride: BuiltInICTRLRunnerAppInfo.launchName,
                                   urlStr: urlStr)
    }
}

extension LCUtils {
    /// The runner's notifications are how it is controlled (pairing approval,
    /// remote access, Stop Server), and iOS only asks for them while the app is
    /// in front, which the runner never is: it goes to the background as soon as
    /// it launches. It runs as LiveContainer, so ask here, while LiveContainer is
    /// on screen, if nobody has answered yet.
    ///
    /// Returns once the question is answered, or after a few seconds if iOS does
    /// not put it on screen at all (it holds a question back while an earlier
    /// one, e.g. from a previous runner start, is unanswered). The runner then
    /// asks again itself and starts anyway.
    static func askForNotificationsBeforeRunner() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                let wait = NotificationQuestionWait(continuation)
                center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
                    DispatchQueue.main.async { wait.finish() }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    if !wait.questionShown {
                        wait.finish()
                    }
                }
            }
        }
    }
}

/// Main thread only.
private final class NotificationQuestionWait {
    private var continuation: CheckedContinuation<Void, Never>?
    private var observer: NSObjectProtocol?
    private(set) var questionShown = false

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
        // the system question covers LiveContainer, which makes it inactive
        observer = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.questionShown = true
        }
    }

    func finish() {
        guard let continuation else {
            return
        }
        self.continuation = nil
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
        continuation.resume()
    }
}
