// SPDX-License-Identifier: Apache-2.0
//! Running a sandbox to completion with its output captured.
//!
//! The build steps — installing a requirements file, installing system
//! packages — are sandboxes like any other, except that nobody is watching
//! their terminal. Everything they print goes to one pipe, so a failure can
//! show the last lines of `pip` or `apt` rather than "exit 1".

use std::io::Read;
use std::os::fd::AsRawFd;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use crate::error::{Error, Result};
use crate::sandbox::SandboxConfig;

/// The most output kept from one build, in bytes, counted from the end.
///
/// The build runs somebody's code, which can print for as long as its time
/// limit lasts, and this buffer is the supervisor's own memory.
const MAX_OUTPUT_BYTES: usize = 1024 * 1024;

/// How often a watched build is looked at.
const WATCH_EVERY: Duration = Duration::from_millis(500);

/// Start `config`, wait for it, and return its exit code with the end of what
/// it wrote to stdout and stderr: up to `MAX_OUTPUT_BYTES`.
///
/// `config.stdio` is replaced by the pipe; whatever it held is ignored.
pub fn run_captured(config: &mut SandboxConfig, paths: &crate::Paths) -> Result<(i32, Vec<u8>)> {
    run_captured_while(config, paths, None)
}

/// [`run_captured`], killed as soon as `keep_going` answers `false`.
///
/// The caller is not told which way it ended: what `keep_going` looks at is
/// still there to be looked at once this returns.
pub fn run_captured_while(
    config: &mut SandboxConfig,
    paths: &crate::Paths,
    keep_going: Option<&(dyn Fn() -> bool + Sync)>,
) -> Result<(i32, Vec<u8>)> {
    let (read_end, write_end) = rustix::pipe::pipe()
        .map_err(|e| Error::primitive("pipe", "internal build error", e.into()))?;
    let drain = {
        let read_end = std::fs::File::from(read_end);
        std::thread::spawn(move || read_end_of(read_end, MAX_OUTPUT_BYTES))
    };
    config.stdio = Some(write_end.as_raw_fd());

    let backend = crate::backend::for_isolation(config.isolation, paths)?;
    let outcome = backend.start(config).and_then(|mut sandbox| {
        let Some(keep_going) = keep_going else {
            return sandbox.wait();
        };
        let init = Init::open(sandbox.pid());
        let done = AtomicBool::new(false);
        std::thread::scope(|scope| {
            let watcher = scope.spawn(|| {
                while !done.load(Ordering::Acquire) {
                    if !keep_going() {
                        init.kill();
                        return;
                    }
                    std::thread::park_timeout(WATCH_EVERY);
                }
            });
            let code = sandbox.wait();
            done.store(true, Ordering::Release);
            watcher.thread().unpark();
            code
        })
    });
    // Ours is the last write end once the sandbox has exited; closing it is
    // what lets the drain thread see end of file.
    drop(write_end);
    config.stdio = None;
    let output = drain.join().unwrap_or_default();

    outcome.map(|code| (code, output))
}

/// A sandbox's init, held so that it can be killed while another thread waits
/// for it.
///
/// Through a pidfd, because the waiting thread reaps it: a plain pid could
/// name somebody else's process by the time it is signalled. The sandbox is a
/// pid namespace, so everything in it dies with its init.
struct Init {
    #[cfg(target_os = "linux")]
    fd: Option<std::os::fd::OwnedFd>,
}

impl Init {
    #[cfg(target_os = "linux")]
    fn open(pid: u32) -> Init {
        use rustix::process::{Pid, PidfdFlags, pidfd_open};
        let fd =
            Pid::from_raw(pid as i32).and_then(|pid| pidfd_open(pid, PidfdFlags::empty()).ok());
        if fd.is_none() {
            tracing::warn!("no pidfd for a build; it is only stopped by its time limit");
        }
        Init { fd }
    }

    #[cfg(not(target_os = "linux"))]
    fn open(_pid: u32) -> Init {
        Init {}
    }

    fn kill(&self) {
        #[cfg(target_os = "linux")]
        if let Some(fd) = &self.fd {
            let _ = rustix::process::pidfd_send_signal(fd, rustix::process::Signal::KILL);
        }
    }
}

/// Read to the end, keeping the last `max` bytes.
fn read_end_of(mut from: impl Read, max: usize) -> Vec<u8> {
    let mut out = Vec::new();
    let mut chunk = [0u8; 16 * 1024];
    loop {
        match from.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => out.extend_from_slice(&chunk[..n]),
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => break,
        }
        // Cut at twice the size, so that each byte is moved once at most.
        if out.len() >= max * 2 {
            out.drain(..out.len() - max);
        }
    }
    let from = out.len().saturating_sub(max);
    out.drain(..from);
    out
}

/// The last `n` lines of captured output, as text.
pub fn tail(output: &[u8], n: usize) -> String {
    let text = String::from_utf8_lossy(output);
    let lines: Vec<&str> = text.lines().collect();
    let start = lines.len().saturating_sub(n);
    lines[start..].join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_end_of_a_long_output_is_kept() {
        let long: Vec<u8> = (0..100_000u32).flat_map(u32::to_le_bytes).collect();
        assert_eq!(read_end_of(&long[..], 1000), long[long.len() - 1000..]);
        assert_eq!(read_end_of(&b"short"[..], 1000), b"short");
        assert_eq!(read_end_of(&b""[..], 1000), b"");
    }

    #[test]
    fn tail_keeps_the_last_lines_only() {
        let out = b"a\nb\nc\nd\n";
        assert_eq!(tail(out, 2), "c\nd");
        assert_eq!(tail(out, 10), "a\nb\nc\nd");
        assert_eq!(tail(b"", 3), "");
    }
}
