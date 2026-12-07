#include "pulse.h"
#include <errno.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdlib.h>
#include <sys/sysctl.h>
#include <unistd.h>

static uint64_t start_time_us(const struct proc_bsdinfo *info) {
    return info->pbi_start_tvsec * 1000000 + info->pbi_start_tvusec;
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
            // Only attach the executable path if it still belongs to this sampled process.
            char path[PROC_PIDPATHINFO_MAXSIZE];
            struct proc_bsdinfo identity;
            if (proc_pidpath(pid, path, sizeof(path)) <= 0 ||
                proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &identity, sizeof(identity)) != sizeof(identity) ||
                identity.pbi_uid != uid || identity.pbi_pid != (uint32_t)pid ||
                start_time_us(&identity) != start_time_us(&info.pbsd)) path[0] = '\0';
            visit(context, pid, (int32_t)info.pbsd.pbi_ppid, start_time_us(&info.pbsd), name, path,
                  info.ptinfo.pti_resident_size,
                  info.ptinfo.pti_total_user + info.ptinfo.pti_total_system, mach_absolute_time());
        }
        free(table);
        return true;
    }
    return false;
}
