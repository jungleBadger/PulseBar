#include "pulse.h"
#include <errno.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

static uint64_t start_time_us(const struct proc_bsdinfo *info) {
    return info->pbi_start_tvsec * 1000000 + info->pbi_start_tvusec;
}

size_t pulse_process_long_name(int32_t pid, uint64_t start_us, const uint8_t *short_name,
                               size_t short_len, uint8_t *out, size_t capacity) {
    struct proc_bsdinfo info;
    if (short_len != sizeof(info.pbi_name) - 1 && short_len != sizeof(info.pbi_comm) - 1) return 0;
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, path, sizeof(path)) <= 0) return 0;
    // The process may have exited and its PID been reused since the snapshot.
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info) ||
        info.pbi_uid != geteuid() || info.pbi_pid != (uint32_t)pid || start_time_us(&info) != start_us) return 0;
    const char *slash = strrchr(path, '/');
    if (!slash) return 0;
    const char *name = slash + 1;
    size_t length = strlen(name);
    if (length <= short_len || length > capacity || memcmp(name, short_name, short_len) != 0) return 0;
    memcpy(out, name, length);
    return length;
}

bool pulse_processes(void *context, PulseProcess visit) {
    uid_t uid = geteuid();
    int mib[] = { CTL_KERN, KERN_PROC, KERN_PROC_UID, (int)uid };
    // Processes can start between the size query and the fetch.
    for (int attempt = 0; attempt < 3; attempt++) {
        size_t size = 0;
        if (sysctl(mib, 4, NULL, &size, NULL, 0) != 0) return false;
        size += 32 * sizeof(struct kinfo_proc);
        struct kinfo_proc *table = malloc(size);
        if (!table) return false;
        if (sysctl(mib, 4, table, &size, NULL, 0) != 0) {
            int error = errno;
            free(table);
            if (error == ENOMEM) continue;
            return false;
        }
        for (size_t i = 0; i < size / sizeof(*table); i++) {
            pid_t pid = table[i].kp_proc.p_pid;
            struct proc_taskallinfo info;
            if (pid <= 0 || proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, sizeof(info)) != sizeof(info))
                continue;
            if (info.pbsd.pbi_uid != uid || info.pbsd.pbi_pid != (uint32_t)pid) continue;
            info.pbsd.pbi_name[sizeof(info.pbsd.pbi_name) - 1] = '\0';
            info.pbsd.pbi_comm[sizeof(info.pbsd.pbi_comm) - 1] = '\0';
            const char *name = info.pbsd.pbi_name[0] ? info.pbsd.pbi_name : info.pbsd.pbi_comm;
            visit(context, pid, start_time_us(&info.pbsd), name, info.ptinfo.pti_resident_size,
                  info.ptinfo.pti_total_user + info.ptinfo.pti_total_system, mach_absolute_time());
        }
        free(table);
        return true;
    }
    return false;
}
