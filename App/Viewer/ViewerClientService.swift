import Foundation
import MultipeerConnectivity
import UIKit
import TactiQCore

/// Runs on the viewer iPhone: finds a nearby recording iPhone, pairs with its
/// PIN once, then shows what it sends. Nothing here records or analyses.
@MainActor
final class ViewerClientService: NSObject, ObservableObject {
    enum State: Equatable {
        case idle, browsing, connecting(String), needsPIN(String), live(String), rejected(String)
    }

    struct Host: Identifiable, Equatable {
        let peer: MCPeerID
        let hostID: String
        var id: String { hostID }
        var name: String { peer.displayName }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var hosts: [Host] = []
    @Published private(set) var snapshot: ViewerSnapshot?
    @Published private(set) var lastUpdate: Date?

    private let peer = MCPeerID(displayName: UIDevice.current.name)
    private var session: MCSession?
    private var browser: MCNearbyServiceBrowser?
    private var currentHost: Host?

    private func tokenKey(_ hostID: String) -> String { "viewerToken." + hostID }

    func startBrowsing() {
        stop()
        let s = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        s.delegate = self
        session = s
        let b = MCNearbyServiceBrowser(peer: peer, serviceType: ViewerHostService.serviceType)
        b.delegate = self
        b.startBrowsingForPeers()
        browser = b
        state = .browsing
    }

    func stop() {
        browser?.stopBrowsingForPeers(); browser = nil
        session?.disconnect(); session = nil
        hosts = []; currentHost = nil; snapshot = nil
        state = .idle
    }

    func connect(_ host: Host) {
        guard let session, let browser else { return }
        currentHost = host
        state = .connecting(host.name)
        browser.invitePeer(host.peer, to: session, withContext: nil, timeout: 15)
    }

    func submitPIN(_ pin: String) {
        guard let host = currentHost else { return }
        send(.pairRequest(deviceID: DeviceIdentity.id, deviceName: peer.displayName, pin: pin), to: host)
    }

    func answer(_ cardID: UUID, accept: Bool) {
        guard let host = currentHost else { return }
        send(.cardAnswer(cardID: cardID, accept: accept), to: host)
        if snapshot?.openCard?.id == cardID { snapshot?.openCard = nil }
    }

    /// Forget the pairing with this host (the host can also revoke it).
    func forget(_ host: Host) { Keychain.remove(tokenKey(host.hostID)) }

    private func send(_ m: ViewerMessage, to host: Host) {
        guard let session, let data = try? m.encoded() else { return }
        try? session.send(data, toPeers: [host.peer], with: .reliable)
    }

    private func connected(_ p: MCPeerID) {
        guard let host = currentHost, host.peer == p else { return }
        if let d = Keychain.data(tokenKey(host.hostID)), let token = String(data: d, encoding: .utf8) {
            send(.hello(deviceID: DeviceIdentity.id, deviceName: peer.displayName, token: token), to: host)
        } else {
            state = .needsPIN(host.name)
        }
    }

    private func received(_ data: Data) {
        guard let host = currentHost, let m = try? ViewerMessage.decode(data) else { return }
        switch m {
        case let .paired(token, hostName):
            Keychain.set(Data(token.utf8), for: tokenKey(host.hostID))
            state = .live(hostName)
        case let .rejected(reason):
            if Keychain.data(tokenKey(host.hostID)) != nil, case .connecting = state {
                // Our saved pairing was revoked: ask for a new PIN.
                Keychain.remove(tokenKey(host.hostID))
                state = .needsPIN(host.name)
            } else {
                state = .rejected(reason)
            }
        case let .snapshot(s):
            snapshot = s; lastUpdate = Date()
        default: break
        }
    }

    private func disconnected(_ p: MCPeerID) {
        guard currentHost?.peer == p else { return }
        if case .live = state { state = .rejected("Connection to the recording iPhone was lost. Move closer and reconnect.") }
        else if case .connecting = state { state = .rejected("Could not connect. Check the recording iPhone has the viewer switched on.") }
    }
}

extension ViewerClientService: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        guard let hostID = info?["host"] else { return }
        DispatchQueue.main.async {
            self.hosts.removeAll { $0.hostID == hostID }
            self.hosts.append(Host(peer: peerID, hostID: hostID))
        }
    }
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async { self.hosts.removeAll { $0.peer == peerID } }
    }
}

extension ViewerClientService: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            switch state {
            case .connected: self.connected(peerID)
            case .notConnected: self.disconnected(peerID)
            default: break
            }
        }
    }
    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        DispatchQueue.main.async { self.received(data) }
    }
    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
