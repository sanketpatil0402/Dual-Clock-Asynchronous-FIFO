//=============================================================================
// rst_sync.v -- Asynchronous-assert / synchronous-de-assert reset synchronizer
//-----------------------------------------------------------------------------
// A raw asynchronous reset that de-asserts close to a clock edge violates the
// recovery/removal timing of the flops it feeds. Different flops then come out
// of reset on different cycles, which in a FIFO means the write and read
// pointers can start from inconsistent states.
//
// This block asserts rst_n asynchronously (so reset works even with no clock)
// and de-asserts it synchronously to `clk`, guaranteeing every flop in the
// domain leaves reset on the same edge.
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

module rst_sync (
    input  wire clk,
    input  wire arst_n,   // asynchronous, active-low, from system
    output wire rst_n     // async-asserted, sync-de-asserted, active-low
);

    (* ASYNC_REG = "TRUE" *) reg q1, q2;

    always @(posedge clk or negedge arst_n) begin
        if (!arst_n) begin
            q1 <= 1'b0;
            q2 <= 1'b0;
        end else begin
            q1 <= 1'b1;
            q2 <= q1;
        end
    end

    assign rst_n = q2;

endmodule

`default_nettype wire
