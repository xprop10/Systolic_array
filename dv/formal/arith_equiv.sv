`default_nettype none
module arith_equiv
    import array_pkg::*;
(
    input logic clk,
    input logic signed [p_DW-1:0] a,
    input logic signed [p_DW-1:0] w,
    input psum_t psum,
    input logic signed [p_ACC_W-1:0] acc,
    input rq_t rq,
    output logic ok_mac,
    output logic ok_carry,
    output logic ok_rq
);

psum_t r_n, r;

mac_n u_mac (
    .i_a(a),
    .i_w(w),
    .i_psum(psum),
    .o_psum_n(r_n)
);

assign r = ~r_n;
assign ok_mac = p_ACC_W'(r.s + r.c) == p_ACC_W'(psum.s + psum.c + p_ACC_W'(a * w));
// psum_link_t drops these between tiles
assign ok_carry = r.c[1:0] == 2'b00;

logic [p_row_w-1:0] res;
logic [p_rq_lat-1:0][p_DW-1:0] expect_q;

requant u_requant (
    .i_clk(clk),
    .i_valid(1'b1),
    .i_acc({p_N{acc}}),
    .i_rq(rq),
    .o_res(res)
);

always_ff @(posedge clk) begin
    expect_q <= {expect_q[p_rq_lat-2:0], requant(acc, rq)};
end

assign ok_rq = res[p_DW-1:0] == expect_q[p_rq_lat-1] && res[p_row_w-1 -: p_DW] == expect_q[p_rq_lat-1];

endmodule
`default_nettype wire
