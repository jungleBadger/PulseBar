#include "pulse.h"
#include <mach/mach.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/if_types.h>
#include <net/route.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>

bool pulse_memory(PulseMemory *out) {
    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t status = host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count);
    mach_port_deallocate(mach_task_self(), host);
    uint64_t total = 0;
    size_t len = sizeof(total);
    if (status != KERN_SUCCESS || sysctlbyname("hw.memsize", &total, &len, NULL, 0) != 0 || !total)
        return false;
    *out = (PulseMemory){ total, vm_kernel_page_size, vm.internal_page_count, vm.purgeable_count,
                          vm.wire_count, vm.compressor_page_count };
    return true;
}

uint32_t pulse_memory_pressure(void) {
    // XNU exposes the current system-wide dispatch memory-pressure level.
    uint32_t level = 0;
    size_t size = sizeof(level);
    if (sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, NULL, 0) != 0 ||
        size != sizeof(level)) return 0;
    return level;
}

bool pulse_cpu(uint32_t ticks[4]) {
    host_cpu_load_info_data_t cpu;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t status = host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&cpu, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (status != KERN_SUCCESS) return false;
    ticks[0] = cpu.cpu_ticks[CPU_STATE_USER];
    ticks[1] = cpu.cpu_ticks[CPU_STATE_SYSTEM];
    ticks[2] = cpu.cpu_ticks[CPU_STATE_NICE];
    ticks[3] = cpu.cpu_ticks[CPU_STATE_IDLE];
    return true;
}

// NET_RT_IFLIST2 supplies 64-bit byte counters. The older getifaddrs counters
// wrap after 4 GiB on Darwin. Only take en* Ethernet-family link records.
bool pulse_network(void *context, PulseInterface visit) {
    int mib[] = { CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0 };
    size_t size = 0;
    if (sysctl(mib, 6, NULL, &size, NULL, 0) != 0) return false;
    if (!size) return true;
    char *buffer = malloc(size);
    if (!buffer) return false;
    bool ok = sysctl(mib, 6, buffer, &size, NULL, 0) == 0;
    for (size_t offset = 0; ok && offset < size;) {
        // All routing message types begin with length, version, and type.
        size_t remaining = size - offset;
        uint16_t length;
        if (remaining < 4) { ok = false; break; }
        memcpy(&length, buffer + offset, sizeof(length));
        if (length < 4 || length > remaining) { ok = false; break; }
        if ((unsigned char)buffer[offset + 3] == RTM_IFINFO2 && length >= sizeof(struct if_msghdr2)) {
            struct if_msghdr2 info;
            memcpy(&info, buffer + offset, sizeof(info));
            if (info.ifm_data.ifi_type == IFT_ETHER && (info.ifm_flags & IFF_UP) &&
                (info.ifm_addrs & RTA_IFP) && !(info.ifm_addrs & (RTA_IFP - 1))) {
                struct sockaddr_dl link = {0};
                size_t available = length - sizeof(info);
                memcpy(&link, buffer + offset + sizeof(info), available < sizeof(link) ? available : sizeof(link));
                if (link.sdl_family == AF_LINK && link.sdl_nlen > 2 &&
                    link.sdl_nlen <= sizeof(link.sdl_data) && link.sdl_nlen < IFNAMSIZ &&
                    offsetof(struct sockaddr_dl, sdl_data) + link.sdl_nlen <= available &&
                    strncmp(link.sdl_data, "en", 2) == 0) {
                    char name[IFNAMSIZ] = {0};
                    memcpy(name, link.sdl_data, link.sdl_nlen);
                    visit(context, name, info.ifm_data.ifi_ibytes, info.ifm_data.ifi_obytes);
                }
            }
        }
        offset += length;
    }
    free(buffer);
    return ok;
}
