// Asynchronous assertion and synchronous release.
`default_nettype none
module reset_sync #(
    parameter int STAGES = 2
) (
    input logic i_clk,
    input logic i_arstn,
    output logic o_rstn_sync
);

(* keep = "true", async_reg = "true" *) logic [STAGES-1:0] sync_ff;

always_ff @(posedge i_clk or negedge i_arstn) begin
    if (!i_arstn) begin
        sync_ff <= '0;
    end else begin
        sync_ff <= {sync_ff[STAGES-2:0], 1'b1};
    end
end

assign o_rstn_sync = sync_ff[STAGES-1];

endmodule
`default_nettype wire
