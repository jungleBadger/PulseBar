#include "pulse.h"
#include <IOKit/IOKitLib.h>
#include <math.h>
#include <string.h>

// AppleSMC's selector 2 accepts a fixed-size request. These are the only
// two commands used here, both reads of the CPU die maximum key (TCMz).
enum { SMC_CALL = 2, SMC_READ_BYTES = 5, SMC_READ_KEY_INFO = 9 };

typedef struct {
    uint32_t length, type;
    uint8_t attributes;
} SMCKeyInfo;

typedef struct {
    uint32_t key;
    struct { uint8_t major, minor, build, reserved; uint16_t release; } version;
    struct { uint16_t version, length; uint32_t cpu, gpu, memory; } limits;
    SMCKeyInfo info;
    uint8_t result, status, command;
    uint32_t index;
    uint8_t data[32];
} SMCMessage;

_Static_assert(sizeof(SMCMessage) == 80, "Unexpected AppleSMC message layout");

static bool smc_read(io_connect_t connection, const SMCMessage *request, SMCMessage *reply) {
    size_t size = sizeof(*reply);
    kern_return_t status = IOConnectCallStructMethod(connection, SMC_CALL, request,
        sizeof(*request), reply, &size);
    return status == KERN_SUCCESS && size == sizeof(*reply) && reply->result == 0;
}

static double read_die_max(io_connect_t connection) {
    SMCMessage request = {.key = 'TCMz', .command = SMC_READ_KEY_INFO};
    SMCMessage metadata = {0};
    if (!smc_read(connection, &request, &metadata) ||
        metadata.info.type != 'flt ' || metadata.info.length != sizeof(float)) {
        return NAN;
    }

    request.command = SMC_READ_BYTES;
    request.info = metadata.info;
    SMCMessage reading = {0};
    if (!smc_read(connection, &request, &reading)) return NAN;
    float celsius;
    memcpy(&celsius, reading.data, sizeof(celsius));
    return isfinite(celsius) && celsius > 0 && celsius <= 150 ? celsius : NAN;
}

double pulse_cpu_die_max(void) {
    io_service_t service = IOServiceGetMatchingService(MACH_PORT_NULL,
        IOServiceNameMatching("AppleSMCKeysEndpoint"));
    if (!service) return NAN;
    io_connect_t connection = IO_OBJECT_NULL;
    kern_return_t status = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    if (status != KERN_SUCCESS) return NAN;

    double celsius = read_die_max(connection);
    IOServiceClose(connection);
    return celsius;
}
