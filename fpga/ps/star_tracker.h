// PS side of the star tracker: sets up the MT9V034 and the PL detector, reads the fixed-length star packet over
// AXI4-Lite and identifies the field with the C solver in identifier/.
#pragma once
#include <cstdint>
#include <string>

#include "reg_io.h"

extern "C" {
#include "identify_tetra.h"
#include "star_types.h"
}

// Register map, see fpga/rtl/st_axil.v
namespace reg {
constexpr uint32_t ID = 0x000, GEOM = 0x004, CTRL = 0x008, STATUS = 0x00C, THRESH = 0x010, AREA = 0x014, FOCAL = 0x018,
                   CENTER = 0x01C, RADIUS = 0x020, LOCK = 0x024, FRAMES = 0x028, DROPPED = 0x02C, I2C = 0x030,
                   PIXCLK = 0x034, CAMDIM = 0x038, INJECT = 0x03C, SNAP = 0x040, PACKET = 0x100, SNAP_ROWS = 0x400;
constexpr uint32_t ID_VALUE = 0x5354524B;
constexpr uint32_t CTRL_RUN = 1, CTRL_MORPH = 2, CTRL_IRQ = 4, CTRL_CAM_ON = 8, CTRL_INJECT = 16;
constexpr uint32_t SNAP_BUSY = 1u << 31;
constexpr uint32_t ST_NEW = 1, ST_OVF = 2, ST_I2C_BUSY = 4, ST_I2C_NACK = 8, ST_INJ_READY = 16;
}  // namespace reg

constexpr int PACKET_WORDS = 64;
constexpr int PACKET_STARS = 20;
constexpr int PACKET_TETRADS = 10;

struct PacketStar {
    float x, y;                 // pixels, centre of the first pixel = 0
    uint32_t brightness;        // summed gray level
};

struct StarPacket {
    uint16_t frame = 0;
    uint32_t time_us = 0;       // PL time of the frame's first pixel
    int star_count = 0;
    int tetrad_count = 0;
    int component_count = 0;    // blobs that passed the area filter (may exceed 20)
    bool label_overflow = false, fifo_overflow = false;
    PacketStar stars[PACKET_STARS] = {};
    TetraSeed tetrads[PACKET_TETRADS] = {};
};

struct Settings {
    float fov_deg = 12.0f;      // horizontal field of view of the full sensor width
    int threshold = 20;         // gray levels, same meaning as in centroid_extract.cpp
    int area_min = 4, area_max = 500;
    bool morph = false;         // 3x3 opening; off keeps faint 1-2 px stars
    float neighbour_radius_deg = 6.6443f;   // db_meta.json radius_deg
    bool mirror_x = false;      // set when the optics mirror the image (odd number of mirrors)
    bool fallback = false;      // full software search when the FPGA tetrads do not solve; blocks for seconds
    float exposure_ms = 100.0f;
    float gain = 4.0f;          // sensor analog gain, 1..4
};

struct Attitude {
    double ra_deg, dec_deg, roll_deg;
    double qw, qx, qy, qz;      // catalog -> camera
    int matched;
    int mean_residual_arcsec;
    bool used_fallback;
};

class StarTracker {
public:
    StarTracker(RegIo &io, const Settings &settings);

    // Checks the PL id and writes the detector settings. Throws std::runtime_error on a wrong bitstream.
    void configure();
    // Resets the sensor, finds it on I2C, writes and verifies its registers. Throws std::runtime_error.
    void start_camera();
    // Uses images sent with inject_image() instead of the camera.
    void start_injection();
    void inject_image(const uint8_t *gray);     // width() * height() bytes
    void stop();

    // Fetches a packet if a new one is ready. Returns false when there is none.
    bool poll_packet(StarPacket &packet);
    // Identifies the stars of a packet.
    bool solve(const StarPacket &packet, Attitude &attitude);
    // Finds the field of view from one packet (slow, once per lens) and uses it from then on.
    bool calibrate_fov(const StarPacket &packet, float &fov_deg);

    // Copies four picture rows (4 * width() bytes) of the next frame. first_row <= height() - 4.
    void snapshot_begin(int first_row);
    bool snapshot_busy();
    void snapshot_read(uint8_t *rows);
    // The same, waiting for the camera. A whole picture needs height() / 4 frames, so the scene must not move.
    void snapshot(int first_row, uint8_t *rows);
    // Makes the sensor send one constant value (0..255 on D7..D0); negative returns to the picture.
    void camera_constant(int value);

    int width() const { return width_; }
    int height() const { return height_; }
    std::string camera_status();

    static bool decode_packet(const uint32_t words[PACKET_WORDS], StarPacket &packet);

private:
    void write_optics();
    uint16_t cam_read(uint8_t reg_address);
    void cam_write(uint8_t reg_address, uint16_t value, bool verify);
    bool i2c(uint32_t command, uint16_t *data);
    void to_observed(const StarPacket &packet, ObservedStar *observed) const;

    RegIo &io_;
    Settings cfg_;
    int width_ = 0, height_ = 0;
    float focal_px_ = 0.0f;
    uint8_t cam_address_ = 0;
    float frame_ms_ = 0.0f;     // expected time between camera frames
    uint32_t ctrl_ = 0;
    int last_frame_ = -1;
};
