// Measures the camera path of the core: pixel FIFO fill, frame time, latency from the last pixel to the packet.
//   perf comb PX WX PY WY HOLES    one comb pattern at 26.667 MHz: columns WX of PX, rows WY of PY, 1 pixel in HOLES dark
//   perf [PCLK_MHZ ...]      default 26.667 (the MT9V034), then faster clocks to find the margin
// FIFO fill is the writer's view (its own pointer minus the synchronised read pointer): what `full` compares.
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <string>

#include "../ps/sky.h"
#include "../ps/star_tracker.h"
#include "sim_core.h"
#include "Vst_core___024root.h"

static uint32_t g2b(uint32_t g) { for (uint32_t s = g >> 1; s; s >>= 1) g ^= s; return g; }

int main(int argc, char **argv) {
    std::vector<double> mhz; const bool comb = argc == 7 && std::string(argv[1]) == "comb";
    for (int i = comb ? argc : 1; i < argc; ++i) mhz.push_back(std::atof(argv[i]));
    if (mhz.empty()) mhz = comb ? std::vector<double>{26.667} : std::vector<double>{26.667, 40, 48, 54, 60};
    std::mt19937 g(11);
    std::vector<std::pair<std::string, Image>> scene;
    SkyTruth t;
    for (int i = 0; i < 2; ++i) scene.push_back({"stars", render_sky(g, W, H, 12, t)});
    Image im(W * H);
    for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x) im[y * W + x] = ((x / 3 + y / 3) & 1) ? 230 : 10;
    scene.push_back({"checkerboard", im});
    for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x) im[y * W + x] = ((x % 7) < 2 || (y % 21) < 2) && g() % 40 ? 200 : 0;
    scene.push_back({"combs", im});
    for (auto &v : im) v = (uint8_t)g();
    scene.push_back({"white noise", im});
    if (comb) {
        int a[5]; std::string n = "comb"; for (int i = 0; i < 5; ++i) { a[i] = std::atoi(argv[2 + i]); n += "-" + std::to_string(a[i]); }
        for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x) im[y * W + x] = (x % a[0] < a[1] || y % a[2] < a[3]) && (!a[4] || g() % a[4]) ? 200 : 0;
        scene = {{n, im}};
    }
    std::printf("%-13s %8s %9s %9s %9s %11s %11s\n", "scene", "PCLK MHz", "fill max", "fill p99.9", "overflow", "latency us", "embed us");
    for (double f : mhz) for (auto &sc : scene) {
        Sim s; s.random_axi = false; s.pclk_half_ps = (uint64_t)(500000 / f + .5);
        s.cam_image = [&](int) { return &sc.second; }; s.cam_on = true;
        StarTracker st(s, Settings{}); st.configure();
        s.write(reg::CTRL, reg::CTRL_CAM_ON | reg::CTRL_RUN);
        auto *r = s.d->rootp;
        const uint32_t mask = 2 * (sizeof r->st_core__DOT__u_fifo__DOT__mem / 2) - 1;
        std::vector<uint64_t> hist(mask + 2);
        uint64_t last_px = 0, done = 0, pk = 0, packets = 0, worst = 0, embed = 0;
        s.on_tick = [&] {
            uint32_t w = r->st_core__DOT__u_fifo__DOT__wbin;
            ++hist[(w - g2b(r->st_core__DOT__u_fifo__DOT__rgray_w2)) & mask];
            if (s.d->cam_href) last_px = s.cycles;
            if (r->st_core__DOT__s_done) done = s.cycles;
            if (r->st_core__DOT__pk_done) { pk = s.cycles; ++packets; worst = std::max(worst, pk - last_px); embed = std::max(embed, pk - done); }
        };
        while (packets < 2 && s.cycles < 8000000) s.run(1000);
        uint64_t n = 0, sum = 0; int mx = 0, p = 0;
        for (auto h : hist) n += h;
        for (size_t i = 0; i < hist.size(); ++i) { if (hist[i]) mx = (int)i; if (sum < n * .999) p = (int)i; sum += hist[i]; }
        std::printf("%-13s %8.2f %9d %9d %9s %11.1f %11.1f\n", sc.first.c_str(), f, mx, p, s.read(reg::STATUS) & 2 ? "YES" : "no", worst / 100., embed / 100.);
        std::fflush(stdout);
    }
}
