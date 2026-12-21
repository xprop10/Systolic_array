// a * w + psum, carry-save, inverted out: 4 CSA levels of fa_n
// FA is self-dual, so polarity alternates with no inverters between levels
`default_nettype none
module mac_n import array_pkg::*; (
    input logic signed [p_DW-1:0] i_a,
    input logic signed [p_DW-1:0] i_w,
    input psum_t i_psum,
    output psum_t o_psum_n
);

localparam int W = p_ACC_W;

// bits needing an fa_n cell (p_DW = 8); others have a constant input
`ifdef PE_COMPACT_MAC
localparam logic [W-1:0] L2B_FA = 20'h07f90; // bit 6 is a half adder
localparam logic [W-1:0] L4_FA = 20'h07ff8; // bit 3 drives s[3], c[4] directly
`else
localparam logic [W-1:0] L2B_FA = 20'h07fd0;
localparam logic [W-1:0] L4_FA = 20'h07ff0;
`endif
localparam logic [W-1:0] p_fa [4] = '{20'h007f4, L2B_FA, 20'h01ffa, L4_FA};

booth_w_t d;
logic [p_booth_pp-1:0][W-1:0] row;
psum_t l1;
// per level: inputs, sum, unshifted carry
logic [W-1:0] x [4] /* verilator split_var */;
logic [W-1:0] y [4] /* verilator split_var */;
logic [W-1:0] z [4] /* verilator split_var */;
logic [W-1:0] s [4] /* verilator split_var */;
logic [W-1:0] c [4] /* verilator split_var */;

assign d = booth(i_w);
assign row = booth_rows(i_a, d);

// level 1: add last row's +1 to psum
`ifdef PE_COMPACT_MAC
// compress only bits from CUT up; lower bits pass through
localparam int CUT = 2*p_booth_pp-2;
localparam logic [W-1:0] UPPER = {W{1'b1}} << CUT;
psum_t upper_sum;
assign upper_sum = csa(i_psum.s & UPPER, i_psum.c & UPPER,
                       W'(d[p_booth_pp-1].neg) << CUT);
assign l1.s = {upper_sum.s[W-1:CUT], i_psum.s[CUT-1:0]};
assign l1.c = {upper_sum.c[W-1:CUT], i_psum.c[CUT-1:0]};
`else
assign l1 = csa(i_psum.s, i_psum.c, W'(d[p_booth_pp-1].neg) << (2*p_booth_pp-2));
`endif

assign {x[0], y[0], z[0]} = {row[0], row[1], row[2]}; // -> ~l2a
assign {x[1], y[1], z[1]} = {row[3], l1.s, l1.c}; // -> ~l2b
assign {x[2], y[2], z[2]} = {s[0], c[0][W-2:0], 1'b1, s[1]}; // -> l3
assign {x[3], y[3], z[3]} = {s[2], c[2][W-2:0], 1'b0, ~c[1][W-2:0], 1'b0}; // -> ~l4
assign o_psum_n = '{c: {c[3][W-2:0], 1'b1}, s: s[3]};

for (genvar l = 0; l < 4; l++) begin : g_lvl
    for (genvar i = 0; i < W; i++) begin : g_bit
        if (p_fa[l][i]) begin : g_fa
            fa_n u_fa (
                .i_a(x[l][i]),
                .i_b(y[l][i]),
                .i_c(z[l][i]),
                .o_co_n(c[l][i]),
                .o_s_n(s[l][i])
            );
        end else begin : g_logic
            assign s[l][i] = ~(x[l][i] ^ y[l][i] ^ z[l][i]);
            assign c[l][i] = ~((x[l][i] & y[l][i]) | (y[l][i] & z[l][i]) | (x[l][i] & z[l][i]));
        end
    end
end

endmodule
`default_nettype wire