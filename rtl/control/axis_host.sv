`default_nettype none
// WR_MASK and RD_MASK are the banks this port may write and read. A write to another bank is
// dropped and a read of one returns zeros, both with o_addr_err. RD_MASK = 0 removes the read path.
module axis_host import array_pkg::*; #(
    parameter logic [p_nbufs-1:0] WR_MASK = '1,
    parameter logic [p_nbufs-1:0] RD_MASK = '1
) (
    input logic i_clk, i_rstn,
    input logic [63:0] s_axis_tdata,
    input logic s_axis_tvalid, s_axis_tlast,
    output logic s_axis_tready,
    output logic [63:0] m_axis_tdata,
    output logic m_axis_tvalid, m_axis_tlast,
    input logic m_axis_tready,
    output logic o_addr_err,
    input logic [p_nbufs-1:0] i_wr_block, i_rd_block,
    output logic [p_nbufs-1:0] o_wr_sel, o_rd_sel, o_wr_pend,
    output logic [p_row_addr_w-1:0] o_wr_row, o_rd_row,
    output logic [p_row_w-1:0] o_wr_data,
    input logic [p_nbufs-1:0][p_row_w-1:0] i_rd_data
);

localparam bit READS = RD_MASK != '0;

typedef enum logic [2:0] {HEADER, LOW, HIGH, READ_CMD, DISCARD} state_t;
state_t state;
logic [8:0] addr;
logic [63:0] low_beat;
logic [5:0] count;
logic invalid, bad_header, pending, reading, take, in_err, rd_err;
// o_wr_pend is a register, so each bank's grant needs only that bank's block.
assign o_wr_sel = o_wr_pend & ~i_wr_block;
assign s_axis_tready = i_rstn && state != READ_CMD && !(pending && state == HIGH);
assign take = s_axis_tvalid && s_axis_tready;
assign bad_header = |{s_axis_tdata[63:38],s_axis_tdata[31:13],s_axis_tdata[3:0]};

always_comb begin
    in_err = 1'b0;
    if (take) begin
        case (state)
            HEADER: in_err = bad_header || (s_axis_tlast && !READS);
            LOW: in_err = s_axis_tlast;
            HIGH: in_err = !WR_MASK[addr[8:6]] || (&addr && !s_axis_tlast);
            default: in_err = 1'b0;
        endcase
    end
end

// A header carries the byte address and read length. TLAST selects a read.
always_ff @(posedge i_clk) begin
    if (!i_rstn) begin
        state <= HEADER;
        pending <= 0;
        o_wr_pend <= '0;
        o_addr_err <= 0;
    end else begin
        o_addr_err <= in_err || rd_err;
        if (|o_wr_sel) begin
            pending <= 0;
            o_wr_pend <= '0;
        end
        if (state == READ_CMD && !reading) state <= HEADER;
        if (take) begin
            case (state)
                HEADER: begin
                    addr <= s_axis_tdata[12:4];
                    count <= s_axis_tdata[37:32];
                    invalid <= bad_header;
                    // without reads a read command is dropped
                    state <= !s_axis_tlast ? LOW : READS ? READ_CMD : HEADER;
                end
                LOW: begin
                    low_beat <= s_axis_tdata;
                    state <= s_axis_tlast ? HEADER : HIGH;
                end
                HIGH: begin
                    o_wr_data <= {s_axis_tdata,low_beat};
                    o_wr_pend <= invalid ? '0 : WR_MASK & (p_nbufs'(1) << addr[8:6]);
                    o_wr_row <= addr[5:0];
                    addr <= addr + 1'b1;
                    pending <= !invalid && WR_MASK[addr[8:6]];
                    state <= s_axis_tlast ? HEADER : LOW;
                    if (&addr && !s_axis_tlast) state <= DISCARD;
                end
                default: if (s_axis_tlast) state <= HEADER;
            endcase
        end
    end
end

if (READS) begin : g_read
    // Two row slots absorb backpressure without a combinational path from
    // AXI READY to the SRAM clocks. Reserve the free tail until data returns.
    // A row takes two beats, so one outstanding read sustains one beat/cycle.
    logic [8:0] rd_addr, rd_next;
    logic [5:0] remaining;
    logic rd_bad, rd_skip, want, issue, returning, last_return, pop;
    logic [p_nbufs-1:0] rd_bank, rd_sel, eligible;
    logic [127:0] response [2];
    logic [127:0] data;
    logic [1:0] valid, last;
    logic head, tail, high;

    // rd_bank: the next row's bank, zero after a bad header or past the map. rd_skip rows
    // (those, and banks outside RD_MASK) return zeros without a read.
    assign rd_next = rd_addr + 1'b1;
    assign o_rd_row = rd_addr[5:0];
    assign want = reading && !returning && !valid[tail];
    assign eligible = rd_bank & RD_MASK & ~(i_rd_block | o_wr_pend);
    assign o_rd_sel = want ? eligible : '0;
    assign issue = want && (rd_skip || (|eligible));
    // a bank outside RD_MASK, or the first row past the map
    assign rd_err = issue && ((rd_skip && !rd_bad) || ((&rd_addr) && remaining != 0));
    assign m_axis_tvalid = valid[head];
    assign m_axis_tlast = high && last[head];
    assign m_axis_tdata = high ? response[head][127:64] : response[head][63:0];
    assign pop = m_axis_tvalid && m_axis_tready;

    // One row bus passes every readable bank in order, and each bank merges its data beside its SRAM.
    logic [p_row_w-1:0] bus [p_nbufs+1];
    assign bus[0] = '0;
    assign data = bus[p_nbufs];
    for (genvar b = 0; b < p_nbufs; b++) begin : g_bank
        if (RD_MASK[b]) begin : g_on
            read_link #(.W(p_row_w)) u_link (
                .i_bus(bus[b]), .i_sel(rd_sel[b]), .i_data(i_rd_data[b]), .o_bus(bus[b+1]));
        end else begin : g_off
            logic unused;
            assign unused = ^{rd_sel[b], i_rd_data[b]};
            assign bus[b+1] = bus[b];
        end
    end

    always_ff @(posedge i_clk) begin
        if (!i_rstn) begin
            reading <= 0;
            returning <= 0;
            valid <= '0;
            head <= 0;
            tail <= 0;
            high <= 0;
        end else begin
            if (state == READ_CMD && !reading) begin
                reading <= 1;
                rd_addr <= addr;
                remaining <= count;
                rd_bad <= invalid;
                rd_bank <= invalid ? '0 : p_nbufs'(1) << addr[8:6];
                rd_skip <= invalid || !RD_MASK[addr[8:6]];
            end
            returning <= issue;
            if (issue) begin
                rd_sel <= o_rd_sel;
                last_return <= remaining == 0;
                reading <= remaining != 0;
                remaining <= remaining - 1'b1;
                rd_addr <= rd_next;
                rd_bad <= rd_bad || (&rd_addr);
                rd_bank <= rd_bad || (&rd_addr) ? '0 : p_nbufs'(1) << rd_next[8:6];
                rd_skip <= rd_bad || (&rd_addr) || !RD_MASK[rd_next[8:6]];
            end
            if (returning) begin
                response[tail] <= data;
                last[tail] <= last_return;
                valid[tail] <= 1;
                tail <= ~tail;
            end
            if (pop) begin
                high <= ~high;
                if (high) begin
                    valid[head] <= 0;
                    head <= ~head;
                end
            end
        end
    end
end else begin : g_write_only
    logic unused;
    assign unused = ^{count, i_rd_block, i_rd_data, m_axis_tready};
    assign reading = 1'b0;
    assign rd_err = 1'b0;
    assign o_rd_sel = '0;
    assign o_rd_row = '0;
    assign m_axis_tdata = '0;
    assign m_axis_tvalid = 1'b0;
    assign m_axis_tlast = 1'b0;
end
endmodule
`default_nettype wire
