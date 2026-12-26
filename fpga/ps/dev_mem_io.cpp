#include "reg_io.h"

#include <fcntl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <cerrno>
#include <cstring>
#include <stdexcept>
#include <string>

static constexpr size_t MAP_BYTES = 4096;

DevMemIo::DevMemIo(uint32_t base) {
    fd_ = open("/dev/mem", O_RDWR | O_SYNC);   // O_SYNC gives an uncached, ordered mapping
    if (fd_ < 0) throw std::runtime_error(std::string("open /dev/mem: ") + std::strerror(errno));
    void *p = mmap(nullptr, MAP_BYTES, PROT_READ | PROT_WRITE, MAP_SHARED, fd_, static_cast<off_t>(base));
    if (p == MAP_FAILED) {
        std::string message = std::string("mmap /dev/mem: ") + std::strerror(errno);
        close(fd_);
        throw std::runtime_error(message);
    }
    map_ = static_cast<volatile uint32_t *>(p);
}

DevMemIo::~DevMemIo() {
    munmap(const_cast<uint32_t *>(map_), MAP_BYTES);
    close(fd_);
}

uint32_t DevMemIo::read(uint32_t offset) { return map_[offset / 4]; }

void DevMemIo::write(uint32_t offset, uint32_t value) { map_[offset / 4] = value; }

void DevMemIo::sleep_us(uint32_t us) { usleep(us); }
