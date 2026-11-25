// ARGUS-92 timing check: CRPA fir_bank (21 taps) -> phase_bank on one clock,
// as the TX instance would sit between util_rfifo and axi_ad9361 (l_clk).
// Data in and out registered so only internal paths are judged.
// Coefficient buses are ports: AXI domain, asynchronous (CRPA: set_clock_groups).
module tx_cal_top #(parameter NUM_COEFF = 21, DW = 16, CW = 18) (
  input              clk,
  input              valid,
  input  [8*DW-1:0]  din,
  input  [(8*NUM_COEFF*CW)-1:0] fir_c0, fir_c1,
  input              fir_sel,
  input  [4:0]       fir_frac,
  input  [4*CW-1:0]  a0, b0, a1, b1,
  input              ph_sel,
  output reg         vout,
  output reg [8*DW-1:0] dout
);
  reg v_r; reg [8*DW-1:0] d_r;
  always @(posedge clk) begin v_r <= valid; d_r <= din; end
  wire [DW-1:0] f [0:7];
  fir_bank #(.NUM_COEFF(NUM_COEFF), .DATA_WIDTH(DW), .COEFF_WIDTH(CW), .FRAC_WIDTH(5)) u_fir (
    .clk(clk),
    .valid_0(v_r), .valid_1(v_r), .valid_2(v_r), .valid_3(v_r),
    .valid_4(v_r), .valid_5(v_r), .valid_6(v_r), .valid_7(v_r),
    .din_0(d_r[0*DW+:DW]), .din_1(d_r[1*DW+:DW]), .din_2(d_r[2*DW+:DW]), .din_3(d_r[3*DW+:DW]),
    .din_4(d_r[4*DW+:DW]), .din_5(d_r[5*DW+:DW]), .din_6(d_r[6*DW+:DW]), .din_7(d_r[7*DW+:DW]),
    .coeff_flat0(fir_c0), .coeff_flat1(fir_c1), .active_sel(fir_sel), .coeff_frac(fir_frac),
    .dout_fir_0(f[0]), .dout_fir_1(f[1]), .dout_fir_2(f[2]), .dout_fir_3(f[3]),
    .dout_fir_4(f[4]), .dout_fir_5(f[5]), .dout_fir_6(f[6]), .dout_fir_7(f[7]));
  wire vo; wire [DW-1:0] p [0:7];
  phase_bank #(.DATA_WIDTH(DW), .COEFF_WIDTH(CW), .COEFF_FRAC(16)) u_ph (
    .clk(clk), .rstn(1'b1), .valid_in(v_r),
    .din_0(f[0]), .din_1(f[1]), .din_2(f[2]), .din_3(f[3]),
    .din_4(f[4]), .din_5(f[5]), .din_6(f[6]), .din_7(f[7]),
    .active_sel(ph_sel), .coeff_frac(5'd0),
    .a_bank0(a0), .b_bank0(b0), .a_bank1(a1), .b_bank1(b1),
    .valid_out(vo),
    .dout_0(p[0]), .dout_1(p[1]), .dout_2(p[2]), .dout_3(p[3]),
    .dout_4(p[4]), .dout_5(p[5]), .dout_6(p[6]), .dout_7(p[7]));
  always @(posedge clk) begin
    vout <= vo;
    dout <= {p[7],p[6],p[5],p[4],p[3],p[2],p[1],p[0]};
  end
endmodule
