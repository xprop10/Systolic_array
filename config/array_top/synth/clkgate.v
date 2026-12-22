// array_top's CLKGATE_MAP_FILE: the platform's latch icg. VT picks its threshold (R, L or SL), X its
// drive: 1 to 5 the ICGx<X> cells, 8 the ICGx8DC. Size each gate for what it clocks, within the cell's
// max_capacitance and a clean slew at synthesis: about 10 flop clock pins per unit of X (0.46 fF each)
module OPENROAD_CLKGATE #(parameter VT = "R", parameter X = 1) (CK, E, GCK);
  input CK;
  input E;
  output GCK;

`ifdef OPENROAD_CLKGATE
generate
  if (VT == "L") begin : g_l
    if (X == 8) begin : g_x8
      ICGx8DC_ASAP7_75t_L latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 5) begin : g_x5
      ICGx5_ASAP7_75t_L latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 4) begin : g_x4
      ICGx4_ASAP7_75t_L latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 3) begin : g_x3
      ICGx3_ASAP7_75t_L latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 2) begin : g_x2
      ICGx2_ASAP7_75t_L latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else begin : g_x1
      ICGx1_ASAP7_75t_L latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end
  end else if (VT == "SL") begin : g_sl
    if (X == 8) begin : g_x8
      ICGx8DC_ASAP7_75t_SL latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 5) begin : g_x5
      ICGx5_ASAP7_75t_SL latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 4) begin : g_x4
      ICGx4_ASAP7_75t_SL latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 3) begin : g_x3
      ICGx3_ASAP7_75t_SL latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 2) begin : g_x2
      ICGx2_ASAP7_75t_SL latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else begin : g_x1
      ICGx1_ASAP7_75t_SL latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end
  end else begin : g_r
    if (X == 8) begin : g_x8
      ICGx8DC_ASAP7_75t_R latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 5) begin : g_x5
      ICGx5_ASAP7_75t_R latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 4) begin : g_x4
      ICGx4_ASAP7_75t_R latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 3) begin : g_x3
      ICGx3_ASAP7_75t_R latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else if (X == 2) begin : g_x2
      ICGx2_ASAP7_75t_R latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end else begin : g_x1
      ICGx1_ASAP7_75t_R latch (.CLK(CK), .ENA(E), .SE(1'b0), .GCLK(GCK));
    end
  end
endgenerate
`else
  assign GCK = CK;
`endif

endmodule
