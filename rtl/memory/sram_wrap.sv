`default_nettype none
module sram_wrap #(
    parameter int DEPTH = array_pkg::p_sram_depth,
    parameter int DATA_W = array_pkg::p_row_w,
    parameter bit USE_128X64 = 1'b0
) (
    input logic i_clk,
    input logic i_ce,
    input logic i_we,
    input logic [$clog2(DEPTH)-1:0] i_addr,
    input logic [DATA_W-1:0] i_wdata,
    output logic [DATA_W-1:0] o_rdata
);

localparam int MW = array_pkg::p_sram_w;

if (USE_128X64 && DEPTH == 64 && DATA_W == 128) begin : g_128x64
    for (genvar k = 0; k < DATA_W / 128; k++) begin : g_col
        wire [127:0] wd_in = i_wdata[k*128 +: 128];
        wire [127:0] rd_out;
        sram_sp_128x64 u_mem (
            .clk(i_clk), .ce_in(i_ce), .we_in(i_we), .addr_in(i_addr),
            .wd_in, .w_mask_in('1), .rd_out
        );
        assign o_rdata[k*128 +: 128] = rd_out;
    end
`ifdef ARRAY_EDGE_SRAM
end else if (!USE_128X64 && DEPTH == 64 && DATA_W == 128) begin : g_edge
    for (genvar k = 0; k < 1; k++) begin : g_col
        `ARRAY_EDGE_SRAM u_mem (
            .clk(i_clk), .ce_in(i_ce), .we_in(i_we), .addr_in(i_addr),
            .wd_in(i_wdata), .w_mask_in('1), .rd_out(o_rdata)
        );
    end
`endif
end else if (!USE_128X64 && DEPTH == 64 && MW == 64 && DATA_W % MW == 0) begin : g_64x64
    for (genvar k = 0; k < DATA_W / MW; k++) begin : g_col
        wire [63:0] wd_in = i_wdata[k*MW +: MW];
        wire [63:0] rd_out;
        sram_sp_64x64 u_mem (
            .clk(i_clk), .ce_in(i_ce), .we_in(i_we), .addr_in(i_addr),
            .wd_in, .w_mask_in('1), .rd_out
        );
        assign o_rdata[k*MW +: MW] = rd_out;
    end
end else begin : g_unsupported
    $error("sram_wrap: no macro for DEPTH=%0d DATA_W=%0d", DEPTH, DATA_W);
end

endmodule
`default_nettype wire
