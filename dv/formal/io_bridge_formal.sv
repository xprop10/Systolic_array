// io_bridge at i_clk_io = i_clk / K, edges aligned, two steps an i_clk cycle
// push: one i_clk cycle per i_clk_io push, its first. events: each i_clk_io edge sees its period's
module io_bridge_formal #(
    parameter K = 4
) (
    input wire push_in,
    input wire ev_in
);

reg [7:0] ph = 0;
reg [7:0] hist = 0;
wire clk = !ph[0];
wire clk_io = ph < K;
wire mid = ph[0];
wire last = ph == 2*K - 1;

always @($global_clock) begin
    ph <= last ? 0 : ph + 1;
    if (mid) begin
        hist <= {hist[6:0], ev};
    end
end

reg push_io = 0, ev = 0;
always @(posedge clk_io) push_io <= push_in;
always @(posedge clk) ev <= ev_in;

wire push, ev_io;

io_bridge #(.NEV(1)) dut (
    .i_clk(clk),
    .i_rstn(1'b1),
    .i_clk_io(clk_io),
    .i_rstn_io(1'b1),
    .i_push_io(push_io),
    .o_push(push),
    .i_ev(ev),
    .o_ev_io(ev_io)
);

wire [7:0] mask = (8'd1 << (K - 1)) - 1;
wire period = ev || |(hist & mask);

always @* begin
    if (mid) begin
        assert (push == (push_io && ph == 1));
    end
    if (last && K > 1) begin
        assert (ev_io == period);
    end
    if (last && K == 1) begin
        assert (!ev || ev_io);
        assert (!ev_io || ev || hist[0]);
    end
end

endmodule
