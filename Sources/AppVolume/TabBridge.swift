import Foundation
import Network
import SwiftUI

public struct BrowserTabItem: Identifiable, Equatable {
    public let id: Int
    public var title: String
    public var url: String
    public var favIconUrl: String
    public var isAudible: Bool
    public var isMuted: Bool
    public var volume: Float

    public static func == (lhs: BrowserTabItem, rhs: BrowserTabItem) -> Bool {
        lhs.id == rhs.id &&
        lhs.title == rhs.title &&
        lhs.isMuted == rhs.isMuted &&
        abs(lhs.volume - rhs.volume) < 0.001 &&
        lhs.isAudible == rhs.isAudible
    }
}

@MainActor
public final class TabBridge: ObservableObject {
    @Published public private(set) var tabs: [BrowserTabItem] = []
    @Published public private(set) var isConnected: Bool = false

    private var listener: NWListener?
    private var activeConnection: NWConnection?

    public init() {
        startServer()
    }

    public func startServer() {
        let wsOptions = NWProtocolWebSocket.Options()
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

        do {
            let l = try NWListener(using: parameters, on: 49280)
            self.listener = l
            l.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    self?.handleNewConnection(connection)
                }
            }
            l.start(queue: .main)
            NSLog("[TabBridge] Listening on port 49280")
        } catch {
            NSLog("[TabBridge] Failed to start listener on 49280: \(error)")
        }
    }

    private func handleNewConnection(_ connection: NWConnection) {
        self.activeConnection?.cancel()
        self.activeConnection = connection
        self.isConnected = true

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            Task { @MainActor in
                switch state {
                case .cancelled, .failed:
                    if self?.activeConnection === connection {
                        self?.activeConnection = nil
                        self?.isConnected = false
                        self?.tabs = []
                    }
                default:
                    break
                }
            }
        }

        connection.start(queue: .main)
        listen(on: connection)
    }

    private func listen(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] content, context, isComplete, error in
            Task { @MainActor in
                guard let self = self, let connection = connection else { return }
                if let error = error {
                    NSLog("[TabBridge] Receive error: \(error)")
                    return
                }
                if let data = content {
                    self.processIncomingData(data)
                }
                self.listen(on: connection)
            }
        }
    }

    private func processIncomingData(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return }

        if type == "tabs_update", let rawTabs = json["tabs"] as? [[String: Any]] {
            var newTabs: [BrowserTabItem] = []
            for item in rawTabs {
                guard let id = item["id"] as? Int,
                      let title = item["title"] as? String else { continue }
                let url = item["url"] as? String ?? ""
                let favIcon = item["favIconUrl"] as? String ?? ""
                let isAudible = item["isAudible"] as? Bool ?? false
                let isMuted = item["isMuted"] as? Bool ?? false
                let volume = (item["volume"] as? NSNumber)?.floatValue ?? 1.0
                newTabs.append(BrowserTabItem(
                    id: id,
                    title: title,
                    url: url,
                    favIconUrl: favIcon,
                    isAudible: isAudible,
                    isMuted: isMuted,
                    volume: volume
                ))
            }
            self.tabs = newTabs
        }
    }

    public func setVolume(_ volume: Float, for tab: BrowserTabItem) {
        if let idx = tabs.firstIndex(where: { $0.id == tab.id }) {
            tabs[idx].volume = volume
        }
        send(["type": "set_volume", "tabId": tab.id, "volume": volume])
    }

    public func toggleMute(for tab: BrowserTabItem) {
        if let idx = tabs.firstIndex(where: { $0.id == tab.id }) {
            tabs[idx].isMuted.toggle()
        }
        send(["type": "toggle_mute", "tabId": tab.id])
    }

    private func send(_ dict: [String: Any]) {
        guard let connection = activeConnection,
              let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "msg", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed({ _ in }))
    }

    public func shutdown() {
        activeConnection?.cancel()
        listener?.cancel()
    }
}
