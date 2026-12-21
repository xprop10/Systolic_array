// Bridge the CSR and compute clocks. Both clocks come from one divider, so no synchronizers are needed.
`default_nettype none
module io_bridge #(
    parameter int NEV = 1
) (
    input logic i_clk,
    input logic i_rstn,
    input logic i_clk_io,
    input logic i_rstn_io,
    input logic i_push_io,
    output logic o_push,
    input logic [NEV-1:0] i_ev,
    output logic [NEV-1:0] o_ev_io
);

logic tgl_io, tgl_q, first;

always_ff @(posedge i_clk_io) begin
    if (!i_rstn_io) begin
        tgl_io <= 1'b0;
    end else begin
        tgl_io <= ~tgl_io;
    end
end

always_ff @(posedge i_clk) begin
    if (!i_rstn) begin
        tgl_q <= 1'b0;
    end else begin
        tgl_q <= tgl_io;
    end
end

// First i_clk cycle after an i_clk_io edge.
assign first = tgl_io ^ tgl_q;
assign o_push = i_push_io && first;

// Hold events until the next i_clk_io edge captures them.
logic [NEV-1:0] pend;

always_ff @(posedge i_clk) begin
    if (!i_rstn) begin
        pend <= '0;
    end else begin
        pend <= i_ev | (pend & ~{NEV{first}});
    end
end

assign o_ev_io = pend | i_ev;

endmodule
`default_nettype wire
