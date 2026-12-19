import Foundation
import MultipeerConnectivity
import UIKit
import TactiQCore

/// Runs on the recording iPhone: advertises nearby (Bluetooth / peer-to-peer
/// Wi-Fi, no internet), pairs viewers with a PIN and sends them 2 Hz summaries.
/// The session requires encryption.
@MainActor
final class ViewerHostService: NSObject, ObservableObject {
    static let serviceType = "tactiq-view"

    @Published private(set) var isAdvertising = false
    @Published private(set) var pin: PairingPIN?
    @Published private(set) var registry: ViewerPairingRegistry
    /// Viewers connected and paired right now.
    @Published private(set) var connectedNames: [String] = []

    /// Called when a paired viewer taps Accept or Dismiss.
    var onCardAnswer: ((UUID, Bool) -> Void)?

    private let peer = MCPeerID(displayName: UIDevice.current.name)
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var authorised: [MCPeerID: UUID] = [:]
    private static let registryKey = "hostRegistry"

    override init() {
        if let d = Keychain.data(Self.registryKey), let r = try? JSONDecoder().decode(ViewerPairingRegistry.self, from: d) {
            registry = r
        } else {
            registry = ViewerPairingRegistry()
        }
        super.init()
    }

    func start() {
        guard !isAdvertising else { return }
        let s = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        s.delegate = self
        session = s
        let a = MCNearbyServiceAdvertiser(peer: peer, discoveryInfo: ["host": DeviceIdentity.id.uuidString],
                                          serviceType: Self.serviceType)
        a.delegate = self
        a.startAdvertisingPeer()
        advertiser = a
        isAdvertising = true
    }

    func stop() {
        advertiser?.stopAdvertisingPeer()
        advertiser = nil
        session?.disconnect()
        session = nil
        authorised = [:]
        connectedNames = []
        pin = nil
        isAdvertising = false
    }

    /// Shows a new 6-digit PIN for 2 minutes.
    func newPIN() {
        if !isAdvertising { start() }
        pin = PairingPIN(now: Date().timeIntervalSince1970)
    }

    func cancelPIN() { pin = nil }

    func revoke(_ id: UUID) {
        registry.revoke(id)
        saveRegistry()
        for (p, v) in authorised where v == id { session?.cancelConnectPeer(p); authorised[p] = nil }
        refreshNames()
    }

    var hasViewers: Bool { !authorised.isEmpty }

    func broadcast(_ snapshot: ViewerSnapshot) {
        guard let session, !authorised.isEmpty, let data = try? ViewerMessage.snapshot(snapshot).encoded() else { return }
        try? session.send(data, toPeers: Array(authorised.keys), with: .reliable)
    }

    private func saveRegistry() {
        if let d = try? JSONEncoder().encode(registry) { Keychain.set(d, for: Self.registryKey) }
    }

    private func refreshNames() {
        connectedNames = authorised.values.compactMap { id in registry.viewers.first { $0.id == id }?.name }.sorted()
    }

    private func received(_ data: Data, from p: MCPeerID) {
        guard let session, let message = try? ViewerMessage.decode(data) else { return }
        if case let .cardAnswer(cardID, accept) = message {
            guard authorised[p] != nil else { return }
            onCardAnswer?(cardID, accept)
            return
        }
        var current = pin
        let result = registry.handle(message, pin: &current, now: Date().timeIntervalSince1970, hostName: peer.displayName)
        pin = current
        if let reply = try? result.reply.encoded() { try? session.send(reply, toPeers: [p], with: .reliable) }
        if let id = result.authorised {
            authorised[p] = id
            saveRegistry()
        } else {
            // Give the viewer a moment to read the reason, then drop the connection.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.authorised[p] == nil else { return }
                self.session?.cancelConnectPeer(p)
            }
        }
        refreshNames()
    }

    private func peerChanged(_ p: MCPeerID, _ state: MCSessionState) {
        if state == .notConnected { authorised[p] = nil; refreshNames() }
        if state == .connected {
            // Unpaired connections that never identify themselves are dropped after 30 s.
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                guard let self, self.authorised[p] == nil else { return }
                self.session?.cancelConnectPeer(p)
            }
        }
    }
}

extension ViewerHostService: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        // Any nearby viewer may connect; nothing is sent until it pairs or presents a valid token.
        DispatchQueue.main.async { invitationHandler(self.session != nil, self.session) }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        DispatchQueue.main.async { self.isAdvertising = false }
    }
}

extension ViewerHostService: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async { self.peerChanged(peerID, state) }
    }
    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        DispatchQueue.main.async { self.received(data, from: peerID) }
    }
    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
