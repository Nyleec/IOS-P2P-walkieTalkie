#import "SessionManager.h"
@import AVFoundation;

@interface SessionManager () <MCSessionDelegate, MCNearbyServiceBrowserDelegate, MCNearbyServiceAdvertiserDelegate, NSStreamDelegate>

@property (nonatomic, strong) MCNearbyServiceAdvertiser *advertiser;
@property (nonatomic, strong) MCNearbyServiceBrowser *browser;
@property (nonatomic, strong) MCSession *session;
@property (nonatomic, strong) NSMutableArray<MCPeerID*> *mutableFoundPeers;
@property (nonatomic, strong) NSMutableArray<MCPeerID*> *mutableConnectedPeers;

// Audio
@property (nonatomic, strong) AVAudioEngine *audioEngine;
@property (nonatomic, strong) AVAudioEngine *playerEngine;
@property (nonatomic, strong) AVAudioPlayerNode *playerNode;

// Stream
@property (nonatomic) NSOutputStream *outputStream;
@property (nonatomic) NSLock *streamLock;

@end

@implementation SessionManager

static NSString * const kServiceType = @"walkie-audio"; // <=15 chars

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    
    _myPeer = [[MCPeerID alloc] initWithDisplayName:UIDevice.currentDevice.name];
    _session = [[MCSession alloc] initWithPeer:_myPeer securityIdentity:nil encryptionPreference:MCEncryptionRequired];
    _session.delegate = self;
    
    _advertiser = [[MCNearbyServiceAdvertiser alloc] initWithPeer:_myPeer discoveryInfo:nil serviceType:kServiceType];
    _advertiser.delegate = self;
    [_advertiser startAdvertisingPeer];
    
    _browser = [[MCNearbyServiceBrowser alloc] initWithPeer:_myPeer serviceType:kServiceType];
    _browser.delegate = self;
    [_browser startBrowsingForPeers];
    
    _mutableFoundPeers = [NSMutableArray array];
    _mutableConnectedPeers = [NSMutableArray array];
    _streamLock = [[NSLock alloc] init];
    
    [self setupPlayer];
    
    return self;
}

- (NSArray<MCPeerID*>*)foundPeers { return [_mutableFoundPeers copy]; }
- (NSArray<MCPeerID*>*)connectedPeers { return [_mutableConnectedPeers copy]; }

- (void)dealloc {
    [_advertiser stopAdvertisingPeer];
    [_browser stopBrowsingForPeers];
    [_session disconnect];
}

#pragma mark - Player

- (void)setupPlayer {
    self.playerEngine = [[AVAudioEngine alloc] init];
    self.playerNode = [[AVAudioPlayerNode alloc] init];
    [self.playerEngine attachNode:self.playerNode];
    
    double sampleRate = 16000.0;
    AVAudioFormat *format = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatInt16 sampleRate:sampleRate channels:1 interleaved:YES];
    [self.playerEngine connect:self.playerNode to:self.playerEngine.mainMixerNode format:format];
    
    NSError *err = nil;
    if (![self.playerEngine startAndReturnError:&err]) {
        NSLog(@"Failed to start player engine: %@", err);
    }
    [self.playerNode play];
}

#pragma mark - Invites

- (void)invitePeer:(MCPeerID*)peer {
    [self.browser invitePeer:peer toSession:self.session withContext:nil timeout:20];
}

#pragma mark - Transmission (PTT)

- (BOOL)isTransmitting { return _outputStream != nil; }

- (void)startTransmission {
    if (self.isTransmitting) return;
    if (self.session.connectedPeers.count == 0) {
        NSLog(@"No connected peers");
        return;
    }
    MCPeerID *firstPeer = self.session.connectedPeers.firstObject;
    NSError *err = nil;
    NSOutputStream *stream = [self.session startStreamWithName:@"audio" toPeer:firstPeer error:&err];
    if (!stream || err) {
        NSLog(@"startStream error: %@", err);
        return;
    }
    stream.delegate = self;
    [stream scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
    [stream open];
    
    [self.streamLock lock];
    self.outputStream = stream;
    [self.streamLock unlock];
    
    [self startCapturingAndSendingToStream:stream];
}

- (void)stopTransmission {
    if (!self.isTransmitting) return;
    
    [self.audioEngine.inputNode removeTapOnBus:0];
    [self.audioEngine stop];
    self.audioEngine = nil;
    
    [self.streamLock lock];
    [self.outputStream close];
    self.outputStream = nil;
    [self.streamLock unlock];
}

#pragma mark - Capture & Send

- (void)startCapturingAndSendingToStream:(NSOutputStream*)stream {
    // Configure AVAudioEngine for input
    self.audioEngine = [[AVAudioEngine alloc] init];
    AVAudioInputNode *inputNode = self.audioEngine.inputNode;
    AVAudioFormat *inputFormat = [inputNode outputFormatForBus:0];
    
    double targetSampleRate = 16000.0;
    AVAudioFormat *targetFormat = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:targetSampleRate channels:1 interleaved:NO];
    
    AVAudioConverter *converter = [[AVAudioConverter alloc] initFromFormat:inputFormat toFormat:targetFormat];
    if (!converter) {
        NSLog(@"Failed to create converter");
        return;
    }
    
    AVAudioFrameCount bufferSize = 1024;
    __weak typeof(self) weakSelf = self;
    [inputNode installTapOnBus:0 bufferSize:bufferSize format:inputFormat block:^(AVAudioPCMBuffer * _Nonnull buffer, AVAudioTime * _Nullable when) {
        __strong typeof(self) strong = weakSelf;
        if (!strong) return;
        AVAudioPCMBuffer *converted = [[AVAudioPCMBuffer alloc] initWithPCMFormat:targetFormat frameCapacity:(AVAudioFrameCount)buffer.frameLength];
        converted.frameLength = 0;
        
        AVAudioConverterInputBlock inputBlock = ^AVAudioBuffer * _Nullable(AVAudioPacketCount inNumberOfPackets, AVAudioConverterInputStatus *outStatus) {
            *outStatus = AVAudioConverterInputStatus_HaveData;
            return buffer;
        };
        NSError *convErr = nil;
        BOOL ok = [converter convertToBuffer:converted error:&convErr withInputFromBlock:inputBlock];
        if (!ok || convErr) {
            NSLog(@"Conversion error: %@", convErr);
            return;
        }
        // Convert float32 [-1..1] to int16 little-endian bytes
        uint32_t frames = (uint32_t)converted.frameLength;
        NSMutableData *outData = [NSMutableData dataWithCapacity:frames * 2];
        float *floatPtr = converted.floatChannelData[0];
        for (uint32_t i=0;i<frames;i++) {
            float f = floatPtr[i];
            if (f > 1.0f) f = 1.0f;
            if (f < -1.0f) f = -1.0f;
            int16_t sample = (int16_t) (f * INT16_MAX);
            int16_t little = CFSwapInt16HostToLittle(sample);
            [outData appendBytes:&little length:sizeof(little)];
        }
        // Write to output stream (thread-safe)
        [strong.streamLock lock];
        if (strong.outputStream && strong.outputStream.hasSpaceAvailable) {
            const uint8_t *bytes = outData.bytes;
            NSUInteger remaining = outData.length;
            while (remaining > 0) {
                NSInteger written = [strong.outputStream write:bytes maxLength:remaining];
                if (written <= 0) break;
                bytes += written;
                remaining -= written;
            }
        }
        [strong.streamLock unlock];
    }];
    
    NSError *startErr = nil;
    if (![self.audioEngine startAndReturnError:&startErr]) {
        NSLog(@"Audio engine start failed: %@", startErr);
        [self stopTransmission];
    }
}

#pragma mark - Receive Stream Handling

- (void)handleIncomingAudioStream:(NSInputStream*)inputStream {
    // Read Int16 LE PCM, convert to float and schedule to playerNode
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [inputStream open];
        uint8_t buffer[4096];
        while (inputStream.streamStatus == NSStreamStatusOpen || inputStream.hasBytesAvailable) {
            NSInteger bytes = [inputStream read:buffer maxLength:sizeof(buffer)];
            if (bytes <= 0) {
                [NSThread sleepForTimeInterval:0.01];
                continue;
            }
            // each sample is 2 bytes
            NSUInteger sampleCount = bytes / 2;
            AVAudioFormat *floatFormat = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:16000.0 channels:1 interleaved:NO];
            AVAudioPCMBuffer *pcm = [[AVAudioPCMBuffer alloc] initWithPCMFormat:floatFormat frameCapacity:(AVAudioFrameCount)sampleCount];
            pcm.frameLength = (AVAudioFrameCount)sampleCount;
            float *fptr = pcm.floatChannelData[0];
            for (NSUInteger i=0;i<sampleCount;i++) {
                uint8_t low = buffer[i*2];
                uint8_t high = buffer[i*2 + 1];
                uint16_t word = (uint16_t)low | ((uint16_t)high << 8);
                int16_t val = (int16_t)word;
                fptr[i] = ((float)val) / (float)INT16_MAX;
            }
            // schedule buffer to playerNode
            if (self.playerNode) {
                [self.playerNode scheduleBuffer:pcm completionHandler:nil];
            }
        }
        [inputStream close];
    });
}

#pragma mark - MCSessionDelegate

- (void)session:(MCSession *)session peer:(MCPeerID *)peerID didChangeState:(MCSessionState)state {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.mutableConnectedPeers = [NSMutableArray arrayWithArray:session.connectedPeers];
    });
}

- (void)session:(MCSession *)session didReceiveData:(NSData *)data fromPeer:(MCPeerID *)peerID {
    // not used
}

- (void)session:(MCSession *)session didReceiveStream:(NSInputStream *)stream withName:(NSString *)streamName fromPeer:(MCPeerID *)peerID {
    [self handleIncomingAudioStream:stream];
}

- (void)session:(MCSession *)session didStartReceivingResourceWithName:(NSString *)resourceName fromPeer:(MCPeerID *)peerID withProgress:(NSProgress *)progress {}
- (void)session:(MCSession *)session didFinishReceivingResourceWithName:(NSString *)resourceName fromPeer:(MCPeerID *)peerID atURL:(nullable NSURL *)localURL withError:(nullable NSError *)error {}
- (void)session:(MCSession *)session didReceiveCertificate:(nullable NSArray *)certificate fromPeer:(MCPeerID *)peerID certificateHandler:(void (^)(BOOL))certificateHandler {
    // Accept by default (demo)
    certificateHandler(YES);
}

#pragma mark - Browser / Advertiser delegates

- (void)browser:(MCNearbyServiceBrowser *)browser foundPeer:(MCPeerID *)peerID withDiscoveryInfo:(nullable NSDictionary<NSString *,NSString *> *)info {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self.mutableFoundPeers containsObject:peerID]) {
            [self.mutableFoundPeers addObject:peerID];
        }
    });
}
- (void)browser:(MCNearbyServiceBrowser *)browser lostPeer:(MCPeerID *)peerID {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.mutableFoundPeers removeObject:peerID];
    });
}
- (void)browser:(MCNearbyServiceBrowser *)browser didNotStartBrowsingForPeers:(NSError *)error {
    NSLog(@"Browser error: %@", error);
}

- (void)advertiser:(MCNearbyServiceAdvertiser *)advertiser didReceiveInvitationFromPeer:(MCPeerID *)peerID withContext:(nullable NSData *)context invitationHandler:(void (^)(BOOL, MCSession * _Nullable))invitationHandler {
    // Auto-accept for demo. In production show UI.
    invitationHandler(YES, self.session);
}
- (void)advertiser:(MCNearbyServiceAdvertiser *)advertiser didNotStartAdvertisingPeer:(NSError *)error {
    NSLog(@"Advertiser error: %@", error);
}

#pragma mark - Stream delegate

- (void)stream:(NSStream *)aStream handleEvent:(NSStreamEvent)eventCode {
    switch (eventCode) {
        case NSStreamEventOpenCompleted:
            NSLog(@"Stream opened");
            break;
        case NSStreamEventHasSpaceAvailable:
            break;
        case NSStreamEventErrorOccurred:
            NSLog(@"Stream error: %@", aStream.streamError);
            break;
        case NSStreamEventEndEncountered:
            NSLog(@"Stream ended");
            break;
        default:
            break;
    }
}

@end
