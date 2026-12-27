// Picture and reference for the Vivado simulation, made from the repository's own code.
//   frame_tool gen SEED DIR     DIR/frame.mem   752 x 480 sky from render_sky(), one hex byte per line ($readmemh)
//                               DIR/expected.txt truth attitude and the stars of extract_centroids()
//   frame_tool check DIR        DIR/packet_*.txt (64 words each, written by tb_top.sv): decode_packet(), the stars
//                               against extract_centroids() exactly as sim/tb.cpp does, then solve() against the truth
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <string>
#include <vector>

#include "../ps/sky.h"
#include "../ps/star_tracker.h"

extern "C" void extract_centroids(const uint8_t *, uint8_t *, uint8_t *, uint16_t *, uint16_t *, uint64_t *, int *, int, int, int);

static constexpr int W = 752, H = 480;
static int checks = 0, failures = 0;
#define CHECK(c, ...) do { ++checks; if (!(c)) { ++failures; std::printf("FAIL "); std::printf(__VA_ARGS__); std::puts(""); } } while (0)

// Answers configure() like the PL (id, geometry) and ignores the writes: solve() needs nothing else.
class PacketOnly : public RegIo {
public:
    uint32_t read(uint32_t offset) override { return offset == reg::ID ? reg::ID_VALUE : offset == reg::GEOM ? (uint32_t)H << 16 | W : 0; }
    void write(uint32_t, uint32_t) override {}
    void sleep_us(uint32_t) override {}
};

static void software(const std::vector<uint8_t> &im, uint16_t *x, uint16_t *y, uint64_t *b, int *n) {
    std::vector<uint8_t> rgb(W * H * 3), a(W * H), m(W * H);
    for (int i = 0; i < W * H * 3; ++i) rgb[i] = im[i / 3];
    extract_centroids(rgb.data(), a.data(), m.data(), x, y, b, n, W, H, 0);     // morph off, as Settings{} and the RTL
}

static int gen(int seed, const std::string &dir) {
    std::mt19937 g(seed * 1009 + 3);                     // the same stream as `tb sky SEED`
    for (int k = 0; k < 200; ++k) {
        SkyTruth t; std::vector<uint8_t> im = render_sky(g, W, H, 12.0, t);
        uint16_t x[20], y[20]; uint64_t b[20]; int n = 0;
        software(im, x, y, b, &n);
        if (n < 10) continue;                            // keep a field the solver can use (8 is the minimum)
        FILE *f = std::fopen((dir + "/frame.mem").c_str(), "w");
        if (!f) { std::perror("frame.mem"); return 2; }
        for (uint8_t v : im) std::fprintf(f, "%02x\n", v);
        std::fclose(f);
        f = std::fopen((dir + "/expected.txt").c_str(), "w");
        std::fprintf(f, "%.9f %.9f %.9f %.12f %.12f %.12f %d\n", t.ra_deg, t.dec_deg, t.roll_deg, t.boresight[0], t.boresight[1], t.boresight[2], n);
        for (int i = 0; i < n; ++i) std::fprintf(f, "%u %u %llu\n", x[i], y[i], (unsigned long long)b[i]);
        std::fclose(f);
        f = std::fopen((dir + "/frame.pgm").c_str(), "wb");
        std::fprintf(f, "P5\n%d %d\n255\n", W, H); std::fwrite(im.data(), 1, im.size(), f); std::fclose(f);
        std::printf("frame: seed %d field %d, %d catalog stars, %d detected by extract_centroids, RA %.4f DEC %.4f ROLL %.4f\n",
                    seed, k, t.stars, n, t.ra_deg, t.dec_deg, t.roll_deg);
        return 0;
    }
    std::printf("no field with 10 stars found\n");
    return 2;
}

static int check(const std::string &dir) {
    FILE *f = std::fopen((dir + "/expected.txt").c_str(), "r");
    if (!f) { std::perror("expected.txt"); return 2; }
    SkyTruth t{}; int n = 0;
    if (std::fscanf(f, "%lf %lf %lf %lf %lf %lf %d", &t.ra_deg, &t.dec_deg, &t.roll_deg, &t.boresight[0], &t.boresight[1], &t.boresight[2], &n) != 7) return 2;
    unsigned x[20], y[20]; unsigned long long b[20];
    for (int i = 0; i < n; ++i) if (std::fscanf(f, "%u %u %llu", &x[i], &y[i], &b[i]) != 3) return 2;
    std::fclose(f);

    int packets = 0;
    for (int k = 0;; ++k) {
        f = std::fopen((dir + "/packet_" + std::to_string(k) + ".txt").c_str(), "r");
        if (!f) break;
        uint32_t w[PACKET_WORDS]; int got = 0;
        while (got < PACKET_WORDS && std::fscanf(f, "%x", &w[got]) == 1) ++got;
        std::fclose(f);
        ++packets;
        StarPacket p;
        CHECK(got == PACKET_WORDS, "packet %d: %d words", k, got);
        bool ok = got == PACKET_WORDS && StarTracker::decode_packet(w, p);
        CHECK(ok, "packet %d: header or checksum", k);
        if (!ok) continue;
        CHECK(!p.label_overflow && !p.fifo_overflow, "packet %d: overflow flags", k);
        CHECK(p.star_count == n, "packet %d: %d stars, extract_centroids %d", k, p.star_count, n);
        int same = 0;
        for (int i = 0; i < std::min(n, p.star_count); ++i) {
            bool eq = (unsigned)p.stars[i].x == x[i] && (unsigned)p.stars[i].y == y[i] && p.stars[i].brightness == b[i] / 2 * 2;
            CHECK(eq, "packet %d star %d: PL (%.3f, %.3f) %u, software (%u, %u) %llu", k, i, p.stars[i].x, p.stars[i].y, p.stars[i].brightness, x[i], y[i], b[i]);
            same += eq;
        }
        PacketOnly io; Settings c; StarTracker tracker(io, c); tracker.configure();
        Attitude a;
        bool solved = tracker.solve(p, a);
        CHECK(solved, "packet %d: not solved from its %d tetrads", k, p.tetrad_count);
        if (solved) {
            double e = separation_deg(a.ra_deg, a.dec_deg, t.ra_deg, t.dec_deg);
            double r = std::fabs(std::remainder(a.roll_deg - t.roll_deg, 360)) * std::cos(t.dec_deg * M_PI / 180);
            double bx = 2 * (a.qx * a.qz - a.qw * a.qy), by = 2 * (a.qy * a.qz + a.qw * a.qx), bz = 1 - 2 * (a.qx * a.qx + a.qy * a.qy);
            CHECK(e < .05, "packet %d: %.4f deg off", k, e);     // same limits as `tb sky`
            CHECK(r < .2, "packet %d: roll %.3f deg off", k, r);
            CHECK(std::fabs(bx - t.boresight[0]) + std::fabs(by - t.boresight[1]) + std::fabs(bz - t.boresight[2]) < 2e-3, "packet %d: quaternion", k);
            std::printf("packet %d: frame %u, %d stars (%d identical to extract_centroids), %d tetrads, solved RA %.4f DEC %.4f ROLL %.4f, "
                        "%.4f deg from truth, %d matched\n", k, p.frame, p.star_count, same, p.tetrad_count, a.ra_deg, a.dec_deg, a.roll_deg, e, a.matched);
        }
    }
    CHECK(packets > 0, "no packet_*.txt in %s", dir.c_str());
    std::printf("frame_tool check: %d checks, %d failures\n", checks, failures);
    return failures ? 1 : 0;
}

int main(int argc, char **argv) {
    if (argc == 4 && !std::strcmp(argv[1], "gen")) return gen(std::atoi(argv[2]), argv[3]);
    if (argc == 3 && !std::strcmp(argv[1], "check")) return check(argv[2]);
    std::fprintf(stderr, "usage: frame_tool gen SEED DIR | frame_tool check DIR\n");
    return 2;
}
