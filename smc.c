#include "smc.h"
#include <IOKit/IOKitLib.h>
#include <string.h>

typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } Vers;
typedef struct { uint16_t version, length; uint32_t cpu, gpu, mem; } PLimit;
typedef struct { uint32_t size, type; uint8_t attr; } Info;
typedef struct { uint32_t key; Vers vers; PLimit pl; Info info; uint8_t result, status, data8; uint32_t data32; uint8_t bytes[32]; } SMC;
_Static_assert(sizeof(SMC) == 80, "SMC struct layout");

enum { READ = 5, WRITE = 6, KEYINFO = 9 };
#define BCLM 0x42434C4Du
#define UI8  0x75693820u

static io_connect_t connect_smc(void) {
    io_connect_t c = 0;
    io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!s) return 0;
    if (IOServiceOpen(s, mach_task_self(), 0, &c) != KERN_SUCCESS) c = 0;
    IOObjectRelease(s);
    return c;
}

static int call(io_connect_t c, uint8_t command, uint8_t value, SMC *out) {
    SMC in = {0};
    size_t n = sizeof *out;
    memset(out, 0, sizeof *out);
    in.key = BCLM; in.data8 = command;
    if (command != KEYINFO) in.info.size = 1;
    if (command == WRITE) in.bytes[0] = value;
    return IOConnectCallStructMethod(c, 2, &in, sizeof in, out, &n) == KERN_SUCCESS && out->result == 0 ? 0 : -1;
}

static int read_limit(io_connect_t c) {
    SMC out;
    if (call(c, KEYINFO, 0, &out) || out.info.size != 1 || out.info.type != UI8) return -1;
    return call(c, READ, 0, &out) ? -1 : out.bytes[0];
}

int smc_get_limit(void) {
    io_connect_t c = connect_smc();
    if (!c) return -1;
    int v = read_limit(c);
    IOServiceClose(c);
    return v;
}

int smc_set_limit(int level) {
    if (level < 50 || level > 100) return -1;
    io_connect_t c = connect_smc();
    if (!c) return -1;
    int now = read_limit(c), ok = -1;
    SMC out;
    if (now == level) ok = 0;
    else if (now >= 0 && call(c, WRITE, (uint8_t)level, &out) == 0 && read_limit(c) == level) ok = 0;
    IOServiceClose(c);
    return ok;
}
