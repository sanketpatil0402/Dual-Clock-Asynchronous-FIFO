//=============================================================================
// rptr_empty.v -- Read-domain pointer, empty flag, programmable almost-empty,
//                 occupancy counter and sticky underflow status.
//-----------------------------------------------------------------------------
// Mirror image of wptr_full. Empty is an exact-match comparison because both
// pointers use the same Gray encoding and the extra MSB already separates the
// "wrapped once more" case, which is full rather than empty.
//
// Empty is pessimistic in the safe direction: it asserts on the exact cycle the
// last word is popped, and de-asserts 2-3 rclk cycles after a write actually
// happens. The reader therefore never sees a location that is still being
// written.
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

module rptr_empty #(
    parameter AW = 5
) (
    input  wire            rclk,
    input  wire            rrst_n,
    input  wire            rinc,
    input  wire [AW:0]     rq2_wptr,      // write Gray pointer, synced into rclk
    input  wire [AW:0]     ae_thresh,     // programmable almost-empty level
    input  wire            runf_clr,      // clear sticky underflow

    output wire [AW-1:0]   raddr,
    output reg  [AW:0]     rptr,          // Gray, feeds the CDC synchronizer
    output wire            do_read,       // qualified pop strobe
    output reg             rempty,
    output reg             ralmost_empty,
    output reg  [AW:0]     rcount,
    output reg             runderflow
);

    reg [AW:0] rbin;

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
    assign do_read = rinc & ~rempty;

    wire [AW:0] rbin_nxt  = rbin + {{AW{1'b0}}, do_read};
    wire [AW:0] rgray_nxt = (rbin_nxt >> 1) ^ rbin_nxt;

    assign raddr = rbin[AW-1:0];

    always @(posedge rclk or negedge rrst_n) begin
        if (!rrst_n) begin
            rbin <= {(AW+1){1'b0}};
            rptr <= {(AW+1){1'b0}};
        end else begin
            rbin <= rbin_nxt;
            rptr <= rgray_nxt;   // registered CDC source
        end
    end

    // ---- Empty --------------------------------------------------------------
    wire rempty_nxt = (rgray_nxt == rq2_wptr);

    always @(posedge rclk or negedge rrst_n) begin
        if (!rrst_n) rempty <= 1'b1;   // a FIFO comes out of reset empty
        else         rempty <= rempty_nxt;
    end

    // ---- Occupancy and programmable almost-empty ---------------------------
    // rq2_wptr lags reality, so rcount is pessimistic-low (<= true occupancy)
    // -- the safe direction for a "how much can I still read" signal.
    wire [AW:0] wbin_in_r = gray2bin(rq2_wptr);
    wire [AW:0] rfill     = wbin_in_r - rbin_nxt;

    always @(posedge rclk or negedge rrst_n) begin
        if (!rrst_n) begin
            rcount        <= {(AW+1){1'b0}};
            ralmost_empty <= 1'b1;
        end else begin
            rcount        <= rfill;
            ralmost_empty <= (rfill <= ae_thresh) | rempty_nxt;
        end
    end

    // ---- Sticky underflow status -------------------------------------------
    always @(posedge rclk or negedge rrst_n) begin
        if (!rrst_n)            runderflow <= 1'b0;
        else if (rinc & rempty) runderflow <= 1'b1;
        else if (runf_clr)      runderflow <= 1'b0;
    end

endmodule

`default_nettype wire
