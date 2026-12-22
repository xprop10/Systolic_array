// Delays i_d by DEPTH cycles through a rotating ring of slots
// Keep i_step hihg while data is in flight
`default_nettype none
module delay_ring #(
    parameter int W = 8,
    parameter int DEPTH = 2
) (
    input logic i_clk,
    input logic i_rstn,
    input logic i_step,
    input logic i_we,
    input logic [W-1:0] i_d,
    output logic [W-1:0] o_q
);

if (DEPTH == 1) begin : g_one
    logic unused;
    assign unused = i_rstn ^ i_step;
    always_ff @(posedge i_clk)
        if (i_we) o_q <= i_d;
end else begin : g_ring
    logic [DEPTH-1:0] ptr;   // one-hot
    always_ff @(posedge i_clk) begin
        if (!i_rstn) ptr <= DEPTH'(1);
        else if (i_step) ptr <= {ptr[DEPTH-2:0], ptr[DEPTH-1]};
    end
`ifdef FORMAL
    // The proof starts from any state the reset and the rotation can reach.
    always_comb assume (ptr != '0 && (ptr & (ptr - 1'b1)) == '0);
`endif

    // Synthesis infers one clock gate per slot.
    logic [DEPTH-1:0][W-1:0] q;
    for (genvar k = 0; k < DEPTH; k++) begin : g_slot
        logic [W-1:0] r;
        always_ff @(posedge i_clk)
            if (i_we && ptr[k]) r <= i_d;
        assign q[k] = r & {W{ptr[k]}};
    end
    always_comb begin
        o_q = '0;
        for (int k = 0; k < DEPTH; k++) o_q |= q[k];
    end
end

endmodule
`default_nettype wire
