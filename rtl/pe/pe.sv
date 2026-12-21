// weight stationary mac with 2 w banks
`default_nettype none
module pe import array_pkg::*; #(
    parameter bit INVERT_A_STORAGE = 0
) (
    input logic i_clk_w0,
    input logic i_clk_w1,
    input logic i_clk_adv,
    input logic i_w_sel,
    input logic [p_DW-1:0] i_w,
    output logic [p_DW-1:0] o_w,
    input logic [p_DW-1:0] i_a,
    input logic i_a_sel,
    input psum_t i_psum,
    output logic [p_DW-1:0] o_a,
    output logic o_a_sel,
    output psum_t o_psum
);

logic [p_DW-1:0] w0, w1, w;
psum_t mac_psum_n, psum_n;

always_ff @(posedge i_clk_w0) begin
    w0 <= i_w;
end

always_ff @(posedge i_clk_w1) begin
    w1 <= i_w;
end

`ifdef PE_INV_OPT
// Both muxes consume the DFFs' QN outputs directly.
for (genvar b = 0; b < p_DW; b++) begin : g_weight_mux
    pe_mux_n u_shift (.a_n(~w0[b]), .b_n(~w1[b]), .sel(i_w_sel), .sel_n(~i_w_sel), .y(o_w[b]));
    pe_mux_n u_mac_w (.a_n(~w0[b]), .b_n(~w1[b]), .sel(o_a_sel), .sel_n(~o_a_sel), .y(w[b]));
end
`else
assign o_w = i_w_sel ? w1 : w0;
assign w = o_a_sel ? w1 : w0;
`endif

mac_n u_mac (
    .i_a(i_a),
    .i_w(w),
    .i_psum(i_psum),
    .o_psum_n(mac_psum_n)
);

// Alternate storage polarity so neighbouring registers can chain QN to D.
logic [p_DW-1:0] a_q;
logic sel_q;
always_ff @(posedge i_clk_adv) begin
    a_q <= INVERT_A_STORAGE ? ~i_a : i_a;
    sel_q <= INVERT_A_STORAGE ? ~i_a_sel : i_a_sel;
    psum_n <= mac_psum_n;
end
assign o_a = INVERT_A_STORAGE ? ~a_q : a_q;
assign o_a_sel = INVERT_A_STORAGE ? ~sel_q : sel_q;

// held as the adders give it, inverted: asap7's flops hand it back true on QN
assign o_psum = ~psum_n;

if (p_booth_pp != 4) begin : g_unsupported
    $error("pe: mac_n needs 4 Booth partial products (p_DW = 7 or 8)");
end

endmodule
`ifdef PE_INV_OPT
module pe_mux_n (input logic a_n, b_n, sel, sel_n, output logic y);
    assign y = ~((a_n | sel) & (b_n | sel_n));
endmodule
`endif
`default_nettype wire
