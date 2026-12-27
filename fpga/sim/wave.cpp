// Records waveforms (VCD, for GTKWave) of the core with the camera running.   wave DIR
//   fifo.vcd    first pixels of a line: sensor pins -> capture -> clock crossing -> 100 MHz pipeline
//   label.vcd   the first rows of a star in the labelling block
//   i2c.vcd     register write and read back at full speed, 165 ns rise time (1.5 k pull-ups)
//   i2c_slow.vcd  the same write with 900 ns rise time
//   frame.csv, frame_comb.csv   stars / worst pattern for the FIFO: one whole frame, 1 us per line: frame valid, line valid, FIFO fill, labelling state, star graph state, irq
#include <algorithm>
#include <cstdio>
#include <string>

#include "../ps/sky.h"
#include "../ps/star_tracker.h"
#include "sim_core.h"
#include "Vst_core___024root.h"
#include "verilated_vcd_c.h"

int main(int argc, char **argv) {
    std::string dir = argc > 1 ? argv[1] : ".";
    std::mt19937 g(1 * 1009 + 3); SkyTruth t; Image im = render_sky(g, W, H, 12, t);
    Sim s; s.random_axi = false; auto *r = s.d->rootp;
    VerilatedVcdC v; s.d->trace(&v, 99);
    v.set_time_unit("1ps"); v.set_time_resolution("1ps");
    auto on = [&](const char *name) { v.open((dir + "/" + name).c_str()); s.on_eval = [&](uint64_t ps) { v.dump(ps); }; };
    auto off = [&] { s.on_eval = nullptr; v.close(); };
    auto wait_i2c = [&] { while (s.read(reg::STATUS) & reg::ST_I2C_BUSY) s.sleep_us(1); };

    // ---- I2C
    s.write(reg::CTRL, reg::CTRL_CAM_ON);
    s.rise = 17; s.run(200); on("i2c.vcd");
    uint64_t c0 = s.cycles; s.write(reg::I2C, 0x580B01E0); wait_i2c(); uint64_t c1 = s.cycles;
    s.write(reg::I2C, 0xD80B0000); wait_i2c(); uint64_t c2 = s.cycles;
    s.run(200); off();
    std::printf("i2c: write %.1f us, read %.1f us, value 0x%04X\n", (c1 - c0) / 100., (c2 - c1) / 100., s.read(reg::I2C));
    s.rise = 90; on("i2c_slow.vcd"); s.write(reg::I2C, 0x580B01E0); wait_i2c(); s.run(200); off(); s.rise = 0;

    // ---- camera
    s.cam_image = [&](int) { return &im; }; s.cam_on = true;
    StarTracker st(s, Settings{}); st.configure();
    s.write(reg::CTRL, reg::CTRL_CAM_ON | reg::CTRL_RUN | reg::CTRL_IRQ);
    while (!s.d->cam_vsync) s.run(1);
    on("fifo.vcd"); s.run(600); off();
    while (!r->st_core__DOT__d_m) s.run(1);
    on("label.vcd"); s.run(8000); off();
    while (!s.d->irq) s.run(100);
    s.write(reg::STATUS, 1);
    auto frame = [&](const char *name) {
        while (s.d->cam_vsync) s.run(1);
        FILE *f = std::fopen((dir + name).c_str(), "w");
        std::fprintf(f, "us,fv,lv,fill,ccl,embed,irq\n");
        uint64_t t0 = s.cycles; int fill = 0, lv = 0;
        s.on_tick = [&] {
            fill = std::max(fill, (int)((r->st_core__DOT__u_fifo__DOT__wbin - r->st_core__DOT__u_fifo__DOT__rbin) & 4095)); lv |= s.d->cam_href;
            if ((s.cycles - t0) % 100) return;
            std::fprintf(f, "%d,%d,%d,%d,%d,%d,%d\n", (int)((s.cycles - t0) / 100), s.d->cam_vsync, lv, fill, r->st_core__DOT__u_ccl__DOT__st,
                         r->st_core__DOT__u_embed__DOT__st, s.d->irq);
            fill = lv = 0;
        };
        s.run(1666000 + 60000);
        std::fclose(f); s.on_tick = nullptr;
    };
    frame("/frame.csv");
    // the pattern that fills the FIFO most (perf comb 6 1 21 2 10)
    for (int y = 0; y < H; ++y) for (int x = 0; x < W; ++x) im[y * W + x] = (x % 6 < 1 || y % 21 < 2) && g() % 10 ? 200 : 0;
    s.run(1700000);
    frame("/frame_comb.csv");
}
