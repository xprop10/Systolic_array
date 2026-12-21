// DEPTH-stage shift register, a wire when DEPTH == 0. Stage k runs on i_clk[k]: the caller hands
// each stage a clock gate sized for it (systolic_array), all on one enable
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
    // a register per stage, not an array: yosys would read stages on different clocks as a memory
    logic [DEPTH:0][W-1:0] q;
    assign q[0] = i_d;
    for (genvar k = 0; k < DEPTH; k++) begin : g_stage
        logic [W-1:0] r;
`ifdef DELAY_QN
        // Pair inverting stages. An odd-length chain starts with one normal stage.
        // Each pair passes the original value after two enabled clock edges.
        localparam bit INVERT = k != 0 || DEPTH % 2 == 0;
`else
        localparam bit INVERT = 1'b0;
`endif
        always_ff @(posedge i_clk[k]) begin
            r <= INVERT ? ~q[k] : q[k];
        end
        assign q[k+1] = r;
    end
    assign o_q = q[DEPTH];
end

endmodule
`default_nettype wire
