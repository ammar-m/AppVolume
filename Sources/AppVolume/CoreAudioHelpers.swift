import Foundation
import CoreAudio
import AudioToolbox

enum CAError: Error { case osStatus(OSStatus, String) }

@discardableResult
func check(_ status: OSStatus, _ what: String) throws -> OSStatus {
    guard status == noErr else { throw CAError.osStatus(status, what) }
    return status
}

extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = AudioObjectID(kAudioObjectUnknown)

    func address(_ selector: AudioObjectPropertySelector,
                 _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                 _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    func dataSize(_ addr: AudioObjectPropertyAddress) throws -> UInt32 {
        var a = addr
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(self, &a, 0, nil, &size), "size \(addr.mSelector)")
        return size
    }

    func read<T>(_ selector: AudioObjectPropertySelector,
                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                 element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                 default def: T) throws -> T {
        var a = address(selector, scope, element)
        var size = UInt32(MemoryLayout<T>.size)
        var value = def
        try check(AudioObjectGetPropertyData(self, &a, 0, nil, &size, &value), "read \(selector)")
        return value
    }

    func readArray<T>(_ selector: AudioObjectPropertySelector,
                      scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                      element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                      of type: T.Type) throws -> [T] {
        var a = address(selector, scope, element)
        let size = try dataSize(a)
        let count = Int(size) / MemoryLayout<T>.size
        guard count > 0 else { return [] }
        var buffer = [T](unsafeUninitializedCapacity: count) { _, c in c = count }
        var s = size
        try check(buffer.withUnsafeMutableBytes { raw in
            AudioObjectGetPropertyData(self, &a, 0, nil, &s, raw.baseAddress!)
        }, "readArray \(selector)")
        return buffer
    }

    func readString(_ selector: AudioObjectPropertySelector,
                    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> String {
        var a = address(selector, scope)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString? = nil
        try check(AudioObjectGetPropertyData(self, &a, 0, nil, &size, &value), "readString \(selector)")
        return (value as String?) ?? ""
    }

    func write<T>(_ selector: AudioObjectPropertySelector,
                  scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                  element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                  value: T) throws {
        var a = address(selector, scope, element)
        var v = value
        try check(AudioObjectSetPropertyData(self, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v), "write \(selector)")
    }

    func hasProperty(_ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                     element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> Bool {
        var a = address(selector, scope, element)
        return AudioObjectHasProperty(self, &a)
    }

    func isSettable(_ selector: AudioObjectPropertySelector,
                    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                    element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> Bool {
        var a = address(selector, scope, element)
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(self, &a, &settable) == noErr else { return false }
        return settable.boolValue
    }
}

/// Observes a Core Audio property and calls back on the main queue.
final class PropertyListener {
    private let objectID: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let handler: () -> Void
    private var block: AudioObjectPropertyListenerBlock?

    init(objectID: AudioObjectID,
         selector: AudioObjectPropertySelector,
         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
         element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
         handler: @escaping () -> Void) {
        self.objectID = objectID
        self.address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        self.handler = handler
        let b: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        self.block = b
        AudioObjectAddPropertyListenerBlock(objectID, &address, DispatchQueue.main, b)
    }

    deinit {
        if let block {
            AudioObjectRemovePropertyListenerBlock(objectID, &address, DispatchQueue.main, block)
        }
    }
}
