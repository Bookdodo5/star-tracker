#include "board_check.h"

#include <dirent.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <stdexcept>
#include <string>

// Zynq-7000 TRM (UG585), system level control registers
static constexpr uint32_t SLCR = 0xF8000000, UNLOCK = 0x008, ARM_PLL = 0x100, DDR_PLL = 0x104, IO_PLL = 0x108,
                          FPGA0_CLK = 0x170, FPGA0_THR_CNT = 0x178, FPGA_RST = 0x240, LVL_SHFTR = 0x900;
static constexpr double PS_CLK_MHZ = 100.0 / 3;           // AX7010 crystal

double fclk0_mhz(unsigned ctrl, unsigned io_pll, unsigned arm_pll, unsigned ddr_pll) {
    unsigned source = ctrl >> 4 & 3, div0 = ctrl >> 8 & 0x3F, div1 = ctrl >> 20 & 0x3F;
    unsigned pll = source < 2 ? io_pll : source == 2 ? arm_pll : ddr_pll;
    if (!div0 || !div1) return 0;
    return PS_CLK_MHZ * (pll >> 12 & 0x7F) / div0 / div1;
}

static bool process_running(const char *name) {
    DIR *dir = opendir("/proc");
    if (!dir) return false;
    bool found = false;
    while (dirent *entry = readdir(dir)) {
        std::ifstream file(std::string("/proc/") + entry->d_name + "/comm");
        std::string comm;
        if (entry->d_name[0] >= '1' && entry->d_name[0] <= '9' && std::getline(file, comm) && comm == name) found = true;
    }
    closedir(dir);
    return found;
}

void check_board(bool set_fclk) {
    // the SD image of the ax7010_camera project starts this service, which keeps writing to the same AXI address
    if (process_running("padbridge"))
        throw std::runtime_error("padbridge is running and writes to the same PL registers; stop it first (killall padbridge)");

    std::ifstream state_file("/sys/class/fpga_manager/fpga0/state");
    std::string state;
    if (std::getline(state_file, state)) std::fprintf(stderr, "fpga manager: %s\n", state.c_str());

    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) throw std::runtime_error(std::string("open /dev/mem: ") + std::strerror(errno) + " (run as root on the board)");
    void *p = mmap(nullptr, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)SLCR);
    int error = errno;
    close(fd);
    if (p == MAP_FAILED) throw std::runtime_error(std::string("mmap of the PS clock registers: ") + std::strerror(error));
    volatile uint32_t *slcr = static_cast<volatile uint32_t *>(p);
    auto rate = [&] { return fclk0_mhz(slcr[FPGA0_CLK / 4], slcr[IO_PLL / 4], slcr[ARM_PLL / 4], slcr[DDR_PLL / 4]); };

    std::string problem;
    double mhz = rate();
    bool stopped = slcr[FPGA0_THR_CNT / 4] & 1;
    if ((slcr[LVL_SHFTR / 4] & 0xF) != 0xF) {
        problem = "the PS-PL level shifters are off: the PL was not loaded by the boot loader or after ps7_post_config";
    } else if (set_fclk && (stopped || mhz < 95 || mhz > 100.5 || (slcr[FPGA_RST / 4] & 1))) {
        unsigned pll = slcr[IO_PLL / 4] >> 12 & 0x7F;      // 30 on this board: 1000 MHz
        if (pll != 30) {
            problem = "the IO PLL does not run at 1000 MHz, FCLK_CLK0 was not changed";
        } else {
            slcr[UNLOCK / 4] = 0xDF0D;                     // Linux leaves the block unlocked as well
            slcr[FPGA_RST / 4] = slcr[FPGA_RST / 4] | 1;
            slcr[FPGA0_CLK / 4] = 2u << 20 | 5u << 8;      // IO PLL / 5 / 2 = 100 MHz
            slcr[FPGA0_THR_CNT / 4] = 0;
            usleep(1000);
            slcr[FPGA_RST / 4] = slcr[FPGA_RST / 4] & ~1u;
            usleep(1000);
            std::fprintf(stderr, "FCLK_CLK0 was %.1f MHz%s, now %.1f MHz\n", mhz, stopped ? " and stopped" : "", rate());
        }
    } else if (stopped || mhz < 95 || mhz > 100.5) {
        char text[200];
        std::snprintf(text, sizeof text, "FCLK_CLK0 is %.1f MHz%s, this design needs 100 MHz: boot with the BOOT.BIN of this "
                      "project, or add --set-fclk if only the bitstream was loaded", mhz, stopped ? " and stopped" : "");
        problem = text;
    } else if (slcr[FPGA_RST / 4] & 1) {
        problem = "the PS holds the PL in reset (FCLK_RESET0_N); try --set-fclk";
    }
    munmap(p, 4096);
    if (!problem.empty()) throw std::runtime_error(problem);
}
