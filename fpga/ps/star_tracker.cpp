#include "star_tracker.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <stdexcept>

extern "C" {
#include "star_math.h"
}

static constexpr double PI = 3.14159265358979323846;
static constexpr double RAD_TO_DEG = 180.0 / PI;

// ---------------------------------------------------------------- attitude output, same convention as live_identify.cpp

static void rotation_to_attitude(const float r[3][3], Attitude &a) {
    double bx = r[2][0], by = r[2][1], bz = r[2][2];
    double norm = std::sqrt(bx * bx + by * by + bz * bz);
    bx /= norm; by /= norm; bz /= norm;
    double ra = std::atan2(by, bx), dec = std::asin(std::clamp(bz, -1.0, 1.0));
    double ex = -std::sin(ra), ey = std::cos(ra);
    double nx = -std::sin(dec) * std::cos(ra), ny = -std::sin(dec) * std::sin(ra), nz = std::cos(dec);
    a.roll_deg = std::atan2(r[1][0] * ex + r[1][1] * ey, r[1][0] * nx + r[1][1] * ny + r[1][2] * nz) * RAD_TO_DEG;
    a.ra_deg = ra * RAD_TO_DEG + (ra < 0 ? 360.0 : 0.0);
    a.dec_deg = dec * RAD_TO_DEG;

    double m00 = r[0][0], m11 = r[1][1], m22 = r[2][2], trace = m00 + m11 + m22, s;
    if (trace > 0) {
        s = std::sqrt(trace + 1.0) * 2;
        a.qw = s / 4; a.qx = (r[2][1] - r[1][2]) / s; a.qy = (r[0][2] - r[2][0]) / s; a.qz = (r[1][0] - r[0][1]) / s;
    } else if (m00 > m11 && m00 > m22) {
        s = std::sqrt(1.0 + m00 - m11 - m22) * 2;
        a.qw = (r[2][1] - r[1][2]) / s; a.qx = s / 4; a.qy = (r[0][1] + r[1][0]) / s; a.qz = (r[0][2] + r[2][0]) / s;
    } else if (m11 > m22) {
        s = std::sqrt(1.0 + m11 - m00 - m22) * 2;
        a.qw = (r[0][2] - r[2][0]) / s; a.qx = (r[0][1] + r[1][0]) / s; a.qy = s / 4; a.qz = (r[1][2] + r[2][1]) / s;
    } else {
        s = std::sqrt(1.0 + m22 - m00 - m11) * 2;
        a.qw = (r[1][0] - r[0][1]) / s; a.qx = (r[0][2] + r[2][0]) / s; a.qy = (r[1][2] + r[2][1]) / s; a.qz = s / 4;
    }
}

// ---------------------------------------------------------------- PL setup

StarTracker::StarTracker(RegIo &io, const Settings &settings) : io_(io), cfg_(settings) {}

void StarTracker::configure() {
    uint32_t id = io_.read(reg::ID);
    if (id != reg::ID_VALUE) {
        char text[96];
        std::snprintf(text, sizeof text, "PL id is 0x%08X, expected 0x%08X: wrong bitstream?", (unsigned)id,
                      (unsigned)reg::ID_VALUE);
        throw std::runtime_error(text);
    }
    uint32_t geometry = io_.read(reg::GEOM);
    width_ = geometry & 0xFFFF;
    height_ = geometry >> 16;
    if (!(cfg_.fov_deg > 0.5f && cfg_.fov_deg < 90.0f)) throw std::runtime_error("field of view must be 0.5 to 90 degrees");
    focal_px_ = static_cast<float>(width_ * 0.5 / std::tan(cfg_.fov_deg * PI / 360.0));

    ctrl_ = 0;
    io_.write(reg::CTRL, 0);
    io_.write(reg::LOCK, 0);
    io_.write(reg::THRESH, std::clamp(cfg_.threshold, 1, 255));
    io_.write(reg::AREA, (uint32_t)std::clamp(cfg_.area_max, 1, 511) << 16 | (uint32_t)std::clamp(cfg_.area_min, 1, 511));
    write_optics();
    io_.write(reg::STATUS, reg::ST_NEW | reg::ST_OVF);
}

void StarTracker::write_optics() {
    long focal = std::lround(focal_px_ * 64.0);
    if (focal >= 1 << 20) throw std::runtime_error("field of view too small for the PL focal length register");
    io_.write(reg::FOCAL, (uint32_t)focal);
    io_.write(reg::CENTER, (uint32_t)((height_ - 1) * 32) << 16 | (uint32_t)((width_ - 1) * 32));
    io_.write(reg::RADIUS, (uint32_t)std::lround(cfg_.neighbour_radius_deg / RAD_TO_DEG * (1 << 26)));
}

void StarTracker::start_injection() {
    ctrl_ = reg::CTRL_INJECT | (cfg_.morph ? reg::CTRL_MORPH : 0);
    io_.write(reg::CTRL, ctrl_);
    ctrl_ |= reg::CTRL_RUN;
    io_.write(reg::CTRL, ctrl_);
}

void StarTracker::inject_image(const uint8_t *gray) {
    for (int i = 0; i < width_ * height_; i += 4) {
        for (int tries = 0; !(io_.read(reg::STATUS) & reg::ST_INJ_READY); ++tries) {
            if (tries > 1000000) throw std::runtime_error("PL does not accept test pixels");
        }
        io_.write(reg::INJECT, (uint32_t)gray[i] | (uint32_t)gray[i + 1] << 8 | (uint32_t)gray[i + 2] << 16 |
                                   (uint32_t)gray[i + 3] << 24);
    }
}

void StarTracker::stop() {
    ctrl_ &= ~reg::CTRL_RUN;
    io_.write(reg::CTRL, ctrl_);
}

// ---------------------------------------------------------------- MT9V034

bool StarTracker::i2c(uint32_t command, uint16_t *data) {
    io_.write(reg::I2C, command);
    for (int tries = 0; tries < 1000; ++tries) {      // one transfer takes about 0.5 ms
        uint32_t status = io_.read(reg::STATUS);
        if (!(status & reg::ST_I2C_BUSY)) {
            if (status & reg::ST_I2C_NACK) return false;
            if (data) *data = (uint16_t)io_.read(reg::I2C);
            return true;
        }
        io_.sleep_us(20);
    }
    return false;
}

uint16_t StarTracker::cam_read(uint8_t reg_address) {
    uint16_t value = 0;
    if (!i2c(1u << 31 | (uint32_t)cam_address_ << 24 | (uint32_t)reg_address << 16, &value))
        throw std::runtime_error("camera stopped answering on I2C");
    return value;
}

void StarTracker::cam_write(uint8_t reg_address, uint16_t value, bool verify) {
    if (!i2c((uint32_t)cam_address_ << 24 | (uint32_t)reg_address << 16 | value, nullptr))
        throw std::runtime_error("camera stopped answering on I2C");
    if (!verify) return;
    uint16_t back = cam_read(reg_address);
    if (back != value) {
        char text[96];
        std::snprintf(text, sizeof text, "camera register 0x%02X reads 0x%04X after writing 0x%04X", reg_address, back, value);
        throw std::runtime_error(text);
    }
}

void StarTracker::start_camera() {
    ctrl_ = cfg_.morph ? reg::CTRL_MORPH : 0;
    io_.write(reg::CTRL, ctrl_);                      // RESET_BAR low
    io_.sleep_us(1000);
    ctrl_ |= reg::CTRL_CAM_ON;
    io_.write(reg::CTRL, ctrl_);
    io_.sleep_us(1000);

    // the module's address straps are not documented, so try all four
    static const uint8_t addresses[] = {0x48, 0x4C, 0x58, 0x5C};
    cam_address_ = 0;
    for (uint8_t address : addresses) {
        uint16_t version = 0;
        if (i2c(1u << 31 | (uint32_t)address << 24, &version) && version == 0x1324) {
            cam_address_ = address;
            break;
        }
    }
    if (!cam_address_) throw std::runtime_error("no MT9V034 (chip id 0x1324) on the camera I2C bus");

    constexpr int H_BLANK = 94, V_BLANK = 45;
    cam_write(0x0C, 0x0001, false);                   // soft reset, clears itself
    io_.sleep_us(5000);
    io_.sleep_us(2500);                               // let the pixel clock measurement settle
    uint32_t khz = io_.read(reg::PIXCLK);
    if (khz < 10000 || khz > 30000)
        throw std::runtime_error("camera pixel clock is " + std::to_string(khz) + " kHz, expected 13000 to 27000");

    // one row lasts (width + H_BLANK) pixel clocks; the sensor stretches the frame for exposures longer than a frame
    long rows = std::lround(cfg_.exposure_ms * khz / (double)(width_ + H_BLANK));
    long gain = std::lround(cfg_.gain * 16.0f);
    frame_ms_ = (std::max<long>(rows, height_) + V_BLANK) * (float)(width_ + H_BLANK) / khz;
    cam_write(0x01, (uint16_t)(1 + (752 - width_) / 2), true);     // column start
    cam_write(0x02, (uint16_t)(4 + (480 - height_) / 2), true);    // row start
    cam_write(0x03, (uint16_t)height_, true);
    cam_write(0x04, (uint16_t)width_, true);
    cam_write(0x05, H_BLANK, true);
    cam_write(0x06, V_BLANK, true);
    cam_write(0x0D, 0x0300, true);                    // no binning, no flip
    cam_write(0xAF, 0x0000, true);                    // automatic exposure and gain off: a dark sky would confuse them
    cam_write(0x0B, (uint16_t)std::clamp(rows, 1L, 32765L), true); // exposure in rows
    cam_write(0x35, (uint16_t)std::clamp(gain, 16L, 64L), true);   // analog gain, 1/16 steps
    cam_write(0x7F, 0x0000, true);                    // test pattern off

    io_.write(reg::STATUS, reg::ST_NEW | reg::ST_OVF);
    ctrl_ |= reg::CTRL_RUN;
    io_.write(reg::CTRL, ctrl_);
}

std::string StarTracker::camera_status() {
    uint32_t dim = io_.read(reg::CAMDIM), status = io_.read(reg::STATUS);
    char text[160];
    std::snprintf(text, sizeof text, "camera 0x%02X, pixel clock %u kHz, frame %u x %u, packets %u, dropped %u%s", cam_address_,
                  (unsigned)io_.read(reg::PIXCLK), (unsigned)(dim & 0x7FF), (unsigned)(dim >> 16 & 0x7FF),
                  (unsigned)io_.read(reg::FRAMES), (unsigned)io_.read(reg::DROPPED),
                  status & reg::ST_OVF ? ", PIXEL FIFO OVERFLOW" : "");
    return text;
}

// ---------------------------------------------------------------- picture rows

void StarTracker::snapshot_begin(int first_row) { io_.write(reg::SNAP, (uint32_t)std::clamp(first_row, 0, height_ - 4)); }

bool StarTracker::snapshot_busy() { return io_.read(reg::SNAP) & reg::SNAP_BUSY; }

void StarTracker::snapshot_read(uint8_t *rows) {
    for (int i = 0; i < width_; ++i) {
        uint32_t v = io_.read(reg::SNAP_ROWS + 4 * i);
        for (int j = 0; j < 4; ++j) rows[4 * i + j] = (uint8_t)(v >> (8 * j));
    }
}

void StarTracker::snapshot(int first_row, uint8_t *rows) {
    snapshot_begin(first_row);
    for (int tries = (int)(frame_ms_ * 4 + 500); snapshot_busy(); --tries) {
        if (tries <= 0) throw std::runtime_error("no picture from the camera (" + camera_status() + ")");
        io_.sleep_us(1000);
    }
    snapshot_read(rows);
}

void StarTracker::camera_constant(int value) {
    // register 0x7F: bit 13 test pattern on, bit 10 use the data in bits 9:0; the board gets the upper 8 of the 10 bits
    cam_write(0x7F, value < 0 ? 0 : (uint16_t)(0x2400 | (value & 0xFF) << 2), true);
}

// ---------------------------------------------------------------- packets

bool StarTracker::decode_packet(const uint32_t w[PACKET_WORDS], StarPacket &p) {
    uint32_t sum = 0;
    for (int i = 0; i < PACKET_WORDS; ++i) if (i != 3) sum += w[i];
    if (w[0] >> 16 != 0xA57A || sum != w[3]) return false;
    p = StarPacket{};
    p.frame = (uint16_t)w[0];
    p.time_us = w[1];
    p.star_count = std::min<int>(w[2] & 0x1F, PACKET_STARS);
    p.tetrad_count = std::min<int>(w[2] >> 8 & 0xF, PACKET_TETRADS);
    p.label_overflow = w[2] >> 12 & 1;
    p.fifo_overflow = w[2] >> 13 & 1;
    p.component_count = (int)(w[2] >> 16);
    for (int i = 0; i < p.star_count; ++i) {
        const uint32_t *group = w + 4 + 3 * (i / 2);
        uint32_t position = group[i % 2], brightness = i % 2 ? group[2] >> 16 : group[2] & 0xFFFF;
        p.stars[i] = {(position & 0xFFFF) / 64.0f, (position >> 16) / 64.0f, brightness * 2};
    }
    for (int i = 0; i < p.tetrad_count; ++i) {
        const uint32_t *t = w + 34 + 3 * i;
        for (int j = 0; j < 4; ++j) p.tetrads[i].obs_ids[j] = (uint8_t)(t[0] >> (4 * j) & 0xF);
        p.tetrads[i].feature[0] = (uint16_t)(t[0] >> 16);
        p.tetrads[i].feature[1] = (uint16_t)t[1];
        p.tetrads[i].feature[2] = (uint16_t)(t[1] >> 16);
        p.tetrads[i].feature[3] = (uint16_t)t[2];
        p.tetrads[i].feature[4] = (uint16_t)(t[2] >> 16);
    }
    return true;
}

bool StarTracker::poll_packet(StarPacket &packet) {
    if (!(io_.read(reg::STATUS) & reg::ST_NEW)) return false;
    // clear the flag before reading, so a packet that arrives meanwhile is not missed
    io_.write(reg::STATUS, reg::ST_NEW);
    uint32_t words[PACKET_WORDS];
    io_.write(reg::LOCK, 1);
    for (int i = 0; i < PACKET_WORDS; ++i) words[i] = io_.read(reg::PACKET + 4 * i);
    io_.write(reg::LOCK, 0);
    if (!decode_packet(words, packet)) throw std::runtime_error("star packet failed its checksum");
    if (packet.frame == last_frame_) return false;    // the same packet, flagged twice
    last_frame_ = packet.frame;
    return true;
}

// ---------------------------------------------------------------- identification

void StarTracker::to_observed(const StarPacket &packet, ObservedStar *observed) const {
    float cx = (width_ - 1) * 0.5f, cy = (height_ - 1) * 0.5f;
    for (int i = 0; i < packet.star_count; ++i) {
        // same camera frame as pixel_to_unit_vector(), but keeping the sub-pixel part of the centroid
        float dx = cx - packet.stars[i].x;
        Vec3f v = normalize3({(cfg_.mirror_x ? -dx : dx) / focal_px_, (cy - packet.stars[i].y) / focal_px_, 1.0f});
        observed[i] = {v.x, v.y, v.z, packet.stars[i].brightness};
    }
}

bool StarTracker::solve(const StarPacket &packet, Attitude &attitude) {
    ObservedStar observed[MAX_OBS_STARS];
    to_observed(packet, observed);
    MatchResult result;
    attitude.used_fallback = false;
    bool ok = identify_tetra_seeded(observed, (uint8_t)packet.star_count, packet.tetrads, (uint8_t)packet.tetrad_count, &result);
    if (!ok && cfg_.fallback && packet.star_count >= 8) {   // the verifier needs 8 matches, fewer stars can never pass
        ok = identify_tetra(observed, (uint8_t)packet.star_count, &result);
        attitude.used_fallback = ok;
    }
    if (!ok) return false;
    rotation_to_attitude(result.catalog_to_observed, attitude);
    attitude.matched = result.count;
    attitude.mean_residual_arcsec = result.mean_residual_arcsec;
    return true;
}

bool StarTracker::calibrate_fov(const StarPacket &packet, float &fov_deg) {
    ObservedStar observed[MAX_OBS_STARS];
    to_observed(packet, observed);
    MatchResult result;
    if (packet.star_count < 8 || !identify_tetra_calibrate(observed, (uint8_t)packet.star_count, &result)) return false;
    focal_px_ *= result.focal_scale;
    write_optics();
    fov_deg = static_cast<float>(2.0 * std::atan(width_ * 0.5 / focal_px_) * RAD_TO_DEG);
    return true;
}
