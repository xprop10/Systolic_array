// Synthesis blackbox; simulation uses the generated behavioural model.
`default_nettype none
(* blackbox *) module sram_sp_128x64_b2 (
    input  logic         clk,
    input  logic         ce_in,
    input  logic         we_in,
    input  logic [5:0]   addr_in,
    input  logic [127:0] wd_in,
    input  logic [127:0] w_mask_in,
    output logic [127:0] rd_out
);
endmodule
`default_nettype wire
