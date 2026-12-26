// Star tracker application for the AX7010 (Linux, run as root).
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <stdexcept>
#include <string>
#include <vector>

#include "board_check.h"
#include "bringup.h"
#include "star_tracker.h"

static volatile std::sig_atomic_t g_stop = 0;

static void usage() {
    std::puts(
        "star_tracker_ps [options]\n"
        "  --fov DEG          horizontal field of view (default 12)\n"
        "  --fov-search       measure the field of view from the first frame that solves\n"
        "  --exposure MS      sensor exposure (default 100, up to about 1000)\n"
        "  --gain G           sensor analog gain 1..4 (default 4)\n"
        "  --threshold N      detection threshold in gray levels (default 20)\n"
        "  --morph 0|1        3x3 opening of the mask (default 0, keeps faint stars)\n"
        "  --mirror           the optics mirror the image\n"
        "  --fallback         when the FPGA tetrads fail, try the full software search (can take seconds)\n"
        "  --frames N         stop after N frames (default: run until Ctrl+C)\n"
        "  --stars            print the star list of every frame\n"
        "  --image FILE.pgm   send a 752x480 8-bit PGM through the FPGA instead of using the camera\n"
        "  --base ADDR        AXI base address (default 0x43C00000)\n"
        "board bring-up:\n"
        "  --selftest         rendered star fields through the PL, no camera needed\n"
        "  --camtest          checks the camera wiring: I2C, pixel clock, sync, each data line\n"
        "  --snapshot F.pgm   save a camera picture (120 frames, keep the scene still)\n"
        "  --focus            print a sharpness reading until Ctrl+C\n"
        "  --set-fclk         set the PL clock to 100 MHz (bitstream loaded over JTAG into a running Linux)");
}

static std::vector<uint8_t> load_pgm(const std::string &path, int width, int height) {
    std::ifstream file(path, std::ios::binary);
    std::string magic, token;
    int header[3], n = 0;
    file >> magic;
    while (n < 3 && file >> token) {
        if (token[0] == '#') { std::getline(file, token); continue; }
        header[n++] = std::atoi(token.c_str());
    }
    file.get();
    if (!file || magic != "P5" || n != 3 || header[0] != width || header[1] != height || header[2] != 255)
        throw std::runtime_error(path + ": need a binary 8-bit PGM of " + std::to_string(width) + "x" + std::to_string(height));
    std::vector<uint8_t> pixels((size_t)width * height);
    if (!file.read(reinterpret_cast<char *>(pixels.data()), (std::streamsize)pixels.size()))
        throw std::runtime_error(path + ": file is too short");
    return pixels;
}

int main(int argc, char **argv) {
    Settings settings;
    bool fov_search = false, print_stars = false;
    long max_frames = 0;
    uint32_t base = 0x43C00000;
    std::string image, snapshot;
    bool selftest = false, camtest = false, focus = false, set_fclk = false;
    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        auto value = [&]() -> const char * {
            if (i + 1 >= argc) { std::fprintf(stderr, "%s needs a value\n", a.c_str()); std::exit(2); }
            return argv[++i];
        };
        if (a == "--fov") settings.fov_deg = std::strtof(value(), nullptr);
        else if (a == "--fov-search") fov_search = true;
        else if (a == "--exposure") settings.exposure_ms = std::strtof(value(), nullptr);
        else if (a == "--gain") settings.gain = std::strtof(value(), nullptr);
        else if (a == "--threshold") settings.threshold = std::atoi(value());
        else if (a == "--morph") settings.morph = std::atoi(value()) != 0;
        else if (a == "--mirror") settings.mirror_x = true;
        else if (a == "--fallback") settings.fallback = true;
        else if (a == "--frames") max_frames = std::atol(value());
        else if (a == "--stars") print_stars = true;
        else if (a == "--image") image = value();
        else if (a == "--selftest") selftest = true;
        else if (a == "--camtest") camtest = true;
        else if (a == "--snapshot") snapshot = value();
        else if (a == "--focus") focus = true;
        else if (a == "--set-fclk") set_fclk = true;
        else if (a == "--base") base = (uint32_t)std::strtoul(value(), nullptr, 0);
        else { usage(); return a == "--help" || a == "-h" ? 0 : 2; }
    }
    std::signal(SIGINT, [](int) { g_stop = 1; });
    std::signal(SIGTERM, [](int) { g_stop = 1; });
    std::setvbuf(stdout, nullptr, _IOLBF, 0);

    try {
        check_board(set_fclk);
        DevMemIo io(base);
        StarTracker tracker(io, settings);
        tracker.configure();
        if (selftest) return run_selftest(tracker, io, settings.fov_deg) ? 0 : 1;
        if (camtest || focus || !snapshot.empty()) {
            tracker.start_camera();
            int result = 0;
            if (camtest) result = run_camtest(tracker, io) ? 0 : 1;
            if (!snapshot.empty()) save_snapshot(tracker, snapshot);
            while (focus && !g_stop) print_focus(tracker);
            tracker.stop();
            return result;
        }
        if (image.empty()) {
            tracker.start_camera();
        } else {
            std::vector<uint8_t> pixels = load_pgm(image, tracker.width(), tracker.height());
            tracker.start_injection();
            tracker.inject_image(pixels.data());
            max_frames = 1;
        }

        using Clock = std::chrono::steady_clock;
        auto last_packet = Clock::now();
        long frames = 0, solved = 0;
        while (!g_stop && (max_frames == 0 || frames < max_frames)) {
            StarPacket packet;
            if (!tracker.poll_packet(packet)) {
                if (Clock::now() - last_packet > std::chrono::seconds(5)) {
                    std::fprintf(stderr, "no frames for 5 s: %s\n", tracker.camera_status().c_str());
                    if (!image.empty()) return 1;
                    last_packet = Clock::now();
                }
                io.sleep_us(500);
                continue;
            }
            ++frames;
            if (frames == 1) std::fprintf(stderr, "%s\n", tracker.camera_status().c_str());
            if (print_stars)
                for (int i = 0; i < packet.star_count; ++i)
                    std::printf("  star %2d  x %8.3f  y %8.3f  b %u\n", i, packet.stars[i].x, packet.stars[i].y,
                                (unsigned)packet.stars[i].brightness);
            if (fov_search) {
                float fov = 0;
                if (tracker.calibrate_fov(packet, fov)) {
                    std::printf("field of view %.3f deg\n", fov);
                    fov_search = false;
                }
            }
            auto t0 = Clock::now();
            Attitude a;
            bool ok = !fov_search && tracker.solve(packet, a);
            double ms = std::chrono::duration<double, std::milli>(Clock::now() - t0).count();
            solved += ok;
            std::printf("frame %5u  t %10.3f s  stars %2d/%-3d  ", packet.frame, packet.time_us * 1e-6, packet.star_count,
                        packet.component_count);
            if (ok)
                std::printf("RA %9.4f  DEC %8.4f  ROLL %9.4f  match %d  err %d\"  %.1f ms%s", a.ra_deg, a.dec_deg, a.roll_deg,
                            a.matched, a.mean_residual_arcsec, ms, a.used_fallback ? "  (software search)" : "");
            else
                std::printf("no solution  %.1f ms", ms);
            std::printf("%s%s\n", packet.label_overflow ? "  LABEL OVERFLOW" : "", packet.fifo_overflow ? "  FIFO OVERFLOW" : "");
            last_packet = Clock::now();
        }
        tracker.stop();
        std::fprintf(stderr, "%ld of %ld frames solved\n", solved, frames);
        return !image.empty() && solved == 0;
    } catch (const std::exception &e) {
        std::fprintf(stderr, "error: %s\n", e.what());
        return 1;
    }
}
