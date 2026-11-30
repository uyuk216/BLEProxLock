import AppKit
import CoreAudio
import ApplicationServices
import Foundation
import IOKit.pwr_mgt
import ProxCore

/// Primary returns nil when unavailable; fallback is used only then.
public enum LockMethod {
    public static func run(primary: () -> Int32?, fallback: () throws -> Int32) throws -> Int32 {
        if let status = primary() { return status }
        return try fallback()
    }

    static func systemLockScreen() -> Int32? {
        let path = "/System/Library/PrivateFrameworks/login.framework/login"
        guard let handle = dlopen(path, RTLD_NOW) else { return nil }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        typealias LockFunction = @convention(c) () -> Void
        unsafeBitCast(symbol, to: LockFunction.self)()
        return 0
    }

    static func displaySleep() throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}

public enum ScreenError: Error, Equatable {
    case accessibilityDenied
    case lockFailed(String)
    case unlockFailed(String)
}

/// Side effects are injectable so tests never wake the display or post events.
public protocol KeyEventPosting {
    func wakeDisplay() throws
    func wait(seconds: TimeInterval)
    func dismissBlankState() throws
    func type(character: Character) throws
    func pressReturn() throws
}

public final class ScreenController: ScreenControlling {
    public static let loginWindowBundleID = "com.apple.loginwindow"

    private let locked: () -> Bool
    private let onConsole: () -> Bool
    private let trusted: () -> Bool
    private let runLock: () throws -> Int32
    private let events: KeyEventPosting
    private let frontmostBundleID: () -> String?
    private let displayAsleep: () -> Bool

    public convenience init() {
        self.init(
            isLocked: {
                let session = CGSessionCopyCurrentDictionary() as? [String: Any]
                return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
            },
            // Fast user switching: a session in the background is not on the console; typed
            // keys could reach another user's session or the login window's user picker.
            isOnConsole: {
                let session = CGSessionCopyCurrentDictionary() as? [String: Any]
                return session?[kCGSessionOnConsoleKey] as? Bool ?? false
            },
            isAccessibilityTrusted: { AXIsProcessTrusted() },
            runLock: {
                try LockMethod.run(primary: LockMethod.systemLockScreen, fallback: LockMethod.displaySleep)
            },
            events: SystemKeyEventPoster(),
            // Measured on hardware: NSWorkspace never reports loginwindow while locked,
            // so only the locked-state recheck guards typing.
            frontmostBundleID: { nil },
            displayAsleep: { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
        )
    }

    /// `frontmostBundleID` returns nil when the frontmost application cannot be determined;
    /// then only the locked-state check guards typing.
    public init(
        isLocked: @escaping () -> Bool,
        isOnConsole: @escaping () -> Bool = { true },
        isAccessibilityTrusted: @escaping () -> Bool,
        runLock: @escaping () throws -> Int32,
        events: KeyEventPosting,
        frontmostBundleID: @escaping () -> String? = { nil },
        displayAsleep: @escaping () -> Bool = { true }
    ) {
        self.displayAsleep = displayAsleep
        locked = isLocked
        onConsole = isOnConsole
        trusted = isAccessibilityTrusted
        self.runLock = runLock
        self.events = events
        self.frontmostBundleID = frontmostBundleID
    }

    /// Locked and on the console. A session that is not on the console (fast user switching)
    /// counts as not locked, so the Coordinator starts no episode and never unlocks it.
    public var isLocked: Bool { onConsole() && locked() }

    public func lock() throws {
        let status: Int32
        do { status = try runLock() }
        catch { throw ScreenError.lockFailed("Unable to launch display sleep command") }
        guard status == 0 else {
            throw ScreenError.lockFailed("Display sleep command exited with status \(status)")
        }
    }

    /// True only while this session is on the console, its screen is locked and (when it can be
    /// determined) the login window is frontmost, so typed characters can only reach our lock screen.
    private func safeToType() -> Bool {
        guard isLocked else { return false }
        if let bundleID = frontmostBundleID(), bundleID != Self.loginWindowBundleID { return false }
        return true
    }

    /// Synchronous; the host should call off its UI thread on a serial context.
    /// Re-checks the lock screen right before the first character and before Return and
    /// aborts silently if it is gone. Successful event delivery does not prove that login
    /// succeeded.
    public func unlock(password: String) throws -> UnlockOutcome {
        guard trusted() else { throw ScreenError.accessibilityDenied }
        guard safeToType() else { return .notAttempted }
        var typedAny = false
        do {
            // A sleeping display needs time to wake before the lock screen takes keys;
            // a lit lock screen (the usual case right after an auto-lock) does not.
            let asleep = displayAsleep()
            try events.wakeDisplay()
            events.wait(seconds: asleep ? 1 : 0.3)
            try events.dismissBlankState()
            events.wait(seconds: asleep ? 0.5 : 0.2)
            guard safeToType() else { return .notAttempted }
            for character in password {
                try events.type(character: character)
                typedAny = true
                events.wait(seconds: 0.01)
            }
            guard safeToType() else { return typedAny ? .abandoned : .notAttempted }
            try events.pressReturn()
        } catch {
            // Do not forward dependency errors: they could contain typed text.
            throw ScreenError.unlockFailed("Unable to deliver unlock input")
        }
        return .submitted
    }

    static func systemFrontmostBundleID() -> String? {
        let read = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
        if Thread.isMainThread { return read() }
        var result: String?
        DispatchQueue.main.sync { result = read() }
        return result
    }
}

private struct SystemKeyEventPoster: KeyEventPosting {
    func wakeDisplay() throws {
        var assertionID = IOPMAssertionID(0)
        guard IOPMAssertionDeclareUserActivity(
            "BLEProxLock unlock" as CFString, kIOPMUserActiveLocal, &assertionID
        ) == kIOReturnSuccess else {
            throw ScreenError.unlockFailed("Unable to wake display")
        }
    }

    func wait(seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    func dismissBlankState() throws { try postKey(code: 56, flags: .maskShift) }
    func pressReturn() throws { try postKey(code: 36) }

    func type(character: Character) throws {
        let units = Array(String(character).utf16)
        try postKey(code: 0, unicode: units)
    }

    private func postKey(code: CGKeyCode, flags: CGEventFlags = [], unicode: [UniChar]? = nil) throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else {
            throw ScreenError.unlockFailed("Unable to create keyboard event")
        }
        down.flags = flags
        up.flags = []
        if let unicode {
            unicode.withUnsafeBufferPointer { buffer in
                down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress!)
                up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress!)
            }
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

/// Media control through the private MediaRemote framework. If it cannot be loaded, pause and
/// play do nothing (there is deliberately no play/pause-toggle fallback: a toggle could start
/// playback).
public final class MediaController: MediaControlling {
    private typealias SendCommand = @convention(c) (Int32, CFDictionary?) -> Bool

    private static let playCommand: Int32 = 0
    private static let pauseCommand: Int32 = 1

    private let sendCommand: SendCommand?

    public init() {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        // Kept open for the process lifetime.
        if let handle = dlopen(path, RTLD_NOW) {
            sendCommand = dlsym(handle, "MRMediaRemoteSendCommand").map { unsafeBitCast($0, to: SendCommand.self) }
        } else {
            sendCommand = nil
        }
    }

    public func pause() { _ = sendCommand?(Self.pauseCommand, nil) }
    public func play() { _ = sendCommand?(Self.playCommand, nil) }

    /// MediaRemote's now-playing state is withheld from third-party apps on current macOS (it always
    /// reports "not playing"), so it is not used. Heuristic instead (macOS 14+ CoreAudio process
    /// objects): true when some process is running audio output, false when none is. nil when it
    /// cannot be determined (macOS 13, or the query failed); the Coordinator then never pauses or
    /// resumes.
    public var isPlaying: Bool? {
        guard #available(macOS 14, *) else { return nil }
        return anyProcessRunningAudioOutput()
    }

    @available(macOS 14, *)
    private func anyProcessRunningAudioOutput() -> Bool? {
        var list = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &list, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &list, 0, nil, &size, &ids) == noErr else { return nil }
        var running = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningOutput,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return ids.contains { id in
            var value: UInt32 = 0
            var valueSize = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(id, &running, 0, nil, &valueSize, &value) == noErr && value != 0
        }
    }
}
