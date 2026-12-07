use std::{
    collections::BTreeMap,
    ffi::{CStr, c_char, c_void},
    time::{Duration, Instant},
};

struct Process {
    name: Vec<u8>,
    start_us: u64,
    resident_bytes: u64,
    cpu_ticks: u64,
    sampled_at: u64,
}

impl Process {
    fn cpu_percent(&self, previous: &Self) -> Option<f64> {
        if self.start_us != previous.start_us {
            return None; // The PID was reused.
        }
        let work = self.cpu_ticks.checked_sub(previous.cpu_ticks)?;
        let elapsed = self.sampled_at.checked_sub(previous.sampled_at)?;
        (elapsed > 0).then(|| 100.0 * work as f64 / elapsed as f64)
    }
}

type Snapshot = BTreeMap<i32, Process>;
type Visitor = extern "C" fn(*mut c_void, i32, u64, *const c_char, u64, u64, u64);

unsafe extern "C" {
    fn pulse_processes(context: *mut c_void, visit: Visitor) -> bool;
    fn pulse_process_long_name(pid: i32, start_us: u64, short_name: *const u8, short_len: usize,
        out: *mut u8, capacity: usize) -> usize;
}

extern "C" fn collect(context: *mut c_void, pid: i32, start_us: u64, name: *const c_char,
                      resident_bytes: u64, cpu_ticks: u64, sampled_at: u64) {
    // The native reader visits synchronously with a NUL-terminated process name.
    let snapshot = unsafe { &mut *context.cast::<Snapshot>() };
    // Keep the bytes until display. The kernel can truncate a name mid-character.
    let name = unsafe { CStr::from_ptr(name) }.to_bytes().to_vec();
    snapshot.insert(pid, Process { name, start_us, resident_bytes, cpu_ticks, sampled_at });
}

pub const PROCESS_INTERVAL: Duration = Duration::from_secs(5);
const LIMIT: usize = 10;

fn row(pid: i32, process: &Process, value: String) -> String {
    let mut full = [0u8; 1024];
    // The native reader writes at most full.len() bytes and only returns a longer matching basename.
    let len = unsafe { pulse_process_long_name(pid, process.start_us, process.name.as_ptr(),
        process.name.len(), full.as_mut_ptr(), full.len()) };
    let bytes = if len == 0 { &process.name[..] } else { &full[..len] };
    let name = String::from_utf8_lossy(bytes).replace(char::is_control, " ");
    let name = if name.trim().is_empty() { "Process" } else { &name };
    format!("{name} ({pid})    {value}")
}

fn top_memory(current: &Snapshot, total_memory_bytes: Option<u64>) -> Vec<String> {
    let capacity = total_memory_bytes.filter(|&bytes| bytes > 0);
    let mut by_memory: Vec<_> = current.iter().collect();
    by_memory.sort_by_key(|&(pid, p)| (std::cmp::Reverse(p.resident_bytes), *pid));
    let mut memory: Vec<_> = by_memory.into_iter().take(LIMIT).map(|(&pid, p)| {
        let mib = p.resident_bytes as f64 / 1048576.0;
        let mut size = if mib >= 1024.0 { format!("{:.2} GiB", mib / 1024.0) } else { format!("{mib:.1} MiB") };
        if let Some(total) = capacity {
            let percent = 100.0 * p.resident_bytes as f64 / total as f64;
            if percent > 0.0 && percent < 0.1 {
                size.push_str(" (<0.1% of RAM)");
            } else {
                size.push_str(&format!(" ({percent:.1}% of RAM)"));
            }
        }
        row(pid, p, size)
    }).collect();
    if memory.is_empty() {
        memory.push("No readable processes".into());
    }

    memory
}

fn top_cpu(current: &Snapshot, previous: &Snapshot) -> Option<Vec<String>> {
    let mut comparable = current.iter().filter_map(|(&pid, p)| {
        let percent = p.cpu_percent(previous.get(&pid)?)?;
        Some((pid, p, percent))
    }).peekable();
    comparable.peek()?; // Without a valid pair, keep the last completed ranking.
    let mut by_cpu: Vec<_> = comparable.filter(|&(_, _, percent)| percent > 0.0).collect();
    if by_cpu.is_empty() { return Some(vec!["No measurable CPU activity".into()]); }
    by_cpu.sort_by(|a, b| b.2.total_cmp(&a.2).then(a.0.cmp(&b.0)));
    Some(by_cpu.into_iter().take(LIMIT).map(|(pid, p, percent)| {
        row(pid, p, format!("{percent:.1}%"))
    }).collect())
}

#[derive(Default)]
pub struct ProcessSampler {
    previous: Option<(Instant, Snapshot)>,
}

impl ProcessSampler {
    // Ok(None) means a fresh CPU interval has started. Keep displaying the last ranking.
    pub fn sample(&mut self, cpu: bool, total_memory_bytes: Option<u64>) -> Result<Option<Vec<String>>, ()> {
        let mut current = Snapshot::new();
        let now = Instant::now();
        if !unsafe { pulse_processes((&raw mut current).cast(), collect) } {
            if cpu { self.previous = None; }
            return Err(());
        }
        if !cpu { return Ok(Some(top_memory(&current, total_memory_bytes))); }
        Ok(self.cpu_interval(now, current))
    }

    fn cpu_interval(&mut self, now: Instant, current: Snapshot) -> Option<Vec<String>> {
        // Allow run-loop jitter, but never report a long closed interval as current CPU.
        let limit = PROCESS_INTERVAL + Duration::from_secs(1);
        let rows = self.previous.as_ref().filter(|(at, _)| now.duration_since(*at) <= limit)
            .and_then(|(_, before)| top_cpu(&current, before));
        self.previous = Some((now, current));
        rows
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample(pid: i32, ticks: u64, when: u64) -> Process {
        Process { name: format!("P{pid}").into_bytes(), start_us: pid as u64, resident_bytes: (pid as u64) << 20,
                  cpu_ticks: ticks, sampled_at: when }
    }

    #[test]
    fn immediate_memory_and_interval_cpu_have_independent_rankings() {
        let before: Snapshot = (1..=12).map(|p| (p, sample(p, 20, 100))).collect();
        let memory = top_memory(&before, Some(100 << 20));
        assert_eq!(memory.len(), 10);
        assert_eq!(memory[0], "P12 (12)    12.0 MiB (12.0% of RAM)");
        assert_eq!(memory[9], "P3 (3)    3.0 MiB (3.0% of RAM)");

        let after = (1..=12).map(|p| (p, sample(p, 20 + (13 - p) as u64 * 10, 150))).collect();
        let cpu = top_cpu(&after, &before).unwrap();
        assert_eq!(cpu.len(), 10);
        assert_eq!(cpu[0], "P1 (1)    240.0%");
        assert_eq!(cpu[9], "P10 (10)    60.0%");
    }

    #[test]
    fn memory_shares_use_unrounded_bytes_and_handle_missing_capacity() {
        let mut large = sample(1, 0, 0);
        large.resident_bytes = 1050 << 20;
        let processes = [(1, large), (2, sample(2, 0, 0))].into_iter().collect();
        let rows = top_memory(&processes, Some(36 << 30));
        assert_eq!(rows[0], "P1 (1)    1.03 GiB (2.8% of RAM)");
        assert_eq!(rows[1], "P2 (2)    2.0 MiB (<0.1% of RAM)");
        for capacity in [None, Some(0)] {
            assert_eq!(top_memory(&processes, capacity)[0], "P1 (1)    1.03 GiB");
        }
    }

    #[test]
    fn reused_pids_and_invalid_intervals_have_no_cpu_rate() {
        let old = sample(1, 50, 100);
        assert_eq!(sample(2, 100, 150).cpu_percent(&old), None);
        assert_eq!(sample(1, 49, 150).cpu_percent(&old), None);
        assert_eq!(sample(1, 100, 100).cpu_percent(&old), None);
    }

    #[test]
    fn unavailable_long_name_keeps_a_displayable_kernel_name() {
        let mut process = sample(1, 0, 0);
        process.name = b"abcdefghijklmnopqrstuvwxyz1234\xc3".to_vec();
        assert_eq!(row(-1, &process, "2%".into()), "abcdefghijklmnopqrstuvwxyz1234� (-1)    2%");
        process.name = b"Helper\nProcess".to_vec();
        assert_eq!(row(-1, &process, "2%".into()), "Helper Process (-1)    2%");
    }

    #[test]
    fn cpu_needs_comparable_processes_before_reporting_idle() {
        let before = Snapshot::from([(1, sample(1, 100, 100))]);
        assert_eq!(top_cpu(&Snapshot::new(), &before), None);
        assert_eq!(top_cpu(&Snapshot::from([(2, sample(2, 100, 200))]), &before), None);
        assert_eq!(top_cpu(&Snapshot::from([(1, sample(2, 100, 200))]), &before), None);
        assert_eq!(top_cpu(&Snapshot::from([(1, sample(1, 90, 200))]), &before), None);
        let idle = Snapshot::from([(1, sample(1, 100, 200)), (2, sample(2, 88, 200))]);
        assert_eq!(top_cpu(&idle, &before).unwrap(), ["No measurable CPU activity"]);
    }

    #[test]
    fn cpu_reopen_keeps_a_recent_baseline_and_restarts_after_an_idle_gap() {
        let mut sampler = ProcessSampler::default();
        let start = Instant::now();
        let snapshot = |n: u64| [(1, sample(1, n * 100, n * 100))].into_iter().collect();
        assert!(sampler.cpu_interval(start, snapshot(1)).is_none());
        let interval = PROCESS_INTERVAL;
        assert_eq!(sampler.cpu_interval(start + interval, snapshot(2)).unwrap().len(), 1);
        let reopen = start + Duration::from_secs(60);
        assert!(sampler.cpu_interval(reopen, snapshot(3)).is_none());
        assert_eq!(sampler.cpu_interval(reopen + interval, snapshot(4)).unwrap(),
                   ["P1 (1)    100.0%"]);
    }
}
