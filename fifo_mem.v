//=============================================================================
// fifo_mem.v -- Dual-port storage array for the asynchronous FIFO
//-----------------------------------------------------------------------------
// SYNC_READ = 0 : combinational (asynchronous) read port.
//                 Required for First-Word Fall-Through, where the head of the
//                 queue must be visible on rdata before rinc is asserted.
//                 Infers distributed RAM in Vivado / a flop array in OpenLane.
//
// SYNC_READ = 1 : registered read port, enabled by rclken.
//                 One-cycle read latency, but infers block RAM in Vivado and
//                 keeps the read-side critical path off the memory array,
//                 which is what closes timing in the ASIC flow.
//
// The write port is always synchronous to wclk. There is no read/write
// collision hazard: the full flag guarantees the write pointer never overtakes
// the read pointer, so waddr != raddr whenever a write is enabled.
//=============================================================================
`timescale 1ns/1ps
`default_nettype none

module fifo_mem #(
    parameter DW        = 16,
    parameter AW        = 5,
    parameter SYNC_READ = 0
) (
    // write port
    input  wire          wclk,
    input  wire          wclken,
    input  wire [AW-1:0] waddr,
    input  wire [DW-1:0] wdata,
    // read port
    input  wire          rclk,
    input  wire          rclken,
    input  wire [AW-1:0] raddr,
    output wire [DW-1:0] rdata
);

    localparam DEPTH = (1 << AW);

    reg [DW-1:0] mem [0:DEPTH-1];

    always @(posedge wclk) begin
        if (wclken) mem[waddr] <= wdata;
    end

    generate
        if (SYNC_READ) begin : g_sync_read
            reg [DW-1:0] rdata_r;
            always @(posedge rclk) begin
                if (rclken) rdata_r <= mem[raddr];
            end
            assign rdata = rdata_r;
        end else begin : g_async_read
            assign rdata = mem[raddr];
        end
    endgenerate

endmodule

`default_nettype wire
