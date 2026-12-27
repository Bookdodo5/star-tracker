// Test bench for the star tracker core. The real PS code (fpga/ps/star_tracker.cpp) drives the RTL.
//   tb pixels SEED N   random images, detector + embedding against reference models
//   tb software SEED N centroids against centroid_extract.cpp itself
//   tb camera          sensor bring-up over I2C, camera timing, lock, overflow, cut frames
//   tb stress          noise frames beyond the label memory between normal frames
//   tb bringup         --selftest, --camtest and snapshots, with good and bad camera wiring
//   tb sky SEED N      rendered catalog skies: attitude against truth and against the software pipeline
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

#include "../ps/bringup.h"
#include "../ps/sky.h"
#include "../ps/star_tracker.h"
#include "reference.h"
#include "sim_core.h"

extern "C" void extract_centroids(const uint8_t *, uint8_t *, uint8_t *, uint16_t *, uint16_t *, uint64_t *, int *, int, int, int);
extern "C" int identify_frame(const uint8_t *, int, int, float, double *, double *, double *, double *, double *, double *, double *, int);

static int checks = 0, failures = 0;
#define CHECK(c, ...) do { ++checks; if (!(c)) { if (++failures <= 20) { std::printf("FAIL %s:%d ", __FILE__, __LINE__); std::printf(__VA_ARGS__); std::puts(""); } } } while (0)

static StarPacket get(Sim &s, StarTracker &t, int max_us = 40000) {
    StarPacket p;
    for (int i = 0; i < max_us / 20; ++i) { if (t.poll_packet(p)) return p; s.sleep_us(20); }
    throw std::runtime_error("no packet");
}

// ---------------------------------------------------------------- embedding reference, in double precision
static void check_embedding(const StarPacket &p, double focal, double radius_deg) {
    int n = std::min(p.star_count, 16);
    static double ang[16][16];
    double lim = radius_deg * M_PI / 180;
    std::vector<int> nb[16];
    for (int i = 0; i < n; ++i) for (int j = i + 1; j < n; ++j) {
        double a[3] = {(W - 1) / 2. - p.stars[i].x, (H - 1) / 2. - p.stars[i].y, focal};
        double b[3] = {(W - 1) / 2. - p.stars[j].x, (H - 1) / 2. - p.stars[j].y, focal};
        double c[3] = {a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]};
        ang[i][j] = std::atan2(std::sqrt(c[0] * c[0] + c[1] * c[1] + c[2] * c[2]), a[0] * b[0] + a[1] * b[1] + a[2] * b[2]);
        if (std::fabs(ang[i][j] - lim) < 1e-6) return;                      // too close to call
        if (ang[i][j] <= lim && nb[i].size() < 4) nb[i].push_back(j);
    }
    static const int pick[4][3] = {{0, 1, 2}, {0, 1, 3}, {0, 2, 3}, {1, 2, 3}};
    int k = 0;
    for (int r = 0; r < 4; ++r) for (int a = 0; a < n && k < PACKET_TETRADS; ++a) {
        if ((int)nb[a].size() <= pick[r][2]) continue;
        int id[4] = {a, nb[a][pick[r][0]], nb[a][pick[r][1]], nb[a][pick[r][2]]};
        std::vector<double> e;
        for (int i = 0; i < 4; ++i) for (int j = i + 1; j < 4; ++j) e.push_back(ang[id[i]][id[j]]);
        std::sort(e.begin(), e.end());
        if (e[5] == 0) continue;
        CHECK(k < p.tetrad_count, "tetrad %d missing (%d stars)", k, p.star_count);
        for (int i = 0; i < 4; ++i) CHECK(p.tetrads[k].obs_ids[i] == id[i], "tetrad %d id %d", k, i);
        for (int i = 0; i < 5; ++i) {
            double want = e[i] / e[5] * 65535;
            CHECK(std::fabs(p.tetrads[k].feature[i] - want) <= 3, "tetrad %d feature %d is %d, want %.2f", k, i, p.tetrads[k].feature[i], want);
        }
        ++k;
    }
    CHECK(k == p.tetrad_count, "%d tetrads, want %d", p.tetrad_count, k);
}

static void check_stars(const StarPacket &p, const RefResult &r, const char *what) {
    CHECK(p.star_count == (int)r.stars.size(), "%s: %d stars, want %zu", what, p.star_count, r.stars.size());
    CHECK(p.component_count == r.components, "%s: %d components, want %d", what, p.component_count, r.components);
    for (int i = 0; i < std::min(p.star_count, (int)r.stars.size()); ++i) {
        const RefStar &s = r.stars[i];
        CHECK(p.stars[i].x * 64 == s.x64 && p.stars[i].y * 64 == s.y64 && p.stars[i].brightness == s.bright / 2 * 2,
              "%s: star %d (%.3f %.3f %u) want (%.3f %.3f %ld)", what, i, p.stars[i].x, p.stars[i].y, p.stars[i].brightness,
              s.x64 / 64., s.y64 / 64., s.bright);
    }
}

// ---------------------------------------------------------------- random pictures
static Image picture(std::mt19937 &g, int kind) {
    Image im(W * H);
    auto u = [&](int n) { return (int)(g() % n); };
    int base = u(60);
    switch (kind) {
    case 0: for (auto &v : im) v = u(256); break;                             // white noise
    case 1: for (auto &v : im) v = u(100) < 4 ? 255 : base; break;            // hot pixels
    case 2: { int s = 2 + u(6); for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x) im[y * W + x] = ((x / s + y / s) & 1) ? 230 : 10; break; }
    case 3: { int p = 6 + u(8); for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x)            // combs: many label merges
              im[y * W + x] = ((x % p) < 2 || (y % (3 * p)) < 2) && u(40) ? 200 : 0; break; }
    case 4: { for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x)          // rings and arcs
              im[y * W + x] = std::sin(std::hypot(x - W * .5, y - H * .3) * .7) > .3 && u(50) ? 220 : 5; break; }
    case 5: for (int i = 0; i < W * H; ++i) im[i] = (i * 7 / W + u(3)) & 255; break;
    default: {                                                                // stars, also on the borders
        for (auto &v : im) v = base + u(5);
        for (int k = 1 + u(kind == 6 ? 40 : 12); k--;) {
            double x = u(W * 10) / 10., y = u(H * 10) / 10., a = 40 + u(400), s = .6 + u(15) / 10.;
            if (u(5) == 0) x = u(2) ? 0 : W - 1;
            if (u(5) == 0) y = u(2) ? 0 : H - 1;
            for (int j = std::max(0, (int)y - 8); j < std::min(H, (int)y + 9); ++j)
                for (int i = std::max(0, (int)x - 8); i < std::min(W, (int)x + 9); ++i)
                    im[j * W + i] = std::min(255., im[j * W + i] + a * std::exp(-((i - x) * (i - x) + (j - y) * (j - y)) / (2 * s * s)));
        } }
    }
    return im;
}

static void test_pixels(int seed, int n) {
    Sim s; s.rng.seed(seed); std::mt19937 g(seed * 77 + 1);
    int stars = 0, tetrads = 0, over = 0;
    for (int k = 0; k < n; ++k) {
        Settings c;
        c.morph = g() & 1; c.threshold = (g() % 3 == 0) ? 1 + g() % 40 : 20;
        c.area_min = 1 + g() % 6; c.area_max = (g() & 1) ? 500 : 20 + g() % 490;
        c.fov_deg = 4 + g() % 40; c.neighbour_radius_deg = c.fov_deg * (0.2f + (g() % 10) / 10.f);
        StarTracker t(s, c); t.configure(); t.start_injection();
        // two pictures back to back without a restart: nothing may leak from one frame into the next
        for (int f = 0; f < 2; ++f) {
            int kind = g() % 9; Image im = picture(g, kind);
            t.inject_image(im.data());
            StarPacket p = get(s, t);
            std::string what = "image " + std::to_string(k) + " kind " + std::to_string(kind);
            RefResult r = reference(im, W, H, c.threshold, c.morph, c.area_min, c.area_max);
            CHECK(p.label_overflow == (r.labels > 1023), "%s: overflow flag %d, %d labels", what.c_str(), p.label_overflow, r.labels);
            if (r.labels > 1023) ++over; else check_stars(p, r, what.c_str());
            check_embedding(p, (float)(W * .5 / std::tan(c.fov_deg * M_PI / 360)), c.neighbour_radius_deg);
            stars += p.star_count; tetrads += p.tetrad_count;
        }
        t.stop();
    }
    std::printf("pixels %dx%d seed %d: %d images (%d beyond the label memory, all flagged), %d stars, %d tetrads\n", W, H, seed, 2 * n, over, stars, tetrads);
}

static void software(const Image &im, int morph, uint16_t *x, uint16_t *y, uint64_t *b, int *n) {
    static uint8_t rgb[W * H * 3], a[W * H], m[W * H];
    for (int i = 0; i < W * H * 3; ++i) rgb[i] = im[i / 3];
    extract_centroids(rgb, a, m, x, y, b, n, W, H, morph);
}

static void test_software(int seed, int n) {
    Sim s; s.rng.seed(seed); std::mt19937 g(seed * 131 + 5);
    int stars = 0;
    for (int k = 0; k < n; ++k) {
        Settings c; c.morph = k & 1;
        StarTracker t(s, c); t.configure(); t.start_injection();
        int kind = g() % 9; Image im = picture(g, kind);
        while (reference(im, W, H, c.threshold, c.morph, c.area_min, c.area_max).labels > 1023) kind = g() % 9, im = picture(g, kind);
        t.inject_image(im.data());
        StarPacket p = get(s, t);
        uint16_t x[20], y[20]; uint64_t b[20]; int m = 0;
        software(im, c.morph, x, y, b, &m);
        CHECK(p.star_count == m, "image %d kind %d: %d stars, software %d", k, kind, p.star_count, m);
        for (int i = 0; i < std::min(m, p.star_count); ++i)
            CHECK((int)p.stars[i].x == x[i] && (int)p.stars[i].y == y[i] && p.stars[i].brightness == b[i] / 2 * 2, "image %d kind %d star %d", k, kind, i);
        stars += m; t.stop();
    }
    std::printf("software %dx%d seed %d: %d images, %d stars identical to extract_centroids\n", W, H, seed, n, stars);
}

static void test_camera() {
    Sim s; std::mt19937 g(9);
    std::vector<Image> im; for (int i = 0; i < 12; ++i) im.push_back(picture(g, 6 + i % 3));
    s.cam_image = [&](int f) { return &im[f % 12]; };
    s.cam_on = true;
    Settings c; StarTracker t(s, c); t.configure();
    auto ref = [&](int f) { return reference(im[f % 12], W, H, c.threshold, c.morph, c.area_min, c.area_max); };
    s.cut_frame = -1;

    // wrong device: a clear error instead of a hang
    s.dev = 0x33;
    try { t.start_camera(); CHECK(false, "missing camera was not reported"); } catch (const std::exception &) { ++checks; }
    s.dev = 0x5C;
    // SCL shorted to ground: reported as not acknowledged, and the engine works again afterwards
    s.scl_stuck = true;
    try { t.start_camera(); CHECK(false, "dead I2C clock line was not reported"); } catch (const std::exception &) { ++checks; }
    s.scl_stuck = false;
    s.rise = 60;                                     // weak pull-ups: slower than half a bit of this bench's I2C clock
    t.start_camera();
    CHECK(s.regs[0x03] == H && s.regs[0x35] == 64, "sensor registers with slow I2C edges");
    s.rise = 0;
    t.start_camera();
    CHECK(s.regs[0x04] == W && s.regs[0x03] == H && s.regs[0xAF] == 0 && s.regs[0x35] == 64 && s.regs[0x05] == 94, "sensor registers");
    CHECK(std::abs((int)s.regs[0x0B] - (int)std::lround(100 * 26667. / (W + 94))) <= 4, "exposure rows %d", s.regs[0x0B]);
    std::puts(t.camera_status().c_str());
    // the first packet belongs to some whole frame, later ones follow without gaps
    StarPacket p = get(s, t); int f = s.cam_frame - 1;
    check_stars(p, ref(f), "camera frame");
    for (int i = 0; i < 2; ++i) { p = get(s, t); ++f; check_stars(p, ref(f), "camera frame"); CHECK(!p.fifo_overflow, "overflow"); }
    CHECK((s.read(reg::CAMDIM) & 0x7FF) == (unsigned)W && s.read(reg::CAMDIM) >> 16 == (unsigned)H, "measured frame size");
    int khz = s.read(reg::PIXCLK); CHECK(std::abs(khz - 26667) < 60, "pixel clock %d kHz", khz);

    // LOCK: the packet stays readable and unchanged while the next one is dropped
    s.write(reg::LOCK, 1);
    uint32_t w0 = s.read(reg::PACKET), dropped = s.read(reg::DROPPED), w3 = s.read(reg::PACKET + 12);
    while (s.read(reg::DROPPED) == dropped) s.sleep_us(50);
    CHECK(s.read(reg::PACKET) == w0 && s.read(reg::PACKET + 12) == w3, "locked packet changed");
    ++f; s.write(reg::LOCK, 0);

    // a frame cut short by the sensor must vanish without damaging the next one
    s.cut_frame = s.cam_frame + 1; s.cut_line = H / 2;
    p = get(s, t); ++f; check_stars(p, ref(f), "before the cut");
    p = get(s, t, 80000); f += 2; check_stars(p, ref(f), "after the cut");

    // stop in the middle of a frame and start again
    s.sleep_us(H * 10); t.stop(); s.sleep_us(300);
    s.write(reg::STATUS, 3);
    s.write(reg::CTRL, reg::CTRL_RUN | reg::CTRL_CAM_ON);
    p = get(s, t, 80000); check_stars(p, ref(s.cam_frame - 1), "after restart");
    CHECK(!(s.read(reg::STATUS) & reg::ST_OVF), "unexpected overflow");
    // interrupt output
    s.write(reg::CTRL, reg::CTRL_RUN | reg::CTRL_CAM_ON | reg::CTRL_IRQ);
    s.write(reg::STATUS, 1); s.run(4); CHECK(!s.d->irq, "interrupt not cleared");
    for (int i = 0; i < 2000 && !s.d->irq; ++i) s.sleep_us(20);
    CHECK(s.d->irq, "no interrupt");
    std::printf("camera %dx%d: done at frame %d\n", W, H, s.cam_frame);
}

// worst case: noise frames that exceed the label memory, live from the camera, each followed by a normal frame
static void test_stress() {
    Sim s; std::mt19937 g(21);
    std::vector<Image> im; for (int i = 0; i < 6; ++i) im.push_back(picture(g, i & 1 ? 7 : i == 4 ? 1 : 0));
    s.cam_image = [&](int f) { return &im[f % 6]; };
    s.cam_on = true;
    Settings c; StarTracker t(s, c); t.configure(); t.start_camera();
    int flagged = 0, good = 0;
    for (int i = 0; i < 10; ++i) {
        StarPacket p = get(s, t, 80000); int f = s.cam_frame - 1;
        if (f % 2 == 0) { flagged += p.label_overflow; continue; }
        RefResult r = reference(im[f % 6], W, H, c.threshold, false, c.area_min, c.area_max);
        std::printf("  frame %d: labels ovf %d fifo ovf %d stars %d/%zu\n", f, p.label_overflow, p.fifo_overflow, p.star_count, r.stars.size());
        check_stars(p, r, "after a noise frame"); ++good;
        CHECK(!p.label_overflow, "stale label overflow flag");
    }
    std::printf("stress %dx%d: %d noise frames flagged, %d normal frames intact, dropped %u, overflow %d\n", W, H, flagged, good,
                s.read(reg::DROPPED), !!(s.read(reg::STATUS) & reg::ST_OVF));
    CHECK(good >= 4 && (W < 100 || flagged > 0), "stress did not exercise the limits");
}

// ---------------------------------------------------------------- the board bring-up commands, against good and bad wiring
static void test_bringup() {
    { Sim s; s.random_axi = false; StarTracker t(s, Settings{}); t.configure(); CHECK(run_selftest(t, s, 12), "self test"); }
    std::mt19937 g(5); Image im = picture(g, 7);
    for (int fault = 0; fault < 3; ++fault) {
        Sim s; s.random_axi = false; s.cam_image = [&](int) { return &im; }; s.cam_on = true;
        s.wiring = [fault](uint8_t v) -> uint8_t {
            if (fault == 1) return (uint8_t)((v & 0xF3) | (v & 4) << 1 | (v & 8) >> 1);          // D2 and D3 swapped
            if (fault == 2) return v | 0x20;                                                     // D5 stuck at 1
            return v; };
        Settings c; c.exposure_ms = 5; StarTracker t(s, c); t.configure(); t.start_camera();
        CHECK(run_camtest(t, s) == (fault == 0), "camera test with fault %d", fault);
        if (fault) continue;
        std::vector<uint8_t> rows(4 * W);
        t.snapshot(0, rows.data());
        for (int y : {0, 237, H - 4}) {
            t.snapshot(y, rows.data());
            CHECK(!std::memcmp(rows.data(), &im[y * W], rows.size()), "snapshot of row %d", y);
        }
        print_focus(t);
        StarPacket p; while (t.poll_packet(p)) {}
        p = get(s, t); check_stars(p, reference(im, W, H, 20, false, 4, 500), "after snapshots");
    }
}

// ---------------------------------------------------------------- sky
static void test_sky(int seed, int n, const char *dump) {
    Sim s; s.random_axi = false; std::mt19937 g(seed * 1009 + 3);
    Settings c; c.fallback = false;
    StarTracker t(s, c); t.configure(); t.start_injection();
    int seeded = 0, fb = 0, sw = 0, both = 0, enough = 0; double worst = 0, worst_sw = 0, sum = 0, worst_roll = 0;
    for (int k = 0; k < n; ++k) {
        SkyTruth o; Image im = render_sky(g, W, H, c.fov_deg, o);
        if (dump) { FILE *fp = std::fopen(dump, "wb"); std::fprintf(fp, "P5\n%d %d\n255\n", W, H); std::fwrite(im.data(), 1, im.size(), fp); std::fclose(fp);
                    std::printf("truth RA %.4f DEC %.4f ROLL %.4f\n", o.ra_deg, o.dec_deg, o.roll_deg); }
        t.inject_image(im.data());
        StarPacket p = get(s, t); Attitude a;
        bool ok = t.solve(p, a);
        enough += p.star_count >= 8;
        if (!ok) { Settings c2 = c; c2.fallback = true; Sim *q = &s; StarTracker t2(*q, c2); t2.configure(); t2.start_injection(); t2.inject_image(im.data());
                   StarPacket p2 = get(s, t2); fb += t2.solve(p2, a); t.configure(); t.start_injection(); }
        else {
            ++seeded; double e = separation_deg(a.ra_deg, a.dec_deg, o.ra_deg, o.dec_deg);
            double r = std::fabs(std::remainder(a.roll_deg - o.roll_deg, 360)) * std::cos(o.dec_deg * M_PI / 180);
            if (getenv("VERBOSE")) std::printf("  sky %d: %.4f deg off, %d stars, %d matched, residual %d arcsec\n", k, e, p.star_count, a.matched, a.mean_residual_arcsec);
            // usually < 0.002 deg; the solver keeps the coarser TRIAD attitude when refining swaps the stars of a close pair
            CHECK(e < .05, "sky %d: %.4f deg off", k, e); CHECK(r < .2, "sky %d: roll %.3f deg off", k, r);
            worst = std::max(worst, e); worst_roll = std::max(worst_roll, r); sum += e;
            // the quaternion must describe the same rotation: boresight = R^T (0,0,1)
            double bx = 2 * (a.qx * a.qz - a.qw * a.qy), by = 2 * (a.qy * a.qz + a.qw * a.qx), bz = 1 - 2 * (a.qx * a.qx + a.qy * a.qy);
            CHECK(std::fabs(bx - o.boresight[0]) + std::fabs(by - o.boresight[1]) + std::fabs(bz - o.boresight[2]) < 2e-3, "sky %d: quaternion", k);
        }
        std::vector<uint8_t> rgb(W * H * 3); for (int i = 0; i < W * H * 3; ++i) rgb[i] = im[i / 3];
        double ra, de, ro, q[4];
        if (identify_frame(rgb.data(), W, H, c.fov_deg, &ra, &de, &ro, q, q + 1, q + 2, q + 3, 0) == 1) {
            ++sw; both += ok; if (getenv("VERBOSE")) std::printf("  sky %d: software %.4f\n", k, separation_deg(ra, de, o.ra_deg, o.dec_deg)); worst_sw = std::max(worst_sw, separation_deg(ra, de, o.ra_deg, o.dec_deg));
        }
    }
    std::printf("sky seed %d: %d fields (%d with >= 8 stars) | solved from FPGA tetrads %d, +fallback %d | software pipeline %d | "
                "error mean %.4f max %.4f deg, roll max %.3f (software max %.4f)\n", seed, n, enough, seeded, fb, sw, sum / std::max(1, seeded), worst, worst_roll, worst_sw);
    CHECK(seeded + fb >= sw, "FPGA path solves fewer fields (%d) than the software (%d)", seeded + fb, sw);
}

int main(int argc, char **argv) {
    std::string cmd = argc > 1 ? argv[1] : "";
    int seed = argc > 2 ? std::atoi(argv[2]) : 1, n = argc > 3 ? std::atoi(argv[3]) : 10;
    try {
        if (cmd == "pixels") test_pixels(seed, n);
        else if (cmd == "software") test_software(seed, n);
        else if (cmd == "camera") test_camera();
        else if (cmd == "stress") test_stress();
        else if (cmd == "bringup") test_bringup();
        else if (cmd == "sky") test_sky(seed, n, argc > 4 ? argv[4] : nullptr);
        else { std::puts("tb pixels|software|camera|stress|bringup|sky [seed] [count]"); return 2; }
    } catch (const std::exception &e) { std::printf("FAIL exception: %s\n", e.what()); ++failures; }
    std::printf("%s: %d checks, %d failures\n", failures ? "FAILED" : "PASS", checks, failures);
    return failures != 0;
}
