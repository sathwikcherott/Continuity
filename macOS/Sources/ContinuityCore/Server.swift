import Foundation
import CryptoKit
import Network
import Security
import SystemConfiguration

public final class ContinuityServer {
    public struct TransferProgress {
        public let bytes: Int64
        public let total: Int64?
        public let finishing: Bool

        init(bytes: Int64, total: Int64?, finishing: Bool = false) {
            self.bytes = bytes
            self.total = total
            self.finishing = finishing
        }
    }

    public enum Event {
        case status(String)
        case offer(String?)
        case manualRoute(String?)
        case listenerPort(UInt16?)
        case usbLink(Bool)
        case contactsAvailability(Bool)
        case contactsStatus(String)
        case contactsSnapshot(pin: String, contacts: [Wire.Contact])
        case connected(Bool, galaxyM34: Bool = false, phoneName: String? = nil)
        case paired(Bool)
        case text(String)
        case mirrorAvailability(Bool)
        case mirrorSharing(Bool)
        case mirrorFrame(Data)
        case storageAvailable(Bool)
        case photosAccess(supported: Bool, allowed: Bool)
        case smsAvailable(Bool)
        case directSMS(available: Bool, allowed: Bool)
        case smsSendResult(String)
        case smsStatus(String)
        case smsSnapshot([Wire.SMS])
        case phoneState(Wire.PhoneState?)
        case dndResult(String)
        case soundResult(String)
        case notificationsEnabled(Bool)
        case notification(Wire.MirroredNotification)
        case clipboardSetting(ClipboardSetting)
        case clipboardReceiverReady(Bool)
        case clipboardReceived(String, reply: (String) -> Void)
        case filesAvailable(limit: Int64?)
        case cancelAvailable(Bool)
        case fileReceived(String)
        case fileReceiveFailed(String)
        case fileSent(String, saved: Bool = false)
        case sendProgress(TransferProgress)
        case receiveProgress(TransferProgress?)
    }

    private final class Session {
        let connection: NWConnection
        var deadline = Date().addingTimeInterval(10)
        var authenticated = false
        var outstanding = 0
        var files = false
        var fileCancel = false
        var largeFiles = false
        var fileLimit: Int64 { largeFiles ? Wire.fileLimit : Wire.legacyFileLimit }
        var clipboardSupported = false
        var clipboardUploadSupported = false
        var clipboardSync = false
        var localSetting: ClipboardSetting?
        var remoteSetting: ClipboardSetting?
        var clipboardAgreed: Bool {
            !clipboardSync || (localSetting?.enabled == true && localSetting == remoteSetting)
        }
        var clipboardReceiverReady = false
        var incomingClipboard: (id: String, data: Data)?
        var outgoingClipboard: (id: String, data: Data, offset: Int)?
        var pendingClipboard: String?
        var deviceControls = false
        var mirrorSupported = false
        var mirrorSharing = false
        var storageSupported = false
        var storageJob: StorageJob?
        func finishStorage(_ result: StorageResult) {
            let job = storageJob
            storageJob = nil
            job?.completion(result)
        }
        var photosSupported = false
        var photosAllowed = false
        var photoRequests: [String: (PhotoReply?) -> Void] = [:]
        var videoPreview: PendingVideoPreview?
        var smsSupported = false
        var directSMS = false
        var smsSendAllowed = false
        var smsSend: (id: String, deadline: Date)?
        var smsSnapshot: [Wire.SMS]?
        var smsDeadline: Date?
        var contactsSupported = false
        var contactsAllowed = false
        var contactsSnapshot: [Wire.Contact]?
        var contactBytes = 0
        var peerPin: String?
        var notificationsSupported = false
        var notificationsEnabled = false
        var incoming: IncomingFile?
        var lastReceiveUpdate = Date.distantPast
        var outgoing: OutgoingFile?
        var ping: (start: UInt64, completion: (Int?) -> Void)?

        init(_ connection: NWConnection) { self.connection = connection }
    }

    private final class PendingVideoPreview {
        let id: String
        let buffer: TemporaryVideo
        var completion: ((TemporaryVideo?) -> Void)?

        init(id: String, buffer: TemporaryVideo, completion: @escaping (TemporaryVideo?) -> Void) {
            self.id = id
            self.buffer = buffer
            self.completion = completion
        }

        func finish(_ result: TemporaryVideo?) {
            let callback = completion
            completion = nil
            callback?(result)
        }
    }

    private final class OutgoingFile {
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let handle: FileHandle
        let total: Int64?
        var size: Int64 = 0
        var hash = SHA256()
        var replyDeadline: Date?
        var cancelled = false
        var lastUpdate = Date.distantPast

        init(url: URL, total: Int64?) throws {
            handle = try FileHandle(forReadingFrom: url)
            self.total = total
        }
        deinit { try? handle.close() }
    }

    private let queue = DispatchQueue(label: "local.continuity.server")
    private let identity: MacIdentity
    private let defaults: UserDefaults
    private let emit: (Event) -> Void
    private let sweep: DispatchSourceTimer
    private var listener: NWListener?
    private var sessions: [ObjectIdentifier: Session] = [:]
    private var active: Session?
    private var pairing: Pairing
    private let portKey = "listenerPortV1"
    private let defaultPort: UInt16 = 53870

    public init(identity: MacIdentity, defaults: UserDefaults = .standard, emit: @escaping (Event) -> Void) {
        self.identity = identity
        self.defaults = defaults
        self.emit = emit
        self.pairing = Pairing(peerPin: defaults.string(forKey: "trustedAndroidPinV1"))
        sweep = DispatchSource.makeTimerSource(queue: queue)
        sweep.schedule(deadline: .now() + 1, repeating: 1)
        sweep.setEventHandler { [weak self] in self?.checkDeadlines() }
        sweep.resume()
        queue.async { [weak self] in
            guard let self else { return }
            self.emit(.paired(self.pairing.peerPin != nil))
            self.startListener()
        }
    }

    deinit {
        sweep.cancel()
        listener?.cancel()
        sessions.values.forEach { $0.connection.cancel() }
    }

    public func ping(completion: @escaping (Int?) -> Void) {
        queue.async { [weak self] in
            guard let self, let session = self.active else {
                completion(nil)
                return
            }
            if let previous = session.ping?.completion {
                previous(nil)
            }
            session.ping = (DispatchTime.now().uptimeNanoseconds, completion)
            self.send(Wire.Message("ping"), to: session)
        }
    }

    public func openPairing() {
        queue.async { [weak self] in
            guard let self, self.pairing.peerPin == nil else { return }
            do {
                let offer = try self.pairing.createOffer()
                self.emit(.offer(offer.url(pin: self.identity.pin,
                                           address: Pairing.localIPv4Address(),
                                           port: self.listener?.port?.rawValue)))
            } catch {
                self.emit(.status("Could not generate a pairing code."))
            }
        }
    }

    /// Triggers Keychain authorization for the TLS key (if needed) and restarts
    /// the local listener so Bonjour re-advertises immediately.
    public func reconnect(completion: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                completion?()
                return
            }
            _ = self.identity.unlockKey()
            self.queue.async { [weak self] in
                guard let self else {
                    completion?()
                    return
                }
                if let active = self.active {
                    self.send(Wire.Message("pong"), to: active)
                }
                self.listener?.cancel()
                self.listener = nil
                self.emit(.status("Searching for your phone…"))
                self.startListener()
                completion?()
            }
        }
    }

    public func forgetPhone() {
        queue.async { [weak self] in
            guard let self else { return }
            self.pairing = Pairing()
            self.defaults.removeObject(forKey: "trustedAndroidPinV1")
            Array(self.sessions.values).forEach { self.close($0) }
            self.emit(.offer(nil))
            self.emit(.paired(false))
        }
    }

    public func sendText(_ text: String) {
        queue.async { [weak self] in
            guard let self, let active = self.active else { return }
            self.send(Wire.Message("text", text: text), to: active)
        }
    }

    public func sendMirrorInput(_ input: String) {
        queue.async { [weak self] in
            guard let self, let session = self.active, session.mirrorSharing, session.outstanding < 8,
                  (1...1024).contains(input.utf8.count) else { return }
            self.send(Wire.Message("mirror-input", text: input), to: session)
        }
    }

    public func stopMirror() {
        queue.async { [weak self] in
            guard let self, let session = self.active, session.mirrorSharing else { return }
            self.send(Wire.Message("mirror-stop"), to: session)
        }
    }

    public func requestStorage(path: [String], copy: Bool = false) async -> StorageResult {
        guard path.count <= 128, path.allSatisfy(Wire.validFilename), !copy || !path.isEmpty else { return .failed }
        return await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self, let session = self.active, session.storageSupported else {
                    continuation.resume(returning: .failed)
                    return
                }
                guard session.storageJob == nil, session.outstanding < 15,
                      !copy || (session.incoming == nil && session.videoPreview == nil) else {
                    continuation.resume(returning: .busy)
                    return
                }
                let job = StorageJob(copyName: copy ? path.last : nil) { continuation.resume(returning: $0) }
                let request = StorageRequest(action: copy ? "copy" : "list", path: path)
                guard let data = try? JSONEncoder().encode(request), data.count <= 12_000 else {
                    continuation.resume(returning: .failed)
                    return
                }
                session.storageJob = job
                let id = job.id
                self.send(Wire.Message("storage-request", text: id + "\n" + String(decoding: data, as: UTF8.self)), to: session)
                self.queue.asyncAfter(deadline: .now() + 60) { [weak session] in
                    guard let session, session.storageJob?.id == id, session.incoming?.id != id else { return }
                    session.finishStorage(.failed)
                }
            }
        }
    }

    public func requestPhoto(_ request: PhotoRequest) async -> PhotoReply? {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self, let session = self.active, session.photosAllowed,
                      session.photoRequests.count < 5, session.outstanding < 15,
                      let json = try? JSONEncoder().encode(request) else {
                    continuation.resume(returning: nil)
                    return
                }
                let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                session.photoRequests[id] = { continuation.resume(returning: $0) }
                self.send(Wire.Message("photos-request", text: id + "\n" + String(decoding: json, as: UTF8.self)), to: session)
                self.queue.asyncAfter(deadline: .now() + 15) { [weak session] in
                    session?.photoRequests.removeValue(forKey: id)?(nil)
                }
            }
        }
    }

    public func requestVideoPreview(_ item: String) async -> TemporaryVideo? {
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            return await withCheckedContinuation { continuation in
                queue.async { [weak self] in
                    guard let self, let session = self.active, session.photosAllowed, session.fileCancel,
                          session.videoPreview == nil, session.incoming == nil, session.outstanding < 15,
                          let json = try? JSONEncoder().encode(PhotoRequest.video(item)),
                          let buffer = try? TemporaryVideo() else {
                        continuation.resume(returning: nil)
                        return
                    }
                    session.videoPreview = PendingVideoPreview(id: id, buffer: buffer) {
                        continuation.resume(returning: $0)
                    }
                    self.send(Wire.Message("photos-request", text: id + "\n" + String(decoding: json, as: UTF8.self)), to: session)
                    self.queue.asyncAfter(deadline: .now() + 30) { [weak self, weak session] in
                        guard let self, let session, session.videoPreview?.id == id, session.incoming?.id != id else { return }
                        session.videoPreview?.finish(nil)
                        session.videoPreview = nil
                        self.send(Wire.Message("photos-cancel-video", text: id), to: session)
                    }
                }
            }
        } onCancel: { [weak self] in
            self?.queue.async { [weak self] in
                guard let self, let session = self.active, session.videoPreview?.id == id else { return }
                session.videoPreview?.finish(nil)
                self.send(Wire.Message("photos-cancel-video", text: id), to: session)
            }
        }
    }

    public func requestSMS() {
        queue.async { [weak self] in
            guard let self, let session = self.active, session.smsSupported, session.smsSnapshot == nil else { return }
            session.smsSnapshot = []
            session.smsDeadline = Date().addingTimeInterval(20)
            self.emit(.smsStatus("Loading recent SMS…"))
            self.send(Wire.Message("sms-request"), to: session)
        }
    }

    public func sendSMS(address: String, body: String) {
        queue.async { [weak self] in
            guard let self else { return }
            guard let session = self.active, session.directSMS, session.smsSendAllowed else {
                self.emit(.smsSendResult("denied"))
                return
            }
            guard session.smsSend == nil else { self.emit(.smsSendResult("busy")); return }
            guard let draft = Wire.smsDraft(address: address, body: body) else {
                self.emit(.smsSendResult("failed"))
                return
            }
            let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            session.smsSend = (id, Date().addingTimeInterval(55))
            self.send(Wire.Message("sms-send", text: id + "\n" + draft), to: session)
        }
    }

    public func requestContacts() {
        queue.async { [weak self] in
            guard let self, let session = self.active, session.contactsSupported,
                  session.contactsAllowed, session.contactsSnapshot == nil,
                  session.outstanding < 15 else { return }
            self.send(Wire.Message("contacts-request"), to: session)
        }
    }

    public func setPhoneDoNotDisturb(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            guard let session = self.active, session.deviceControls else {
                self.emit(.dndResult("failed"))
                return
            }
            self.send(Wire.Message("dnd-set", text: enabled ? "on" : "off"), to: session)
        }
    }

    public func setPhoneSoundMode(_ mode: String) {
        queue.async { [weak self] in
            guard let self else { return }
            guard let session = self.active, session.deviceControls else {
                self.emit(.soundResult("failed"))
                return
            }
            self.send(Wire.Message("sound-set", text: mode), to: session)
        }
    }

    public func syncClipboardSetting(_ setting: ClipboardSetting) {
        queue.async { [weak self] in
            guard let self, let session = self.active, session.clipboardSync,
                  session.localSetting != setting else { return }
            session.localSetting = setting
            if !setting.enabled {
                session.pendingClipboard = nil
                session.outgoingClipboard = nil
            }
            self.send(Wire.Message("clipboard-setting", text: String(setting.revision), clipboard: setting.enabled), to: session)
        }
    }

    public func sendClipboard(_ text: String) {
        queue.async { [weak self] in
            guard let self, let session = self.active, session.clipboardAgreed, session.clipboardReceiverReady else { return }
            let data = Data(text.utf8)
            guard !data.isEmpty else { return }
            if data.count <= Wire.textLimit, session.outgoingClipboard == nil, session.outstanding < 15 {
                self.send(Wire.Message("clipboard", text: text), to: session)
                return
            }
            if session.outgoingClipboard != nil {
                session.pendingClipboard = text
                return
            }
            guard session.outstanding < 15 else { return }
            let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            session.outgoingClipboard = (id, data, 0)
            self.send(Wire.Message("clipboard-start", fileId: id), to: session, then: self.sendNextClipboardChunk)
        }
    }

    private func sendNextClipboardChunk(_ session: Session) {
        guard active === session, session.clipboardAgreed, session.clipboardReceiverReady,
              var current = session.outgoingClipboard else {
            session.outgoingClipboard = nil
            session.pendingClipboard = nil
            return
        }
        if current.offset < current.data.count {
            let end = min(current.data.count, current.offset + Wire.chunkLimit)
            let chunk = current.data[current.offset..<end]
            current.offset = end
            session.outgoingClipboard = current
            send(Wire.Message("clipboard-chunk", text: Data(chunk).base64EncodedString(), fileId: current.id),
                 to: session, then: sendNextClipboardChunk)
        } else {
            session.outgoingClipboard = nil
            let queued = session.pendingClipboard
            session.pendingClipboard = nil
            send(Wire.Message("clipboard-end", fileId: current.id), to: session) { [weak self] _ in
                guard let self, let queued else { return }
                self.sendClipboard(queued)
            }
        }
    }

    public func sendFile(_ url: URL) {
        queue.async { [weak self] in
            guard let self else { return }
            guard let session = self.active, session.files, session.outgoing == nil else {
                self.emit(.fileSent("File sending is unavailable."))
                return
            }
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, Wire.validFilename(url.lastPathComponent) else {
                    self.emit(.fileSent("Choose a regular file with a valid file name."))
                    return
                }
                let total = values.fileSize.map(Int64.init)
                guard (total ?? 0) <= session.fileLimit else {
                    self.emit(.fileSent("Update Continuity on Android to send files over 16 MiB."))
                    return
                }
                let file = try OutgoingFile(url: url, total: total)
                session.outgoing = file
                self.emit(.sendProgress(.init(bytes: 0, total: file.total)))
                self.send(Wire.Message("file-start", text: url.lastPathComponent, fileId: file.id, fileSize: file.total),
                          to: session, then: self.sendNextFileFrame)
            } catch {
                self.emit(.fileSent("Could not open the selected file."))
            }
        }
    }

    public func cancelFile() {
        queue.async { [weak self] in
            guard let self, let session = self.active, session.fileCancel,
                  let file = session.outgoing, file.replyDeadline == nil else { return }
            file.cancelled = true
        }
    }

    private func sendNextFileFrame(_ session: Session) {
        guard let file = session.outgoing, file.replyDeadline == nil else { return }
        do {
            if file.cancelled {
                try file.handle.close()
                file.replyDeadline = Date().addingTimeInterval(45)
                emit(.sendProgress(.init(bytes: file.size, total: file.total, finishing: true)))
                send(Wire.Message("file-cancel", text: "cancelled", fileId: file.id), to: session)
                return
            }
            let chunkLimit = session.largeFiles ? Wire.binaryChunkLimit : Wire.chunkLimit
            if let bytes = try file.handle.read(upToCount: chunkLimit), !bytes.isEmpty {
                let ceiling = file.total ?? session.fileLimit
                guard file.size <= ceiling - Int64(bytes.count) else { throw FileTransferError.tooLarge }
                file.size += Int64(bytes.count)
                file.hash.update(data: bytes)
                let finishedChunk: (Session) -> Void = { [weak self] session in
                    guard let self else { return }
                    let now = Date()
                    if now.timeIntervalSince(file.lastUpdate) >= 0.1 {
                        file.lastUpdate = now
                        self.emit(.sendProgress(.init(bytes: file.size, total: file.total)))
                    }
                    self.sendNextFileFrame(session)
                }
                if session.largeFiles {
                    sendFrame(Wire.binaryFrame(bytes), to: session, then: finishedChunk)
                } else {
                    send(Wire.Message("file-chunk", text: bytes.base64EncodedString(), fileId: file.id),
                         to: session, then: finishedChunk)
                }
            } else {
                try file.handle.close()
                file.replyDeadline = Date().addingTimeInterval(45)
                emit(.sendProgress(.init(bytes: file.size, total: file.total, finishing: true)))
                send(Wire.Message("file-end", text: Wire.hex(file.hash.finalize()), fileId: file.id), to: session)
            }
        } catch {
            close(session)
        }
    }

    private func startListener() {
        guard listener == nil else { return }
        do {
            let tls = NWProtocolTLS.Options()
            let options = tls.securityProtocolOptions
            guard let local = sec_identity_create(identity.identity) else { throw IdentityError.invalid }
            sec_protocol_options_set_local_identity(options, local)
            sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
            sec_protocol_options_set_max_tls_protocol_version(options, .TLSv13)
            sec_protocol_options_set_peer_authentication_required(options, true)
            sec_protocol_options_set_tls_resumption_enabled(options, false)
            sec_protocol_options_set_verify_block(options, { [weak self] _, peerTrust, complete in
                let trust = sec_trust_copy_ref(peerTrust).takeRetainedValue()
                guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                      chain.count == 1, let leaf = chain.first else {
                    complete(false)
                    return
                }
                // TLS proves possession of this key. The QR token or stored pin authorizes the peer.
                complete(self?.pairing.allowsHandshake(pin: Wire.pin(leaf)) == true)
            }, queue)

            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 5
            tcp.keepaliveInterval = 2
            tcp.keepaliveCount = 3
            let parameters = NWParameters(tls: tls, tcp: tcp)
            parameters.includePeerToPeer = false
            let storedPort = UInt16(exactly: defaults.integer(forKey: portKey)) ?? 0
            let requestedPort = storedPort == 0 ? defaultPort : storedPort
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
            listener.service = NWListener.Service(name: Wire.serviceName(for: identity.pin), type: Wire.serviceType)
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.accept(connection)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener, self.listener === listener else { return }
                switch state {
                case .ready:
                    if let port = listener.port { self.defaults.set(Int(port.rawValue), forKey: self.portKey) }
                    self.emit(.listenerPort(listener.port?.rawValue))
                    self.emit(.manualRoute(self.localRoute()))
                    self.emit(.status("Listening on the local network"))
                case .waiting(.posix(.EADDRINUSE)), .failed(.posix(.EADDRINUSE)):
                    self.emit(.listenerPort(nil))
                    self.emit(.status("Continuity is already running. Close the other window, then reopen this one."))
                    self.listener = nil
                    listener.cancel()
                case .waiting:
                    self.emit(.status("Waiting for local network access"))
                case .failed(let error):
                    self.emit(.listenerPort(nil))
                    self.emit(.status("Listener unavailable: \(error.localizedDescription)"))
                    self.listener = nil
                    listener.cancel()
                default:
                    break
                }
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch {
            emit(.status("Could not start the listener: \(error.localizedDescription)"))
        }
    }

    private func accept(_ connection: NWConnection) {
        guard sessions.count < 8 else { connection.cancel(); return }
        let session = Session(connection)
        sessions[ObjectIdentifier(session)] = session
        connection.stateUpdateHandler = { [weak self, weak session] state in
            guard let self, let session, self.contains(session) else { return }
            switch state {
            case .ready:
                self.read(session)
            case .failed, .cancelled:
                self.close(session)
            default:
                break
            }
        }
        connection.viabilityUpdateHandler = { [weak self, weak session] viable in
            guard let self, let session, self.contains(session), !viable else { return }
            self.close(session)
        }
        connection.start(queue: queue)
    }

    private func read(_ session: Session) {
        receive(4, from: session) { [weak self, weak session] prefix in
            guard let self, let session else { return }
            let binaryCount = session.authenticated && session.largeFiles && session.incoming != nil
                ? Wire.binaryPayloadSize(prefix) : nil
            let mirrorCount = session.authenticated && session.mirrorSharing && self.active === session
                ? Wire.mirrorPayloadSize(prefix) : nil
            guard let count = mirrorCount ?? binaryCount ?? Wire.payloadSize(prefix) else { self.close(session); return }
            self.receive(count, from: session) { [weak self, weak session] payload in
                guard let self, let session else { return }
                let accepted: Bool
                if mirrorCount != nil {
                    self.emit(.mirrorFrame(payload))
                    accepted = true
                } else if binaryCount != nil {
                    accepted = self.appendFileChunk(payload, to: session)
                } else if let message = try? Wire.decode(payload) {
                    accepted = self.handle(message, from: session)
                } else {
                    accepted = false
                }
                if accepted, self.contains(session) {
                    session.deadline = Date().addingTimeInterval(20)
                    self.read(session)
                } else {
                    self.close(session)
                }
            }
        }
    }

    private func receive(_ count: Int, from session: Session, then: @escaping (Data) -> Void) {
        session.connection.receive(minimumIncompleteLength: count, maximumLength: count) {
            [weak self, weak session] data, _, ended, error in
            guard let self, let session, self.contains(session) else { return }
            guard !ended, error == nil, let data, data.count == count else {
                self.close(session)
                return
            }
            then(data)
        }
    }

    private func handle(_ message: Wire.Message, from session: Session) -> Bool {
        if !session.authenticated {
            guard let pin = peerPin(session),
                  pairing.authorize(message, pin: pin) else { return false }
            if defaults.string(forKey: "trustedAndroidPinV1") != pin {
                defaults.set(pin, forKey: "trustedAndroidPinV1")
            }
            let previous = active
            active = session
            if let previous { close(previous) }
            session.authenticated = true
            session.peerPin = pin
            session.contactsSupported = message.contacts == true
            session.mirrorSupported = message.mirror == true
            session.photosSupported = message.photos == true
            session.smsSupported = message.sms == true
            session.directSMS = session.smsSupported && message.smsDirect == true
            session.clipboardSupported = message.clipboard == true
            session.clipboardSync = session.clipboardSupported && message.clipboardSync == true
            session.clipboardUploadSupported = session.clipboardSupported && message.clipboardUpload == true
            session.deviceControls = message.deviceControls == true
            session.notificationsSupported = message.notifications == true
            session.files = message.files == true
            session.storageSupported = session.files && message.storage == true
            session.fileCancel = session.files && message.fileCancel == true
            session.largeFiles = session.files && message.largeFiles == true
            let computerName = SCDynamicStoreCopyComputerName(nil, nil) as String?
            send(Wire.Message("ready", files: session.files ? true : nil,
                              fileCancel: session.fileCancel ? true : nil,
                              clipboard: session.clipboardSupported ? true : nil,
                              largeFiles: session.largeFiles ? true : nil,
                              macName: computerName.flatMap { Wire.validDeviceName($0) ? $0 : nil },
                              notifications: session.notificationsSupported ? true : nil,
                              deviceControls: session.deviceControls ? true : nil,
                              contacts: session.contactsSupported ? true : nil,
                              sms: session.smsSupported ? true : nil,
                              smsDirect: session.directSMS ? true : nil,
                              photos: session.photosSupported ? true : nil,
                              mirror: session.mirrorSupported ? true : nil,
                              clipboardUpload: session.clipboardUploadSupported ? true : nil,
                              clipboardSync: session.clipboardSync ? true : nil,
                              storage: session.storageSupported ? true : nil), to: session)
            emit(.offer(nil))
            emit(.paired(true))
            emit(.connected(true, galaxyM34: message.galaxyM34 == true, phoneName: message.phoneName))
            if case .hostPort(let host, _) = session.connection.endpoint {
                emit(.usbLink(["127.0.0.1", "::1", "::ffff:127.0.0.1"].contains(String(describing: host))))
            } else {
                emit(.usbLink(false))
            }
            emit(.mirrorSharing(false))
            emit(.mirrorAvailability(session.mirrorSupported))
            emit(.storageAvailable(session.storageSupported))
            emit(.photosAccess(supported: session.photosSupported, allowed: false))
            emit(.smsAvailable(session.smsSupported))
            emit(.directSMS(available: session.directSMS, allowed: false))
            emit(.contactsAvailability(false))
            emit(.contactsStatus(session.contactsSupported ? "Checking for Contacts access…" : "Update Continuity on your phone to sync contacts."))
            emit(.phoneState(nil))
            emit(.notificationsEnabled(false))
            emit(.clipboardReceiverReady(false))
            emit(.filesAvailable(limit: session.files ? session.fileLimit : nil))
            emit(.cancelAvailable(session.fileCancel))
            return true
        }
        switch message.type {
        case "ping":
            send(Wire.Message("pong"), to: session)
        case "pong":
            if let pending = session.ping {
                session.ping = nil
                let elapsedMs = max(1, Int((DispatchTime.now().uptimeNanoseconds - pending.start) / 1_000_000))
                pending.completion(elapsedMs)
            }
        case "text":
            if let text = message.text { emit(.text(text)) }
        case "mirror-status":
            guard active === session, session.mirrorSupported else { return false }
            session.mirrorSharing = message.text == "sharing"
            emit(.mirrorSharing(session.mirrorSharing))
        case "photos-access":
            guard active === session, session.photosSupported else { return false }
            session.photosAllowed = message.text == "allowed"
            emit(.photosAccess(supported: true, allowed: session.photosAllowed))
        case "storage-result":
            guard active === session, session.storageSupported,
                  let (id, payload) = Wire.splitSMSFrame(message.text) else { return false }
            guard let job = session.storageJob, job.id == id, session.incoming?.id != id else { return true }
            guard let reply = try? JSONDecoder().decode(StorageReply.self, from: Data(payload.utf8)) else {
                session.finishStorage(.failed)
                return true
            }
            if let result = job.consume(reply) { session.finishStorage(result) }
        case "photos-result":
            guard active === session, session.photosSupported,
                  let (id, payload) = Wire.splitSMSFrame(message.text) else { return false }
            let reply = try? JSONDecoder().decode(PhotoReply.self, from: Data(payload.utf8))
            if let preview = session.videoPreview, preview.id == id {
                if reply?.status != "queued", session.incoming?.id != id {
                    preview.finish(nil)
                    session.videoPreview = nil
                }
            } else if let completion = session.photoRequests.removeValue(forKey: id) {
                completion(reply)
            }
        case "sms-send-access":
            guard active === session, session.directSMS else { return false }
            session.smsSendAllowed = message.text == "allowed"
            emit(.directSMS(available: true, allowed: session.smsSendAllowed))
        case "sms-result":
            guard active === session, session.directSMS,
                  let (id, status) = Wire.splitSMSFrame(message.text) else { return false }
            if session.smsSend?.id == id {
                session.smsSend = nil
                emit(.smsSendResult(status))
            }
        case "sms-item", "sms-end", "sms-error", "sms-denied":
            guard active === session, session.smsSupported else { return false }
            guard let count = session.smsSnapshot?.count else { return true }
            switch message.type {
            case "sms-item":
                guard count < 150, let text = message.text,
                      let row = try? JSONDecoder().decode(Wire.SMS.self, from: Data(text.utf8)), row.valid else { return false }
                session.smsSnapshot?.append(row)
                return true
            case "sms-end":
                emit(.smsSnapshot(session.smsSnapshot ?? []))
            case "sms-denied":
                emit(.smsSnapshot([]))
                emit(.smsStatus("On Android, open Continuity → Device → Allow SMS access, then refresh here."))
            default:
                emit(.smsStatus("Couldn’t read SMS on the phone. Try refreshing."))
            }
            session.smsSnapshot = nil
            session.smsDeadline = nil
        case "contacts-access", "contacts-begin", "contact", "contacts-end", "contacts-error":
            return handleContacts(message, from: session)
        case "phone-state":
            guard active === session, session.deviceControls, let state = message.phoneState else { return false }
            emit(.phoneState(state))
        case "dnd-result":
            guard active === session, session.deviceControls, let result = message.text else { return false }
            emit(.dndResult(result))
        case "sound-result":
            guard active === session, session.deviceControls, let result = message.text else { return false }
            emit(.soundResult(result))
        case "notification-state":
            guard active === session, session.notificationsSupported, let enabled = message.notifications else { return false }
            session.notificationsEnabled = enabled
            emit(.notificationsEnabled(enabled))
        case "notification":
            guard active === session, session.notificationsEnabled, let notification = message.notification else { return false }
            emit(.notification(notification))
        case "clipboard-setting":
            guard active === session, session.clipboardSync, let enabled = message.clipboard,
                  let text = message.text, let revision = Int(text) else { return false }
            let setting = ClipboardSetting(enabled: enabled, revision: revision)
            session.remoteSetting = setting
            emit(.clipboardSetting(setting))
        case "clipboard-state":
            guard session.clipboardSupported, let enabled = message.clipboard else { return false }
            if enabled != session.clipboardReceiverReady {
                session.clipboardReceiverReady = enabled
                emit(.clipboardReceiverReady(enabled))
            }
        case "clipboard":
            guard active === session, session.clipboardUploadSupported, let text = message.text else { return false }
            guard session.clipboardAgreed else {
                send(Wire.Message("clipboard-result", text: "disabled"), to: session)
                return true
            }
            emit(.clipboardReceived(text) { [weak self, weak session] result in
                guard let self, let session else { return }
                self.queue.async {
                    guard self.active === session else { return }
                    self.send(Wire.Message("clipboard-result", text: result), to: session)
                }
            })
        case "clipboard-start":
            guard active === session, session.clipboardUploadSupported, let id = message.fileId else { return false }
            session.incomingClipboard = (id, Data())
        case "clipboard-chunk":
            guard active === session, session.clipboardUploadSupported,
                  let id = message.fileId, var current = session.incomingClipboard, current.id == id,
                  let encoded = message.text, let bytes = Wire.chunk(encoded) else { return false }
            current.data.append(bytes)
            session.incomingClipboard = current
        case "clipboard-end":
            guard active === session, session.clipboardUploadSupported,
                  let id = message.fileId, let current = session.incomingClipboard, current.id == id else { return false }
            session.incomingClipboard = nil
            guard let text = String(data: current.data, encoding: .utf8), !text.isEmpty else {
                send(Wire.Message("clipboard-result", text: "failed"), to: session)
                return true
            }
            guard session.clipboardAgreed else {
                send(Wire.Message("clipboard-result", text: "disabled"), to: session)
                return true
            }
            emit(.clipboardReceived(text) { [weak self, weak session] result in
                guard let self, let session else { return }
                self.queue.async {
                    guard self.active === session else { return }
                    self.send(Wire.Message("clipboard-result", text: result), to: session)
                }
            })
        case "file-start", "file-chunk", "file-end", "file-result", "file-cancel":
            return handleFile(message, from: session)
        default:
            return false
        }
        return true
    }

    private func handleContacts(_ message: Wire.Message, from session: Session) -> Bool {
        guard active === session, session.contactsSupported, let pin = session.peerPin else { return false }
        if message.type == "contacts-access" {
            session.contactsAllowed = message.text == "allowed"
            if !session.contactsAllowed { session.contactsSnapshot = nil }
            emit(.contactsAvailability(session.contactsAllowed))
            emit(.contactsStatus(session.contactsAllowed
                                 ? "Checking for new contacts…"
                                 : "On your phone, open the Mac card in Continuity and tap Allow Contacts access."))
            return true
        }
        guard session.contactsAllowed else { return false }
        switch message.type {
        case "contacts-begin":
            guard session.contactsSnapshot == nil else { return false }
            session.contactsSnapshot = []
            session.contactBytes = 0
            emit(.contactsStatus("Checking for new contacts…"))
        case "contact":
            guard let contact = message.contact, let count = session.contactsSnapshot?.count, count < 50_000 else { return false }
            session.contactBytes += contact.id.utf8.count + contact.name.utf8.count +
                (contact.phones + contact.emails).reduce(0) { $0 + $1.utf8.count }
            guard session.contactBytes <= 64 * 1024 * 1024 else { return false }
            session.contactsSnapshot?.append(contact)
        case "contacts-end":
            guard let contacts = session.contactsSnapshot else { return false }
            session.contactsSnapshot = nil
            emit(.contactsSnapshot(pin: pin, contacts: contacts))
        case "contacts-error":
            session.contactsSnapshot = nil
            emit(.contactsStatus("Couldn’t read contacts on the phone. Try syncing again."))
        default:
            return false
        }
        return true
    }

    private func handleFile(_ message: Wire.Message, from session: Session) -> Bool {
        guard session.files, let id = message.fileId, let value = message.text else { return false }
        switch message.type {
        case "file-start":
            guard session.incoming == nil else { return false }
            if let job = session.storageJob, job.id == id {
                guard job.copyName == value else { return false }
            }
            let preview = session.videoPreview.flatMap { $0.id == id ? $0 : nil }
            guard (message.filePreview == true) == (preview != nil) else { return false }
            do {
                let directory: URL
                if let preview {
                    directory = preview.buffer.directory
                } else {
                    let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                                appropriateFor: nil, create: false)
                    directory = downloads.appendingPathComponent("Continuity", isDirectory: true)
                }
                session.incoming = try IncomingFile(id: id, name: value, total: message.fileSize,
                    limit: session.fileLimit, directory: directory)
                session.lastReceiveUpdate = Date()
                if preview == nil { emit(.receiveProgress(.init(bytes: 0, total: message.fileSize))) }
            } catch {
                if preview == nil { emit(.fileReceiveFailed("Could not create the download. Check access and free space.")) }
                return false
            }
        case "file-chunk":
            guard !session.largeFiles, session.incoming?.id == id, let bytes = Wire.chunk(value) else { return false }
            return appendFileChunk(bytes, to: session)
        case "file-cancel":
            guard session.fileCancel, session.incoming?.id == id else { return false }
            session.incoming = nil
            if let preview = session.videoPreview, preview.id == id {
                preview.finish(nil)
                session.videoPreview = nil
            } else {
                emit(.receiveProgress(nil))
            }
            if session.storageJob?.id == id { session.finishStorage(.failed) }
            send(Wire.Message("file-result", text: "cancelled", fileId: id), to: session)
        case "file-end":
            guard let incoming = session.incoming, incoming.id == id else { return false }
            session.incoming = nil
            let saved = try? incoming.save(digest: value)
            if let preview = session.videoPreview, preview.id == id {
                if let saved { preview.buffer.use(filename: saved) }
                preview.finish(preview.buffer.url == nil ? nil : preview.buffer)
                session.videoPreview = nil
            } else {
                emit(.receiveProgress(nil))
                if let saved {
                    emit(.fileReceived(saved))
                } else {
                    emit(.fileReceiveFailed("Could not verify or save the download."))
                }
            }
            if session.storageJob?.id == id { session.finishStorage(saved.map(StorageResult.saved) ?? .failed) }
            send(Wire.Message("file-result", text: saved == nil ? "failed" : "saved", fileId: id), to: session)
        case "file-result":
            guard let outgoing = session.outgoing, outgoing.id == id, outgoing.replyDeadline != nil,
                  outgoing.cancelled == (value == "cancelled") else { return false }
            session.outgoing = nil
            switch value {
            case "saved": emit(.fileSent("File saved on Android.", saved: true))
            case "cancelled": emit(.fileSent("Transfer cancelled."))
            default: emit(.fileSent("Android could not save the file."))
            }
        default:
            return false
        }
        return true
    }

    private func appendFileChunk(_ bytes: Data, to session: Session) -> Bool {
        guard let incoming = session.incoming else { return false }
        do {
            try incoming.append(bytes)
        } catch {
            if session.videoPreview?.id != incoming.id {
                emit(.fileReceiveFailed("Download stopped. Check available storage on the Mac."))
            }
            return false
        }
        if session.videoPreview?.id == incoming.id { return true }
        let now = Date()
        if now.timeIntervalSince(session.lastReceiveUpdate) >= 0.1 {
            session.lastReceiveUpdate = now
            emit(.receiveProgress(.init(bytes: incoming.size, total: incoming.total)))
        }
        return true
    }

    private func peerPin(_ session: Session) -> String? {
        guard let metadata = session.connection.metadata(definition: NWProtocolTLS.definition)
                as? NWProtocolTLS.Metadata else { return nil }
        var pin: String?
        let accessed = sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) {
            if pin == nil {
                pin = Wire.pin(sec_certificate_copy_ref($0).takeRetainedValue())
            }
        }
        return accessed ? pin : nil
    }

    private func send(_ message: Wire.Message, to session: Session, then: ((Session) -> Void)? = nil) {
        guard let frame = try? Wire.frame(message) else { return }
        sendFrame(frame, to: session, then: then)
    }

    private func sendFrame(_ frame: Data, to session: Session, then: ((Session) -> Void)? = nil) {
        guard session.outstanding < 16 else { close(session); return }
        session.outstanding += 1
        session.connection.send(content: frame, completion: .contentProcessed { [weak self, weak session] error in
            guard let self, let session, self.contains(session) else { return }
            session.outstanding -= 1
            if error != nil { self.close(session) } else { then?(session) }
        })
    }

    private func contains(_ session: Session) -> Bool {
        sessions[ObjectIdentifier(session)] != nil
    }

    private func close(_ session: Session) {
        guard sessions.removeValue(forKey: ObjectIdentifier(session)) != nil else { return }
        session.connection.cancel()
        session.ping?.completion(nil)
        session.ping = nil
        for completion in session.photoRequests.values { completion(nil) }
        session.photoRequests.removeAll()
        session.finishStorage(.failed)
        if let incoming = session.incoming, session.videoPreview?.id != incoming.id { emit(.receiveProgress(nil)) }
        session.incoming = nil
        session.videoPreview?.finish(nil)
        session.videoPreview = nil
        if session.outgoing != nil {
            session.outgoing = nil
            emit(.fileSent("Transfer interrupted. Check Downloads on Android before retrying."))
        }
        if active === session {
            active = nil
            emit(.clipboardReceiverReady(false))
            emit(.connected(false))
            emit(.usbLink(false))
            emit(.mirrorSharing(false))
            emit(.mirrorAvailability(false))
            emit(.storageAvailable(false))
            emit(.photosAccess(supported: false, allowed: false))
            emit(.smsAvailable(false))
            emit(.directSMS(available: false, allowed: false))
            if session.smsSend != nil { emit(.smsSendResult("unknown")) }
            emit(.contactsAvailability(false))
            emit(.contactsStatus("Connect your phone to check for new contacts."))
            emit(.phoneState(nil))
            emit(.notificationsEnabled(false))
            emit(.filesAvailable(limit: nil))
            emit(.cancelAvailable(false))
        }
    }

    private func checkDeadlines() {
        let now = Date()
        if let offer = pairing.offer, now >= offer.expires {
            pairing.offer = nil
            emit(.offer(nil))
        }
        sessions.values.filter {
            $0.deadline <= now || ($0.outgoing?.replyDeadline.map { $0 <= now } ?? false)
        }.forEach { close($0) }
        if let active, let sending = active.smsSend, sending.deadline <= now {
            active.smsSend = nil
            emit(.smsSendResult("unknown"))
        }
        if let active, let deadline = active.smsDeadline, deadline <= now {
            active.smsDeadline = nil
            active.smsSnapshot = nil
            emit(.smsStatus("SMS did not load. Try refreshing."))
        }
        startListener()
    }

    private func localRoute() -> String? {
        guard let address = Pairing.localIPv4Address(), let port = listener?.port?.rawValue else { return nil }
        return "\(address)/\(port)"
    }
}
