`default_nettype none
// sim model of the ORFS latch icg, VT and X only pick the synth cell
module OPENROAD_CLKGATE #(
    parameter string VT = "R",
    parameter int X = 1
) (
    input  logic CK,
    input  logic E,
    output logic GCK
);
logic en_latched;
always_latch
    if (!CK) en_latched = E;   // transparent while CK is low
assign GCK = CK & en_latched;
endmodule
`default_nettype wire
