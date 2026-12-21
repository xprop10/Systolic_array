// tile x tile pe for hardened macro 
// PE_TILE_BLACKBOX leaves pots for top level synth
`default_nettype none
module pe_tile import array_pkg::*; (
    input logic i_clk_w0,
    input logic i_clk_w1,
    input logic i_clk_adv,
    input logic i_w_sel,
    input logic [p_tile*p_DW-1:0] i_a_left,
    input logic [p_tile-1:0] i_a_sel_left,
    output logic [p_tile*p_DW-1:0] o_a_right,
    output logic [p_tile-1:0] o_a_sel_right,
    input psum_link_t [p_tile-1:0] i_psum_top,
    output psum_link_t [p_tile-1:0] o_psum_bottom,
    input logic [p_tile*p_DW-1:0] i_w_top,
    output logic [p_tile*p_DW-1:0] o_w_bottom
);
`ifndef PE_TILE_BLACKBOX
localparam int T = p_tile;
localparam int DW = p_DW;

logic [DW-1:0] a [T][T+1];
logic a_sel [T][T+1];
logic [DW-1:0] w [T+1][T];
psum_t psum [T+1][T];

for (genvar i = 0; i < T; i++) begin : g_edges
    assign a[i][0] = i_a_left[i*DW +: DW];
    assign a_sel[i][0] = i_a_sel_left[i];
    assign o_a_right[i*DW +: DW] = a[i][T];
    assign o_a_sel_right[i] = a_sel[i][T];
    assign psum[0][i] = psum_unlink(i_psum_top[i]);
    assign o_psum_bottom[i] = psum_link(psum[T][i]);
    assign w[0][i] = i_w_top[i*DW +: DW];
    assign o_w_bottom[i*DW +: DW] = w[T][i];
end

for (genvar row = 0; row < T; row++) begin : g_rows
    for (genvar col = 0; col < T; col++) begin : g_cols
        pe
`ifdef PE_INV_OPT
            #(.INVERT_A_STORAGE(col % 2 == 1))
`endif
        u_pe (
            .i_clk_w0(i_clk_w0),
            .i_clk_w1(i_clk_w1),
            .i_clk_adv(i_clk_adv),
            .i_w_sel(i_w_sel),
            .i_w(w[row][col]),
            .o_w(w[row+1][col]),
            .i_a(a[row][col]),
            .i_a_sel(a_sel[row][col]),
            .i_psum(psum[row][col]),
            .o_a(a[row][col+1]),
            .o_a_sel(a_sel[row][col+1]),
            .o_psum(psum[row+1][col])
        );
    end
end
`endif

endmodule
`default_nettype wire
