//=============================================================================
// wptr_full.v -- Write-domain pointer, full flag, programmable almost-full,
//                occupancy counter and sticky overflow status.
//-----------------------------------------------------------------------------
// Pointer scheme (Cummings, SNUG 2002):
//   * Binary counter `wbin` of AW+1 bits addresses the memory with wbin[AW-1:0]
//     and carries one extra MSB used to distinguish full from empty.
//   * The Gray-coded version `wptr` is REGISTERED, so the value that crosses
//     into the read clock domain is driven directly by a flip-flop. This is the
//     key CDC requirement -- a combinationally generated Gray code can glitch
//     between flops and be sampled as an illegal code word.
//
// Full is computed one cycle ahead (from wgray_nxt) so the flag is registered
// yet still asserts on the exact cycle the FIFO becomes full. It is
// pessimistic: it de-asserts late by the 2-flop synchronizer latency, which is
// always safe.
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

module wptr_full #(
    parameter AW = 5
) (
    input  wire            wclk,
    input  wire            wrst_n,
    input  wire            winc,
    input  wire [AW:0]     wq2_rptr,      // read Gray pointer, synced into wclk
    input  wire [AW:0]     af_thresh,     // programmable almost-full level
    input  wire            wovf_clr,      // clear sticky overflow

    output wire [AW-1:0]   waddr,
    output reg  [AW:0]     wptr,          // Gray, feeds the CDC synchronizer
    output reg             wfull,
    output reg             walmost_full,
    output reg  [AW:0]     wcount,
    output reg             woverflow
);

    localparam DEPTH = (1 << AW);

    reg [AW:0] wbin;

    // ---- Gray <-> binary helpers -------------------------------------------
    function [AW:0] gray2bin;
        input [AW:0] gray;
        integer i;
        reg [AW:0] b;
        begin
            b[AW] = gray[AW];
            for (i = AW-1; i >= 0; i = i - 1)
                b[i] = b[i+1] ^ gray[i];
            gray2bin = b;
        end
    endfunction

    // ---- Binary / Gray pointer counter -------------------------------------
    wire        do_write  = winc & ~wfull;
    wire [AW:0] wbin_nxt  = wbin + {{AW{1'b0}}, do_write};
    wire [AW:0] wgray_nxt = (wbin_nxt >> 1) ^ wbin_nxt;

    assign waddr = wbin[AW-1:0];

    always @(posedge wclk or negedge wrst_n) begin
        if (!wrst_n) begin
            wbin <= {(AW+1){1'b0}};
            wptr <= {(AW+1){1'b0}};
        end else begin
            wbin <= wbin_nxt;
            wptr <= wgray_nxt;   // registered CDC source
        end
    end

    // ---- Full ---------------------------------------------------------------
    // Full when the next write Gray pointer equals the synchronized read Gray
    // pointer with its TWO most-significant bits inverted. In Gray space that
    // is exactly "same address, MSB wrapped one extra time".
    wire wfull_nxt = (wgray_nxt == {~wq2_rptr[AW:AW-1], wq2_rptr[AW-2:0]});

    always @(posedge wclk or negedge wrst_n) begin
        if (!wrst_n) wfull <= 1'b0;
        else         wfull <= wfull_nxt;
    end

    // ---- Occupancy and programmable almost-full ----------------------------
    // wq2_rptr is converted back to binary so the two pointers can be
    // subtracted. Because the synchronized read pointer lags reality, wcount is
    // pessimistic-high (>= true occupancy) -- the safe direction for a
    // back-pressure signal in the write domain.
    wire [AW:0] rbin_in_w = gray2bin(wq2_rptr);
    wire [AW:0] wfill     = wbin_nxt - rbin_in_w;

    always @(posedge wclk or negedge wrst_n) begin
        if (!wrst_n) begin
            wcount       <= {(AW+1){1'b0}};
            walmost_full <= 1'b0;
        end else begin
            wcount       <= wfill;
            walmost_full <= (wfill >= af_thresh) | wfull_nxt;
        end
    end

    // ---- Sticky overflow status --------------------------------------------
    // Asserted if the writer ever drives winc while wfull is high. The write
    // itself is always blocked, so data is never corrupted; this flag exists so
    // a system-level monitor can detect a misbehaving producer.
    always @(posedge wclk or negedge wrst_n) begin
        if (!wrst_n)            woverflow <= 1'b0;
        else if (winc & wfull)  woverflow <= 1'b1;
        else if (wovf_clr)      woverflow <= 1'b0;
    end

endmodule

`default_nettype wire
