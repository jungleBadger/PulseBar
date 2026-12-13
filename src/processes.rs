use std::{
    collections::BTreeMap,
    ffi::{CStr, c_char, c_void},
    time::{Duration, Instant},
};

struct Process {
    name: Vec<u8>,
    app: Option<Vec<u8>>,
    parent_pid: i32,
    resident_bytes: u64,
    cpu: CpuCounters,
}

#[derive(Clone, Copy)]
struct CpuCounters {
    start_us: u64,
    ticks: u64,
    sampled_at: u64,
}

impl CpuCounters {
    fn percent_since(&self, previous: &Self) -> Option<f64> {
        if self.start_us != previous.start_us {
            return None; // The PID was reused.
        }
        let work = self.ticks.checked_sub(previous.ticks)?;
        let elapsed = self.sampled_at.checked_sub(previous.sampled_at)?;
        (elapsed > 0).then(|| 100.0 * work as f64 / elapsed as f64)
    }
}

type Snapshot = BTreeMap<i32, Process>;
type CpuBaseline = BTreeMap<i32, CpuCounters>;

fn baseline(snapshot: &Snapshot) -> CpuBaseline {
    snapshot.iter().map(|(&pid, process)| (pid, process.cpu)).collect()
}

type Visitor = extern "C" fn(*mut c_void, i32, i32, u64, *const c_char, *const c_char, u64, u64, u64);

unsafe extern "C" {
    fn pulse_processes(context: *mut c_void, visit: Visitor) -> bool;
}

fn executable_identity<'a>(short: &'a [u8], path: &'a [u8]) -> (&'a [u8], Option<&'a [u8]>) {
    let basename = path.rsplit(|&c| c == b'/').next().unwrap_or_default();
    let name = if basename.starts_with(short) { basename } else { short };
    let marker = b".app/Contents/";
    let app = path.windows(marker.len()).position(|s| s.eq_ignore_ascii_case(marker))
        .map(|i| &path[..i + 4]);
    (name, app)
}

extern "C" fn collect(context: *mut c_void, pid: i32, parent_pid: i32, start_us: u64,
                      name: *const c_char, path: *const c_char, resident_bytes: u64,
                      cpu_ticks: u64, sampled_at: u64) {
    // The native reader visits synchronously with two NUL-terminated byte strings.
    let snapshot = unsafe { &mut *context.cast::<Snapshot>() };
    let (name, app) = executable_identity(unsafe { CStr::from_ptr(name) }.to_bytes(),
        unsafe { CStr::from_ptr(path) }.to_bytes());
    snapshot.insert(pid, Process { name: name.to_vec(), app: app.map(<[u8]>::to_vec), parent_pid,
        resident_bytes, cpu: CpuCounters { start_us, ticks: cpu_ticks, sampled_at } });
}

pub const PROCESS_INTERVAL: Duration = Duration::from_secs(10);
const LIMIT: usize = 10;

#[derive(Debug, PartialEq)]
pub struct RankRow {
    pub title: String,
    pub details: Vec<String>,
}

impl RankRow {
    fn single(title: String) -> Self { Self { title, details: Vec::new() } }
}

fn display_name(bytes: &[u8]) -> String {
    let name = String::from_utf8_lossy(bytes).replace(char::is_control, " ");
    if name.trim().is_empty() { "Process".into() } else { name }
}

#[derive(Ord, PartialOrd, Eq, PartialEq)]
enum Group<'a> {
    App(&'a [u8]),
    Name(&'a [u8]),
    Unnamed(i32),
}

fn group_for<'a>(pid: i32, process: &'a Process, snapshot: &'a Snapshot) -> Group<'a> {
    let mut ancestor = process;
    // Stop at a missing or reused parent. Bound the walk even for a malformed process tree.
    for _ in 0..64 {
        if let Some(app) = &ancestor.app { return Group::App(app); }
        if ancestor.parent_pid <= 1 { break; }
        let Some(parent) = snapshot.get(&ancestor.parent_pid) else { break; };
        if parent.cpu.start_us > ancestor.cpu.start_us || std::ptr::eq(parent, ancestor) { break; }
        ancestor = parent;
    }
    if process.name.is_empty() { Group::Unnamed(pid) } else { Group::Name(&process.name) }
}

#[derive(Clone, Copy)]
enum Metric { Cpu, Memory(Option<u64>) }

impl Metric {
    fn format(self, value: f64) -> String {
        let Self::Memory(capacity) = self else { return format!("{value:.1}%"); };
        let mib = value / 1048576.0;
        let mut size = if mib >= 1024.0 { format!("{:.2} GiB", mib / 1024.0) } else { format!("{mib:.1} MiB") };
        if let Some(total) = capacity.filter(|&bytes| bytes > 0) {
            let percent = 100.0 * value / total as f64;
            if percent > 0.0 && percent < 0.1 { size.push_str(" (<0.1% of RAM)"); }
            else { size.push_str(&format!(" ({percent:.1}% of RAM)")); }
        }
        size
    }
}

#[derive(Default)]
struct Members<'a> {
    total: f64,
    entries: Vec<(i32, &'a Process, f64)>,
}

fn rank_groups<'a>(current: &'a Snapshot, metric: Metric,
        readings: impl Iterator<Item = (i32, &'a Process, f64)>) -> Vec<RankRow> {
    let mut groups = BTreeMap::new();
    for (pid, process, value) in readings {
        let members: &mut Members = groups.entry(group_for(pid, process, current)).or_default();
        members.total += value;
        members.entries.push((pid, process, value));
    }
    let mut ranked: Vec<_> = groups.into_iter()
        .filter(|(_, g)| !matches!(metric, Metric::Cpu) || g.total > 0.0).collect();
    ranked.sort_by(|(ka, a), (kb, b)| b.total.total_cmp(&a.total).then_with(|| ka.cmp(kb)));
    ranked.into_iter().take(LIMIT).map(|(key, mut members)| {
        members.entries.sort_by(|a, b| b.2.total_cmp(&a.2).then(a.0.cmp(&b.0)));
        let (first_pid, first, _) = members.entries[0];
        let name = match key {
            Group::App(path) => {
                let leaf = path.rsplit(|&c| c == b'/').next().unwrap_or(path);
                display_name(&leaf[..leaf.len() - 4])
            }
            _ => display_name(&first.name),
        };
        let value = metric.format(members.total);
        let count = members.entries.len();
        if count == 1 && name == display_name(&first.name) {
            return RankRow::single(format!("{name} ({first_pid})    {value}"));
        }
        let unit = if count == 1 { "process" } else { "processes" };
        let title = format!("{name} · {count} {unit}    {value}");
        let details = members.entries.into_iter().map(|(pid, process, value)| {
            format!("{} ({pid})    {}", display_name(&process.name), metric.format(value))
        }).collect();
        RankRow { title, details }
    }).collect()
}

fn top_memory(current: &Snapshot, total_memory_bytes: Option<u64>) -> Vec<RankRow> {
    let rows = rank_groups(current, Metric::Memory(total_memory_bytes),
        current.iter().map(|(&pid, p)| (pid, p, p.resident_bytes as f64)));
    if rows.is_empty() { vec![RankRow::single("No readable processes".into())] } else { rows }
}

fn top_cpu(current: &Snapshot, previous: &CpuBaseline) -> Option<Vec<RankRow>> {
    let mut comparable = current.iter().filter_map(|(&pid, p)| {
        Some((pid, p, p.cpu.percent_since(previous.get(&pid)?)?))
    }).peekable();
    comparable.peek()?; // Without a valid pair, keep the last completed ranking.
    let rows = rank_groups(current, Metric::Cpu, comparable);
    Some(if rows.is_empty() { vec![RankRow::single("No measurable CPU activity".into())] } else { rows })
}

#[derive(Default)]
pub struct ProcessSampler {
    previous: Option<(Instant, CpuBaseline)>,
}

impl ProcessSampler {
    pub fn has_baseline(&self) -> bool {
        self.previous.is_some()
    }

    // Ok(None) means a fresh CPU interval has started. Keep displaying the last ranking.
    pub fn sample(&mut self, cpu: bool, total_memory_bytes: Option<u64>) -> Result<Option<Vec<RankRow>>, ()> {
        let mut current = Snapshot::new();
        let now = Instant::now();
        if !unsafe { pulse_processes((&raw mut current).cast(), collect) } {
            self.previous = None;
            return Err(());
        }
        let metric = if cpu { Metric::Cpu } else { Metric::Memory(total_memory_bytes) };
        Ok(self.rank(now, &current, metric))
    }

    fn rank(&mut self, now: Instant, current: &Snapshot, metric: Metric) -> Option<Vec<RankRow>> {
        let rows = match metric {
            Metric::Memory(total) => Some(top_memory(current, total)),
            // Allow run-loop jitter, but never report a long closed interval as current CPU.
            Metric::Cpu => self.previous.as_ref()
                .filter(|(at, _)| now.duration_since(*at) <= PROCESS_INTERVAL + Duration::from_secs(1))
                .and_then(|(_, before)| top_cpu(current, before)),
        };
        // Both menus already read CPU counters. Retain only those, and rank just the open menu.
        self.previous = (!current.is_empty()).then(|| (now, baseline(current)));
        rows
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample(pid: i32, ticks: u64, when: u64) -> Process {
        Process { name: format!("P{pid}").into_bytes(), app: None, parent_pid: 1,
                  resident_bytes: (pid as u64) << 20,
                  cpu: CpuCounters { start_us: pid as u64, ticks, sampled_at: when } }
    }

    #[test]
    fn immediate_memory_and_interval_cpu_have_independent_rankings() {
        let before: Snapshot = (1..=12).map(|p| (p, sample(p, 20, 100))).collect();
        let memory = top_memory(&before, Some(100 << 20));
        assert_eq!(memory.len(), 10);
        assert_eq!(memory[0].title, "P12 (12)    12.0 MiB (12.0% of RAM)");
        assert_eq!(memory[9].title, "P3 (3)    3.0 MiB (3.0% of RAM)");

        let after = (1..=12).map(|p| (p, sample(p, 20 + (13 - p) as u64 * 10, 150))).collect();
        let cpu = top_cpu(&after, &baseline(&before)).unwrap();
        assert_eq!(cpu.len(), 10);
        assert_eq!(cpu[0].title, "P1 (1)    240.0%");
        assert_eq!(cpu[9].title, "P10 (10)    60.0%");
    }

    #[test]
    fn memory_shares_use_unrounded_bytes_and_handle_missing_capacity() {
        let mut large = sample(1, 0, 0);
        large.resident_bytes = 1050 << 20;
        let processes = [(1, large), (2, sample(2, 0, 0))].into_iter().collect();
        let rows = top_memory(&processes, Some(36 << 30));
        assert_eq!(rows[0].title, "P1 (1)    1.03 GiB (2.8% of RAM)");
        assert_eq!(rows[1].title, "P2 (2)    2.0 MiB (<0.1% of RAM)");
        for capacity in [None, Some(0)] {
            assert_eq!(top_memory(&processes, capacity)[0].title, "P1 (1)    1.03 GiB");
        }
    }

    #[test]
    fn reused_pids_and_invalid_intervals_have_no_cpu_rate() {
        let old = sample(1, 50, 100).cpu;
        assert_eq!(sample(2, 100, 150).cpu.percent_since(&old), None);
        assert_eq!(sample(1, 49, 150).cpu.percent_since(&old), None);
        assert_eq!(sample(1, 100, 100).cpu.percent_since(&old), None);
    }

    #[test]
    fn unavailable_long_name_keeps_a_displayable_kernel_name() {
        let mut process = sample(1, 0, 0);
        process.name = b"abcdefghijklmnopqrstuvwxyz1234\xc3".to_vec();
        assert_eq!(display_name(&process.name), "abcdefghijklmnopqrstuvwxyz1234�");
        process.name = b"Helper\nProcess".to_vec();
        assert_eq!(display_name(&process.name), "Helper Process");
    }

    #[test]
    fn bundle_helpers_and_descendants_share_one_group_but_other_apps_stay_separate() {
        let (name, app) = executable_identity(b"Browser Helper", b"/Apps/Browser.app/Contents/Helpers/Renderer.app/Contents/MacOS/Browser Helper (Renderer)");
        assert_eq!(name, b"Browser Helper (Renderer)");
        assert_eq!(app.unwrap(), b"/Apps/Browser.app");
        let mut processes: Snapshot = (10..=14).map(|pid| (pid, sample(pid, 10, 10))).collect();
        processes.get_mut(&10).unwrap().app = app.map(<[u8]>::to_vec);
        processes.get_mut(&11).unwrap().app = app.map(<[u8]>::to_vec);
        processes.get_mut(&12).unwrap().parent_pid = 11;
        processes.get_mut(&13).unwrap().app = Some(b"/Elsewhere/Browser.app".to_vec());
        processes.get_mut(&14).unwrap().parent_pid = 10;
        processes.get_mut(&14).unwrap().cpu.start_us = 1; // Its supposed parent is a reused PID.
        let rows = top_memory(&processes, Some(100 << 20));
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[0].title, "Browser · 3 processes    33.0 MiB (33.0% of RAM)");
        assert_eq!(rows[0].details[0], "P12 (12)    12.0 MiB (12.0% of RAM)");
        assert!(rows[1].title.starts_with("P14 (14)"));
        assert!(rows[2].title.starts_with("Browser · 1 process"));
    }

    #[test]
    fn repeated_workers_are_combined_before_the_cutoff_on_both_metrics() {
        let snapshot = |at: u64| (1..=20).map(|pid| {
            let mut p = sample(pid, 0, 100 * at);
            if pid <= 10 {
                p.name = b"Worker".to_vec();
                p.resident_bytes = 3 << 20;
            }
            p.cpu.ticks = if pid <= 10 { 3 * at } else { pid as u64 * at };
            (pid, p)
        }).collect();
        let before = snapshot(1);
        let after = snapshot(2);
        let memory = top_memory(&after, Some(100 << 20));
        let cpu = top_cpu(&after, &baseline(&before)).unwrap();
        assert_eq!(memory.len(), 10);
        assert_eq!(cpu.len(), 10);
        assert_eq!(memory[0].title, "Worker · 10 processes    30.0 MiB (30.0% of RAM)");
        assert_eq!(cpu[0].title, "Worker · 10 processes    30.0%");
        assert_eq!(cpu[0].details.len(), 10);
        assert_eq!(cpu[0].details[0], "Worker (1)    3.0%");
    }

    #[test]
    fn cpu_needs_comparable_processes_before_reporting_idle() {
        let before = CpuBaseline::from([(1, sample(1, 100, 100).cpu)]);
        assert_eq!(top_cpu(&Snapshot::new(), &before), None);
        assert_eq!(top_cpu(&Snapshot::from([(2, sample(2, 100, 200))]), &before), None);
        assert_eq!(top_cpu(&Snapshot::from([(1, sample(2, 100, 200))]), &before), None);
        assert_eq!(top_cpu(&Snapshot::from([(1, sample(1, 90, 200))]), &before), None);
        let idle = Snapshot::from([(1, sample(1, 100, 200)), (2, sample(2, 88, 200))]);
        assert_eq!(top_cpu(&idle, &before).unwrap(), [RankRow::single("No measurable CPU activity".into())]);
    }

    #[test]
    fn cpu_reopen_keeps_a_recent_baseline_and_restarts_after_an_idle_gap() {
        let mut sampler = ProcessSampler::default();
        let start = Instant::now();
        let snapshot = |n: u64| [(1, sample(1, n * 100, n * 100))].into_iter().collect();
        assert!(sampler.rank(start, &snapshot(1), Metric::Cpu).is_none());
        let interval = PROCESS_INTERVAL;
        assert_eq!(sampler.rank(start + interval, &snapshot(2), Metric::Cpu).unwrap().len(), 1);
        let reopen = start + Duration::from_secs(60);
        assert!(sampler.rank(reopen, &snapshot(3), Metric::Cpu).is_none());
        assert_eq!(sampler.rank(reopen + interval, &snapshot(4), Metric::Cpu).unwrap(),
                   [RankRow::single("P1 (1)    100.0%".into())]);
    }

    #[test]
    fn alternating_menus_use_the_most_recent_scan_for_cpu() {
        let mut sampler = ProcessSampler::default();
        let start = Instant::now();
        let mut scan = |i, ticks, metric| {
            let snapshot = Snapshot::from([(1, sample(1, ticks, u64::from(i) * 100))]);
            sampler.rank(start + PROCESS_INTERVAL * i, &snapshot, metric)
        };
        assert!(scan(0, 0, Metric::Cpu).is_none());
        assert_eq!(scan(1, 10, Metric::Memory(None)).unwrap()[0].title, "P1 (1)    1.0 MiB");
        assert_eq!(scan(2, 35, Metric::Cpu).unwrap()[0].title, "P1 (1)    25.0%");
        assert_eq!(scan(3, 45, Metric::Memory(None)).unwrap()[0].title, "P1 (1)    1.0 MiB");
        assert_eq!(scan(4, 85, Metric::Cpu).unwrap()[0].title, "P1 (1)    40.0%");
    }

    #[test]
    fn memory_can_start_a_cpu_interval_but_empty_or_old_scans_cannot() {
        let mut sampler = ProcessSampler::default();
        let start = Instant::now();
        let first = Snapshot::from([(1, sample(1, 10, 100))]);
        let second = Snapshot::from([(1, sample(1, 40, 200))]);
        sampler.rank(start, &first, Metric::Memory(None));
        assert!(sampler.has_baseline());
        let cpu = sampler.rank(start + PROCESS_INTERVAL, &second, Metric::Cpu).unwrap();
        assert_eq!(cpu[0].title, "P1 (1)    30.0%");
        sampler.rank(start + PROCESS_INTERVAL * 2, &Snapshot::new(), Metric::Memory(None));
        assert!(!sampler.has_baseline());
        sampler.rank(start + PROCESS_INTERVAL * 3, &first, Metric::Memory(None));
        assert!(sampler.rank(start + PROCESS_INTERVAL * 5, &second, Metric::Cpu).is_none());
    }
}
