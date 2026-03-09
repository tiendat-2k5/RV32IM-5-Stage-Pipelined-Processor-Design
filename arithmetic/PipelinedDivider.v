module div_step (
    input  wire [31:0] i_dividend,
    input  wire [31:0] i_divisor,
    input  wire [31:0] i_remainder,
    input  wire [31:0] i_quotient,
    output wire [31:0] o_dividend,
    output wire [31:0] o_remainder,
    output wire [31:0] o_quotient
);
    // 1. Dịch Remainder sang trái 1 bit, chèn MSB của Dividend vào
    wire [31:0] partial_remainder = {i_remainder[30:0], i_dividend[31]};

    // 2. So sánh Unsigned
    wire is_less = (partial_remainder < i_divisor);

    // 3. Cập nhật Quotient & Remainder
    assign o_quotient = is_less ? {i_quotient[30:0], 1'b0} : {i_quotient[30:0], 1'b1};
    assign o_remainder = is_less ? partial_remainder : (partial_remainder - i_divisor);
    assign o_dividend = {i_dividend[30:0], 1'b0};
endmodule

// --- DIVIDER PIPELINED ---
module DividerUnsignedPipelined (
    input             clk,
    input             rst,
    input             stall, 
    input      [31:0] i_dividend,
    input      [31:0] i_divisor,
    output wire [31:0] o_remainder,
    output wire [31:0] o_quotient
);
  localparam STAGES = 8;
  localparam STEPS_PER_STAGE = 4;

  reg [31:0] r_dividend  [0:STAGES-2];
  reg [31:0] r_remainder [0:STAGES-2];
  reg [31:0] r_quotient  [0:STAGES-2];
  reg [31:0] r_divisor   [0:STAGES-2];

  genvar i, j;
  generate
    for (i = 0; i < STAGES; i = i + 1) begin: STAGE_LOOP
      wire [31:0] w_dividend  [0:STEPS_PER_STAGE];
      wire [31:0] w_remainder [0:STEPS_PER_STAGE];
      wire [31:0] w_quotient  [0:STEPS_PER_STAGE];
      wire [31:0] current_divisor;

      if (i == 0) begin
            assign w_dividend[0]  = i_dividend;
            assign w_remainder[0] = 32'b0;
            assign w_quotient[0]  = 32'b0;
            assign current_divisor = i_divisor;
      end else begin
          assign w_dividend[0]  = r_dividend[i-1];
          assign w_remainder[0] = r_remainder[i-1];
          assign w_quotient[0]  = r_quotient[i-1];
          assign current_divisor = r_divisor[i-1];
      end

      for (j = 0; j < STEPS_PER_STAGE; j = j + 1) begin : STEP_LOOP
        div_step u_step (
          .i_dividend (w_dividend[j]),
          .i_divisor  (current_divisor),
          .i_remainder(w_remainder[j]),
          .i_quotient (w_quotient[j]),
          .o_dividend (w_dividend[j+1]),
          .o_remainder(w_remainder[j+1]),
          .o_quotient (w_quotient[j+1])
        );
      end

      if (i < STAGES - 1) begin
          always @(posedge clk) begin
            if (rst) begin
               r_dividend[i]  <= 32'b0;
               r_remainder[i] <= 32'b0;
               r_quotient[i]  <= 32'b0;
               r_divisor[i]   <= 32'b0;
            end else if (!stall) begin
               r_dividend[i]  <= w_dividend[STEPS_PER_STAGE];
               r_remainder[i] <= w_remainder[STEPS_PER_STAGE];
               r_quotient[i]  <= w_quotient[STEPS_PER_STAGE];
               r_divisor[i]   <= current_divisor;
            end
          end
      end
    end
  endgenerate

  assign o_remainder = STAGE_LOOP[STAGES-1].w_remainder[STEPS_PER_STAGE];
  assign o_quotient  = STAGE_LOOP[STAGES-1].w_quotient[STEPS_PER_STAGE];
endmodule