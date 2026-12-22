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
localparam int LAT = p_N + p_rq_lat;
// Match the raw column skew while allowing a different accumulator each cycle.
logic [p_N-1:0][p_ACC_W-1:0] lanes;
assign lanes[0] = acc;
always_ff @(posedge clk) lanes[p_N-1:1] <= lanes[p_N-2:0];
logic [LAT-1:0][p_DW-1:0] expect_q;

requant u_requant (
    .i_clk(clk),
    .i_rstn(1'b1),
    .i_valid(1'b1),
    .i_acc(lanes),
    .i_rq(rq),
    .o_res(res)
);

always_ff @(posedge clk) begin
    expect_q <= {expect_q[LAT-2:0], requant(acc, rq)};
end

assign ok_rq = res[p_DW-1:0] == expect_q[LAT-1] && res[p_row_w-1 -: p_DW] == expect_q[LAT-1];

endmodule
`default_nettype wire
