//! BetterAura: opt-in CPU profile of the recorded list calls ([`crate::list::with_state`])
//! and of the draw/bind work below them, with `LARP_PROFILE_HOOKS=1`.
//!
//! Off: one cached bool per call and nothing else. On: time in nanoseconds and
//! calls per hook kind, per draw/bind phase, and how often fast paths or caches
//! took a shortcut. Each counter sits on its own cache line so recording
//! threads only share a line when they hit the same kind.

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

/// Phases of a draw/dispatch bind.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(usize)]
pub(crate) enum Phase {
    /// Everything before `prepare_with` on the hook thread (pipeline probe,
    /// `resolve_indexed`, quad mask check).
    Probe,
    /// `mirror_part` and the quad pipeline pick.
    Prep,
    /// Bind start through pipeline/root cache checks, before the heap, root
    /// signature and pipeline host calls.
    HeadReplay,
    /// Descriptor heaps, root signature and pipeline set (native host calls).
    HeadNative,
    /// After the pipeline set through the cache/epoch preparation before the
    /// stage loop.
    HeadCache,
    /// The whole per-stage loop of `bind`.
    BindStages,
    /// After the stage loop (sent sync/finish, indirect epoch bump).
    BindTail,
    /// `input_buffers`: vertex/index host copies.
    InputBuffers,
    /// `targets_used`: render target and depth use notes.
    TargetsUsed,
    /// Inside one stage: checks before its tables (walks, structures, memory).
    StagePre,
    /// `table_lists` / `sampler_tables` of one stage.
    StageTables,
    /// The `stand()` call on one table (rebuild/carry/owed work), nested in
    /// `StageTables`.
    TableStand,
    /// The record snapshot read of one table's `stand()` (nested in `TableStand`).
    TableRecords,
    /// The layout decode (`tablefill::entries`) of one table's `stand()`
    /// (nested in `TableStand`).
    TableEntries,
    /// The changed list words placed in the list's scratch (nested in
    /// `TableStand`).
    TablePut,
    /// One `list_entry` call resolving a table entry (nested in `TableStand`).
    TableListEntry,
    /// Promoted stage cache eligibility, lookup and pending setup.
    PromotedLookup,
    /// Promoted root SRVs of one stage.
    PromotedSrv,
    /// Promoted table SRVs loop of one stage.
    PromotedTableSrv,
    /// Promoted SRV bundle of one stage.
    PromotedBundle,
    /// Promoted table UAVs loop of one stage.
    PromotedTableUav,
    /// Rest of the promoted block of one stage (UAV bundle).
    PromotedViews,
    /// Promoted sampler tables of one stage.
    PromotedSamplers,
    /// Root constants/user data of one stage.
    StageUserData,
    /// Root CBVs of one stage.
    RootCbv,
    /// Root SRVs of one stage.
    RootSrv,
    /// Promoted CBVs (and pending cache finish) of one stage.
    PromotedCbv,
    /// Root UAV views of one stage.
    StageRootUavs,
}
pub(crate) const PHASE_COUNT: usize = Phase::StageRootUavs as usize + 1;
pub(crate) const PHASE_NAMES: [&str; PHASE_COUNT] = [
    "probe",
    "prep",
    "head_replay",
    "head_native",
    "head_cache",
    "bind_stages",
    "bind_tail",
    "input_buffers",
    "targets_used",
    "stage_pre",
    "stage_tables",
    "table_stand",
    "table_records",
    "table_entries",
    "table_put",
    "table_list_entry",
    "promoted_lookup",
    "promoted_srv",
    "promoted_table_srv",
    "promoted_bundle",
    "promoted_table_uav",
    "promoted_views",
    "promoted_samplers",
    "stage_userdata",
    "root_cbv",
    "root_srv",
    "promoted_cbv",
    "stage_rootuavs",
];

/// Shortcuts, cache outcomes and path counts (counted only while profiling).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(usize)]
pub(crate) enum Fast {
    /// `set_targets` with the same handles and depth as the ones already set.
    TargetsSame,
    /// `tablefill::filled` calls (tables the title refilled).
    TableFills,
    /// `set_table` binds that consumed a fresh fill note.
    TableFillsBound,
    /// `set_table` binds with no fresh fill note.
    TableRebinds,
    /// Stage iterations in `bind`.
    Stages,
    /// Stage iterations whose plan reads tables through lists.
    ListsStages,
    /// Table iterations in `stage_lists`.
    TablesVisited,
    /// Tables whose standing list was reused.
    TablesStood,
    /// Tables whose standing list had to be (re)built/revalidated.
    TablesRebuilt,
    /// Transient table cache (identical refill) hits and misses.
    TransientHits,
    TransientMisses,
    /// Promoted stage cache hits and misses.
    PromotedHits,
    PromotedMisses,
    /// Calls to promoted table view resolution and how many took the
    /// fallback path (per-list slot cache/make).
    PromotedTableViewCalls,
    PromotedFallbackCalls,
    /// Per-list table SRV slot cache hits and misses.
    TableSrvSlotHits,
    TableSrvSlotMisses,
    /// Table entries built by the byte-place fast path vs. `list_entry`.
    StandBytes,
    StandListEntry,
    /// `StagedMemo` lookups: hits and misses (all callers).
    MemoHits,
    MemoMisses,
    /// Promoted table view staged lookup outcomes.
    ProbeQuick,
    ProbeFast,
    ProbeSlow,
    /// Root SRV resolution memo hits and misses.
    RootSrvMemoHits,
    RootSrvMemoMisses,
}
pub(crate) const FAST_COUNT: usize = Fast::RootSrvMemoMisses as usize + 1;
pub(crate) const FAST_NAMES: [&str; FAST_COUNT] = [
    "targets_same",
    "table_fills",
    "table_fills_bound",
    "table_rebinds",
    "stages",
    "list_stages",
    "tables_visited",
    "tables_stood",
    "tables_rebuilt",
    "transient_hits",
    "transient_misses",
    "promoted_hits",
    "promoted_misses",
    "promoted_table_calls",
    "promoted_fallback_calls",
    "table_srv_slot_hits",
    "table_srv_slot_misses",
    "stand_bytes",
    "stand_list_entry",
    "memo_hits",
    "memo_misses",
    "probe_quick",
    "probe_fast",
    "probe_slow",
    "root_srv_memo_hits",
    "root_srv_memo_misses",
];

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

/// Whether list calls, bind phases and path counters are timed
/// (`LARP_PROFILE_HOOKS=1`).
#[inline]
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

/// Adds `n` to a shortcut/cache/path counter; callers check [`on`] first.
#[inline]
pub(crate) fn add_fast(fast: Fast, n: u64) {
    FAST[fast as usize].0.fetch_add(n, Relaxed);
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
