import Foundation
import CoreAudio
import AudioToolbox
import AppKit
import SwiftUI
import Darwin

struct AppAudioItem: Identifiable, Equatable {
    var id: AudioObjectID { processObjectID }
    let processObjectID: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let name: String
    let icon: NSImage?
    var volume: Float
    var isMuted: Bool

    static func == (a: AppAudioItem, b: AppAudioItem) -> Bool {
        a.processObjectID == b.processObjectID && a.volume == b.volume && a.isMuted == b.isMuted && a.name == b.name
    }
}

struct OutputDevice: Identifiable, Hashable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let isHeadphoneLike: Bool
}

@MainActor
final class Mixer: ObservableObject {
    @Published private(set) var apps: [AppAudioItem] = []
    @Published private(set) var devices: [OutputDevice] = []
    @Published var masterVolume: Float = 0.5
    @Published var masterMuted: Bool = false
    @Published private(set) var defaultDeviceID: AudioObjectID = .unknown
    @Published var permissionDenied = false
    @Published var tabBridge = TabBridge()

    private var engines: [AudioObjectID: TapEngine] = [:]
    private var listeners: [PropertyListener] = []
    private var refreshTimer: Timer?
    private let defaults = UserDefaults.standard

    init() {
        reloadDevices()
        reloadMasterVolume()
        refreshApps()

        listeners.append(PropertyListener(objectID: .system, selector: kAudioHardwarePropertyProcessObjectList) { [weak self] in
            self?.refreshApps()
        })
        listeners.append(PropertyListener(objectID: .system, selector: kAudioHardwarePropertyDevices) { [weak self] in
            self?.reloadDevices()
        })
        listeners.append(PropertyListener(objectID: .system, selector: kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            self?.handleDefaultDeviceChange()
        })

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshApps()
                self?.reloadMasterVolume()
            }
        }
    }

    // MARK: - Devices

    func reloadDevices() {
        var result: [OutputDevice] = []
        do {
            let ids = try AudioObjectID.system.readArray(kAudioHardwarePropertyDevices, of: AudioObjectID.self)
            for id in ids {
                // Output devices only.
                guard let size = try? id.dataSize(id.address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)),
                      size > 0 else { continue }
                // Skip our own private aggregates (they are private, but be safe).
                let name = (try? id.readString(kAudioObjectPropertyName)) ?? "Unknown"
                if name.hasPrefix("AppVolume ") { continue }
                let uid = (try? id.readString(kAudioDevicePropertyDeviceUID)) ?? ""
                let transport: UInt32 = (try? id.read(kAudioDevicePropertyTransportType, default: UInt32(0))) ?? 0
                let headphoneLike = transport == kAudioDeviceTransportTypeBluetooth
                    || transport == kAudioDeviceTransportTypeUSB
                    || transport == kAudioDeviceTransportTypeAirPlay
                result.append(OutputDevice(id: id, uid: uid, name: name, isHeadphoneLike: headphoneLike))
            }
            defaultDeviceID = try AudioObjectID.system.read(kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID.unknown)
        } catch {
            NSLog("reloadDevices: \(error)")
        }
        devices = result
    }

    func selectDevice(_ device: OutputDevice) {
        do {
            try AudioObjectID.system.write(kAudioHardwarePropertyDefaultOutputDevice, value: device.id)
            defaultDeviceID = device.id
        } catch {
            NSLog("selectDevice: \(error)")
        }
    }

    private func currentOutputUID() -> String? {
        guard defaultDeviceID != .unknown else { return nil }
        return try? defaultDeviceID.readString(kAudioDevicePropertyDeviceUID)
    }

    private func handleDefaultDeviceChange() {
        reloadDevices()
        reloadMasterVolume()
        // Rebuild every running tap on the new device.
        let active = engines.keys
        for key in active { engines[key]?.stop() }
        engines.removeAll()
        for app in apps where app.volume != 1.0 || app.isMuted {
            applyEngine(for: app)
        }
    }

    // MARK: - Master volume

    func reloadMasterVolume() {
        guard defaultDeviceID != .unknown else { return }
        if let v: Float32 = try? defaultDeviceID.read(kAudioDevicePropertyVolumeScalar,
                                                      scope: kAudioObjectPropertyScopeOutput,
                                                      default: Float32(0)) {
            if abs(v - masterVolume) > 0.001 { masterVolume = v }
        } else if let v: Float32 = try? defaultDeviceID.read(kAudioDevicePropertyVolumeScalar,
                                                            scope: kAudioObjectPropertyScopeOutput,
                                                            element: 1,
                                                            default: Float32(0)) {
            if abs(v - masterVolume) > 0.001 { masterVolume = v }
        }
        if let m: UInt32 = try? defaultDeviceID.read(kAudioDevicePropertyMute,
                                                    scope: kAudioObjectPropertyScopeOutput,
                                                    default: UInt32(0)) {
            masterMuted = m != 0
        }
    }

    func setMasterVolume(_ value: Float) {
        masterVolume = value
        guard defaultDeviceID != .unknown else { return }
        if defaultDeviceID.isSettable(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput) {
            try? defaultDeviceID.write(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, value: Float32(value))
        } else {
            for element in UInt32(1)...2 {
                try? defaultDeviceID.write(kAudioDevicePropertyVolumeScalar,
                                           scope: kAudioObjectPropertyScopeOutput,
                                           element: element,
                                           value: Float32(value))
            }
        }
    }

    func toggleMasterMute() {
        guard defaultDeviceID != .unknown else { return }
        let newValue: UInt32 = masterMuted ? 0 : 1
        try? defaultDeviceID.write(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, value: newValue)
        masterMuted.toggle()
    }

    // MARK: - Per-app

    func refreshApps() {
        var items: [AppAudioItem] = []
        guard let processIDs = try? AudioObjectID.system.readArray(kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self) else {
            permissionDenied = true
            return
        }
        permissionDenied = false

        for object in processIDs {
            let isRunningOutput: UInt32 = (try? object.read(kAudioProcessPropertyIsRunningOutput, default: UInt32(0))) ?? 0
            let hasEngine = engines[object] != nil
            guard isRunningOutput != 0 || hasEngine else { continue }

            let pid: pid_t = (try? object.read(kAudioProcessPropertyPID, default: pid_t(-1))) ?? -1
            let bundleID = (try? object.readString(kAudioProcessPropertyBundleID)) ?? ""
            guard pid > 0 else { continue }
            if pid == ProcessInfo.processInfo.processIdentifier { continue }

            let (name, effectiveBundleID, icon) = Self.resolveAppInfo(pid: pid, rawBundleID: bundleID)
            let key = storageKey(bundleID: effectiveBundleID, name: name)
            let volume = defaults.object(forKey: "vol.\(key)") as? Float ?? 1.0
            let muted = defaults.bool(forKey: "mute.\(key)")

            items.append(AppAudioItem(processObjectID: object,
                                      pid: pid,
                                      bundleID: effectiveBundleID,
                                      name: name,
                                      icon: icon,
                                      volume: volume,
                                      isMuted: muted))
        }

        items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        // Tear down engines for processes that disappeared.
        let liveIDs = Set(items.map(\.processObjectID))
        for (id, engine) in engines where !liveIDs.contains(id) {
            engine.stop()
            engines.removeValue(forKey: id)
        }

        if items != apps { apps = items }

        // Make sure engines exist for anything not at full volume.
        for item in items {
            let needsEngine = item.isMuted || abs(item.volume - 1.0) > 0.001
            if needsEngine && engines[item.processObjectID] == nil {
                applyEngine(for: item)
            }
        }
    }

    private func storageKey(bundleID: String, name: String) -> String {
        bundleID.isEmpty ? name : bundleID
    }

    private static func resolveAppInfo(pid: pid_t, rawBundleID: String) -> (name: String, bundleID: String, icon: NSImage?) {
        // 1. Direct NSRunningApplication if it is a real app (not generic helper)
        if let direct = NSRunningApplication(processIdentifier: pid),
           let name = direct.localizedName, !name.isEmpty,
           !name.lowercased().contains("helper") {
            return (name, direct.bundleIdentifier ?? rawBundleID, direct.icon)
        }

        // 2. Walk up process tree to find parent application (e.g. Chrome for Chrome Helper)
        var currentPID = pid
        for _ in 0..<5 {
            var info = proc_bsdinfo()
            let size = proc_pidinfo(currentPID, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
            guard size == MemoryLayout<proc_bsdinfo>.size else { break }
            let ppid = pid_t(info.pbi_ppid)
            guard ppid > 1 else { break }

            if let parentApp = NSRunningApplication(processIdentifier: ppid),
               let parentName = parentApp.localizedName, !parentName.isEmpty,
               !parentName.lowercased().contains("helper") {
                return (parentName, parentApp.bundleIdentifier ?? rawBundleID, parentApp.icon)
            }
            currentPID = ppid
        }

        // 3. Clean up helper bundle IDs (e.g. com.google.Chrome.helper -> com.google.Chrome)
        let cleanBundle = rawBundleID
            .replacingOccurrences(of: ".helper", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".WebContent", with: "")
            .replacingOccurrences(of: ".GPU", with: "")

        if !cleanBundle.isEmpty {
            if let running = NSRunningApplication.runningApplications(withBundleIdentifier: cleanBundle).first,
               let name = running.localizedName, !name.isEmpty {
                return (name, running.bundleIdentifier ?? cleanBundle, running.icon)
            }

            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: cleanBundle) {
                let name = FileManager.default.displayName(atPath: url.path)
                let icon = NSWorkspace.shared.icon(forFile: url.path)
                return (name, cleanBundle, icon)
            }
        }

        let fallbackName = rawBundleID.split(separator: ".").last.map(String.init) ?? "PID \(pid)"
        return (fallbackName, rawBundleID, NSRunningApplication(processIdentifier: pid)?.icon)
    }

    func setVolume(_ value: Float, for app: AppAudioItem) {
        guard let index = apps.firstIndex(where: { $0.processObjectID == app.processObjectID }) else { return }
        apps[index].volume = value
        let key = storageKey(bundleID: app.bundleID, name: app.name)
        defaults.set(value, forKey: "vol.\(key)")
        applyEngine(for: apps[index])
    }

    func toggleMute(_ app: AppAudioItem) {
        guard let index = apps.firstIndex(where: { $0.processObjectID == app.processObjectID }) else { return }
        apps[index].isMuted.toggle()
        let key = storageKey(bundleID: app.bundleID, name: app.name)
        defaults.set(apps[index].isMuted, forKey: "mute.\(key)")
        applyEngine(for: apps[index])
    }

    /// Creates, updates, or tears down the tap for one app depending on its settings.
    private func applyEngine(for app: AppAudioItem) {
        let effectiveGain: Float = app.isMuted ? 0 : app.volume
        let needsEngine = app.isMuted || abs(app.volume - 1.0) > 0.001

        if !needsEngine {
            engines[app.processObjectID]?.stop()
            engines.removeValue(forKey: app.processObjectID)
            return
        }

        if let engine = engines[app.processObjectID] {
            engine.gain = effectiveGain
            return
        }

        guard let uid = currentOutputUID() else { return }
        let engine = TapEngine(processObjectID: app.processObjectID, outputDeviceUID: uid, gain: effectiveGain)
        do {
            try engine.start(outputDeviceUID: uid)
            engines[app.processObjectID] = engine
        } catch {
            NSLog("tap start failed for \(app.name): \(error)")
            permissionDenied = true
        }
    }

    func resetAll() {
        for (_, engine) in engines { engine.stop() }
        engines.removeAll()
        for index in apps.indices {
            apps[index].volume = 1.0
            apps[index].isMuted = false
            let key = storageKey(bundleID: apps[index].bundleID, name: apps[index].name)
            defaults.removeObject(forKey: "vol.\(key)")
            defaults.removeObject(forKey: "mute.\(key)")
        }
    }

    func shutdown() {
        for (_, engine) in engines { engine.stop() }
        engines.removeAll()
        tabBridge.shutdown()
    }
}
