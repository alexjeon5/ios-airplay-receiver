// Owns the UxPlay raop_t server and the DNS-SD registrations (_raop._tcp and
// _airplay._tcp through the Apple dns_sd backend, lib/dns_sd/dns_sd.c).
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "AMVideoRenderer.h"
#import "AMAudioRenderer.h"

NS_ASSUME_NONNULL_BEGIN

@interface AMServerConfig : NSObject <NSCopying>
@property (copy) NSString *name;              // shown in the iPhone's Screen Mirroring list
@property BOOL pinEnabled;                    // Apple-style on-screen PIN (first connection per client)
@property BOOL h265Enabled;                   // feature bit 42 (SupportsScreenMultiCodec)
@property int width, height, refreshRate, maxFPS;
@property BOOL fixedPorts;                    // NO: ports chosen dynamically by the OS
@property int raopPort, mirrorPort;           // TCP (UxPlay -p: 7000, 7100)
@property int timingPort, controlPort, dataPort; // UDP (UxPlay -p: 7011, 6001, 6000)
@property BOOL debugLog;
@end

typedef NS_ENUM(NSInteger, AMServerState) {
    AMServerStateStopped,
    AMServerStateStarting,
    AMServerStateRunning,
    AMServerStateFailed,
};

@class AMAirPlayServer;

/// All delegate calls arrive on the main thread.
@protocol AMAirPlayServerDelegate <NSObject>
- (void)server:(AMAirPlayServer *)server stateChanged:(AMServerState)state message:(nullable NSString *)message;
- (void)server:(AMAirPlayServer *)server connectionsChanged:(NSInteger)count;
- (void)server:(AMAirPlayServer *)server clientConnected:(NSString *)name model:(NSString *)model;
- (void)server:(AMAirPlayServer *)server mirroringActive:(BOOL)active;
- (void)server:(AMAirPlayServer *)server showPIN:(nullable NSString *)pin;
- (void)server:(AMAirPlayServer *)server coverArt:(nullable UIImage *)image;
@end

@interface AMAirPlayServer : NSObject
- (instancetype)initWithVideo:(AMVideoRenderer *)video audio:(AMAudioRenderer *)audio;
@property (weak, nullable) id<AMAirPlayServerDelegate> delegate;
@property (readonly) AMServerState state;
@property (readonly, copy, nullable) AMServerConfig *config;
@property (readonly) unsigned short boundPort;
- (void)startWithConfig:(AMServerConfig *)config;
- (void)stop;
/// Forgets clients that completed PIN pairing.
- (void)forgetPairedClients;
/// Local IPv4 addresses (for the idle screen).
+ (NSArray<NSString *> *)localIPv4Addresses;

// used by ios_raop_callbacks.m (any thread)
- (void)cb_connectionsChanged:(int)count;
- (void)cb_connectionReset:(int)reason;
- (void)cb_clientName:(NSString *)name model:(NSString *)model;
- (void)cb_mirroring:(BOOL)active;
- (void)cb_showPIN:(nullable NSString *)pin;
- (void)cb_coverArt:(nullable NSData *)data;
- (void)cb_registerClient:(NSString *)pk;
- (BOOL)cb_isRegisteredClient:(NSString *)pk;
@end

NS_ASSUME_NONNULL_END
