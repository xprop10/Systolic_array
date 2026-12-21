// DEPTH-stage shift register, or a wire when DEPTH is zero. Stage k uses i_clk[k].
// The caller supplies a suitably sized clock gate for each stage, driven by one enable.
`default_nettype none
module delay_line #(
    parameter int W = 8,
    parameter int DEPTH = 1,
    localparam int NC = DEPTH > 0 ? DEPTH : 1
) (
    input logic [NC-1:0] i_clk,
    input logic [W-1:0] i_d,
    output logic [W-1:0] o_q
);

if (DEPTH == 0) begin : g_wire
    logic unused_clk;
    assign unused_clk = |i_clk;
    assign o_q = i_d;
end else begin : g_regs
    // Use a separate register per stage. Yosys can infer a memory if differently clocked stages
    // are written as an array of registers.
    logic [DEPTH:0][W-1:0] q;
    assign q[0] = i_d;
    for (genvar k = 0; k < DEPTH; k++) begin : g_stage
        logic [W-1:0] r;
        // Pair inverting stages. An odd-length chain starts with one non-inverting stage.
        // Each pair preserves the input value after two enabled clock edges.
        localparam bit INVERT = k != 0 || DEPTH % 2 == 0;
        always_ff @(posedge i_clk[k]) begin
            r <= INVERT ? ~q[k] : q[k];
        end
        assign q[k+1] = r;
    end
    assign o_q = q[DEPTH];
end

endmodule
`default_nettype wire
