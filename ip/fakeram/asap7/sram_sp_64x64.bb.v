// synth-only blackbox, sim uses the behavioural model
`default_nettype none
(* blackbox *) module sram_sp_64x64 (
    input  logic        clk,
    input  logic        ce_in,
    input  logic        we_in,
    input  logic [5:0]  addr_in,
    input  logic [63:0] wd_in,
    input  logic [63:0] w_mask_in,
    output logic [63:0] rd_out
);
endmodule
`default_nettype wire
