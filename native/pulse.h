#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint64_t total_bytes, page_bytes;
    uint64_t anonymous_pages, purgeable_pages, wired_pages, compressor_pages;
} PulseMemory;

bool pulse_memory(PulseMemory *out);
// user, system, nice, idle (in that order)
bool pulse_cpu(uint32_t ticks[4]);
// Degrees Celsius, or NaN if the CPU die maximum sensor is unavailable.
double pulse_cpu_die_max(void);
typedef void (*PulseInterface)(void *context, const char *name, uint64_t received, uint64_t sent);
bool pulse_network(void *context, PulseInterface visit);

// Strings passed to the view are formatted by Rust and copied during this call.
void pulse_update(const char *memory, double memory_fraction, const char *cpu,
                  const double *history, uintptr_t history_count,
                  const char *upload, const char *download, const char *interfaces);
void pulse_run(void *context, void (*refresh)(void *, bool), double temperature_interval);
