module RegFile (
  input      [        4:0] rd,
  input      [`REG_SIZE:0] rd_data,
  input      [        4:0] rs1,
  output reg [`REG_SIZE:0] rs1_data,
  input      [        4:0] rs2,
  output reg [`REG_SIZE:0] rs2_data,
  input                    clk,
  input                    we,
  input                    rst
);
  localparam NumRegs = 32;
  reg [`REG_SIZE:0] regs[0:NumRegs-1];

  // TODO: your code here
  integer i;
  initial begin
    for (i = 0; i < NumRegs; i = i + 1) regs[i] = 32'b0;
  end

  // Write on Positive Edge
  always @(posedge clk) begin
    if (rst) begin
      for (i = 0; i < NumRegs; i = i + 1) regs[i] <= 32'b0;
    end else if (we && (rd != 5'd0)) begin
      regs[rd] <= rd_data;
    end
  end

  // Async Read (or logic for WD bypass handling externally)
  always @(*) begin
    // Standard register read. 
    // Note: Internal forwarding (writing and reading same cycle) 
    // is usually handled by external bypass logic in Pipelined designs.
    rs1_data = (rs1 == 5'd0) ? 32'd0 : regs[rs1];
    rs2_data = (rs2 == 5'd0) ? 32'd0 : regs[rs2];
  end

endmodule