#import "KinectBridge.h"

#include "../backends/backend.h"

#include <memory>
#include <string>
#include <vector>

@implementation KinectFrame

- (instancetype)initWithRgb:(NSData *)rgb
                      depth:(NSData *)depth
                         ir:(NSData *)ir
                      width:(NSInteger)width
                     height:(NSInteger)height
                  timestamp:(NSTimeInterval)timestamp {
  return [self initWithRgb:rgb
                     depth:depth
                        ir:ir
                     width:width
                    height:height
                  rgbWidth:rgb.length > 0 ? width : 0
                 rgbHeight:rgb.length > 0 ? height : 0
                depthWidth:depth.length > 0 ? width : 0
               depthHeight:depth.length > 0 ? height : 0
                    irWidth:ir.length > 0 ? width : 0
                   irHeight:ir.length > 0 ? height : 0
                scanRgbData:rgb
              scanDepthData:depth
                 scanIrData:ir
                  scanWidth:width
                 scanHeight:height
                  timestamp:timestamp];
}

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
                   timestamp:(NSTimeInterval)timestamp {
  self = [super init];
  if (self) {
    _rgbData = rgb;
    _depthData = depth;
    _irData = ir;
    _width = width;
    _height = height;
    _rgbWidth = rgbWidth;
    _rgbHeight = rgbHeight;
    _depthWidth = depthWidth;
    _depthHeight = depthHeight;
    _irWidth = irWidth;
    _irHeight = irHeight;
    _scanRgbData = scanRgbData;
    _scanDepthData = scanDepthData;
    _scanIrData = scanIrData;
    _scanWidth = scanWidth;
    _scanHeight = scanHeight;
    _timestamp = timestamp;
  }
  return self;
}

@end

@interface KinectBridge () {
  std::unique_ptr<KinectBackend> _backend;
  std::unique_ptr<KinectDevice> _device;
  FrameData _frame;
  NSInteger _selectedGeneration;
  NSInteger _streamType;
  BOOL _streaming;
  NSString *_lastError;
}
@end

@implementation KinectBridge

+ (instancetype)sharedInstance {
  static KinectBridge *shared = nil;
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    shared = [[self alloc] init];
  });
  return shared;
}

- (instancetype)init {
  self = [super init];
  if (self) {
    _selectedGeneration = 1;
    _streamType = 0;
    _streaming = NO;
    _lastError = @"";
  }
  return self;
}

- (BOOL)initializeBackend:(NSInteger)backendType {
  _device.reset();
  _backend.reset();
  _streaming = NO;

  _selectedGeneration = backendType;
  if (backendType == 2) {
    _backend = CreateKinectV2Backend();
  } else {
    _backend = CreateKinectV1Backend();
    _selectedGeneration = 1;
  }
  if (!_backend) {
    _lastError = @"No backend instance available.";
    return NO;
  }
  const ProbeResult probe = _backend->probe();
  _lastError = probe.detail.empty() ? @"" : [NSString stringWithUTF8String:probe.detail.c_str()];
  // Backend initialization succeeded. Even if probe currently reports
  // unavailable, let openDevice() attempt explicit serial/index opening.
  return YES;
}

- (NSArray<NSDictionary *> *)discoverDevices {
  NSMutableArray<NSDictionary *> *result = [NSMutableArray array];

  {
    // Probe each backend independently so the UI can present a combined device
    // list without committing to a single generation up front.
    auto backend = CreateKinectV1Backend();
    if (backend) {
      (void)backend->probe();
      for (const auto &dev : backend->listDevices()) {
        NSString *serial = [NSString stringWithUTF8String:dev.serial.c_str()];
        NSString *name = dev.name.empty() ? @"Kinect v1" : [NSString stringWithUTF8String:dev.name.c_str()];
        [result addObject:@{
          @"generation": @1,
          @"serial": serial ?: @"",
          @"name": name ?: @"Kinect v1"
        }];
      }
    }
  }

  {
    auto backend = CreateKinectV2Backend();
    if (backend) {
      (void)backend->probe();
      for (const auto &dev : backend->listDevices()) {
        NSString *serial = [NSString stringWithUTF8String:dev.serial.c_str()];
        NSString *name = dev.name.empty() ? @"Kinect v2" : [NSString stringWithUTF8String:dev.name.c_str()];
        [result addObject:@{
          @"generation": @2,
          @"serial": serial ?: @"",
          @"name": name ?: @"Kinect v2"
        }];
      }
    }
  }

  return result;
}

- (NSDictionary *)backendDiagnostics {
  NSMutableDictionary *result = [NSMutableDictionary dictionary];

  auto v1 = CreateKinectV1Backend();
  if (v1) {
    const ProbeResult probe = v1->probe();
#if defined(KINECT_HAVE_LIBFREENECT) && KINECT_HAVE_LIBFREENECT
    const BOOL v1Compiled = YES;
#else
    const BOOL v1Compiled = NO;
#endif
    NSString *detail = probe.detail.empty() ? @"" : [NSString stringWithUTF8String:probe.detail.c_str()];
    result[@"v1"] = @{
      @"compiled": @(v1Compiled),
      @"ready": @(probe.available),
      @"detail": detail ?: @""
    };
  }

  auto v2 = CreateKinectV2Backend();
  if (v2) {
    const ProbeResult probe = v2->probe();
#if defined(KINECT_HAVE_LIBFREENECT2) && KINECT_HAVE_LIBFREENECT2
    const BOOL v2Compiled = YES;
#else
    const BOOL v2Compiled = NO;
#endif
    NSString *detail = probe.detail.empty() ? @"" : [NSString stringWithUTF8String:probe.detail.c_str()];
    result[@"v2"] = @{
      @"compiled": @(v2Compiled),
      @"ready": @(probe.available),
      @"detail": detail ?: @""
    };
  }

  return result;
}

- (NSArray<NSString *> *)listDevices {
  if (!_backend) {
    return @[];
  }
  auto devices = _backend->listDevices();
  NSMutableArray<NSString *> *result = [NSMutableArray arrayWithCapacity:devices.size()];
  for (const auto &dev : devices) {
    NSString *serial = [NSString stringWithUTF8String:dev.serial.c_str()];
    [result addObject:(serial ?: @"")];
  }
  return result;
}

- (BOOL)openDeviceWithGeneration:(NSInteger)generation serial:(NSString *)serial {
  if (![self initializeBackend:generation]) {
    return NO;
  }
  return [self openDevice:serial];
}

- (BOOL)openDevice:(nullable NSString *)serial {
  if (!_backend) {
    _lastError = @"Backend is not initialized.";
    return NO;
  }

  std::string serialValue;
  if (serial != nil) {
    serialValue = [serial UTF8String];
  } else {
    const auto devices = _backend->listDevices();
    if (devices.empty()) {
      return NO;
    }
    serialValue = devices[0].serial;
  }

  _device = _backend->openDevice(serialValue);
  if (_device == nullptr) {
    NSString *failureHint = _selectedGeneration == 1
                                ? @"Failed to open device. For Kinect v1, ensure audios.bin firmware is available."
                                : @"Failed to open device.";
    if (_lastError != nil && _lastError.length > 0) {
      _lastError = [_lastError stringByAppendingFormat:@" %@", failureHint];
    } else {
      _lastError = failureHint;
    }
  } else {
    _lastError = @"";
  }
  return _device != nullptr;
}

- (void)closeDevice {
  if (_device) {
    _device->stop();
    _device.reset();
  }
  _backend.reset();
  _streaming = NO;
}

- (void)startStream {
  if (!_device) {
    return;
  }
  _device->setStreamKind(static_cast<StreamKind>(_streamType));
  _streaming = _device->start();
}

- (void)stopStream {
  if (!_device) {
    _streaming = NO;
    return;
  }
  _device->stop();
  _streaming = NO;
}

- (nullable KinectFrame *)pollFrame {
  if (!_device || !_streaming) {
    return nil;
  }

  // Copy the current backend-owned buffers into NSData snapshots before
  // returning to Swift. That keeps preview rendering decoupled from the next
  // backend update cycle.
  _device->update();
  if (!_device->getFrame(_frame)) {
    return nil;
  }

  NSData *rgb = _frame.rgb.empty() ? [NSData data] : [NSData dataWithBytes:_frame.rgb.data() length:_frame.rgb.size()];
  NSData *depth = _frame.depth.empty() ? [NSData data]
                                       : [NSData dataWithBytes:_frame.depth.data()
                                                      length:_frame.depth.size() * sizeof(uint16_t)];
  NSData *ir = _frame.ir.empty() ? [NSData data] : [NSData dataWithBytes:_frame.ir.data() length:_frame.ir.size()];

  const NSInteger scanWidth = _frame.scan_width > 0 ? _frame.scan_width : _frame.depth_width;
  const NSInteger scanHeight = _frame.scan_height > 0 ? _frame.scan_height : _frame.depth_height;
  NSData *scanDepth = [NSData data];
  if (!_frame.scan_depth.empty()) {
    scanDepth = [NSData dataWithBytes:_frame.scan_depth.data() length:_frame.scan_depth.size() * sizeof(uint16_t)];
  } else if (!_frame.depth.empty()) {
    scanDepth = depth;
  }
  NSData *scanRgb = [NSData data];
  if (!_frame.scan_rgb.empty()) {
    scanRgb = [NSData dataWithBytes:_frame.scan_rgb.data() length:_frame.scan_rgb.size()];
  } else if (!_frame.rgb.empty() && _frame.rgb_width == scanWidth && _frame.rgb_height == scanHeight) {
    scanRgb = rgb;
  }
  NSData *scanIr = [NSData data];
  if (!_frame.scan_ir.empty()) {
    scanIr = [NSData dataWithBytes:_frame.scan_ir.data() length:_frame.scan_ir.size()];
  } else if (!_frame.ir.empty() && _frame.ir_width == scanWidth && _frame.ir_height == scanHeight) {
    scanIr = ir;
  }

  const NSInteger rgbWidth = _frame.rgb_width > 0 ? _frame.rgb_width : (_frame.rgb.empty() ? 0 : _frame.width);
  const NSInteger rgbHeight = _frame.rgb_height > 0 ? _frame.rgb_height : (_frame.rgb.empty() ? 0 : _frame.height);
  const NSInteger depthWidth = _frame.depth_width > 0 ? _frame.depth_width : (_frame.depth.empty() ? 0 : _frame.width);
  const NSInteger depthHeight = _frame.depth_height > 0 ? _frame.depth_height : (_frame.depth.empty() ? 0 : _frame.height);
  const NSInteger irWidth = _frame.ir_width > 0 ? _frame.ir_width : (_frame.ir.empty() ? 0 : _frame.width);
  const NSInteger irHeight = _frame.ir_height > 0 ? _frame.ir_height : (_frame.ir.empty() ? 0 : _frame.height);

  return [[KinectFrame alloc] initWithRgb:rgb
                                    depth:depth
                                       ir:ir
                                    width:_frame.width
                                   height:_frame.height
                                rgbWidth:rgbWidth
                               rgbHeight:rgbHeight
                              depthWidth:depthWidth
                             depthHeight:depthHeight
                                  irWidth:irWidth
                                 irHeight:irHeight
                               scanRgbData:scanRgb
                             scanDepthData:scanDepth
                                scanIrData:scanIr
                                 scanWidth:scanWidth
                                scanHeight:scanHeight
                                timestamp:(NSTimeInterval)_frame.timestamp / 1000.0];
}

- (BOOL)isStreaming {
  return _streaming;
}

- (void)setStreamType:(NSInteger)streamType {
  _streamType = MAX(0, MIN(2, streamType));
  if (_device) {
    _device->setStreamKind(static_cast<StreamKind>(_streamType));
  }
}

- (NSInteger)streamType {
  return _streamType;
}

- (void)setTilt:(NSInteger)angle {
  if (_device) {
    _device->setTilt((int)angle);
  }
}

- (void)setLed:(NSInteger)mode {
  if (_device) {
    _device->setLed((int)mode);
  }
}

- (void)setMirror:(BOOL)enabled {
  if (_device) {
    _device->setMirror(enabled);
  }
}

- (void)setAutoExposure:(BOOL)enabled {
  if (_device) {
    _device->setAutoExposure(enabled);
  }
}

- (void)setAutoWhiteBalance:(BOOL)enabled {
  if (_device) {
    _device->setAutoWhiteBalance(enabled);
  }
}

- (void)setNearMode:(BOOL)enabled {
  if (_device) {
    _device->setNearMode(enabled);
  }
}

- (void)setManualExposureUs:(NSInteger)value {
  if (_device) {
    _device->setManualExposureUs((int)value);
  }
}

- (void)setIrBrightness:(NSInteger)value {
  if (_device) {
    _device->setIrBrightness((int)value);
  }
}

- (BOOL)setAudioEnabled:(BOOL)enabled {
  if (!_device) {
    return NO;
  }
  return _device->setAudioEnabled(enabled);
}

- (BOOL)audioEnabled {
  if (!_device) {
    return NO;
  }
  return _device->audioEnabled();
}

- (float)audioLevel {
  if (!_device) {
    return 0.0f;
  }
  return _device->audioLevel();
}

- (NSString *)audioDebugSummary {
  if (!_device) {
    return @"device=none";
  }
  return [NSString stringWithUTF8String:_device->audioDebugSummary().c_str()];
}

- (NSDictionary *)deviceCapabilities {
  if (!_device) {
    return @{
      @"supportsMotor": @NO,
      @"supportsLed": @NO,
      @"supportsAudioInput": @NO,
      @"supportsDepth": @NO,
      @"supportsIr": @NO
    };
  }

  return @{
    @"supportsMotor": @(_device->supportsMotor()),
    @"supportsLed": @(_device->supportsLed()),
    @"supportsAudioInput": @(_device->supportsAudioInput()),
    @"supportsDepth": @(_device->supportsDepth()),
    @"supportsIr": @(_device->supportsIr())
  };
}

- (NSString *)lastError {
  return _lastError ?: @"";
}

@end
