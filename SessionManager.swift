import Foundation
import MultipeerConnectivity
import AVFoundation
import Combine

final class SessionManager: NSObject, ObservableObject {
    // Multipeer
    let myPeer = MCPeerID(displayName: UIDevice.current.name)
    private let serviceType = "walkie-audio" // <= 15 chars, lowercase letters/numbers/hyphen
    private var advertiser: MCNearbyServiceAdvertiser!
    private var browser: MCNearbyServiceBrowser!
    private var session: MCSession!
    
    // Audio
    private var audioEngine: AVAudioEngine?
    private var playerEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var receivingBuffersQueue = DispatchQueue(label: "receive.queue")
    
    // Streams
    private var outputStream: OutputStream?
    private var streamLock = NSLock()
    
    // UI
    @Published var foundPeers: [MCPeerID] = []
    @Published var connectedPeers: [MCPeerID] = []
    @Published var isTransmitting: Bool = false
    
    override init() {
        super.init()
        session = MCSession(peer: myPeer, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        
        advertiser = MCNearbyServiceAdvertiser(peer: myPeer,
                                               discoveryInfo: nil,
                                               serviceType: serviceType)
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        
        browser = MCNearbyServiceBrowser(peer: myPeer, serviceType: serviceType)
        browser.delegate = self
        browser.startBrowsingForPeers()
        
        setupPlayer()
    }
    
    deinit {
        advertiser.stopAdvertisingPeer()
        browser.stopBrowsingForPeers()
        session.disconnect()
    }
    
    // MARK: Player (play incoming audio)
    private func setupPlayer() {
        playerEngine = AVAudioEngine()
        playerNode = AVAudioPlayerNode()
        guard let engine = playerEngine, let node = playerNode else { return }
        engine.attach(node)
        
        // We'll use 16-bit PCM, mono, 16kHz (choose sampleRate that works for both ends)
        let sampleRate: Double = 16000
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)!
        engine.connect(node, to: engine.mainMixerNode, format: format)
        
        do {
            try engine.start()
            node.play()
        } catch {
            print("Failed to start player engine: \(error)")
        }
    }
    
    // MARK: Connect/Invite helpers
    func invitePeer(_ peer: MCPeerID) {
        browser.invitePeer(peer, to: session, withContext: nil, timeout: 20)
    }
    
    // MARK: Start / Stop transmitting (PTT)
    func startTransmission() {
        guard !isTransmitting else { return }
        isTransmitting = true
        // open stream to all connected peers (one stream per peer)
        if let firstPeer = session.connectedPeers.first {
            do {
                let stream = try session.startStream(withName: "audio", toPeer: firstPeer)
                stream.delegate = self
                stream.schedule(in: .current, forMode: .default)
                stream.open()
                
                streamLock.lock()
                outputStream = stream
                streamLock.unlock()
                
                startCapturingAndSending(to: stream)
            } catch {
                print("Failed to start stream: \(error)")
                isTransmitting = false
            }
        } else {
            print("No connected peers to stream to.")
            isTransmitting = false
        }
    }
    
    func stopTransmission() {
        guard isTransmitting else { return }
        isTransmitting = false
        
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        
        streamLock.lock()
        outputStream?.close()
        outputStream = nil
        streamLock.unlock()
    }
    
    // MARK: Capture microphone and send PCM Int16
    private func startCapturingAndSending(to stream: OutputStream) {
        // Configure audio engine
        let engine = AVAudioEngine()
        audioEngine = engine
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        
        // We will convert whatever mic provides to 16kHz mono Int16 interleaved.
        let targetSampleRate: Double = 16000
        let targetChannels: AVAudioChannelCount = 1
        guard let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                               sampleRate: targetSampleRate,
                                               channels: targetChannels,
                                               interleaved: false) else {
            print("Failed to create target format")
            return
        }
        
        // AVAudioConverter: inputFormat -> targetFormat
        let converter = AVAudioConverter(from: inputFormat, to: targetFormat)
        
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, when in
            guard let self = self else { return }
            // Convert to 32-bit float target format
            let convertedBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: AVAudioFrameCount(targetFormat.sampleRate) * buffer.frameLength / AVAudioFrameCount(inputFormat.sampleRate) + 1024)!
            var error: NSError?
            let inputBlock: AVAudioConverterInputBlock = { inNumPackets, outStatus in
                outStatus.pointee = .haveData
                return buffer
            }
            let _ = converter?.convert(to: convertedBuffer, error: &error, withInputFrom: inputBlock)
            if let err = error {
                print("Conversion error: \(err)")
                return
            }
            // Convert float samples [-1,1] to Int16 little-endian interleaved
            let channelData = convertedBuffer.floatChannelData![0]
            let frameLength = Int(convertedBuffer.frameLength)
            var outData = Data(capacity: frameLength * 2)
            for i in 0..<frameLength {
                let f = channelData[i]
                var sample = Int16(max(-1.0, min(1.0, f)) * Float(Int16.max))
                // little endian
                withUnsafeBytes(of: sample.littleEndian) { outData.append(contentsOf: $0) }
            }
            // Write to stream
            self.streamLock.lock()
            if let outStream = self.outputStream, outStream.hasSpaceAvailable {
                _ = outData.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) -> Int in
                    guard let base = ptr.baseAddress else { return 0 }
                    let written = outStream.write(base.assumingMemoryBound(to: UInt8.self), maxLength: outData.count)
                    return written
                }
            }
            self.streamLock.unlock()
        }
        
        do {
            try engine.start()
        } catch {
            print("Audio engine start failed: \(error)")
            stopTransmission()
        }
    }
    
    // MARK: Handling received raw PCM bytes -> playback
    private func handleIncomingAudioStream(_ inputStream: InputStream) {
        // We'll read Int16 little-endian stream, convert to Float32 and schedule to playerNode
        receivingBuffersQueue.async { [weak self] in
            guard let self = self, let node = self.playerNode else { return }
            inputStream.open()
            defer { inputStream.close() }
            let bufferSize = 4096
            let readBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
            defer { readBuffer.deallocate() }
            
            // read continuously
            while inputStream.streamStatus == .open || inputStream.hasBytesAvailable {
                let bytesRead = inputStream.read(readBuffer, maxLength: bufferSize)
                if bytesRead <= 0 { usleep(10000); continue }
                
                // bytesRead is multiple of 2 (Int16 samples); if odd, drop last byte
                let sampleCount = bytesRead / 2
                let sampleBuffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!, frameCapacity: AVAudioFrameCount(sampleCount))!
                sampleBuffer.frameLength = AVAudioFrameCount(sampleCount)
                let floatPtr = sampleBuffer.floatChannelData![0]
                
                for i in 0..<sampleCount {
                    let low = readBuffer[i*2]
                    let high = readBuffer[i*2 + 1]
                    let value = Int16(bitPattern: UInt16(low) | (UInt16(high) << 8))
                    floatPtr[i] = Float(value) / Float(Int16.max)
                }
                
                // schedule to player node
                let nodeFormat = node.outputFormat(forBus: 0)
                // if formats differ, we rely on engine mixing to adapt — for a production app use converter.
                node.scheduleBuffer(sampleBuffer, completionHandler: nil)
            }
        }
    }
}

// MARK: - MCSessionDelegate
extension SessionManager: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            self.connectedPeers = session.connectedPeers
        }
    }
    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        // not used (we stream)
    }
    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {
        // Received an incoming stream; handle it
        handleIncomingAudioStream(stream)
    }
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
    func session(_ session: MCSession, didReceiveCertificate certificate: [Any]?, fromPeer peerID: MCPeerID, certificateHandler: @escaping (Bool) -> Void) {
        // Accept connection
        certificateHandler(true)
    }
}

// MARK: - MCNearbyServiceAdvertiserDelegate & BrowserDelegate
extension SessionManager: MCNearbyServiceAdvertiserDelegate {
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID,
                    withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        // Auto-accept for demo; in production ask user
        invitationHandler(true, session)
    }
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        print("Advertiser error: \(error)")
    }
}

extension SessionManager: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String : String]?) {
        DispatchQueue.main.async {
            if !self.foundPeers.contains(peerID) {
                self.foundPeers.append(peerID)
            }
        }
    }
    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        DispatchQueue.main.async {
            self.foundPeers.removeAll { $0 == peerID }
        }
    }
    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        print("Browser error: \(error)")
    }
}

// MARK: - StreamDelegate (we don't need many callbacks, but keep placeholder)
extension SessionManager: StreamDelegate {
    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        // optional: monitor stream events
        switch eventCode {
        case .openCompleted:
            print("Stream opened")
        case .hasSpaceAvailable:
            break
        case .errorOccurred:
            print("Stream error: \(String(describing: aStream.streamError))")
        case .endEncountered:
            print("Stream ended")
        default:
            break
        }
    }
}
