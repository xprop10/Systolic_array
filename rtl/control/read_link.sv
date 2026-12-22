// Connects one bank to the host read bus
`default_nettype none
module read_link #(
    parameter int W = 128
) (
    input logic [W-1:0] i_bus,
    input logic i_sel,
    input logic [W-1:0] i_data,
    output logic [W-1:0] o_bus
);
assign o_bus = i_bus | (i_data & {W{i_sel}});
endmodule
`default_nettype wire
