#import <Foundation/Foundation.h>
#import "OBSSyphonPublisher.h"

NS_ASSUME_NONNULL_BEGIN

@interface KinectFrame : NSObject
@property (nonatomic, copy, readonly) NSData *rgbData;
@property (nonatomic, copy, readonly) NSData *depthData;
@property (nonatomic, copy, readonly) NSData *irData;
@property (nonatomic, readonly) NSInteger width;
@property (nonatomic, readonly) NSInteger height;
@property (nonatomic, readonly) NSInteger rgbWidth;
@property (nonatomic, readonly) NSInteger rgbHeight;
@property (nonatomic, readonly) NSInteger depthWidth;
@property (nonatomic, readonly) NSInteger depthHeight;
@property (nonatomic, readonly) NSInteger irWidth;
@property (nonatomic, readonly) NSInteger irHeight;
// Depth-aligned color and depth for reconstruction (Kinect v2 is registered in
// the backend; Kinect v1 uses its native depth-aligned output).
@property (nonatomic, copy, readonly) NSData *scanRgbData;
@property (nonatomic, copy, readonly) NSData *scanDepthData;
@property (nonatomic, copy, readonly) NSData *scanIrData;
@property (nonatomic, readonly) NSInteger scanWidth;
@property (nonatomic, readonly) NSInteger scanHeight;
@property (nonatomic, readonly) NSTimeInterval timestamp;

- (instancetype)initWithRgb:(NSData *)rgb
                      depth:(NSData *)depth
                         ir:(NSData *)ir
                      width:(NSInteger)width
                     height:(NSInteger)height
                  timestamp:(NSTimeInterval)timestamp;

- (instancetype)initWithRgb:(NSData *)rgb
                      depth:(NSData *)depth
                         ir:(NSData *)ir
                      width:(NSInteger)width
                     height:(NSInteger)height
                  rgbWidth:(NSInteger)rgbWidth
                 rgbHeight:(NSInteger)rgbHeight
                depthWidth:(NSInteger)depthWidth
               depthHeight:(NSInteger)depthHeight
                    irWidth:(NSInteger)irWidth
                   irHeight:(NSInteger)irHeight
                 scanRgbData:(NSData *)scanRgbData
               scanDepthData:(NSData *)scanDepthData
                  scanIrData:(NSData *)scanIrData
                   scanWidth:(NSInteger)scanWidth
                  scanHeight:(NSInteger)scanHeight
                   timestamp:(NSTimeInterval)timestamp;
@end

/// Objective-C bridge that exposes the C++ backend layer to Swift. The bridge
/// owns the active backend/device pair and returns value-type frame snapshots
/// so the Swift UI does not depend on C++ buffer lifetimes.
@interface KinectBridge : NSObject

+ (instancetype)sharedInstance;

// Legacy API: 1 = V1, 2 = V2
- (BOOL)initializeBackend:(NSInteger)backendType;

// Modern API: discover and select devices across both generations.
- (NSArray<NSDictionary *> *)discoverDevices;
- (NSDictionary *)backendDiagnostics;
- (BOOL)openDeviceWithGeneration:(NSInteger)generation serial:(NSString *)serial;

- (NSArray<NSString *> *)listDevices;

// Open the first available device if serial is nil
- (BOOL)openDevice:(nullable NSString *)serial;

- (void)closeDevice;
- (void)startStream;
- (void)stopStream;

// Poll for the latest frame. Returns nil if no new frame.
- (nullable KinectFrame *)pollFrame;

- (BOOL)isStreaming;

// Stream selection: 0=RGB, 1=IR, 2=Depth
- (void)setStreamType:(NSInteger)streamType;
- (NSInteger)streamType;

// Controls
- (void)setTilt:(NSInteger)angle;
- (void)setLed:(NSInteger)mode;
- (void)setMirror:(BOOL)enabled;
- (void)setAutoExposure:(BOOL)enabled;
- (void)setAutoWhiteBalance:(BOOL)enabled;
- (void)setNearMode:(BOOL)enabled;
- (void)setManualExposureUs:(NSInteger)value;
- (void)setIrBrightness:(NSInteger)value;

// Audio
- (BOOL)setAudioEnabled:(BOOL)enabled;
- (BOOL)audioEnabled;
- (float)audioLevel;
- (NSString *)audioDebugSummary;

// Status/capabilities
- (NSDictionary *)deviceCapabilities;
- (NSString *)lastError;

@end

NS_ASSUME_NONNULL_END
