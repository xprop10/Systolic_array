// ADDER_MAP_FILE: ORFS's cells_adders_R.v without HAxp5, whose B and CON vias break V1.S.4 (README.md),
// and rtl's fa_n (SYNTH_BLACKBOXES) as FAx1 itself, its outputs already inverted

(* techmap_celltype = "$fa" *)
module _tech_fa (A, B, C, X, Y);
  parameter WIDTH = 1;
  (* force_downto *)
  input [WIDTH-1 : 0] A, B, C;
  (* force_downto *)
  output [WIDTH-1 : 0] X, Y;
  parameter _TECHMAP_CONSTVAL_A_ = WIDTH'bx;
  parameter _TECHMAP_CONSTVAL_B_ = WIDTH'bx;
  parameter _TECHMAP_CONSTVAL_C_ = WIDTH'bx;

  genvar i;
  generate for (i = 0; i < WIDTH; i = i + 1) begin : g_bit
    if (_TECHMAP_CONSTVAL_A_[i] === 1'b0 || _TECHMAP_CONSTVAL_B_[i] === 1'b0 || _TECHMAP_CONSTVAL_C_[i] === 1'b0) begin : g_half
      // the constant input drops out in abc
      assign X[i] = (A[i] & B[i]) | (B[i] & C[i]) | (A[i] & C[i]);
      assign Y[i] = A[i] ^ B[i] ^ C[i];
    end else begin : g_full
      wire nx, ny;
      FAx1_ASAP7_75t_R fulladder (.A(A[i]), .B(B[i]), .CI(C[i]), .CON(nx), .SN(ny));
      assign X[i] = ~nx;
      assign Y[i] = ~ny;
    end
  end endgenerate
endmodule

module fa_n (input i_a, i_b, i_c, output o_co_n, o_s_n);
  FAx1_ASAP7_75t_R _TECHMAP_REPLACE_ (.A(i_a), .B(i_b), .CI(i_c), .CON(o_co_n), .SN(o_s_n));
endmodule

module pe_mux_n (input a_n, b_n, sel, sel_n, output y);
  OAI22x1_ASAP7_75t_L _TECHMAP_REPLACE_ (.A1(a_n), .A2(sel), .B1(b_n), .B2(sel_n), .Y(y));
endmodule
