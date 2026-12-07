use std::{
    collections::{BTreeMap, VecDeque},
    ffi::{CStr, c_char, c_void},
    time::{Duration, Instant},
};

pub const SYSTEM_INTERVAL: Duration = Duration::from_secs(5);
pub const TEMPERATURE_INTERVAL: Duration = Duration::from_secs(10);
const HISTORY: usize = 24;

#[repr(C)]
#[derive(Default)]
struct MemoryCounters {
    total_bytes: u64,
    page_bytes: u64,
    anonymous_pages: u64,
    purgeable_pages: u64,
    wired_pages: u64,
    compressor_pages: u64,
}

#[derive(Clone, Copy)]
pub struct Memory {
    used: u64,
    pub total_bytes: u64,
}

impl Memory {
    pub fn fraction(self) -> f64 {
        self.used as f64 / self.total_bytes as f64
    }

    pub fn description(self) -> String {
        let gib = (1u64 << 30) as f64;
        format!("{:.1} of {:.1} GiB ({:.0}%)",
            self.used as f64 / gib, self.total_bytes as f64 / gib, self.fraction() * 100.0)
    }
}

type Interfaces = BTreeMap<String, (u64, u64)>;

unsafe extern "C" {
    fn pulse_memory(out: *mut MemoryCounters) -> bool;
    fn pulse_memory_pressure() -> u32;
    fn pulse_cpu(ticks: *mut u32) -> bool;
    fn pulse_cpu_die_max() -> f64;
    fn pulse_network(context: *mut c_void,
        visit: extern "C" fn(*mut c_void, *const c_char, u64, u64)) -> bool;
}

pub fn cpu_die_max() -> Option<f64> {
    let celsius = unsafe { pulse_cpu_die_max() };
    celsius.is_finite().then_some(celsius)
}

extern "C" fn collect_interface(context: *mut c_void, name: *const c_char, rx: u64, tx: u64) {
    // The native reader calls synchronously with a terminated name and the
    // same exclusive map reference we gave it.
    let interfaces = unsafe { &mut *context.cast::<Interfaces>() };
    let name = unsafe { CStr::from_ptr(name) }.to_string_lossy();
    interfaces.insert(name.into_owned(), (rx, tx));
}

fn read_memory() -> Option<Memory> {
    let mut raw = MemoryCounters::default();
    if !unsafe { pulse_memory(&mut raw) } {
        return None;
    }
    let app_pages = raw.anonymous_pages.saturating_sub(raw.purgeable_pages);
    let used = (app_pages + raw.wired_pages + raw.compressor_pages) * raw.page_bytes;
    Some(Memory { used: used.min(raw.total_bytes), total_bytes: raw.total_bytes })
}

fn read_cpu() -> Option<[u32; 4]> {
    let mut ticks = [0; 4];
    unsafe { pulse_cpu(ticks.as_mut_ptr()) }.then_some(ticks)
}

fn pressure_label(level: u32) -> &'static str {
    // macOS returns DISPATCH_MEMORYPRESSURE_NORMAL, WARN, or CRITICAL.
    match level {
        1 => "Normal",
        2 => "Warning",
        4 => "Critical",
        _ => "Unavailable",
    }
}

fn read_interfaces() -> Option<Interfaces> {
    let mut interfaces = Interfaces::new();
    let ok = unsafe { pulse_network((&raw mut interfaces).cast(), collect_interface) };
    ok.then_some(interfaces)
}

fn cpu_fraction(before: [u32; 4], after: [u32; 4]) -> Option<f64> {
    let delta: [u64; 4] = std::array::from_fn(|i| u64::from(after[i].wrapping_sub(before[i])));
    let total: u64 = delta.iter().sum();
    (total > 0).then(|| (total - delta[3]) as f64 / total as f64)
}

#[derive(Default, Debug, PartialEq)]
pub struct Rates {
    pub down: f64,
    pub up: f64,
}

fn network_rates(before: &Interfaces, after: &Interfaces, elapsed: Duration) -> Option<Rates> {
    if after.is_empty() {
        return Some(Rates::default());
    }
    let mut totals = None;
    for (name, &(rx, tx)) in after {
        if let Some(&(old_rx, old_tx)) = before.get(name)
            && let (Some(down), Some(up)) = (rx.checked_sub(old_rx), tx.checked_sub(old_tx))
        {
            let rates = totals.get_or_insert_with(Rates::default);
            rates.down += down as f64 / elapsed.as_secs_f64();
            rates.up += up as f64 / elapsed.as_secs_f64();
        }
    }
    totals
}

pub fn format_rate(bytes: f64) -> String {
    let mut value = bytes;
    let mut unit = "B/s";
    for next in ["KB/s", "MB/s", "GB/s", "TB/s"] {
        if value < 1000.0 {
            break;
        }
        value /= 1000.0;
        unit = next;
    }
    if unit == "B/s" || value >= 10.0 {
        format!("{value:.0} {unit}")
    } else {
        format!("{value:.1} {unit}")
    }
}

#[derive(Default)]
pub struct Sampler {
    last_at: Option<Instant>,
    last_cpu: Option<[u32; 4]>,
    last_interfaces: Option<Interfaces>,
    // Oldest first. A gap in the samples is shown as a gap in the graph.
    pub history: VecDeque<Option<f64>>,
}

pub struct Reading {
    pub memory: Option<Memory>,
    pub pressure: &'static str,
    pub cpu: Option<f64>,
    pub rates: Option<Rates>,
    pub interfaces: Option<String>,
}

impl Sampler {
    pub fn sample(&mut self) -> Reading {
        let now = Instant::now();
        let elapsed = self.last_at.replace(now).map(|last| now.duration_since(last))
            .filter(|d| !d.is_zero() && *d <= SYSTEM_INTERVAL * 5);
        let cpu_ticks = read_cpu();
        let interfaces = read_interfaces();
        let cpu = elapsed.and(self.last_cpu.zip(cpu_ticks))
            .and_then(|(before, after)| cpu_fraction(before, after));
        let rates = elapsed.and_then(|d|
            network_rates(self.last_interfaces.as_ref()?, interfaces.as_ref()?, d));
        if elapsed.is_none() {
            self.history.clear();
        }
        if self.history.len() == HISTORY {
            self.history.pop_front();
        }
        self.history.push_back(cpu);
        let names = interfaces.as_ref().map(|map| {
            if map.is_empty() { "None active".to_string() }
            else { map.keys().cloned().collect::<Vec<_>>().join(", ") }
        });
        self.last_cpu = cpu_ticks;
        self.last_interfaces = interfaces;
        Reading { memory: read_memory(), pressure: pressure_label(unsafe { pulse_memory_pressure() }),
            cpu, rates, interfaces: names }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pressure_labels_handle_dispatch_levels_and_failed_reads() {
        assert_eq!([1, 2, 4, 0, 3, 8].map(pressure_label),
            ["Normal", "Warning", "Critical", "Unavailable", "Unavailable", "Unavailable"]);
    }

    #[test]
    fn cpu_ticks_can_wrap() {
        assert_eq!(cpu_fraction([u32::MAX - 4, 10, 0, 40], [5, 20, 0, 60]), Some(0.5));
        assert_eq!(cpu_fraction([1; 4], [1; 4]), None);
    }

    #[test]
    fn network_uses_only_comparable_per_interface_deltas() {
        let before = Interfaces::from([("en0".into(), (500, 30)), ("en1".into(), (900, 500))]);
        let after = Interfaces::from([("en0".into(), (1500, 230)), ("en1".into(), (10, 20)),
            ("en2".into(), (5_000_000, 4_000_000))]);
        let elapsed = Duration::from_secs(5);
        assert_eq!(network_rates(&before, &after, elapsed), Some(Rates { down: 200.0, up: 40.0 }));
        assert_eq!(network_rates(&Interfaces::new(), &after, elapsed), None);
        assert_eq!(network_rates(&before, &Interfaces::new(), elapsed), Some(Rates::default()));
    }
}
