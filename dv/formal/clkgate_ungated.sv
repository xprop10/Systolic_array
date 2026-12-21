`default_nettype none
// ungated clock gate for the arith proof
module OPENROAD_CLKGATE #(
    parameter string VT = "R",
    parameter int X = 1
) (
    input  logic CK,
    input  logic E,
    output logic GCK
);
logic unused_e;
assign unused_e = E;
assign GCK = CK;
endmodule
`default_nettype wire
