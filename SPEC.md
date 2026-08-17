# Specification — Dual-Clock Asynchronous FIFO (v2)

Document version 2.0 · supersedes v1 (32×16, fixed full/empty only)

---

## 1. Overview

`async_fifo` is a parameterisable dual-clock FIFO that transfers data between two
completely unrelated clock domains. Only two signals cross the clock boundary —
the write and read Gray-coded pointers — and both cross through registered
two-flop synchronizers.

Default configuration: **32 entries × 16 bits**, 6-bit Gray pointers.

---

## 2. Parameters

| Parameter | Legal range | Default | Description |
|---|---|---|---|
| `DW`   | ≥ 1 | 16 | Data width in bits |
| `AW`   | ≥ 2 | 5  | Address width; `DEPTH = 2**AW` = 32 |
| `FWFT` | 0 or 1 | 1 | Read-output mode (§6) |

`AW ≥ 2` is required because the full comparison inverts the top **two** bits of
the Gray pointer.

---

## 3. Port list

### System

| Port | Dir | Width | Description |
|---|---|---|---|
| `arst_n` | in | 1 | Asynchronous, active-low system reset. Asserted asynchronously, de-asserted synchronously in each domain by an internal `rst_sync`. |

### Write domain (`wclk`)

| Port | Dir | Width | Description |
|---|---|---|---|
| `wclk` | in | 1 | Write clock |
| `winc` | in | 1 | Write request. A write is committed on the rising edge where `winc & ~wfull`. |
| `wdata` | in | `DW` | Write data, sampled with `winc` |
| `af_thresh` | in | `AW+1` | Programmable almost-full level. Quasi-static. |
| `wovf_clr` | in | 1 | Single-cycle clear for `woverflow` |
| `wfull` | out | 1 | FIFO full. Registered. |
| `walmost_full` | out | 1 | `wcount >= af_thresh`, OR'd with `wfull` |
| `wcount` | out | `AW+1` | Occupancy as seen from the write domain |
| `woverflow` | out | 1 | Sticky: set if `winc` was ever driven while `wfull` |

### Read domain (`rclk`)

| Port | Dir | Width | Description |
|---|---|---|---|
| `rclk` | in | 1 | Read clock |
| `rinc` | in | 1 | Read/pop request. A pop occurs where `rinc & ~rempty`. |
| `ae_thresh` | in | `AW+1` | Programmable almost-empty level. Quasi-static. |
| `runf_clr` | in | 1 | Single-cycle clear for `runderflow` |
| `rdata` | out | `DW` | Read data (see §6) |
| `rvalid` | out | 1 | Read data qualifier (see §6) |
| `rempty` | out | 1 | FIFO empty. Registered, `1` out of reset. |
| `ralmost_empty` | out | 1 | `rcount <= ae_thresh`, OR'd with `rempty` |
| `rcount` | out | `AW+1` | Occupancy as seen from the read domain |
| `runderflow` | out | 1 | Sticky: set if `rinc` was ever driven while `rempty` |

---

## 4. Pointer and flag algorithm

Both pointers are `AW+1` bits wide. Bits `[AW-1:0]` address the memory; the extra
MSB distinguishes *full* from *empty* when the two pointers land on the same
address.

**Binary counter → Gray → register → synchronize.** The Gray value is computed
combinationally from `bin_next` but is then **captured in a flip-flop** before
leaving the domain:

```
wbin_nxt  = wbin + (winc & ~wfull)
wgray_nxt = (wbin_nxt >> 1) ^ wbin_nxt
wptr      <= wgray_nxt              // registered CDC source
```

**Full** (write domain, registered, computed one cycle ahead):

```
wfull <= ( wgray_nxt == { ~wq2_rptr[AW:AW-1], wq2_rptr[AW-2:0] } )
```

**Empty** (read domain, registered, computed one cycle ahead):

```
rempty <= ( rgray_nxt == rq2_wptr )
```

### Flag timing contract

| | Assertion | De-assertion |
|---|---|---|
| `wfull` | Exact — asserts on the cycle the FIFO becomes full | Late by 2–3 `wclk` (synchronizer latency) |
| `rempty` | Exact — asserts on the cycle the last word is popped | Late by 2–3 `rclk` |

Late de-assertion is **pessimism in the safe direction**: the FIFO may briefly
claim to be fuller/emptier than it truly is, which costs a small amount of
throughput but can never cause an overwrite or a read of unwritten data.

---

## 5. Occupancy counters and programmable thresholds

The synchronized Gray pointer is converted back to binary and subtracted from the
local binary pointer:

| Output | Expression | Bias | Why the bias is safe |
|---|---|---|---|
| `wcount` | `wbin_nxt − gray2bin(wq2_rptr)` | ≥ true occupancy | Write side over-estimates how full it is → back-pressure is conservative |
| `rcount` | `gray2bin(rq2_wptr) − rbin_nxt` | ≤ true occupancy | Read side under-estimates how much data is available → never reads early |

Both counters are exact once traffic stops and the synchronizers settle.

Threshold semantics:

* `walmost_full` = `(wcount >= af_thresh) | wfull` — legal `af_thresh`: `1 … DEPTH`
* `ralmost_empty` = `(rcount <= ae_thresh) | rempty` — legal `ae_thresh`: `0 … DEPTH-1`

Setting `af_thresh = DEPTH` and `ae_thresh = 0` makes the almost-flags identical
to `wfull` / `rempty`, i.e. the v1 behaviour.

The thresholds are inputs rather than parameters so a producer with a known
pipeline latency *L* can set `af_thresh = DEPTH − L` at runtime and stop *L*
cycles before the FIFO actually fills.

---

## 6. Read output modes

### `FWFT = 1` — First-Word Fall-Through (default)

The head of the queue is permanently presented on `rdata`; `rvalid = ~rempty`.
`rinc` is a *pop-acknowledge*: the consumer takes the word on any cycle where
`rvalid & rinc`.

* Read latency: **0 cycles**
* Handshake: directly compatible with AXI-Stream / ready-valid
* Memory: asynchronous-read array (distributed RAM in Vivado, flop array in ASIC)

### `FWFT = 0` — Standard registered read

`rinc` requests a word; `rdata` and `rvalid` appear **one `rclk` later**.

* Read latency: **1 cycle**
* Memory: synchronous-read array → infers block RAM in Vivado, and keeps the
  memory out of the read-side critical path in the ASIC flow

Both modes deliver one word per clock at full rate; they differ only in latency
and in the memory style inferred.

---

## 7. Reset

`arst_n` is the **only** reset input. It is fanned out to two `rst_sync` blocks,
one per clock domain, each of which asserts its local reset asynchronously and
de-asserts it synchronously to its own clock.

> **Design note.** v1 exposed independent `wrst` and `rrst` inputs. That is a
> latent bug: resetting one domain alone zeroes one pointer while the other keeps
> counting, so the full/empty comparison — and therefore the data — is corrupted
> until both sides are reset again. v2 removes the possibility by construction.

Reset state: `wcount = rcount = 0`, `rempty = 1`, `ralmost_empty = 1`,
`wfull = 0`, `woverflow = runderflow = 0`.

---

## 8. CDC contract for the physical implementation

Signals crossing clock domains: **`wptr[AW:0]` and `rptr[AW:0]` only.** Both are
flop-driven and land on the first stage of a `sync_2ff`.

Required timing exceptions:

```tcl
# Vivado (XDC)
set_clock_groups -asynchronous -group [get_clocks wclk] -group [get_clocks rclk]
set_max_delay -datapath_only -from [get_cells {u_wptr_full/wptr_reg[*]}] \
                             -to   [get_cells {u_sync_w2r/q1_reg[*]}] 5.0
set_max_delay -datapath_only -from [get_cells {u_rptr_empty/rptr_reg[*]}] \
                             -to   [get_cells {u_sync_r2w/q1_reg[*]}] 5.0
```

`-datapath_only` (rather than a plain false path) bounds the skew between the
bits of the Gray bus. The Gray encoding tolerates skew up to roughly one
destination clock period; the constraint keeps the design well inside that.

---

## 9. Guarantees

1. No word is ever overwritten before it is read.
2. No location is ever read before it is written.
3. Words leave in exactly the order they entered.
4. `wfull` and `rempty` are never both wrong in the unsafe direction, for any
   ratio or phase relationship between `wclk` and `rclk`.
5. `winc` while `wfull` is silently discarded and flagged in `woverflow`;
   `rinc` while `rempty` is silently ignored and flagged in `runderflow`.

---

## 10. Changes from v1

| # | v1 | v2 | Consequence |
|---|---|---|---|
| 1 | Gray pointer generated combinationally from the binary counter (`always @(*)`) | Gray pointer registered in its own domain | The CDC source is now a flop; a combinational Gray bus can glitch between the source logic and the synchronizer and be captured as an illegal code |
| 2 | Two independent async resets `wrst` / `rrst` | Single `arst_n` + per-domain reset synchronizers | Removes pointer desynchronisation; fixes recovery/removal timing |
| 3 | `full` compared the *current* Gray pointer | Compared against `wgray_nxt`, registered output | Registered flag, exact assertion, no combinational path from the synchronizer to the `full` output |
| 4 | Only `full` / `empty` | + `almost_full` / `almost_empty` with runtime thresholds | Usable back-pressure for pipelined producers/consumers |
| 5 | No occupancy visibility | + `wcount` / `rcount` | Both domains can see fill level |
| 6 | Illegal writes/reads silently ignored | + sticky `woverflow` / `runderflow` with clear | System-level observability of a misbehaving producer/consumer |
| 7 | Async-read memory only | `FWFT` parameter selects async-read (0-cycle) or sync-read (1-cycle, BRAM-inferable) | One RTL covers both integration styles |
| 8 | Single flat module | 6 modules (`rst_sync`, `sync_2ff`, `fifo_mem`, `wptr_full`, `rptr_empty`, `async_fifo`) | Synchronizers are isolated cells that CDC tools and constraints can target by name |
