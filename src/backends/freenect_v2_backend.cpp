#include "backends/backend.h"

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

#if KINECT_HAVE_LIBFREENECT2
#include <libfreenect2/frame_listener_impl.h>
#include <libfreenect2/libfreenect2.hpp>
#include <libfreenect2/logger.h>
#include <libfreenect2/registration.h>
#endif

namespace {

#if KINECT_HAVE_LIBFREENECT2

class FreenectV2Device final : public KinectDevice {
 public:
  FreenectV2Device(libfreenect2::Freenect2 *ctx, std::string serial)
      : ctx_(ctx), serial_(std::move(serial)), listener_(libfreenect2::Frame::Color | libfreenect2::Frame::Ir |
                                                         libfreenect2::Frame::Depth) {}

  ~FreenectV2Device() override {
    stop();
    if (dev_ != nullptr) {
      dev_->close();
      dev_ = nullptr;
    }
  }

  bool open() {
    if (ctx_ == nullptr) {
      return false;
    }
    dev_ = ctx_->openDevice(serial_);
    if (dev_ == nullptr) {
      return false;
    }
    dev_->setColorFrameListener(&listener_);
    dev_->setIrAndDepthFrameListener(&listener_);
    registration_ = std::make_unique<libfreenect2::Registration>(
        dev_->getIrCameraParams(), dev_->getColorCameraParams());
    return true;
  }

  bool start() override {
    if (dev_ == nullptr || running_) {
      return dev_ != nullptr;
    }
    if (!dev_->start()) {
      return false;
    }
    running_ = true;
    return true;
  }

  bool stop() override {
    if (dev_ == nullptr) {
      return false;
    }
    if (running_) {
      dev_->stop();
      running_ = false;
    }
    return true;
  }

  bool update() override {
    if (!running_) {
      return false;
    }

    libfreenect2::FrameMap frames;
    if (!listener_.waitForNewFrame(frames, 0)) {
      return false;
    }

    StreamKind selected_stream = StreamKind::kRgb;
    {
      std::lock_guard<std::mutex> lock(frame_mutex_);
      selected_stream = selected_stream_;
    }

    std::vector<std::uint8_t> rgb_data;
    std::vector<std::uint16_t> depth_data;
    std::vector<std::uint8_t> ir_data;
    int rgb_w = 0;
    int rgb_h = 0;
    int depth_w = 0;
    int depth_h = 0;
    int ir_w = 0;
    int ir_h = 0;
    std::uint32_t rgb_ts = 0;
    std::uint32_t depth_ts = 0;
    std::uint32_t ir_ts = 0;

    if (frames.count(libfreenect2::Frame::Color) > 0) {
      auto *color = frames[libfreenect2::Frame::Color];
      rgb_w = color->width;
      rgb_h = color->height;
      rgb_ts = color->timestamp;

      // libfreenect2 color frame is typically BGRA. Convert to RGB for UI.
      const std::size_t pixel_count = static_cast<std::size_t>(color->width) * static_cast<std::size_t>(color->height);
      rgb_data.resize(pixel_count * 3);
      const std::uint8_t *src = color->data;
      for (std::size_t i = 0; i < pixel_count; ++i) {
        rgb_data[i * 3 + 0] = src[i * 4 + 2];
        rgb_data[i * 3 + 1] = src[i * 4 + 1];
        rgb_data[i * 3 + 2] = src[i * 4 + 0];
      }
    }

    if (frames.count(libfreenect2::Frame::Depth) > 0) {
      auto *depth = frames[libfreenect2::Frame::Depth];
      depth_w = depth->width;
      depth_h = depth->height;
      depth_ts = depth->timestamp;
      const std::size_t pixel_count = static_cast<std::size_t>(depth->width) * static_cast<std::size_t>(depth->height);
      depth_data.resize(pixel_count);
      const float *src = reinterpret_cast<const float *>(depth->data);
      for (std::size_t i = 0; i < pixel_count; ++i) {
        const float mm = src[i];
        depth_data[i] = static_cast<std::uint16_t>(std::max(0.0f, std::min(65535.0f, mm)));
      }
    }

    if (frames.count(libfreenect2::Frame::Ir) > 0) {
      auto *ir = frames[libfreenect2::Frame::Ir];
      ir_w = ir->width;
      ir_h = ir->height;
      ir_ts = ir->timestamp;
      const std::size_t pixel_count = static_cast<std::size_t>(ir->width) * static_cast<std::size_t>(ir->height);
      ir_data.resize(pixel_count);
      const float *src = reinterpret_cast<const float *>(ir->data);
      for (std::size_t i = 0; i < pixel_count; ++i) {
        const float v = src[i] / 65535.0f;
        ir_data[i] = static_cast<std::uint8_t>(std::max(0.0f, std::min(255.0f, v * 255.0f)));
      }
    }

    // Keep every stream from this synchronized capture. Preview chooses one
    // stream below, while the scanner reads the depth-aligned color and
    // undistorted depth buffers.
    FrameData next_frame;
    if (!rgb_data.empty() && rgb_w > 0 && rgb_h > 0) {
      next_frame.rgb = std::move(rgb_data);
      next_frame.rgb_width = rgb_w;
      next_frame.rgb_height = rgb_h;
    }
    if (!depth_data.empty() && depth_w > 0 && depth_h > 0) {
      next_frame.depth = std::move(depth_data);
      next_frame.depth_width = depth_w;
      next_frame.depth_height = depth_h;
    }
    if (!ir_data.empty() && ir_w > 0 && ir_h > 0) {
      next_frame.ir = std::move(ir_data);
      next_frame.ir_width = ir_w;
      next_frame.ir_height = ir_h;
    }

    if (registration_ && frames.count(libfreenect2::Frame::Depth) > 0) {
      auto *color = frames.count(libfreenect2::Frame::Color) > 0 ? frames[libfreenect2::Frame::Color] : nullptr;
      auto *depth = frames[libfreenect2::Frame::Depth];
      if (color != nullptr) {
        libfreenect2::Frame undistorted(512, 424, 4);
        libfreenect2::Frame registered(512, 424, 4);
        registration_->apply(color, depth, &undistorted, &registered, true);
        const std::size_t depth_pixels = 512u * 424u;
        next_frame.scan_width = 512;
        next_frame.scan_height = 424;
        next_frame.scan_depth.resize(depth_pixels);
        const float *undistorted_data = reinterpret_cast<const float *>(undistorted.data);
        for (std::size_t i = 0; i < depth_pixels; ++i) {
          const float mm = undistorted_data[i];
          next_frame.scan_depth[i] = static_cast<std::uint16_t>(std::max(0.0f, std::min(65535.0f, mm)));
        }
        next_frame.scan_rgb.resize(depth_pixels * 3);
        const std::uint8_t *registered_data = registered.data;
        for (std::size_t i = 0; i < depth_pixels; ++i) {
          next_frame.scan_rgb[i * 3 + 0] = registered_data[i * 4 + 2];
          next_frame.scan_rgb[i * 3 + 1] = registered_data[i * 4 + 1];
          next_frame.scan_rgb[i * 3 + 2] = registered_data[i * 4 + 0];
        }
      }
    }

    bool assigned = false;
    if (selected_stream == StreamKind::kRgb && !next_frame.rgb.empty()) {
      next_frame.width = next_frame.rgb_width;
      next_frame.height = next_frame.rgb_height;
      next_frame.timestamp = rgb_ts;
      assigned = true;
    } else if (selected_stream == StreamKind::kIr && !next_frame.ir.empty()) {
      next_frame.width = next_frame.ir_width;
      next_frame.height = next_frame.ir_height;
      next_frame.timestamp = ir_ts;
      assigned = true;
    } else if (selected_stream == StreamKind::kDepth && !next_frame.depth.empty()) {
      next_frame.width = next_frame.depth_width;
      next_frame.height = next_frame.depth_height;
      next_frame.timestamp = depth_ts;
      assigned = true;
    }
    if (!assigned) {
      if (!next_frame.rgb.empty()) {
        next_frame.width = next_frame.rgb_width;
        next_frame.height = next_frame.rgb_height;
        next_frame.timestamp = rgb_ts;
        assigned = true;
      } else if (!next_frame.ir.empty()) {
        next_frame.width = next_frame.ir_width;
        next_frame.height = next_frame.ir_height;
        next_frame.timestamp = ir_ts;
        assigned = true;
      } else if (!next_frame.depth.empty()) {
        next_frame.width = next_frame.depth_width;
        next_frame.height = next_frame.depth_height;
        next_frame.timestamp = depth_ts;
        assigned = true;
      }
    }

    if (assigned) {
      std::lock_guard<std::mutex> lock(frame_mutex_);
      frame_ = std::move(next_frame);
      has_new_frame_ = true;
    }

    listener_.release(frames);
    return assigned;
  }

  bool getFrame(FrameData &out_frame) override {
    std::lock_guard<std::mutex> lock(frame_mutex_);
    if (!has_new_frame_) {
      return false;
    }
    out_frame = frame_;
    has_new_frame_ = false;
    return true;
  }

  bool supportsDepth() const override {
    return true;
  }

  bool supportsIr() const override {
    return true;
  }

  void setStreamKind(StreamKind kind) override {
    std::lock_guard<std::mutex> lock(frame_mutex_);
    selected_stream_ = kind;
  }

  StreamKind streamKind() const override {
    std::lock_guard<std::mutex> lock(frame_mutex_);
    return selected_stream_;
  }

  void setTilt(int) override {}
  void setLed(int) override {}

 private:
  libfreenect2::Freenect2 *ctx_ = nullptr;
  std::string serial_;
  libfreenect2::Freenect2Device *dev_ = nullptr;
  libfreenect2::SyncMultiFrameListener listener_;

  mutable std::mutex frame_mutex_;
  FrameData frame_;
  bool has_new_frame_ = false;
  bool running_ = false;
  StreamKind selected_stream_ = StreamKind::kRgb;
  std::unique_ptr<libfreenect2::Registration> registration_;
};

class FreenectV2Backend final : public KinectBackend {
 public:
  FreenectV2Backend() {
    libfreenect2::setGlobalLogger(libfreenect2::createConsoleLogger(libfreenect2::Logger::Warning));
  }

  std::string name() const override {
    return "libfreenect2 (Kinect v2)";
  }

  KinectGeneration generation() const override {
    return KinectGeneration::kV2;
  }

  ProbeResult probe() override {
    const int count = ctx_.enumerateDevices();
    if (count <= 0) {
      return {false, "No Kinect v2 devices found."};
    }
    return {true, std::to_string(count) + " Kinect v2 device(s) detected."};
  }

  std::vector<DeviceInfo> listDevices() override {
    std::vector<DeviceInfo> devices;
    const int count = ctx_.enumerateDevices();
    for (int i = 0; i < count; ++i) {
      DeviceInfo info;
      info.generation = KinectGeneration::kV2;
      info.serial = ctx_.getDeviceSerialNumber(i);
      info.name = "Kinect v2";
      devices.push_back(std::move(info));
    }
    return devices;
  }

  std::unique_ptr<KinectDevice> openDevice(const std::string &serial) override {
    if (serial.empty()) {
      return nullptr;
    }
    auto device = std::make_unique<FreenectV2Device>(&ctx_, serial);
    if (!device->open()) {
      return nullptr;
    }
    return device;
  }

  PreviewResult preview(std::chrono::seconds duration) override {
    PreviewResult result;
    const auto devices = listDevices();
    if (devices.empty()) {
      result.detail = "No Kinect v2 device available for preview.";
      return result;
    }
    auto device = openDevice(devices[0].serial);
    if (!device || !device->start()) {
      result.detail = "Could not start Kinect v2 preview.";
      return result;
    }
    const auto end = std::chrono::steady_clock::now() + duration;
    while (std::chrono::steady_clock::now() < end) {
      if (device->update()) {
        FrameData frame;
        if (device->getFrame(frame)) {
          if (!frame.rgb.empty()) {
            ++result.color_frames;
          }
          if (!frame.depth.empty()) {
            ++result.depth_frames;
          }
        }
      }
    }
    device->stop();
    result.success = (result.color_frames + result.depth_frames) > 0;
    result.detail = result.success ? "Preview captured." : "No frames captured.";
    return result;
  }

 private:
  libfreenect2::Freenect2 ctx_;
};

#else

class FreenectV2Backend final : public KinectBackend {
 public:
  std::string name() const override {
    return "libfreenect2 (Kinect v2)";
  }

  KinectGeneration generation() const override {
    return KinectGeneration::kV2;
  }

  ProbeResult probe() override {
    return {false, "libfreenect2 is not available in this build."};
  }

  std::vector<DeviceInfo> listDevices() override {
    return {};
  }

  std::unique_ptr<KinectDevice> openDevice(const std::string &) override {
    return nullptr;
  }

  PreviewResult preview(std::chrono::seconds) override {
    return {false, "Kinect v2 preview unavailable.", 0, 0};
  }
};

#endif

}  // namespace

std::unique_ptr<KinectBackend> CreateKinectV2Backend() {
  return std::make_unique<FreenectV2Backend>();
}
