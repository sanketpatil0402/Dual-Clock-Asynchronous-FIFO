# Dual-Clock Asynchronous FIFO (v2)

A parameterisable dual-clock FIFO in Verilog-2001, with programmable almost-full /
almost-empty thresholds, occupancy counters in both clock domains, sticky
overflow/underflow status, and a selectable first-word-fall-through or registered
read interface.

Default build: **32 entries × 16 bits, 6-bit Gray pointers.**
Verified across six clock-ratio corners with a reference-model scoreboard —
**4,749 words compared per run, zero errors** in all three regression modes.

```
make          # runs everything: FWFT mode, standard mode, and the CDC skew corner
```

---

## Why v2

v1 of this project was a textbook Gray-pointer FIFO. It simulated cleanly, but it
had two defects of the exact kind Cummings calls the *"99 % correct trap"* —
bugs that pass simulation and only surface in silicon:

1. **The Gray pointer was generated combinationally** (`always @(*)`) and fed
   straight into the synchronizer. The whole safety argument for Gray coding
   assumes the crossing bus is driven by a **flip-flop**; combinational logic can
   glitch on its way to the synchronizer and be captured as a code word that was
   never actually asserted.
2. **The two clock domains had independent resets.** Resetting one side alone
   zeroes one pointer while the other keeps counting, which corrupts the
   full/empty comparison and silently destroys data.

Neither of these fails in a zero-delay RTL simulation, which is precisely why
they were still there. v2 fixes both structurally and adds the status/threshold
interface a real system needs. Full change list: [`SPEC.md` §10](SPEC.md).

---

## Architecture

```
                 wclk domain                    │        rclk domain
                                                │
  winc ──┐                                      │
 wdata ──┤   ┌───────────────┐                  │   ┌───────────────┐
         └──▶│   wptr_full   │                  │   │  rptr_empty   │◀── rinc
             │  bin counter  │                  │   │  bin counter  │
             │  bin→gray     │                  │   │  bin→gray     │
             │  full flag    │                  │   │  empty flag   │
             │  gray→bin     │                  │   │  gray→bin     │
             │  wcount / a-f │                  │   │  rcount / a-e │
             └──┬────────┬───┘                  │   └───┬────────┬──┘
        waddr   │        │ wptr (gray, REGISTERED)      │ rptr   │  raddr
         ┌──────┘        └──────────┬───────────┼───────┼──┐     └──────┐
         │                          ▼           │       │  │            │
         │                   ┌────────────┐     │       │  │            │
         │                   │  sync_2ff  │─────┼───────┘  │            │
         │                   │  (w → r)   │     │          │            │
         │                   └────────────┘     │          │            │
         │      ┌────────────┐                  │          │            │
         │      │  sync_2ff  │◀─────────────────┼──────────┘            │
         │      │  (r → w)   │                  │                       │
         │      └────────────┘                  │                       │
         │                                      │                       │
         ▼                                      │                       ▼
     ┌───────────────────────────────────────────────────────────────────────┐
     │                    fifo_mem   32 × 16   dual port                      │
     │        write port @ wclk          │        read port @ rclk            │
     └───────────────────────────────────────────────────────────────────────┘
                                                │                    │
                                                │                    ▼
                                                │              rdata / rvalid

  arst_n ──▶ rst_sync(wclk) ──▶ wrst_n          │  arst_n ──▶ rst_sync(rclk) ──▶ rrst_n
```

Only the two Gray pointer buses cross the boundary. Everything else is local to
its own domain.

### Files

| File | Role |
|---|---|
| `rtl/async_fifo.v` | Top level, read-output mode select, sim assertions |
| `rtl/wptr_full.v` | Write pointer, `full`, `almost_full`, `wcount`, sticky overflow |
| `rtl/rptr_empty.v` | Read pointer, `empty`, `almost_empty`, `rcount`, sticky underflow |
| `rtl/sync_2ff.v` | 2-flop CDC synchronizer (+ optional skew injection model) |
| `rtl/rst_sync.v` | Async-assert / sync-de-assert reset synchronizer |
| `rtl/fifo_mem.v` | Dual-port memory, async- or sync-read |
| `tb/tb_async_fifo.v` | Self-checking testbench with reference model |

---

## Feature summary

| Feature | Detail |
|---|---|
| Depth / width | `2**AW` × `DW`, default 32 × 16 |
| CDC | 6-bit Gray pointers, registered, through 2-flop synchronizers |
| Reset | One `arst_n`; async assert, sync de-assert per domain |
| Programmable thresholds | `af_thresh`, `ae_thresh` as runtime inputs |
| Occupancy | `wcount` (pessimistic-high), `rcount` (pessimistic-low) |
| Error status | Sticky `woverflow` / `runderflow` with clear inputs |
| Read modes | `FWFT=1` → 0-cycle fall-through · `FWFT=0` → 1-cycle registered, BRAM-inferable |
| Throughput | 1 word/clock in both modes |

---

## Verification

### Reference-model scoreboard

A write-domain monitor records every word the FIFO actually accepts; a
read-domain checker pops the model and compares it against `rdata` on **every
single transfer**. Data corruption and ordering violations are caught
transaction-by-transaction, not spot-checked. Flag/counter invariants
(`wfull ⇒ wcount == DEPTH`, `rempty ⇒ rcount == 0`, `wfull ⇒ walmost_full`, …)
are asserted continuously on every clock edge of the whole run.

### Test list

| # | Test |
|---|---|
| 1 | Reset state |
| 2 | Single write / read data integrity |
| 3 | Fill to full — boundary flags and counters |
| 4 | Overflow protection + sticky flag + clear |
| 5 | Drain to empty — boundary flags and counters |
| 6 | Underflow protection + sticky flag + clear |
| 7 | Almost-full threshold sweep (8/16/24/32) — checked low at *N*−1, high at *N* |
| 8 | Almost-empty threshold sweep (0/4/8/12) |
| 9 | Pointer wraparound — 8 fill/drain cycles, Gray MSB toggled 8× |
| 10 | Stress: 100 MHz write / 50 MHz read (write-throttled) |
| 11 | Stress: 50 MHz write / 100 MHz read (read-starved) |
| 12 | Stress: 100 / 97.3 MHz — near-equal, non-harmonic |
| 13 | Stress: 250 MHz write / 20 MHz read — 12.5× ratio, permanently full |
| 14 | 2,048-word random bursty traffic with thresholds active |

### CDC skew corner — making the Gray encoding *testable*

A zero-delay RTL simulation cannot prove a Gray pointer is necessary: a binary
pointer works perfectly in simulation and only fails in hardware. `make skew`
compiles with `-DCDC_SKEW`, which gives every bit of the crossing bus an
independent random routing delay (0–0.8 ns) between the source flop and the
synchronizer.

Result of swapping the Gray pointers for plain binary pointers:

| Build | Binary pointers |
|---|---|
| Normal regression | **PASS** — the bug is invisible |
| `make skew` | **FAIL** — 21 errors, `rcount exceeded DEPTH`, data mismatches |

The correct Gray-coded design passes both, because only one bit ever moves and
bit skew cannot produce an illegal code word.

### Mutation testing

Six classic async-FIFO bugs were injected to confirm the testbench actually has
teeth:

| Injected bug | Caught? |
|---|---|
| Full comparison missing the MSB inversion | ✅ |
| Memory write not gated by `full` | ✅ (data mismatch, `0xdead`) |
| Read pointer increments on `rinc` without `~rempty` | ✅ (`rcount exceeded DEPTH`) |
| Almost-full uses `>` instead of `>=` | ✅ (threshold sweep) |
| Binary pointers instead of Gray | ✅ *only under* `make skew` |
| Synchronizer reduced to one flop | ❌ — not detectable in RTL sim (MTBF, not function) |

The last row is stated honestly: single-flop versus two-flop synchronization is a
mean-time-between-failure question, not a functional one, and no zero-delay
simulator can distinguish them. It is enforced structurally instead — the
synchronizer is an isolated `sync_2ff` cell that CDC tooling and the timing
constraints in [`SPEC.md` §8](SPEC.md) can target by name.

### Results

```
==============================================================
  REGRESSION SUMMARY   (FWFT = 1)
--------------------------------------------------------------
  Directed + stress tests run : 14
  Words pushed through FIFO   : 4749
  Words compared vs reference : 4749
  Clock-ratio corners covered : 6 (0.50x, 1.028x, 1.60x, 2.00x, 12.5x, +wraparound)
  Errors                      : 0
==============================================================
  RESULT: PASS -- zero data, ordering or flag errors
```

Committed logs: [`sim/regression_fwft.log`](sim/regression_fwft.log),
[`sim/regression_std.log`](sim/regression_std.log),
[`sim/regression_skew.log`](sim/regression_skew.log).

---

## Synthesis

`make synth` runs technology-independent synthesis with Yosys — the same
front end OpenLane uses before mapping to sky130 standard cells.

| Metric | 32 × 16, `FWFT = 1` |
|---|---|
| Flip-flops | 580 (512 storage + 68 pointer / CDC / status) |
| Cells after `opt -full` | 1,383 |
| Combinational depth | Gray↔binary XOR chain, 6 bits |

For an FPGA build, `FWFT = 0` infers block RAM for the array and drops the
storage flops to zero.

---

## Usage

```verilog
async_fifo #(
    .DW   (16),
    .AW   (5),     // 32 entries
    .FWFT (1)      // first-word fall-through
) u_fifo (
    .arst_n        (arst_n),

    .wclk          (wclk),
    .winc          (winc),
    .wdata         (wdata),
    .af_thresh     (6'd28),      // back-pressure 4 entries early
    .wovf_clr      (1'b0),
    .wfull         (wfull),
    .walmost_full  (walmost_full),
    .wcount        (wcount),
    .woverflow     (woverflow),

    .rclk          (rclk),
    .rinc          (rinc),
    .ae_thresh     (6'd4),
    .runf_clr      (1'b0),
    .rdata         (rdata),
    .rvalid        (rvalid),
    .rempty        (rempty),
    .ralmost_empty (ralmost_empty),
    .rcount        (rcount),
    .runderflow    (runderflow)
);
```

Timing constraints for the two CDC buses are in [`SPEC.md` §8](SPEC.md).

## Make targets

| Target | Action |
|---|---|
| `make` | FWFT + standard + skew regressions |
| `make fwft` / `make std` / `make skew` | Individual regressions |
| `make wave` | Dump `sim/async_fifo.vcd` for GTKWave |
| `make lint` | Elaborate-only pass, all warnings |
| `make synth` | Yosys generic synthesis + cell statistics |
| `make clean` | Remove build products |

Requires `iverilog` (≥ 11) and, for `make synth`, `yosys`.

---

## Reference

C. E. Cummings, *"Simulation and Synthesis Techniques for Asynchronous FIFO
Design"*, SNUG 2002.

