//! One tracing setup for every binary.
//!
//! Filter with `LARP_LOG` (falls back to `RUST_LOG`), e.g.
//! `LARP_LOG=larp_loader=trace,info`. A plain release build logs info
//! and above whatever the filter asks for; a build with the `diagnostics`
//! feature can log every level and by default logs the layer's own debug
//! lines too.
//!
//! # Levels
//!
//! - `error`: something failed and has consequences the layer cannot
//!   cover (the device is removed, a call with no fallback fails).
//! - `warn`: something went wrong or is not supported and the layer fell
//!   back in a way that may show (a feature refused, a file missing, a view
//!   left null). Once per kind, with a count if it repeats; never for an
//!   expected event.
//! - `info`, what a release build shows: what is running (build, console,
//!   title, device, the settings and switches in effect, the upscaler),
//!   milestones (the world is running, the title exited), and the periodic
//!   frame line with the presents' timing. A few dozen lines at the start,
//!   then a few lines each report.
//! - `debug`, what a diagnostics build shows: the periodic reports of
//!   counters, once-per-kind notes, the debugging switches' states, and
//!   events that come at most a few hundred times a run.
//! - `trace`: one line per object, call or frame beyond that; shown only
//!   when `LARP_LOG` asks for it.
//!
//! # Form
//!
//! - A message starts with its subject and a colon (`copy queue: ...`,
//!   `pipelines: ...`): the thing it is about, in plain words, not the
//!   module, which the target already names.
//! - Then what happened, in plain words. A report says what it counts and
//!   over what (`per frame`, `since the last line`).
//! - Every number has a label and a unit (`sent 12.3 MB/frame`,
//!   `waited 0.4 ms`); identifiers are fields (`hash=...`).
//! - No history and no commentary: no "as before", run names, or why the
//!   code is as it is. That is for comments.
//! - A count that shows a wrong premise when it is not 0 says `expected 0`.
//! - A long report continues on lines indented two spaces; no line much
//!   past 200 characters.

use std::io::Write;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{self, SyncSender, TrySendError};
use std::sync::OnceLock;

use tracing_subscriber::EnvFilter;
use tracing_subscriber::filter::LevelFilter;
use tracing_subscriber::fmt::MakeWriter;
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;

/// The most verbose level this build can log.
const CAP: LevelFilter = if cfg!(feature = "diagnostics") {
    LevelFilter::TRACE
} else {
    LevelFilter::INFO
};

/// The filter without `LARP_LOG`: info, and in a diagnostics build the
/// debug lines of the layer's own crates (every target starting `larp`).
const DEFAULT: &str = if cfg!(feature = "diagnostics") {
    "info,larp=debug"
} else {
    "info"
};

/// Bounded capacity of the background stderr queue. High enough to absorb
/// bursts without dropping, bounded so a stalled terminal never grows RAM.
const ASYNC_QUEUE_CAP: usize = 4096;

enum LogMsg {
    Line(Vec<u8>),
    Flush(mpsc::SyncSender<()>),
}

struct AsyncSink {
    tx: SyncSender<LogMsg>,
    dropped: AtomicU64,
}

static ASYNC_SINK: OnceLock<AsyncSink> = OnceLock::new();

fn start_async_sink() -> &'static AsyncSink {
    ASYNC_SINK.get_or_init(|| {
        let (tx, rx) = mpsc::sync_channel::<LogMsg>(ASYNC_QUEUE_CAP);
        let _ = std::thread::Builder::new()
            .name("larp-log".into())
            .spawn(move || {
                let mut err = std::io::stderr();
                while let Ok(msg) = rx.recv() {
                    match msg {
                        LogMsg::Line(bytes) => {
                            let _ = err.write_all(&bytes);
                        }
                        LogMsg::Flush(ack) => {
                            let _ = err.flush();
                            let _ = ack.send(());
                        }
                    }
                }
                let _ = err.flush();
            });
        AsyncSink { tx, dropped: AtomicU64::new(0) }
    })
}

#[derive(Clone, Copy)]
struct AsyncMakeWriter;

struct AsyncLineWriter {
    buf: Vec<u8>,
}

impl Write for AsyncLineWriter {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.buf.extend_from_slice(buf);
        Ok(buf.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl Drop for AsyncLineWriter {
    fn drop(&mut self) {
        if self.buf.is_empty() {
            return;
        }
        let sink = start_async_sink();
        let bytes = std::mem::take(&mut self.buf);
        if let Err(TrySendError::Full(_) | TrySendError::Disconnected(_)) =
            sink.tx.try_send(LogMsg::Line(bytes))
        {
            sink.dropped.fetch_add(1, Ordering::Relaxed);
        }
    }
}

impl<'a> MakeWriter<'a> for AsyncMakeWriter {
    type Writer = AsyncLineWriter;

    fn make_writer(&'a self) -> Self::Writer {
        AsyncLineWriter { buf: Vec::with_capacity(256) }
    }
}

/// Flushes queued async log lines to stderr (bounded wait so exit never hangs).
pub fn flush() {
    if let Some(sink) = ASYNC_SINK.get() {
        let (ack_tx, ack_rx) = mpsc::sync_channel(1);
        if sink.tx.send(LogMsg::Flush(ack_tx)).is_ok() {
            let _ = ack_rx.recv_timeout(std::time::Duration::from_millis(250));
        }
    }
}

fn sync_requested() -> bool {
    std::env::var("LARP_SYNC_LOG").ok().is_some_and(|v| {
        let v = v.trim();
        v == "1" || v.eq_ignore_ascii_case("true") || v.eq_ignore_ascii_case("on")
    })
}

pub fn init() {
    let filter = std::env::var("LARP_LOG")
        .or_else(|_| std::env::var("RUST_LOG"))
        .ok()
        .and_then(|v| EnvFilter::try_new(v).ok())
        .unwrap_or_else(|| EnvFilter::new(DEFAULT));
    if sync_requested() {
        let _ = tracing_subscriber::registry()
            .with(CAP)
            .with(filter)
            .with(
                tracing_subscriber::fmt::layer()
                    .with_target(true)
                    .with_writer(std::io::stderr),
            )
            .try_init();
    } else {
        let _ = start_async_sink();
        let _ = tracing_subscriber::registry()
            .with(CAP)
            .with(filter)
            .with(
                tracing_subscriber::fmt::layer()
                    .with_target(true)
                    .with_writer(AsyncMakeWriter),
            )
            .try_init();
    }
}
