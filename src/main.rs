mod metrics;
mod processes;

use metrics::{SYSTEM_INTERVAL, TEMPERATURE_INTERVAL, Reading, Sampler, cpu_die_max, format_rate};
use processes::{PROCESS_INTERVAL, ProcessSampler};
use std::{env, ffi::{CString, c_char, c_void}, process::ExitCode, thread, time::Instant};

unsafe extern "C" {
    fn pulse_run(context: *mut c_void, refresh: extern "C" fn(*mut c_void, bool),
        processes: extern "C" fn(*mut c_void, bool), system_interval: f64,
        temperature_interval: f64, process_interval: f64);
    fn pulse_update_process_list(titles: *const *const c_char, detail_counts: *const usize,
        group_count: usize, failed: bool, has_baseline: bool);
    fn pulse_update(memory: *const c_char, memory_fraction: f64, pressure: *const c_char, cpu: *const c_char,
        history: *const f64, history_count: usize, upload: *const c_char,
        download: *const c_char, interfaces: *const c_char, upload_rate: f64, download_rate: f64);
}

#[derive(Default)]
struct AppState {
    system: Sampler,
    processes: ProcessSampler,
    total_memory_bytes: Option<u64>,
}

extern "C" fn refresh_processes(context: *mut c_void, cpu: bool) {
    let state = unsafe { &mut *context.cast::<AppState>() };
    let reading = state.processes.sample(cpu, state.total_memory_bytes);
    let has_baseline = state.processes.has_baseline();
    let Ok(Some(rows)) = reading else {
        unsafe { pulse_update_process_list(std::ptr::null(), std::ptr::null(), 0, reading.is_err(), has_baseline); }
        return;
    };
    let detail_counts: Vec<_> = rows.iter().map(|row| row.details.len()).collect();
    let titles: Vec<_> = rows.into_iter().flat_map(|row| std::iter::once(row.title).chain(row.details))
        .map(|s| CString::new(s).expect("NUL-free process title")).collect();
    let pointers: Vec<_> = titles.iter().map(|s| s.as_ptr()).collect();
    unsafe { pulse_update_process_list(pointers.as_ptr(), detail_counts.as_ptr(), detail_counts.len(), false, has_baseline); }
}

struct Labels {
    memory: String,
    cpu: String,
    up: String,
    down: String,
    interfaces: String,
}

impl From<&Reading> for Labels {
    fn from(reading: &Reading) -> Self {
        let missing = || "—".to_string();
        Self {
            memory: reading.memory.map(|m| m.description()).unwrap_or_else(missing),
            cpu: reading.cpu.map(|c| format!("{:.0}%", c * 100.0)).unwrap_or_else(missing),
            up: reading.rates.as_ref().map(|r| format_rate(r.up)).unwrap_or_else(missing),
            down: reading.rates.as_ref().map(|r| format_rate(r.down)).unwrap_or_else(missing),
            interfaces: reading.interfaces.clone().unwrap_or_else(|| "Unavailable".into()),
        }
    }
}

extern "C" fn refresh(context: *mut c_void, reset: bool) {
    // AppKit invokes this callback only on the main thread, inside pulse_run.
    let state = unsafe { &mut *context.cast::<AppState>() };
    if reset { *state = AppState::default(); } // On wake, take a new CPU baseline.
    let sampler = &mut state.system;
    let reading = sampler.sample();
    if let Some(memory) = reading.memory {
        state.total_memory_bytes = Some(memory.total_bytes);
    }
    let fraction = reading.memory.map(|m| m.fraction()).unwrap_or(f64::NAN);
    let labels = Labels::from(&reading);
    let pressure = CString::new(reading.pressure).expect("NUL-free pressure label");
    let [memory, cpu, up, down, interfaces] =
        [labels.memory, labels.cpu, labels.up, labels.down, labels.interfaces]
        .map(|s| CString::new(s).expect("display text is NUL-free"));
    let history: Vec<_> = sampler.history.iter().map(|v| v.unwrap_or(f64::NAN)).collect();
    let (up_rate, down_rate) = reading.rates.map(|r| (r.up, r.down)).unwrap_or((f64::NAN, f64::NAN));
    unsafe { pulse_update(memory.as_ptr(), fraction, pressure.as_ptr(), cpu.as_ptr(),
        history.as_ptr(), history.len(), up.as_ptr(), down.as_ptr(), interfaces.as_ptr(), up_rate, down_rate); }
}

fn terminal(watch: bool) -> ExitCode {
    let mut sampler = Sampler::default();
    sampler.sample(); // CPU usage and byte rates need two observations.
    let mut temperature = cpu_die_max();
    let start = Instant::now();
    let mut next_sample = start + SYSTEM_INTERVAL;
    let mut next_temperature = start + TEMPERATURE_INTERVAL;
    loop {
        thread::sleep(next_sample.min(next_temperature).saturating_duration_since(Instant::now()));
        let now = Instant::now();
        if now >= next_temperature {
            temperature = cpu_die_max();
            next_temperature = now + TEMPERATURE_INTERVAL;
        }
        if now < next_sample { continue; }
        next_sample = now + SYSTEM_INTERVAL;
        let reading = sampler.sample();
        let l = Labels::from(&reading);
        let die = temperature.map(|c| format!("{c:.1} °C")).unwrap_or_else(|| "—".into());
        println!("Memory {}  |  Memory pressure {}  |  CPU {}  |  ↑ {}  ↓ {}  ({})  |  CPU die max {die}",
            l.memory, reading.pressure, l.cpu, l.up, l.down, l.interfaces);
        if !watch {
            return if reading.memory.is_some() && reading.cpu.is_some() && reading.rates.is_some()
                { ExitCode::SUCCESS } else { ExitCode::FAILURE };
        }
    }
}

fn main() -> ExitCode {
    let args: Vec<_> = env::args().skip(1).collect();
    match args.as_slice() {
        [] => {
            let mut state = AppState::default();
            unsafe { pulse_run((&raw mut state).cast(), refresh, refresh_processes,
                SYSTEM_INTERVAL.as_secs_f64(), TEMPERATURE_INTERVAL.as_secs_f64(), PROCESS_INTERVAL.as_secs_f64()); }
            ExitCode::SUCCESS
        }
        [arg] if arg == "--sample" => terminal(false),
        [arg] if arg == "--watch" => terminal(true),
        [arg] if arg == "--help" => {
            println!("pulsebar [--sample | --watch]\nWith no options, show the macOS menu bar monitor.");
            ExitCode::SUCCESS
        }
        _ => {
            eprintln!("Usage: pulsebar [--sample | --watch]");
            ExitCode::FAILURE
        }
    }
}
