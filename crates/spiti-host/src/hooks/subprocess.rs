use std::{
    io::{Read, Write},
    process::{Command, ExitStatus, Stdio},
    thread,
    time::{Duration, Instant},
};

pub(super) struct SubprocessRequest {
    pub stdin_bytes: Vec<u8>,
    pub timeout: Duration,
    pub max_stdout_bytes: Option<usize>,
    pub max_stderr_bytes: usize,
}

pub(super) enum SubprocessOutcome {
    SpawnError(std::io::Error),
    TimedOut {
        duration_ms: u64,
    },
    WaitFailed {
        duration_ms: u64,
    },
    Exited {
        status: ExitStatus,
        stdout: Vec<u8>,
        stderr: Vec<u8>,
        duration_ms: u64,
    },
}

fn spawn_bounded_reader<R: Read + Send + 'static>(
    mut reader: R,
    max_bytes: usize,
) -> thread::JoinHandle<Vec<u8>> {
    thread::spawn(move || {
        let mut captured = Vec::new();
        let mut chunk = [0u8; 4096];
        loop {
            match reader.read(&mut chunk) {
                Ok(0) => break,
                Ok(n) => {
                    let remaining = max_bytes.saturating_sub(captured.len());
                    if remaining > 0 {
                        captured.extend_from_slice(&chunk[..n.min(remaining)]);
                    }
                }
                Err(err) if err.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(_) => break,
            }
        }
        captured
    })
}

/// Runs a configured `Command` synchronously with concurrent stdin writing, bounded stdout/stderr
/// draining (never closing pipes early so verbose children do not get SIGPIPE), and hard timeout
/// reaping (never blocking on detached reader threads if a grandchild holds stdio open).
pub(super) fn run_bounded_subprocess(
    mut cmd: Command,
    req: SubprocessRequest,
) -> SubprocessOutcome {
    let start = Instant::now();
    cmd.stdin(Stdio::piped())
        .stdout(if req.max_stdout_bytes.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stderr(Stdio::piped());

    let mut child = match cmd.spawn() {
        Ok(child) => child,
        Err(err) => return SubprocessOutcome::SpawnError(err),
    };

    let stdout_handle = req.max_stdout_bytes.and_then(|limit| {
        child
            .stdout
            .take()
            .map(|out| spawn_bounded_reader(out, limit))
    });
    let stderr_handle = child
        .stderr
        .take()
        .map(|err| spawn_bounded_reader(err, req.max_stderr_bytes));

    if let Some(mut stdin) = child.stdin.take() {
        let stdin_bytes = req.stdin_bytes;
        thread::spawn(move || {
            let _ = stdin.write_all(&stdin_bytes);
            let _ = stdin.flush();
        });
    }

    let deadline = start + req.timeout;
    let mut timed_out = false;
    let exit_status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break Some(status),
            Ok(None) => {
                if Instant::now() >= deadline {
                    timed_out = true;
                    let _ = child.kill();
                    let _ = child.wait();
                    break None;
                }
                thread::sleep(Duration::from_millis(20));
            }
            Err(_) => {
                let _ = child.kill();
                let _ = child.wait();
                break None;
            }
        }
    };

    let duration_ms = start.elapsed().as_millis() as u64;
    if timed_out {
        return SubprocessOutcome::TimedOut { duration_ms };
    }
    let Some(status) = exit_status else {
        return SubprocessOutcome::WaitFailed { duration_ms };
    };
    let stdout = stdout_handle
        .and_then(|h| h.join().ok())
        .unwrap_or_default();
    let stderr = stderr_handle
        .and_then(|h| h.join().ok())
        .unwrap_or_default();
    SubprocessOutcome::Exited {
        status,
        stdout,
        stderr,
        duration_ms,
    }
}
