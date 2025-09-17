#import <Foundation/Foundation.h>
#import <MultipeerConnectivity/MultipeerConnectivity.h>

NS_ASSUME_NONNULL_BEGIN

@interface SessionManager : NSObject

@property (nonatomic, strong, readonly) MCPeerID *myPeer;
@property (nonatomic, strong, readonly) NSArray<MCPeerID*> *foundPeers;
@property (nonatomic, strong, readonly) NSArray<MCPeerID*> *connectedPeers;
@property (nonatomic, assign, readonly) BOOL isTransmitting;

- (instancetype)init;
- (void)invitePeer:(MCPeerID*)peer;
- (void)startTransmission;
- (void)stopTransmission;

@end

NS_ASSUME_NONNULL_END
