// io_bridge at an apb period of K i_clk cycles, two steps an i_clk cycle
// push: one i_clk cycle per csr push, the period's first. events: each enabled edge sees its period's
module io_bridge_formal #(
    parameter K = 4
) (
    input wire push_in,
    input wire ev_in
);

reg [7:0] ph = 0;
reg [7:0] hist = 0;
wire clk = !ph[0];
wire mid = ph[0];
wire last = ph == 2*K - 1;
wire en = ph >= 2*K - 2;

always @($global_clock) begin
    ph <= last ? 0 : ph + 1;
    if (mid) begin
        hist <= {hist[6:0], ev};
    end
end

reg push_q = 0, ev = 0;
always @(posedge clk) if (en) push_q <= push_in;
always @(posedge clk) ev <= ev_in;

wire push, ev_csr;

io_bridge #(.NEV(1)) dut (
    .i_clk(clk),
    .i_rstn(1'b1),
    .i_en(en),
    .i_push(push_q),
    .o_push(push),
    .i_ev(ev),
    .o_ev(ev_csr)
);

wire [7:0] mask = (8'd1 << (K - 1)) - 1;
wire period = ev || |(hist & mask);

always @* begin
    if (mid) begin
        assert (push == (push_q && ph == 1));
    end
    if (last) begin
        assert (ev_csr == period);
    end
end

endmodule
