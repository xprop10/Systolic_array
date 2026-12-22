
`default_nettype none
module io_bridge #(
    parameter int NEV = 1
) (
    input logic i_clk,
    input logic i_rstn,
    input logic i_en,
    input logic i_push,
    output logic o_push,
    input logic [NEV-1:0] i_ev,
    output logic [NEV-1:0] o_ev
);

logic first;
always_ff @(posedge i_clk) begin
    first <= i_en;
end

assign o_push = i_push && first;

// Hold events until the CSRs load
logic [NEV-1:0] pend;

always_ff @(posedge i_clk) begin
    if (!i_rstn || i_en) begin
        pend <= '0;
    end else begin
        pend <= o_ev;
    end
end

assign o_ev = pend | i_ev;

endmodule
`default_nettype wire
