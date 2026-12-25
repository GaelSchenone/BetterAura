//! BetterAura: opt-in CPU profile of the recorded list calls ([`crate::list::with_state`])
//! and of the draw/bind work below them, with `LARP_PROFILE_HOOKS=1`.
//!
//! Off: one cached bool per call and nothing else. On: time in nanoseconds and
//! calls per hook kind, per draw/bind phase, and how often a fast path skipped
//! resolve work. Each counter sits on its own cache line so recording threads
//! only share a line when they hit the same kind.

use std::sync::OnceLock;
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};

/// The recorded list calls measured at `with_state`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(usize)]
pub(crate) enum Hook {
    Reset,
    SetPipeline,
    Topology,
    Viewports,
    Scissors,
    BlendFactor,
    StencilRef,
    DepthBounds,
    QuadMask,
    Heaps,
    Table,
    Constants,
    View,
    Srv,
    Uav,
    IndexBuffer,
    VertexBuffers,
    Targets,
    Draw,
    DrawIndexed,
    Dispatch,
    Other,
}
pub(crate) const HOOK_COUNT: usize = Hook::Other as usize + 1;
pub(crate) const HOOK_NAMES: [&str; HOOK_COUNT] = [
    "reset",
    "pipeline",
    "topology",
    "viewports",
    "scissors",
    "blend",
    "stencil",
    "depth_bounds",
    "quad_mask",
    "heaps",
    "table",
    "constants",
    "view",
    "srv",
    "uav",
    "index",
    "vertex",
    "targets",
    "draw",
    "draw_indexed",
    "dispatch",
    "other",
];

/// Phases below a draw (or dispatch) bind.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(usize)]
pub(crate) enum Phase {
    /// Everything before `prepare_with` on the hook thread (pipeline probe,
    /// `resolve_indexed`, quad mask check).
    Probe,
    /// `mirror_part` and the quad pipeline pick.
    Prep,
    /// Bind setup up to the stage loop.
    BindHead,
    /// The per-stage loop: tables, promoted views, root views, constants.
    BindStages,
    /// After the stage loop: sampler tables, user data, root views/UAVs.
    BindTail,
    /// `input_buffers`: vertex/index host copies.
    InputBuffers,
    /// `targets_used`: render target and depth use notes.
    TargetsUsed,
}
pub(crate) const PHASE_COUNT: usize = Phase::TargetsUsed as usize + 1;
pub(crate) const PHASE_NAMES: [&str; PHASE_COUNT] = [
    "probe",
    "prep",
    "bind_head",
    "bind_stages",
    "bind_tail",
    "input_buffers",
    "targets_used",
];

/// Short-circuits that skipped work (counted only while profiling is on).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(usize)]
pub(crate) enum Fast {
    /// `set_targets` with the same handles and depth as the ones already set.
    TargetsSame,
}
pub(crate) const FAST_COUNT: usize = Fast::TargetsSame as usize + 1;
pub(crate) const FAST_NAMES: [&str; FAST_COUNT] = ["targets_same"];

#[repr(align(64))]
struct Stat {
    ns: AtomicU64,
    calls: AtomicU64,
}

impl Stat {
    const fn new() -> Self {
        Self { ns: AtomicU64::new(0), calls: AtomicU64::new(0) }
    }

    #[inline]
    fn add(&self, ns: u64) {
        self.ns.fetch_add(ns, Relaxed);
        self.calls.fetch_add(1, Relaxed);
    }

    fn take(&self) -> (u64, u64) {
        (self.ns.swap(0, Relaxed), self.calls.swap(0, Relaxed))
    }
}

static HOOKS: [Stat; HOOK_COUNT] = [const { Stat::new() }; HOOK_COUNT];
static PHASES: [Stat; PHASE_COUNT] = [const { Stat::new() }; PHASE_COUNT];

#[repr(align(64))]
struct FastCount(AtomicU64);
static FAST: [FastCount; FAST_COUNT] = [const { FastCount(AtomicU64::new(0)) }; FAST_COUNT];

/// Whether list calls and draw phases are timed (`LARP_PROFILE_HOOKS=1`).
pub(crate) fn on() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| {
        let on = std::env::var("LARP_PROFILE_HOOKS")
            .ok()
            .is_some_and(|v| v.trim() == "1" || v.trim().eq_ignore_ascii_case("on"));
        if on {
            tracing::info!("perf: profiling time inside recorded list calls (LARP_PROFILE_HOOKS)");
        }
        on
    })
}

#[inline]
pub(crate) fn add_hook(hook: Hook, ns: u64) {
    HOOKS[hook as usize].add(ns);
}

#[inline]
pub(crate) fn add_phase(phase: Phase, ns: u64) {
    PHASES[phase as usize].add(ns);
}

/// Adds one `fast` short-circuit; callers check [`on`] first.
#[inline]
pub(crate) fn add_fast(fast: Fast) {
    FAST[fast as usize].0.fetch_add(1, Relaxed);
}

/// Closes the phase `phase` started at `*since` and restarts the clock there
/// when profiling is on. Does nothing when `*since` is `None`.
#[inline]
pub(crate) fn mark(phase: Phase, since: &mut Option<std::time::Instant>) {
    if let Some(t) = since.take() {
        let now = std::time::Instant::now();
        add_phase(phase, now.duration_since(t).as_nanos() as u64);
        *since = Some(now);
    }
}

/// Closes a phase started with `mark` without recording it.
#[inline]
pub(crate) fn restart(since: &mut Option<std::time::Instant>) {
    if since.is_some() {
        *since = Some(std::time::Instant::now());
    }
}

/// Counters since the last take, per hook kind and per phase: (ns, calls).
pub(crate) struct Report {
    pub hooks: [(u64, u64); HOOK_COUNT],
    pub phases: [(u64, u64); PHASE_COUNT],
    pub fast: [u64; FAST_COUNT],
}

impl Report {
    pub(crate) fn hooks_idle(&self) -> bool {
        self.hooks.iter().all(|&(_, calls)| calls == 0)
    }
}

pub(crate) fn take() -> Report {
    let hooks = std::array::from_fn(|i| HOOKS[i].take());
    let phases = std::array::from_fn(|i| PHASES[i].take());
    let fast = std::array::from_fn(|i| FAST[i].0.swap(0, Relaxed));
    Report { hooks, phases, fast }
}
