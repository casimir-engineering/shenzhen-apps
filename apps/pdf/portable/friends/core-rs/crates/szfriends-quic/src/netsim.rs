//! Test builds only (feature `netsim`, behind the helper's network-conditions tool, `szfriends-helper/src/netsim`):
//! every UDP socket quinn uses here goes through [`Shaped`], which asks the [`Shaper`] the helper installed about each
//! datagram, sent or received: let it through, drop it (loss, a blocked route, a full queue), or hold it until an
//! instant (rate, delay, jitter). So quinn's BBR, loss recovery, idle timeout and path validation meet real loss and
//! delay on real datagrams. While nothing is shaped, datagrams take the socket's own path untouched (GSO and GRO
//! included); while something is, each datagram of a batch is judged on its own.

use std::cmp::Reverse;
use std::collections::BinaryHeap;
use std::fmt;
use std::future::Future;
use std::io::{self, IoSliceMut};
use std::net::{IpAddr, SocketAddr};
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, Weak};
use std::task::{Context, Poll};
use std::time::{Duration, Instant};

use quinn::udp::{EcnCodepoint, RecvMeta, Transmit};
use quinn::{AsyncUdpSocket, UdpPoller};

pub use crate::PathKind;

/// What happens to one datagram.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Verdict {
    Pass,
    Drop,
    /// Held until then (a rate's queue, a delay).
    At(Instant),
}

/// The helper's conditions, asked about every datagram.
pub trait Shaper: Send + Sync + 'static {
    /// Whether anything is shaped now; when not, datagrams take the socket's own path.
    fn active(&self) -> bool;
    /// One datagram of `len` bytes to `peer` (`outgoing`) or from it, on a socket of `path` (an online path's own
    /// kind; `None` on a LAN socket, whose kind follows the peer's address).
    fn datagram(&self, peer: SocketAddr, path: Option<PathKind>, outgoing: bool, len: usize) -> Verdict;
    /// `bytes` went to or came from `peer` untouched while nothing was shaped (the tool's byte counts).
    fn passed(&self, peer: SocketAddr, path: Option<PathKind>, outgoing: bool, bytes: usize);
}

static SHAPER: OnceLock<Arc<dyn Shaper>> = OnceLock::new();

/// Installs the shaper every socket asks from now on (once per process).
pub fn install(shaper: Arc<dyn Shaper>) {
    let _ = SHAPER.set(shaper);
}

fn shaper() -> Option<&'static Arc<dyn Shaper>> {
    SHAPER.get().filter(|s| s.active())
}

/// Counts what passed untouched.
fn passed(peer: SocketAddr, path: Option<PathKind>, outgoing: bool, bytes: usize) {
    if let Some(shaper) = SHAPER.get() {
        shaper.passed(peer, path, outgoing, bytes);
    }
}

/// How often the sending line looks again while datagrams wait (tokio's timers count milliseconds).
const LINE_TICK: Duration = Duration::from_millis(1);
/// How long an idle line waits for a datagram before checking its socket still exists.
const LINE_IDLE: Duration = Duration::from_secs(1);

/// One held datagram, in the order it is due (then the order it came).
struct Held {
    at: Instant,
    seq: u64,
    peer: SocketAddr,
    bytes: Vec<u8>,
    ecn: Option<EcnCodepoint>,
    local: Option<IpAddr>,
}

impl PartialEq for Held {
    fn eq(&self, other: &Self) -> bool {
        (self.at, self.seq) == (other.at, other.seq)
    }
}
impl Eq for Held {}
impl PartialOrd for Held {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}
impl Ord for Held {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        (self.at, self.seq).cmp(&(other.at, other.seq))
    }
}

/// Datagrams waiting to be sent, and the wake-up for the task that sends them.
#[derive(Default)]
struct Line {
    queue: Mutex<BinaryHeap<Reverse<Held>>>,
    wake: tokio::sync::Notify,
}

/// Received datagrams waiting to be handed to quinn, and the timer that wakes it for the next one.
#[derive(Default)]
struct Arrivals {
    queue: BinaryHeap<Reverse<Held>>,
    timer: Option<Pin<Box<tokio::time::Sleep>>>,
}

/// A UDP socket whose datagrams the shaper judges.
pub(crate) struct Shaped {
    inner: Arc<dyn AsyncUdpSocket>,
    path: Option<PathKind>,
    line: Arc<Line>,
    line_started: AtomicBool,
    arrivals: Mutex<Arrivals>,
    seq: AtomicU64,
}

impl fmt::Debug for Shaped {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Shaped").field("inner", &self.inner).finish()
    }
}

/// `inner` behind the shaper; `path`: the kind of an online path's socket (its datagrams are that kind whatever the
/// peer's address, as a loopback test's Internet and relay paths are).
pub(crate) fn wrap(inner: Arc<dyn AsyncUdpSocket>, path: Option<PathKind>) -> Arc<dyn AsyncUdpSocket> {
    Arc::new(Shaped {
        inner,
        path,
        line: Arc::default(),
        line_started: AtomicBool::new(false),
        arrivals: Mutex::default(),
        seq: AtomicU64::new(0),
    })
}

impl Shaped {
    fn next_seq(&self) -> u64 {
        self.seq.fetch_add(1, Ordering::Relaxed)
    }

    /// Queues one datagram for its time; the line's task (started on first use, on the runtime's thread) sends it.
    fn send_later(&self, at: Instant, transmit: &Transmit, bytes: &[u8]) {
        let held = Held {
            at,
            seq: self.next_seq(),
            peer: transmit.destination,
            bytes: bytes.to_vec(),
            ecn: transmit.ecn,
            local: transmit.src_ip,
        };
        self.line.queue.lock().unwrap_or_else(|e| e.into_inner()).push(Reverse(held));
        self.line.wake.notify_one();
        if !self.line_started.swap(true, Ordering::SeqCst) {
            tokio::spawn(run_line(Arc::downgrade(&self.line), Arc::downgrade(&self.inner)));
        }
    }

    /// Everything the socket holds now, judged into the arrivals queue; whether the socket said it has no more.
    fn take_arrivals(
        &self,
        shaper: &Arc<dyn Shaper>,
        arrivals: &mut Arrivals,
        cx: &mut Context,
        bufs: &mut [IoSliceMut<'_>],
        meta: &mut [RecvMeta],
    ) -> io::Result<bool> {
        // A bounded number of passes: past it, the caller asks to be polled again.
        for _ in 0..64 {
            let count = match self.inner.poll_recv(cx, bufs, meta) {
                Poll::Ready(Ok(count)) => count,
                Poll::Ready(Err(error)) => return Err(error),
                Poll::Pending => return Ok(true),
            };
            let now = Instant::now();
            for (buf, meta) in bufs.iter().zip(meta.iter()).take(count) {
                let stride = meta.stride.max(1);
                for datagram in buf[..meta.len.min(buf.len())].chunks(stride) {
                    let at = match shaper.datagram(meta.addr, self.path, false, datagram.len()) {
                        Verdict::Drop => continue,
                        Verdict::Pass => now,
                        Verdict::At(at) => at,
                    };
                    let held = Held {
                        at,
                        seq: self.next_seq(),
                        peer: meta.addr,
                        bytes: datagram.to_vec(),
                        ecn: meta.ecn,
                        local: meta.dst_ip,
                    };
                    arrivals.queue.push(Reverse(held));
                }
            }
        }
        Ok(false)
    }
}

/// Sends each queued datagram when it is due; ends once its socket is gone.
async fn run_line(line: Weak<Line>, inner: Weak<dyn AsyncUdpSocket>) {
    loop {
        let Some(line) = line.upgrade() else { return };
        let wait = {
            let mut queue = line.queue.lock().unwrap_or_else(|e| e.into_inner());
            let now = Instant::now();
            while queue.peek().is_some_and(|Reverse(held)| held.at <= now) {
                let Some(Reverse(held)) = queue.pop() else { break };
                let Some(socket) = inner.upgrade() else { return };
                let transmit = Transmit {
                    destination: held.peer,
                    ecn: held.ecn,
                    contents: &held.bytes,
                    segment_size: None,
                    src_ip: held.local,
                };
                // A full socket buffer drops the datagram, as a full queue would.
                let _ = socket.try_send(&transmit);
            }
            match queue.peek() {
                Some(Reverse(held)) => held.at.saturating_duration_since(now).clamp(LINE_TICK, LINE_IDLE),
                None => LINE_IDLE,
            }
        };
        let _ = tokio::time::timeout(wait, line.wake.notified()).await;
    }
}

impl AsyncUdpSocket for Shaped {
    fn create_io_poller(self: Arc<Self>) -> Pin<Box<dyn UdpPoller>> {
        self.inner.clone().create_io_poller()
    }

    fn try_send(&self, transmit: &Transmit) -> io::Result<()> {
        let Some(shaper) = shaper() else {
            self.inner.try_send(transmit)?;
            passed(transmit.destination, self.path, true, transmit.contents.len());
            return Ok(());
        };
        let size = transmit.segment_size.unwrap_or(transmit.contents.len()).max(1);
        let verdicts: Vec<Verdict> = transmit
            .contents
            .chunks(size)
            .map(|d| shaper.datagram(transmit.destination, self.path, true, d.len()))
            .collect();
        if verdicts.iter().all(|v| *v == Verdict::Pass) {
            return self.inner.try_send(transmit);
        }
        for (datagram, verdict) in transmit.contents.chunks(size).zip(verdicts) {
            match verdict {
                Verdict::Drop => {}
                Verdict::At(at) => self.send_later(at, transmit, datagram),
                Verdict::Pass => {
                    let one = Transmit { contents: datagram, segment_size: None, ..transmit.clone() };
                    let _ = self.inner.try_send(&one);
                }
            }
        }
        Ok(())
    }

    fn poll_recv(
        &self,
        cx: &mut Context,
        bufs: &mut [IoSliceMut<'_>],
        meta: &mut [RecvMeta],
    ) -> Poll<io::Result<usize>> {
        let mut arrivals = self.arrivals.lock().unwrap_or_else(|e| e.into_inner());
        let Some(shaper) = shaper() else {
            if arrivals.queue.is_empty() {
                drop(arrivals);
                let received = self.inner.poll_recv(cx, bufs, meta);
                if let Poll::Ready(Ok(count)) = &received {
                    meta.iter().take(*count).for_each(|m| passed(m.addr, self.path, false, m.len));
                }
                return received;
            }
            // Conditions cleared while datagrams were held: they go now.
            for Reverse(held) in std::mem::take(&mut arrivals.queue) {
                let mut held = held;
                held.at = Instant::now();
                arrivals.queue.push(Reverse(held));
            }
            return deliver(&mut arrivals, cx, bufs, meta, true);
        };
        let drained = match self.take_arrivals(shaper, &mut arrivals, cx, bufs, meta) {
            Ok(drained) => drained,
            Err(error) if arrivals.queue.is_empty() => return Poll::Ready(Err(error)),
            Err(_) => true,
        };
        deliver(&mut arrivals, cx, bufs, meta, drained)
    }

    fn local_addr(&self) -> io::Result<SocketAddr> {
        self.inner.local_addr()
    }

    fn max_transmit_segments(&self) -> usize {
        self.inner.max_transmit_segments()
    }

    fn max_receive_segments(&self) -> usize {
        self.inner.max_receive_segments()
    }

    fn may_fragment(&self) -> bool {
        self.inner.may_fragment()
    }
}

/// Hands quinn the held datagrams that are due, one per buffer; otherwise sets the timer for the next one.
/// `drained`: the socket said it has nothing more (so its waker is registered); else quinn is asked to poll again.
fn deliver(
    arrivals: &mut Arrivals,
    cx: &mut Context,
    bufs: &mut [IoSliceMut<'_>],
    meta: &mut [RecvMeta],
    drained: bool,
) -> Poll<io::Result<usize>> {
    let now = Instant::now();
    let mut count = 0;
    while count < bufs.len().min(meta.len()) {
        if arrivals.queue.peek().is_none_or(|Reverse(held)| held.at > now) {
            break;
        }
        let Some(Reverse(held)) = arrivals.queue.pop() else { break };
        let len = held.bytes.len().min(bufs[count].len());
        bufs[count][..len].copy_from_slice(&held.bytes[..len]);
        meta[count] = RecvMeta { addr: held.peer, len, stride: len, ecn: held.ecn, dst_ip: held.local };
        count += 1;
    }
    if count > 0 {
        return Poll::Ready(Ok(count));
    }
    if !drained {
        cx.waker().wake_by_ref();
        return Poll::Pending;
    }
    if let Some(at) = arrivals.queue.peek().map(|Reverse(held)| held.at) {
        let deadline = tokio::time::Instant::from_std(at);
        let timer = arrivals.timer.get_or_insert_with(|| Box::pin(tokio::time::sleep_until(deadline)));
        timer.as_mut().reset(deadline);
        if timer.as_mut().poll(cx).is_ready() {
            cx.waker().wake_by_ref();
        }
    }
    Poll::Pending
}
