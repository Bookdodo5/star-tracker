// Checks on the Zynq that must pass before the first PL access: with the PL empty, its clock stopped or the PS-PL level
// shifters off, one read of the AXI window hangs the whole board.
#pragma once

// Throws std::runtime_error with the reason and the remedy. set_fclk: program FCLK_CLK0 to 100 MHz and reset the PL
// instead of failing when its rate is wrong (for a bitstream loaded over JTAG into a Linux booted from another design).
void check_board(bool set_fclk);

// FCLK_CLK0 in MHz from the PS clock registers; exposed for the unit test.
double fclk0_mhz(unsigned clk_ctrl, unsigned io_pll, unsigned arm_pll, unsigned ddr_pll);
