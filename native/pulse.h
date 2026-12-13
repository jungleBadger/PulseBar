#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint64_t total_bytes, page_bytes;
    uint64_t anonymous_pages, purgeable_pages, wired_pages, compressor_pages;
} PulseMemory;

bool pulse_memory(PulseMemory *out);
// A DISPATCH_MEMORYPRESSURE_* level, or zero on failure.
uint32_t pulse_memory_pressure(void);
// user, system, nice, idle (in that order)
bool pulse_cpu(uint32_t ticks[4]);
// Degrees Celsius, or NaN if the CPU die maximum sensor is unavailable.
double pulse_cpu_die_max(void);
typedef void (*PulseInterface)(void *context, const char *name, uint64_t received, uint64_t sent);
bool pulse_network(void *context, PulseInterface visit);
// Both tick counts use the same Mach absolute time units.
typedef void (*PulseProcess)(void *context, int32_t pid, int32_t parent_pid, uint64_t start_us,
                             const char *name, const char *path,
                             uint64_t resident_bytes, uint64_t cpu_ticks, uint64_t sampled_at);
bool pulse_processes(void *context, PulseProcess visit);
// Strings passed to the view are formatted by Rust and copied during this call.
void pulse_update(const char *memory, double memory_fraction, const char *pressure, const char *cpu,
                  const double *history, uintptr_t history_count,
                  const char *upload, const char *download, const char *interfaces,
                  double upload_rate, double download_rate);
// Each group title is followed by its detail titles. A null list keeps the last completed ranking.
void pulse_update_process_list(const char *const *titles, const uintptr_t *detail_counts,
                               uintptr_t group_count, bool failed, bool has_baseline);
typedef void (*PulseProcessRefresh)(void *context, bool cpu);
void pulse_run(void *context, void (*refresh)(void *, bool), PulseProcessRefresh processes,
               double system_interval, double temperature_interval, double process_interval);
