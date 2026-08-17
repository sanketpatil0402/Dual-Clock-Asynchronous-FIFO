//=============================================================================
// sync_2ff.v -- Parameterised two-flip-flop CDC synchronizer
//-----------------------------------------------------------------------------
// Used ONLY for Gray-coded pointers. Because a Gray code changes exactly one
// bit per increment, at most one bit of the bus can be in flux when the
// destination clock samples it, so the synchronizer always resolves to either
// the old value or the new value -- never to an illegal intermediate code.
//
// The ASYNC_REG attribute tells Vivado to place the two flops in the same
// slice to maximise MTBF; it is ignored by simulators and by Yosys/OpenLane.
//
// CDC_SKEW (simulation only)
//   Compiling with -DCDC_SKEW inserts an independent random delay on every bit
//   of the crossing bus, emulating routing skew between the source flop and
//   the synchronizer. This is what makes the Gray encoding *testable* in a
//   zero-delay RTL simulation: a Gray bus is provably immune to bit skew
//   because only one bit ever moves, whereas a binary pointer decodes to a
//   garbage value and breaks the full/empty comparison.
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

`ifndef CDC_SKEW_MAX
  `define CDC_SKEW_MAX 0.80   // ns of peak bit-to-bit skew on the crossing
`endif

module sync_2ff #(
    parameter W = 1
) (
    input  wire         dclk,    // destination clock
    input  wire         drst_n,  // destination-domain reset (from rst_sync)
    input  wire [W-1:0] din,     // source-domain data (must be flop-driven)
    output wire [W-1:0] dout
);

    wire [W-1:0] din_x;

`ifdef CDC_SKEW
    genvar gi;
    generate
        for (gi = 0; gi < W; gi = gi + 1) begin : g_skew
            reg  bit_d;
            real dly;
            initial bit_d = 1'b0;
            always @(din[gi]) begin
                dly = (({$random} % 1000) / 1000.0) * `CDC_SKEW_MAX;
                #(dly) bit_d = din[gi];
            end
            assign din_x[gi] = bit_d;
        end
    endgenerate
`else
    assign din_x = din;
`endif

    (* ASYNC_REG = "TRUE" *) reg [W-1:0] q1, q2;

    always @(posedge dclk or negedge drst_n) begin
        if (!drst_n) begin
            q1 <= {W{1'b0}};
            q2 <= {W{1'b0}};
        end else begin
            q1 <= din_x;
            q2 <= q1;
        end
    end

    assign dout = q2;

endmodule

`default_nettype wire
