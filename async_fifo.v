//=============================================================================
// async_fifo.v -- Parameterisable dual-clock asynchronous FIFO  (v2)
//-----------------------------------------------------------------------------
//  Default configuration : 32 deep x 16 bit, 6-bit Gray pointers
//
//  Features
//    * Gray-coded, REGISTERED pointers crossing through 2-flop synchronizers
//    * Single system reset, synchronously de-asserted in each clock domain
//    * Programmable almost-full / almost-empty thresholds (runtime inputs)
//    * Occupancy counters in both domains, each pessimistic in the safe
//      direction (wcount >= true fill, rcount <= true fill)
//    * Sticky overflow / underflow status flags with clear inputs
//    * Selectable output mode:
//        FWFT = 1 -> First-Word Fall-Through, zero read latency, rvalid = !rempty
//        FWFT = 0 -> Standard registered read, 1-cycle latency, BRAM-friendly
//
//  CDC contract
//    Only the two Gray pointer buses cross clock domains. Every other signal is
//    local to its own domain. Both crossings are flop -> 2FF -> flop, so the
//    only timing constraint needed is a max-delay / false-path exception on
//    those two buses (see constraints in the README).
//
//  Threshold ports are quasi-static: change them only while the FIFO is in
//  reset or drained, otherwise the almost-* flags may glitch for one cycle.
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

module async_fifo #(
    parameter DW   = 16,   // data width
    parameter AW   = 5,    // address width  -> DEPTH = 2**AW
    parameter FWFT = 1     // 1 = first-word fall-through, 0 = registered read
) (
    // ---- system --------------------------------------------------------
    input  wire            arst_n,          // single async reset, active low

    // ---- write domain --------------------------------------------------
    input  wire            wclk,
    input  wire            winc,
    input  wire [DW-1:0]   wdata,
    input  wire [AW:0]     af_thresh,       // almost-full  at fill >= af_thresh
    input  wire            wovf_clr,
    output wire            wfull,
    output wire            walmost_full,
    output wire [AW:0]     wcount,
    output wire            woverflow,

    // ---- read domain ---------------------------------------------------
    input  wire            rclk,
    input  wire            rinc,
    input  wire [AW:0]     ae_thresh,       // almost-empty at fill <= ae_thresh
    input  wire            runf_clr,
    output wire [DW-1:0]   rdata,
    output wire            rvalid,
    output wire            rempty,
    output wire            ralmost_empty,
    output wire [AW:0]     rcount,
    output wire            runderflow
);

    localparam DEPTH = (1 << AW);

    // ------------------------------------------------------------------
    // Per-domain reset synchronizers
    // ------------------------------------------------------------------
    // A single asynchronous system reset is used deliberately. Resetting only
    // one side of an asynchronous FIFO desynchronises the two pointers and
    // corrupts the full/empty comparison, so both domains must be reset
    // together -- but each must leave reset synchronously to its OWN clock.
    wire wrst_n, rrst_n;

    rst_sync u_wrst_sync (.clk(wclk), .arst_n(arst_n), .rst_n(wrst_n));
    rst_sync u_rrst_sync (.clk(rclk), .arst_n(arst_n), .rst_n(rrst_n));

    // ------------------------------------------------------------------
    // Pointers
    // ------------------------------------------------------------------
    wire [AW:0]   wptr, rptr;          // Gray, registered in their own domain
    wire [AW:0]   wq2_rptr, rq2_wptr;  // after 2-flop synchronization
    wire [AW-1:0] waddr, raddr;
    wire          do_read;

    // read Gray pointer -> write clock domain
    sync_2ff #(.W(AW+1)) u_sync_r2w (
        .dclk   (wclk),
        .drst_n (wrst_n),
        .din    (rptr),
        .dout   (wq2_rptr)
    );

    // write Gray pointer -> read clock domain
    sync_2ff #(.W(AW+1)) u_sync_w2r (
        .dclk   (rclk),
        .drst_n (rrst_n),
        .din    (wptr),
        .dout   (rq2_wptr)
    );

    wptr_full #(.AW(AW)) u_wptr_full (
        .wclk         (wclk),
        .wrst_n       (wrst_n),
        .winc         (winc),
        .wq2_rptr     (wq2_rptr),
        .af_thresh    (af_thresh),
        .wovf_clr     (wovf_clr),
        .waddr        (waddr),
        .wptr         (wptr),
        .wfull        (wfull),
        .walmost_full (walmost_full),
        .wcount       (wcount),
        .woverflow    (woverflow)
    );

    rptr_empty #(.AW(AW)) u_rptr_empty (
        .rclk          (rclk),
        .rrst_n        (rrst_n),
        .rinc          (rinc),
        .rq2_wptr      (rq2_wptr),
        .ae_thresh     (ae_thresh),
        .runf_clr      (runf_clr),
        .raddr         (raddr),
        .rptr          (rptr),
        .do_read       (do_read),
        .rempty        (rempty),
        .ralmost_empty (ralmost_empty),
        .rcount        (rcount),
        .runderflow    (runderflow)
    );

    // ------------------------------------------------------------------
    // Storage
    // ------------------------------------------------------------------
    wire [DW-1:0] mem_dout;

    fifo_mem #(
        .DW        (DW),
        .AW        (AW),
        .SYNC_READ (FWFT ? 0 : 1)
    ) u_mem (
        .wclk   (wclk),
        .wclken (winc & ~wfull),
        .waddr  (waddr),
        .wdata  (wdata),
        .rclk   (rclk),
        .rclken (do_read),
        .raddr  (raddr),
        .rdata  (mem_dout)
    );

    // ------------------------------------------------------------------
    // Read data path / output mode
    // ------------------------------------------------------------------
    generate
        if (FWFT) begin : g_fwft
            // Head of the queue is permanently presented on rdata. rinc is a
            // pop-acknowledge: the consumer takes rdata on any cycle where
            // rvalid & rinc are both high.
            assign rdata  = mem_dout;
            assign rvalid = ~rempty;
        end else begin : g_std
            // Classic FIFO handshake: assert rinc, data appears one rclk later
            // together with rvalid.
            reg rvalid_r;
            always @(posedge rclk or negedge rrst_n) begin
                if (!rrst_n) rvalid_r <= 1'b0;
                else         rvalid_r <= do_read;
            end
            assign rdata  = mem_dout;
            assign rvalid = rvalid_r;
        end
    endgenerate

    // ------------------------------------------------------------------
    // Simulation-only sanity checks (stripped by synthesis)
    // ------------------------------------------------------------------
`ifndef SYNTHESIS
    always @(posedge wclk) begin
        if (wrst_n && wfull && !walmost_full)
            $display("[%0t] ASSERT FAIL: wfull without walmost_full", $time);
        if (wrst_n && wcount > DEPTH)
            $display("[%0t] ASSERT FAIL: wcount=%0d exceeds DEPTH", $time, wcount);
    end
    always @(posedge rclk) begin
        if (rrst_n && rempty && !ralmost_empty)
            $display("[%0t] ASSERT FAIL: rempty without ralmost_empty", $time);
        if (rrst_n && rcount > DEPTH)
            $display("[%0t] ASSERT FAIL: rcount=%0d exceeds DEPTH", $time, rcount);
    end
`endif

endmodule

`default_nettype wire
