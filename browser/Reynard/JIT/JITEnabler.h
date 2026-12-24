//
//  JITEnabler.h
//  Reynard
//
//  Created by Minh Ton on 11/3/26.
//

@import Foundation;

NS_ASSUME_NONNULL_BEGIN

@interface JITEnabler : NSObject

@property(nonatomic, assign) BOOL usesLoopbackVPN;

- (BOOL)enableJITForPID:(int32_t)pid
          hasTXMSupport:(BOOL)hasTXMSupport
                  error:(NSError *_Nullable *_Nullable)error

NS_SWIFT_NAME(enableJIT(forPID:hasTXMSupport:));

- (void)prewarm NS_SWIFT_NAME(prewarm());

- (void)detachAllJITSessions NS_SWIFT_NAME(detachAllJITSessions());

/// Cellular data support: do not give up a tunnel that cannot be rebuilt.
@property(atomic, assign) BOOL keepsTunnel;

/// Builds the tunnel ahead of time.
- (BOOL)prepareTunnel:(NSError *_Nullable *_Nullable)error NS_SWIFT_NAME(prepareTunnel());

@end

NS_ASSUME_NONNULL_END
