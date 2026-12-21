`default_nettype none
module axis_host import array_pkg::*; (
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

typedef enum logic [2:0] {HEADER, LOW, HIGH, READ_CMD, DISCARD} state_t;
state_t state;
logic [8:0] addr, rd_addr;
logic [63:0] low_beat;
logic [p_nbufs-1:0] write_bank;
logic [5:0] count, remaining;
logic invalid, rd_bad, pending, reading, take, issue, returning, last_return;
logic [p_nbufs-1:0] rd_mask, rd_sel;
logic [127:0] response, data;
logic [63:0] upper;
logic valid, high, last, high_last;

assign o_rd_row = rd_addr[5:0];
assign o_wr_pend = pending ? write_bank : '0;
assign o_wr_sel = o_wr_pend & ~i_wr_block;
assign s_axis_tready = i_rstn && state != READ_CMD && !(pending && state == HIGH);
assign take = s_axis_tvalid && s_axis_tready;

// A header carries the byte address and read length. TLAST selects a read.
always_ff @(posedge i_clk) begin
    if (!i_rstn) begin
        state <= HEADER;
        pending <= 0;
        o_addr_err <= 0;
    end else begin
        o_addr_err <= issue && (&rd_addr) && remaining != 0;
        if (|o_wr_sel) pending <= 0;
        if (state == READ_CMD && !reading) state <= HEADER;
        if (take) begin
            case (state)
                HEADER: begin
                    addr <= s_axis_tdata[12:4];
                    count <= s_axis_tdata[37:32];
                    invalid <= |{s_axis_tdata[63:38],s_axis_tdata[31:13],s_axis_tdata[3:0]};
                    o_addr_err <= |{s_axis_tdata[63:38],s_axis_tdata[31:13],s_axis_tdata[3:0]};
                    state <= s_axis_tlast ? READ_CMD : LOW;
                end
                LOW: begin
                    low_beat <= s_axis_tdata;
                    o_addr_err <= s_axis_tlast;
                    state <= s_axis_tlast ? HEADER : HIGH;
                end
                HIGH: begin
                    o_wr_data <= {s_axis_tdata,low_beat};
                    write_bank <= p_nbufs'(1) << addr[8:6];
                    o_wr_row <= addr[5:0];
                    addr <= addr + 1'b1;
                    pending <= !invalid;
                    state <= s_axis_tlast ? HEADER : LOW;
                    if (&addr && !s_axis_tlast) begin
                        state <= DISCARD;
                        o_addr_err <= 1;
                    end
                end
                default: if (s_axis_tlast) state <= HEADER;
            endcase
        end
    end
end

// One response row plus a separate high beat allows prefetch during backpressure.
assign rd_mask = p_nbufs'(1) << rd_addr[8:6];
assign issue = reading && !returning && (!valid || (!high && m_axis_tready))
             && (rd_bad || !(|(rd_mask & (i_rd_block | o_wr_pend))));
assign o_rd_sel = issue && !rd_bad ? rd_mask : '0;
assign m_axis_tvalid = high || valid;
assign m_axis_tlast = high && high_last;
assign m_axis_tdata = high ? upper : response[63:0];

always_comb begin
    data = '0;
    for (int b = 0; b < p_nbufs; b++)
        data |= i_rd_data[b] & {p_row_w{rd_sel[b]}};
end

always_ff @(posedge i_clk) begin
    if (!i_rstn) begin
        reading <= 0;
        returning <= 0;
        valid <= 0;
        high <= 0;
    end else begin
        if (state == READ_CMD && !reading) begin
            reading <= 1;
            rd_addr <= addr;
            remaining <= count;
            rd_bad <= invalid;
        end
        returning <= issue;
        if (issue) begin
            rd_sel <= o_rd_sel;
            last_return <= remaining == 0;
            reading <= remaining != 0;
            remaining <= remaining - 1'b1;
            rd_addr <= rd_addr + 1'b1;
            rd_bad <= rd_bad || (&rd_addr);
        end
        if (returning) begin
            response <= data;
            valid <= 1;
            last <= last_return;
        end
        if (m_axis_tready && high) high <= 0;
        if (m_axis_tready && !high && valid) begin
            high <= 1;
            upper <= response[127:64];
            high_last <= last;
            valid <= 0;
        end
    end
end
endmodule
`default_nettype wire
