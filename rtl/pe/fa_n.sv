// full adder, outputs inverted (asap7 FAx1): a black box in synth, adders.v maps it to the cell
`default_nettype none
module fa_n (
    input logic i_a,
    input logic i_b,
    input logic i_c,
    output logic o_co_n,
    output logic o_s_n
);

assign o_s_n = ~(i_a ^ i_b ^ i_c);
assign o_co_n = ~((i_a & i_b) | (i_b & i_c) | (i_a & i_c));

endmodule
`default_nettype wire
