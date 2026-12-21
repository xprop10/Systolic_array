/// Accelerator top level: APB4 CSRs, job queue, scheduler, buffers, and requantizer.
// Jobs select weight, activation, and result buffers, allowing software to configure double buffering.
// The array has priority over host accesses to the buffers.
// i_clk clocks the data path and host port; i_clk_io clocks the CSRs. Both clocks come from one divider.
`default_nettype none
module array_top import array_pkg::*; (
    input logic i_clk,
    input logic i_clk_io,
    input logic i_rstn,
    input logic i_psel,
    input logic i_penable,
    input logic i_pwrite,
    input logic [p_apb_addr_w-1:0] i_paddr,
    input logic [p_apb_data_w-1:0] i_pwdata,
    input logic [p_apb_data_w/8-1:0] i_pstrb,
    output logic o_pready,
    output logic [p_apb_data_w-1:0] o_prdata,
    output logic o_pslverr,
    input logic [63:0] s_axis_tdata,
    input logic s_axis_tvalid, s_axis_tlast,
    output logic s_axis_tready,
    output logic [63:0] m_axis_tdata,
    output logic m_axis_tvalid, m_axis_tlast,
    input logic m_axis_tready,
    output logic o_irq
);

localparam int N = p_N;
localparam int ACC_W = p_ACC_W;
localparam int NB = p_nbufs;
localparam int RW = p_row_addr_w;
localparam int RQ_LAT = p_rq_lat;
`ifdef ARRAY_NO_CAPTURE
localparam int ARRAY_CAPTURE = 0;
`else
localparam int ARRAY_CAPTURE = 1;
`endif
localparam int ARRAY_LAT = p_total_lat + ARRAY_CAPTURE;

logic rstn, rstn_io;

reset_sync u_reset_sync (
    .i_clk(i_clk), .i_arstn(i_rstn), .o_rstn_sync(rstn)
);

reset_sync u_reset_sync_io (
    .i_clk(i_clk_io), .i_arstn(i_rstn), .o_rstn_sync(rstn_io)
);

// CSRs
accelerator_pkg::accelerator__in_t hwif_in;
accelerator_pkg::accelerator__out_t hwif_out;

accelerator u_csr (
    .clk(i_clk_io),
    .rst(~rstn_io),
    .s_apb_psel(i_psel),
    .s_apb_penable(i_penable),
    .s_apb_pwrite(i_pwrite),
    .s_apb_pprot('0),
    .s_apb_paddr(i_paddr),
    .s_apb_pwdata(i_pwdata),
    .s_apb_pstrb(i_pstrb),
    .s_apb_pready(o_pready),
    .s_apb_prdata(o_prdata),
    .s_apb_pslverr(o_pslverr),
    .hwif_in(hwif_in),
    .hwif_out(hwif_out)
);

logic push_io, push;
job_t job;

always_ff @(posedge i_clk_io) begin
    push_io <= rstn_io && hwif_out.job.rows_m1.swmod;
end

assign job.rows_m1 = hwif_out.job.rows_m1.value;
assign job.a_buf = hwif_out.job.a_buf.value;
assign job.r_buf = hwif_out.job.r_buf.value;
assign job.w_buf = hwif_out.job.w_buf.value;
assign job.w_slot = hwif_out.job.w_slot.value;
assign job.reuse_w = hwif_out.job.reuse_w.value;
assign job.rq.mult = hwif_out.rq.mult.value;
assign job.rq.shift = hwif_out.rq.shift.value;
assign job.rq.zp = hwif_out.rq.zp.value;

// Job scheduler
logic overflow, full, busy, done;
logic [p_q_count_w-1:0] q_count;
logic [7:0] jobs_done;
logic [NB-1:0] hw_pend;
logic [NB-1:0] r_pending;
logic [NB-1:0] ld_sel, ld_oh, is_sel, r_sel, a_sel_oh;
logic [RW-1:0] ld_row, is_row, r_row;
logic [1:0] w_load;
logic w_sel, a_advance, tile_advance, a_sel, rq_start;
rq_t rq;

array_scheduler #(.RQ_LAT(RQ_LAT), .ARRAY_LAT(ARRAY_LAT)) u_scheduler (
    .i_clk(i_clk),
    .i_rstn(rstn),
    .i_push(push),
    .i_job(job),
    .o_overflow(overflow),
    .o_full(full),
    .o_q_count(q_count),
    .o_busy(busy),
    .o_done(done),
    .o_jobs_done(jobs_done),
    .i_hw_pend(hw_pend),
    .o_r_pending(r_pending),
    .o_ld_sel(ld_sel),
    .o_ld_oh(ld_oh),
    .o_ld_row(ld_row),
    .o_is_sel(is_sel),
    .o_is_row(is_row),
    .o_r_sel(r_sel),
    .o_r_row(r_row),
    .o_w_load(w_load),
    .o_w_sel(w_sel),
    .o_a_advance(a_advance),
    .o_tile_advance(tile_advance),
    .o_a_sel(a_sel),
    .o_a_sel_oh(a_sel_oh),
    .o_rq_start(rq_start),
    .o_rq(rq)
);

logic addr_err;
logic [2:0] ev_io;

io_bridge #(.NEV(3)) u_bridge (
    .i_clk(i_clk),
    .i_rstn(rstn),
    .i_clk_io(i_clk_io),
    .i_rstn_io(rstn_io),
    .i_push_io(push_io),
    .o_push(push),
    .i_ev({overflow, addr_err, done}),
    .o_ev_io(ev_io)
);

logic status_busy_q, status_full_q;
logic [p_q_count_w-1:0] status_queued_q;

always_ff @(posedge i_clk) begin
    if (!rstn) begin
        status_busy_q <= 1'b0;
        status_full_q <= 1'b0;
        status_queued_q <= '0;
    end else begin
        status_busy_q <= busy;
        status_full_q <= full;
        status_queued_q <= q_count;
    end
end

assign hwif_in.status.busy.next = status_busy_q;
assign hwif_in.status.full.next = status_full_q;
assign hwif_in.status.queued.next = status_queued_q;
assign hwif_in.status.jobs_done.next = jobs_done;
assign hwif_in.events.done.hwset = ev_io[0];
assign hwif_in.events.addr_err.hwset = ev_io[1];
assign hwif_in.events.overflow.hwset = ev_io[2];
assign o_irq = hwif_out.ctrl.irq_en.value
    & (hwif_out.events.done.value | hwif_out.events.addr_err.value | hwif_out.events.overflow.value);

// AXI Stream host port
logic [NB-1:0] arr_use;
logic [NB-1:0][p_row_w-1:0] rdata;
logic [NB-1:0] h_wr_sel, h_rd_sel;
logic [RW-1:0] h_wr_row, h_rd_row;
logic [p_row_w-1:0] h_wr_data;

axis_host u_host (
    .i_clk(i_clk),
    .i_rstn(rstn),
    .s_axis_tdata, .s_axis_tvalid, .s_axis_tlast, .s_axis_tready,
    .m_axis_tdata, .m_axis_tvalid, .m_axis_tlast, .m_axis_tready,
    .o_addr_err(addr_err),
    .i_wr_block(arr_use),
    .i_rd_block(arr_use | r_pending),
    .o_wr_sel(h_wr_sel),
    .o_wr_row(h_wr_row),
    .o_wr_data(h_wr_data),
    .o_rd_sel(h_rd_sel),
    .o_rd_row(h_rd_row),
    .i_rd_data(rdata),
    .o_wr_pend(hw_pend)
);

// Requantization. The scheduler writes each row back N + RQ_LAT cycles after rq_start.
logic [N*ACC_W-1:0] c_data;
logic [p_row_w-1:0] res;

requant u_requant (
    .i_clk(i_clk),
    .i_rstn(rstn),
    .i_valid(rq_start),
    .i_acc(c_data),
    .i_rq(rq),
    .o_res(res)
);

// Each buffer accepts at most one request per cycle and is clocked only when selected.
for (genvar b = 0; b < NB; b++) begin : g_buf
    logic use_ld, use_is, use_r, use_hw, use_hr, ce, clk_b;
    logic [RW-1:0] addr;

    assign use_ld = ld_sel[b];
    assign use_is = is_sel[b];
    assign use_r = r_sel[b];
    assign use_hw = h_wr_sel[b];
    assign use_hr = h_rd_sel[b];
    assign arr_use[b] = use_ld | use_is | use_r;
    assign ce = arr_use[b] | use_hw | use_hr;

    // Arbitration guarantees one-hot grants.
    assign addr = ({RW{use_ld}} & ld_row) | ({RW{use_is}} & is_row)
                | ({RW{use_r}} & r_row) | ({RW{use_hw}} & h_wr_row)
                | ({RW{use_hr}} & h_rd_row);

    OPENROAD_CLKGATE #(.VT("L")) u_cg (.CK(i_clk), .E(ce), .GCK(clk_b));

    if (b < NB/2) begin : g_activation
        sram_wrap #(.USE_128X64(1'b1)) u_activation_sram (
            .i_clk(clk_b),
            .i_ce(ce),
            .i_we(use_r | use_hw),
            .i_addr(addr),
            .i_wdata(use_r ? res : h_wr_data),
            .o_rdata(rdata[b])
        );
    end else if (b < (3*NB)/4) begin : g_weight
        sram_wrap u_weight_sram (
            .i_clk(clk_b),
            .i_ce(ce),
            .i_we(use_r | use_hw),
            .i_addr(addr),
            .i_wdata(use_r ? res : h_wr_data),
            .o_rdata(rdata[b])
        );
    end else begin : g_result
        sram_wrap u_result_sram (
            .i_clk(clk_b),
            .i_ce(ce),
            .i_we(use_r | use_hw),
            .i_addr(addr),
            .i_wdata(use_r ? res : h_wr_data),
            .o_rdata(rdata[b])
        );
    end

`ifndef SYNTHESIS
    always_ff @(posedge i_clk) begin
        if (rstn) begin
            assert ($onehot0({use_ld, use_is, use_r, use_hw, use_hr}))
            else $error("buffer %0d: more than one request in a cycle", b);
        end
    end
`endif
end

// Select weight and activation rows for the array.
logic [p_row_w-1:0] w_data, a_data;
always_comb begin
    w_data = '0;
    a_data = '0;
    for (int b = 0; b < NB; b++) begin
        a_data |= rdata[b] & {p_row_w{a_sel_oh[b]}};
        w_data = w_data | (rdata[b] & {p_row_w{ld_oh[b]}});
    end
end

// Systolic array
systolic_array #(.CAPTURE(ARRAY_CAPTURE), .RAW_COLUMNS(1)) u_array (
    .i_clk(i_clk),
    .i_w_load(w_load),
    .i_w_sel(w_sel),
    .i_w_data(w_data),
    .i_a_advance(a_advance),
    .i_tile_advance(tile_advance),
    .i_a_sel(a_sel),
    .i_a_data(a_data),
    .o_c_data(c_data)
);

endmodule
`default_nettype wire
