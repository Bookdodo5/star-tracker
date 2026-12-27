#include "bringup.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <stdexcept>

#include "sky.h"

bool run_selftest(StarTracker &tracker, RegIo &io, float fov_deg) {
    const int w = tracker.width(), h = tracker.height();
    std::mt19937 rng(2024);
    std::vector<uint8_t> rows(4 * w);
    int good = 0, tested = 0;
    for (int i = 0; tested < 5 && i < 50; ++i) {
        SkyTruth truth;
        std::vector<uint8_t> image = render_sky(rng, w, h, fov_deg, truth);
        if (truth.stars < 12) continue;                    // nearly empty field: not a test of the hardware
        ++tested;
        int row = i * 97 % (h - 4);
        tracker.start_injection();
        tracker.snapshot_begin(row);
        tracker.inject_image(image.data());
        StarPacket packet;
        int tries = 0;
        while (!tracker.poll_packet(packet) && ++tries < 1000) io.sleep_us(100);
        if (tries >= 1000) { std::printf("field %d: no packet from the PL\n", tested); tracker.stop(); continue; }
        bool pixels = !tracker.snapshot_busy();
        if (pixels) { tracker.snapshot_read(rows.data()); pixels = !std::memcmp(rows.data(), &image[(size_t)row * w], rows.size()); }
        tracker.stop();
        Attitude a{};
        bool solved = tracker.solve(packet, a);
        double error = solved ? separation_deg(a.ra_deg, a.dec_deg, truth.ra_deg, truth.dec_deg) : 0;
        bool ok = pixels && solved && error < 0.02;
        good += ok;
        std::printf("field %d: RA %8.3f DEC %7.3f  %2d stars  ", tested, truth.ra_deg, truth.dec_deg, packet.star_count);
        if (solved) std::printf("solved, %.4f deg off", error); else std::printf("not solved");
        std::printf("%s  %s\n", pixels ? "" : ", PIXELS DIFFER", ok ? "ok" : "FAILED");
    }
    std::printf("self test: %s (%d of %d)\n", good == tested ? "PASS" : "FAIL", good, tested);
    return tested > 0 && good == tested;
}

bool run_camtest(StarTracker &tracker, RegIo &io) {
    const int w = tracker.width();
    std::vector<uint8_t> rows(4 * w);
    tracker.snapshot(0, rows.data());                      // proves that frames arrive
    std::puts(tracker.camera_status().c_str());
    uint32_t dim = io.read(reg::CAMDIM);
    bool ok = (int)(dim & 0x7FF) == w && (int)(dim >> 16 & 0x7FF) == tracker.height();
    if (!ok) std::printf("frame size should be %d x %d: check PCLK, HREF (LINE_VALID) and VSYNC (FRAME_VALID)\n", w, tracker.height());

    // value of every line when the sensor sends `value`: 0, 1, or -1 if it toggles
    auto lines = [&](int value, int state[8]) {
        tracker.camera_constant(value);
        for (int i = 0; i < 3; ++i) tracker.snapshot(200 % (tracker.height() - 4), rows.data());   // the third is surely new
        for (int b = 0; b < 8; ++b) {
            size_t ones = 0;
            for (uint8_t p : rows) ones += p >> b & 1;
            state[b] = ones > rows.size() * 99 / 100 ? 1 : ones < rows.size() / 100 ? 0 : -1;
        }
    };
    int sent[8][8], idle[8], full[8];
    lines(0x00, idle);
    lines(0xFF, full);
    for (int b = 0; b < 8; ++b) lines(1 << b, sent[b]);
    tracker.camera_constant(-1);
    for (int b = 0; b < 8; ++b) {                          // b: input pin of the board
        std::printf("D%d: ", b);
        if (idle[b] != 0 || full[b] != 1) {
            std::printf(idle[b] == 1 && full[b] == 1 ? "stuck at 1\n" : idle[b] == 0 && full[b] == 0 ? "stuck at 0\n" : "unstable or wrong\n");
            ok = false;
            continue;
        }
        std::string from;
        for (int s = 0; s < 8; ++s) if (sent[s][b] != 0) from += " " + std::to_string(s);
        bool good = from == " " + std::to_string(b);
        if (good) std::puts("ok"); else std::printf("receives sensor bit(s)%s\n", from.empty() ? " none" : from.c_str());
        ok &= good;
    }
    std::printf("camera test: %s\n", ok ? "PASS" : "FAIL");
    return ok;
}

void save_snapshot(StarTracker &tracker, const std::string &path) {
    const int w = tracker.width(), h = tracker.height();
    std::vector<uint8_t> image((size_t)w * h);
    std::vector<uint8_t> skip(4 * w);
    tracker.snapshot(0, skip.data());                      // the first frame after a start may still have the old exposure
    for (int y = 0; y + 4 <= h; y += 4) {
        tracker.snapshot(y, &image[(size_t)y * w]);
        std::fprintf(stderr, "\r%d of %d rows", y + 4, h);
    }
    std::fputc('\n', stderr);
    std::ofstream file(path, std::ios::binary);
    file << "P5\n" << w << " " << h << "\n255\n";
    file.write(reinterpret_cast<const char *>(image.data()), (std::streamsize)image.size());
    if (!file.flush()) throw std::runtime_error("cannot write " + path);
    auto range = std::minmax_element(image.begin(), image.end());
    double sum = 0;
    for (uint8_t p : image) sum += p;
    std::printf("%s: darkest %d, mean %.1f, brightest %d\n", path.c_str(), *range.first, sum / image.size(), *range.second);
}

void print_focus(StarTracker &tracker) {
    const int w = tracker.width();
    std::vector<uint8_t> rows(4 * w);
    tracker.snapshot(tracker.height() / 2 - 2, rows.data());
    double mean = 0, edges = 0;
    for (uint8_t p : rows) mean += p;
    mean /= rows.size();
    for (int y = 0; y < 4; ++y)
        for (int x = 0; x + 1 < w; ++x) { double d = (double)rows[y * w + x + 1] - rows[y * w + x]; edges += d * d; }
    std::printf("sharpness %8.2f  mean %5.1f  brightest %3d\n", edges / rows.size(), mean, *std::max_element(rows.begin(), rows.end()));
}
