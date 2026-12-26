// 32-bit register access to the PL. The board uses DevMemIo; the simulation drives the RTL through the same interface.
#pragma once
#include <cstdint>

class RegIo {
public:
    virtual ~RegIo() = default;
    virtual uint32_t read(uint32_t offset) = 0;
    virtual void write(uint32_t offset, uint32_t value) = 0;
    virtual void sleep_us(uint32_t us) = 0;
};

// /dev/mem mapping of the AXI4-Lite window (Linux on the Zynq, needs root).
class DevMemIo : public RegIo {
public:
    explicit DevMemIo(uint32_t base);          // throws std::runtime_error
    ~DevMemIo() override;
    DevMemIo(const DevMemIo &) = delete;
    DevMemIo &operator=(const DevMemIo &) = delete;
    uint32_t read(uint32_t offset) override;
    void write(uint32_t offset, uint32_t value) override;
    void sleep_us(uint32_t us) override;

private:
    int fd_ = -1;
    volatile uint32_t *map_ = nullptr;
};
