// Verilated st_core with a camera (pixel timing), an MT9V034 I2C model and an AXI4-Lite master.
#pragma once
#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <random>
#include <stdexcept>
#include <vector>

#include "../ps/reg_io.h"
#include "Vst_core.h"
#include "verilated.h"

constexpr int W = SIM_W, H = SIM_H;
using Image = std::vector<uint8_t>;

class Sim : public RegIo {
public:
    std::unique_ptr<VerilatedContext> ctx{new VerilatedContext};
    std::unique_ptr<Vst_core> d{new Vst_core{ctx.get()}};
    std::mt19937 rng{1};
    bool random_axi = true;
    uint64_t cycles = 0;
    uint64_t pclk_half_ps = 18750;                   // 26.67 MHz camera clock
    std::function<void()> on_tick;                   // measurement hook, once per aclk cycle

    // ---- camera
    bool cam_on = false;
    std::function<const Image *(int)> cam_image;     // frame number -> picture
    int hblank = 94, vblank = 45, cut_line = -1, cut_frame = -1;     // cut_*: end that frame early
    int cam_frame = 0;
    std::function<uint8_t(uint8_t)> wiring = [](uint8_t v) { return v; };     // sensor D7..D0 -> board D7..D0
    // ---- sensor registers
    uint8_t dev = 0x58;
    std::map<uint8_t, uint16_t> regs{{0x00, 0x1324}};
    int i2c_writes = 0;
    int rise = 0;                                    // aclk cycles a released I2C line needs to read as high

    std::function<void(uint64_t)> on_eval;           // after every evaluation, with the time in ps (wave dumps)
    bool scl_stuck = false;                          // the clock line is shorted to ground

    Sim() {
#ifdef SIM_TRACE
        ctx->traceEverOn(true);
#endif
        d->aresetn = 0; d->s_axi_wstrb = 15; d->sda_i = 1; d->scl_i = 1;
        run(20);
        d->aresetn = 1;
        run(20);
    }

    void run(uint64_t n) { while (n--) tick(); }

    void sleep_us(uint32_t us) override { run(us * 100ull); }

    uint32_t read(uint32_t a) override {
        gap();
        d->s_axi_araddr = a; d->s_axi_arvalid = 1;
        wait([&] { return d->s_axi_arready; });
        d->s_axi_arvalid = 0;
        gap();
        d->s_axi_rready = 1;
        uint32_t v = 0;
        wait([&] { v = d->s_axi_rdata; return d->s_axi_rvalid; });
        d->s_axi_rready = 0;
        return v;
    }

    void write(uint32_t a, uint32_t v) override {
        gap();
        bool aw_first = random_axi && (rng() & 1), w_first = random_axi && !aw_first && (rng() & 1);
        d->s_axi_awaddr = a; d->s_axi_wdata = v;
        if (aw_first) { d->s_axi_awvalid = 1; gap(); }
        if (w_first) { d->s_axi_wvalid = 1; gap(); }
        d->s_axi_awvalid = 1; d->s_axi_wvalid = 1;
        wait([&] { return d->s_axi_awready && d->s_axi_wready; });
        d->s_axi_awvalid = 0; d->s_axi_wvalid = 0;
        gap();
        d->s_axi_bready = 1;
        wait([&] { return d->s_axi_bvalid; });
        d->s_axi_bready = 0;
    }

private:
    uint64_t t_ = 0, t_a_ = 5000, t_p_ = 3000;       // ps
    bool a_ = false, p_ = false;

    void gap() { if (random_axi) run(rng() % 3); }

    // samples the condition just before the rising clock edge, as a synchronous master does
    template <class F> void wait(F cond) {
        for (int i = 0; i < 1000; ++i) {
            d->eval();
            bool ok = cond();
            tick();
            if (ok) return;
        }
        throw std::runtime_error("AXI timeout");
    }

    // one aclk cycle (100 MHz) with the 26.67 MHz camera clock running alongside; returns just after the falling edge
    void tick() {
        for (int e = 0; e < 2;) {
            if (t_a_ <= t_p_) {
                t_ = t_a_; t_a_ += 5000; a_ = !a_;
                if (a_) i2c();
                d->aclk = a_;
                ++e;
            } else {
                t_ = t_p_; t_p_ += pclk_half_ps; p_ = !p_;
                if (!p_) camera();                   // the sensor changes its outputs on the falling edge
                d->cam_pclk = p_;
            }
            d->eval();
            if (on_eval) on_eval(t_);
        }
        ++cycles;
        if (on_tick) on_tick();
    }

    // ---- MT9V034 parallel output
    int cx_ = 0, cy_ = 0;
    const Image *img_ = nullptr;
    void camera() {
        d->cam_vsync = 0; d->cam_href = 0; d->cam_d = 0xEE;
        if (!cam_on || !d->cam_rst_n) { cx_ = 0; cy_ = -1; return; }
        const int line = W + hblank;
        if (cy_ < 0) {                               // vertical blanking
            if (++cx_ >= line * vblank) {
                cx_ = 0; cy_ = 0; img_ = cam_image(cam_frame);
            }
            return;
        }
        d->cam_vsync = 1;
        int x = cx_ - (hblank - 23);                 // 23 clocks from the last pixel to the end of the row period
        if (x >= 0 && x < W) { d->cam_href = 1; 
            uint16_t tp = regs[0x7F];
            d->cam_d = wiring((tp & 0x2400) == 0x2400 ? (uint8_t)(tp >> 2) : (*img_)[cy_ * W + x]); }
        if (++cx_ == line) {
            cx_ = 0;
            if (++cy_ == H || (cam_frame == cut_frame && cy_ == cut_line)) { cy_ = -1; ++cam_frame; }
        }
    }

    // ---- I2C slave, sampled every aclk
    bool scl_ = true, sda_ = true, low_ = false;
    int c_up_ = 1 << 20, d_up_ = 1 << 20;            // cycles since the line was released
    int bit_ = -1, byte_ = 0; uint8_t sh_ = 0, ra_ = 0, hi_ = 0; bool sel_ = false, rd_ = false, mack_ = false; uint16_t out_ = 0;
    void i2c() {
        c_up_ = d->scl_low ? 0 : c_up_ + 1; d_up_ = d->sda_low || low_ ? 0 : d_up_ + 1;
        bool scl = c_up_ > rise && !scl_stuck, sda = d_up_ > rise;
        d->scl_i = scl; d->sda_i = sda;
        if (scl && scl_ && sda_ && !sda) { bit_ = 0; byte_ = 0; sel_ = true; rd_ = false; sh_ = 0; low_ = false; }   // start
        else if (scl && scl_ && !sda_ && sda) { bit_ = -1; low_ = false; }                                       // stop
        else if (bit_ >= 0 && scl && !scl_) {                                                                    // SCL rises
            if (bit_ < 8) sh_ = (uint8_t)(sh_ << 1 | sda); else mack_ = !sda;
            ++bit_;
        } else if (bit_ >= 0 && !scl && scl_) {                                                                  // SCL falls
            if (bit_ == 8) {                         // a byte is complete: acknowledge, or release for the master
                low_ = false;
                if (byte_ == 0) { sel_ = (sh_ >> 1) == dev && d->cam_rst_n; rd_ = sh_ & 1; low_ = sel_; if (rd_) out_ = regs[ra_]; }
                else if (sel_ && !rd_) {
                    low_ = true;
                    if (byte_ == 1) ra_ = sh_;
                    else if (byte_ == 2) hi_ = sh_;
                    else { if (ra_ != 0x0C) regs[ra_] = (uint16_t)(hi_ << 8 | sh_); ++i2c_writes; }
                }
            } else if (bit_ == 9) { bit_ = 0; ++byte_; low_ = false; if (rd_ && byte_ > 1 && !mack_) sel_ = false; }
            if (sel_ && rd_ && bit_ < 8 && byte_ >= 1) low_ = !((byte_ == 1 ? out_ >> 8 : out_) >> (7 - bit_) & 1);
        }
        scl_ = scl; sda_ = sda;
    }
};
