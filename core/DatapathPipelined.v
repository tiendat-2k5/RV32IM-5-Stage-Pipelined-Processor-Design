module DatapathPipelined (
    input                     clk,
    input                     rst,
    output      [`REG_SIZE:0] pc_to_imem,
    input       [`INST_SIZE:0] inst_from_imem,
    // dmem is read/write
    output reg  [`REG_SIZE:0] addr_to_dmem,
    input       [`REG_SIZE:0] load_data_from_dmem,
    output reg  [`REG_SIZE:0] store_data_to_dmem,
    output reg  [        3:0] store_we_to_dmem,
    output reg                halt,
    // The PC of the inst currently in Writeback. 0 if not a valid inst.
    output  reg [`REG_SIZE:0] trace_writeback_pc,
    // The bits of the inst currently in Writeback. 0 if not a valid inst.
    output  reg [`INST_SIZE:0] trace_writeback_inst
);

    // opcodes - see section 19 of RiscV spec
    localparam [`OPCODE_SIZE:0] OpcodeLoad    = 7'b00_000_11;
    localparam [`OPCODE_SIZE:0] OpcodeStore   = 7'b01_000_11;
    localparam [`OPCODE_SIZE:0] OpcodeBranch  = 7'b11_000_11;
    localparam [`OPCODE_SIZE:0] OpcodeJalr    = 7'b11_001_11;
    localparam [`OPCODE_SIZE:0] OpcodeMiscMem = 7'b00_011_11;
    localparam [`OPCODE_SIZE:0] OpcodeJal     = 7'b11_011_11;

    localparam [`OPCODE_SIZE:0] OpcodeRegImm  = 7'b00_100_11;
    localparam [`OPCODE_SIZE:0] OpcodeRegReg  = 7'b01_100_11;
    localparam [`OPCODE_SIZE:0] OpcodeEnviron = 7'b11_100_11;

    localparam [`OPCODE_SIZE:0] OpcodeAuipc   = 7'b00_101_11;
    localparam [`OPCODE_SIZE:0] OpcodeLui     = 7'b01_101_11;

    // cycle counter
    reg [`REG_SIZE:0] cycles_current;
    always @(posedge clk) begin
        if (rst) begin
            cycles_current <= 0;
        end else begin
            cycles_current <= cycles_current + 1;
        end
    end

    // ========================================================================
    // WIRES & REGISTERS DECLARATION
    // ========================================================================
    
    // --- IF/ID Pipeline Register ---
    reg [31:0] d_pc, d_inst;

    // --- ID/EX Pipeline Register ---
    reg [31:0] x_pc, x_rs1_val, x_rs2_val, x_imm, x_inst;
    reg [4:0]  x_rd, x_rs1_addr, x_rs2_addr;
    reg [6:0]  x_opcode;
    reg [2:0]  x_funct3;
    reg [6:0]  x_funct7;
    reg x_fence_i;
    // Control Signals in X
    reg x_reg_write, x_mem_read, x_mem_write, x_branch, x_jal, x_jalr, x_halt;
    reg x_is_mul;
    reg x_is_div_op, x_div_signed; 

    // --- EX/MEM Pipeline Register ---
    reg [31:0] m_pc, m_alu_result, m_store_data, m_inst;
    reg [4:0]  m_rd;
    // Control Signals in M
    reg m_reg_write, m_mem_read, m_mem_write, m_halt;
    reg [2:0] m_funct3;
    reg [4:0]  m_rs2_addr;
    
    // --- MEM/WB Pipeline Register ---
    reg [31:0] w_pc, w_alu_result, w_mem_read_data, w_inst;
    reg [4:0]  w_rd;
    // Control Signals in W
    reg w_reg_write, w_mem_read, w_halt;
    reg [2:0] w_funct3;
    reg [1:2] w_addr_offset;

    // Forwarding Wires
    wire [31:0] w_final_data; 

    initial begin
        d_inst = 32'h00000013;
        x_inst = 32'h00000013;
        m_inst = 32'h00000013;
        w_inst = 32'h00000013;
    end

    wire branch_taken;
    wire [31:0] branch_target;

    /***************/
    /* FETCH STAGE */
    /***************/

    reg  [`REG_SIZE:0] f_pc_current;
    wire [`REG_SIZE:0] f_inst;
    wire [`REG_SIZE:0] pc_next;

    wire stall_pipeline; 

    assign pc_next = (branch_taken) ? branch_target : f_pc_current + 4;
    
    always @(posedge clk) begin
        if (rst) begin
            f_pc_current <= 32'd0;
        end else if(!stall_pipeline) begin
            f_pc_current <= pc_next;
        end
    end

    assign pc_to_imem = f_pc_current;
    assign f_inst = inst_from_imem;

    always @(posedge clk) begin
        if (rst)  begin 
            d_pc <= 0;
            d_inst <= 32'h00000013; 
        end else if (branch_taken) begin
            d_pc <= 0;      
            d_inst <= 32'h00000013; 
        end else if (!stall_pipeline) begin
            d_pc <= f_pc_current;
            d_inst <= f_inst;
        end
    end

    /****************/
    /* DECODE STAGE */
    /****************/

    wire [6:0] d_opcode = d_inst[6:0];
    wire [4:0] d_rd     = d_inst[11:7];
    wire [2:0] d_funct3 = d_inst[14:12];
    wire [4:0] d_rs1    = d_inst[19:15];
    wire [4:0] d_rs2    = d_inst[24:20];
    wire [6:0] d_funct7 = d_inst[31:25];
    // wire [6:0] opcode_R_type = 7'b0110011;

    reg [31:0] d_imm_sext; 
    always @(*) begin
        case (d_opcode)
            OpcodeStore:  d_imm_sext = {{20{d_inst[31]}}, d_inst[31:25], d_inst[11:7]};
            OpcodeBranch: d_imm_sext = {{19{d_inst[31]}}, d_inst[31], d_inst[7], d_inst[30:25], d_inst[11:8], 1'b0};
            OpcodeJal:    d_imm_sext = {{11{d_inst[31]}}, d_inst[31], d_inst[19:12], d_inst[20], d_inst[30:21], 1'b0};
            OpcodeLui, OpcodeAuipc: d_imm_sext = {d_inst[31:12], 12'b0};
            default:      d_imm_sext = {{20{d_inst[31]}}, d_inst[31:20]};
        endcase
    end

    wire ctrl_reg_write = (d_opcode == OpcodeRegReg || d_opcode == OpcodeRegImm || d_opcode == OpcodeLoad || d_opcode == OpcodeLui || d_opcode == OpcodeAuipc || d_opcode == OpcodeJal || d_opcode == OpcodeJalr);
    wire ctrl_mem_read  = (d_opcode == OpcodeLoad);
    wire ctrl_mem_write = (d_opcode == OpcodeStore);
    wire ctrl_branch    = (d_opcode == OpcodeBranch);
    wire ctrl_jal       = (d_opcode == OpcodeJal);
    wire ctrl_jalr      = (d_opcode == OpcodeJalr);
    wire ctrl_halt      = (d_opcode == OpcodeEnviron && d_inst[31:20] == 0);

    wire ctrl_is_mul    = (d_opcode == OpcodeRegReg) && (d_funct7 == 7'd1) && (d_funct3[2] == 1'b0);

    wire ctrl_is_div    = (d_opcode == OpcodeRegReg) && (d_funct7 == 7'd1) && (d_funct3[2] == 1'b1);

    wire ctrl_div_signed= ~d_funct3[0];
    wire ctrl_fence_i   = (d_opcode == OpcodeMiscMem) && (d_funct3 == 3'b001);

    wire [31:0] rf_data1, rf_data2;
    RegFile rf (
        .clk(clk), .rst(rst), .we(w_reg_write), 
        .rd(w_rd), .rd_data(w_final_data), 
        .rs1(d_rs1), .rs1_data(rf_data1),
        .rs2(d_rs2), .rs2_data(rf_data2)
    );

    wire [31:0] d_rs1_val = (w_reg_write && w_rd != 0 && w_rd == d_rs1) ? w_final_data : rf_data1;
    wire [31:0] d_rs2_val = (w_reg_write && w_rd != 0 && w_rd == d_rs2) ? w_final_data : rf_data2;

    wire d_uses_rs1 = !(d_opcode == OpcodeLui || d_opcode == OpcodeAuipc || d_opcode == OpcodeJal);
    wire d_uses_rs2 = (d_opcode == OpcodeBranch || d_opcode == OpcodeStore || d_opcode == OpcodeRegReg);
    
    wire stall_load_use = x_mem_read && (x_rd != 0) && (
        (d_uses_rs1 && (x_rd == d_rs1)) || 
        (d_uses_rs2 && (x_rd == d_rs2) && (d_opcode != OpcodeStore))
    );

    // ========================================================================
    // PIPELINED DIVIDER LOGIC (Shift Register 0..6 for 7 Cycles Latency)
    // ========================================================================
    
    reg       div_pipe_valid    [0:6];
    reg [4:0] div_pipe_rd       [0:6];
    reg [2:0] div_pipe_funct3   [0:6];
    reg       div_pipe_neg_quo  [0:6];
    reg       div_pipe_neg_rem  [0:6];
    reg [31:0]div_pipe_pc       [0:6];
    reg [31:0]div_pipe_inst     [0:6]; 
    // Initial block to clean up simulation state
    integer i_init;
    initial begin
        for(i_init=0; i_init<7; i_init=i_init+1) begin
            div_pipe_valid[i_init]   = 0;
            div_pipe_rd[i_init]      = 0;
            div_pipe_funct3[i_init]  = 0;
            div_pipe_neg_quo[i_init] = 0;
            div_pipe_neg_rem[i_init] = 0;
            div_pipe_pc[i_init]      = 0;
            div_pipe_inst[i_init]    = 0;
        end
    end
    
    // Result ready at end of stage 6
    wire div_result_ready = div_pipe_valid[6];
    
    // Structural Hazard: Divider wants to write to WB, so we must stall the pipeline
    // to preserve the instruction currently in MEM (it will stay there for 1 cycle),
    // while Divider overwrites the WB latch.
    wire stall_div_structural = div_result_ready && m_reg_write; 
    
    // --- HAZARD DETECTION & STALLS ---
    
    reg div_data_hazard;
    integer k;
    
    // 1. Data Hazard (RAW): Check 0..5 (Instruction at stage 6 is exiting/injecting, so it's fine)
    always @(*) begin
        div_data_hazard = 0;
        for(k=0; k<6; k=k+1) begin
            if (div_pipe_valid[k] && div_pipe_rd[k] != 0) begin
                if (div_pipe_rd[k] == d_rs1 && d_uses_rs1) div_data_hazard = 1;
                if (div_pipe_rd[k] == d_rs2 && d_uses_rs2) div_data_hazard = 1;
            end
        end
        // Check EX stage
        if (x_is_div_op && x_rd != 0) begin
             if (x_rd == d_rs1 && d_uses_rs1) div_data_hazard = 1;
             if (x_rd == d_rs2 && d_uses_rs2) div_data_hazard = 1;
        end
    end

    // 2. Ordering Hazard (In-Order Commit for Non-Div instructions)
    reg div_busy_in_pipe;
    always @(*) begin
        div_busy_in_pipe = 0;
        for(k=0; k<6; k=k+1) begin 
             // Use explicit check to avoid X propagation during reset
             if (div_pipe_valid[k] == 1'b1) div_busy_in_pipe = 1;
        end
    end
    
    wire div_busy_in_ex = x_is_div_op;
    wire div_system_busy = !rst && (div_busy_in_pipe || div_busy_in_ex);
    
    wire d_is_div_inst = (d_opcode == OpcodeRegReg) && (d_funct7 == 7'd1) && (d_funct3[2] == 1'b1);
    
    // Stall if Divider is busy AND new instruction is NOT a divider
    wire stall_div_ordering = div_system_busy && !d_is_div_inst;

    // Combined Stall Signal (Including Structural Stall)
    assign stall_pipeline = stall_load_use || div_data_hazard || stall_div_ordering || stall_div_structural;

    // ID/EX Register Logic
    always @(posedge clk) begin
        if (rst) begin
            x_pc <= 0; x_inst <= 32'h00000013;
            x_reg_write <= 0; x_mem_read <= 0; x_mem_write <= 0; 
            x_branch <= 0; x_jal <= 0; x_jalr <= 0; x_halt <= 0;
            x_rd <= 0; x_rs1_addr <= 0; x_rs2_addr <= 0;
            x_is_div_op <= 0; x_div_signed <= 0;
            x_is_mul <= 0;
            x_rs1_val <= 0; x_rs2_val <= 0; x_imm <= 0; 
            x_opcode <= 0; x_funct3 <= 0; x_funct7 <= 0;
            x_fence_i <= 0;
        end else if (branch_taken || stall_load_use || div_data_hazard || stall_div_ordering) begin
            // Flush/Insert NOP only if we are NOT stalled structurally
            // (If stalled structurally, we freeze the whole pipe, so ID/EX keeps value)
            if (!stall_div_structural) begin
                x_pc <= 0; x_inst <= 32'h00000013; 
                x_reg_write <= 0; x_mem_read <= 0; x_mem_write <= 0; 
                x_branch <= 0; x_jal <= 0; x_jalr <= 0; x_halt <= 0;
                x_rd <= 0; x_rs1_addr <= 0; x_rs2_addr <= 0;
                x_is_div_op <= 0; x_div_signed <= 0;
                x_is_mul <= 0;
                x_fence_i <= 0;
            end
        end else if (!stall_div_structural) begin
            // Normal Flow (Update only if not frozen)
            x_pc <= d_pc; x_inst <= d_inst;
            x_rs1_val <= d_rs1_val; x_rs2_val <= d_rs2_val;
            x_imm <= d_imm_sext;
            x_rd <= d_rd; x_rs1_addr <= d_rs1; x_rs2_addr <= d_rs2;
            x_opcode <= d_opcode; x_funct3 <= d_funct3; x_funct7 <= d_funct7;
            
            x_reg_write <= ctrl_reg_write;
            x_mem_read <= ctrl_mem_read;
            x_mem_write <= ctrl_mem_write;
            x_branch <= ctrl_branch;
            x_jal <= ctrl_jal;
            x_jalr <= ctrl_jalr;
            x_halt <= ctrl_halt;
            x_is_div_op <= ctrl_is_div;
            x_div_signed <= ctrl_div_signed;
            x_is_mul <= ctrl_is_mul;
            x_fence_i <= ctrl_fence_i;
        end
    end

    /*****************/
    /* EXECUTE STAGE */
    /*****************/

    reg [1:0] fwd_a_sel, fwd_b_sel;
    
    assign fwd_a_sel = (m_reg_write && m_rd != 0 && m_rd == x_rs1_addr) ? 2'b10 :
                       (w_reg_write && w_rd != 0 && w_rd == x_rs1_addr) ? 2'b01 : 2'b00;
    assign fwd_b_sel = (m_reg_write && m_rd != 0 && m_rd == x_rs2_addr) ? 2'b10 :
                       (w_reg_write && w_rd != 0 && w_rd == x_rs2_addr) ? 2'b01 : 2'b00;

    wire [31:0] m_forward_data = (m_mem_read) ? load_data_from_dmem : m_alu_result;

    wire [31:0] forward_a_val = (fwd_a_sel == 2'b10) ? m_forward_data : ((fwd_a_sel == 2'b01) ? w_final_data : x_rs1_val);
    wire [31:0] forward_b_val = (fwd_b_sel == 2'b10) ? m_forward_data : ((fwd_b_sel == 2'b01) ? w_final_data : x_rs2_val);

    wire [31:0] alu_in_a = (x_opcode == OpcodeAuipc) ? x_pc : forward_a_val;
    wire [31:0] alu_in_b = (x_opcode == OpcodeRegImm || x_opcode == OpcodeLoad || x_opcode == OpcodeStore || x_opcode == OpcodeLui || x_opcode == OpcodeAuipc || x_opcode == OpcodeJalr) ? x_imm : forward_b_val;

    wire [31:0] cla_sum;
    wire cla_sub = (x_opcode == OpcodeBranch) || (x_opcode == OpcodeRegReg && x_funct7[5]); 
    cla alu_adder (.a(alu_in_a), .b(cla_sub ? ~alu_in_b : alu_in_b), .cin(cla_sub), .sum(cla_sum));

    // --- [ADDED FOR MULTIPLIER] ---
    // Separate Multiplier Logic
    reg [63:0] mul_full_result;

    // Cast operands to signed for easier mixed-mode handling
    wire signed [31:0] s_op_a = forward_a_val;
    wire signed [31:0] s_op_b = forward_b_val;

    always @(*) begin
        case (x_funct3)
            3'b000: mul_full_result = s_op_a * s_op_b;                       // MUL: Signed * Signed (Lower 32 bits, sign doesn't matter)
            3'b001: mul_full_result = s_op_a * s_op_b;                       // MULH: Signed * Signed
            3'b010: mul_full_result = s_op_a * $signed({1'b0, forward_b_val}); // MULHSU: Signed * Unsigned
            3'b011: mul_full_result = forward_a_val * forward_b_val;         // MULHU: Unsigned * Unsigned
            default: mul_full_result = 64'd0;
        endcase
    end

    // Select Upper or Lower 32 bits
    wire [31:0] mul_final_32b = (x_funct3 == 3'b000) ? mul_full_result[31:0] : mul_full_result[63:32];
    // ------------------------------

    reg [31:0] alu_out;
    always @(*) begin
        // --- [ADDED FOR MULTIPLIER] ---
        // Priority MUX: If it is a MUL instruction, pick multiplier result
        if (x_is_mul) begin
            alu_out = mul_final_32b;
        end else begin
            case (x_funct3)
                3'b000: alu_out = cla_sum; 
                3'b001: alu_out = alu_in_a << alu_in_b[4:0]; 
                3'b010: alu_out = ($signed(alu_in_a) < $signed(alu_in_b)) ? 1 : 0; 
                3'b011: alu_out = (alu_in_a < alu_in_b) ? 1 : 0; 
                3'b100: alu_out = alu_in_a ^ alu_in_b; 
                3'b101: alu_out = (x_funct7[5]) ? 32'($signed(alu_in_a) >>> alu_in_b[4:0]) : (alu_in_a >> alu_in_b[4:0]); 
                3'b110: alu_out = alu_in_a | alu_in_b; 
                3'b111: alu_out = alu_in_a & alu_in_b; 
                default: alu_out = 0;
            endcase
            if (x_opcode == OpcodeLui) alu_out = x_imm;
            else if (x_opcode == OpcodeLoad || x_opcode == OpcodeStore || x_opcode == OpcodeAuipc) alu_out = cla_sum;
            else if (x_opcode == OpcodeJalr) alu_out = cla_sum;
        end
    end

    wire is_eq  = (forward_a_val == forward_b_val);
    wire is_lt  = ($signed(forward_a_val) < $signed(forward_b_val));
    wire is_ltu = (forward_a_val < forward_b_val);

    reg cmp_res;
    always @(*) begin
        case (x_funct3)
            3'b000: cmp_res = is_eq;         
            3'b001: cmp_res = !is_eq;        
            3'b100: cmp_res = is_lt;         
            3'b101: cmp_res = !is_lt;        
            3'b110: cmp_res = is_ltu;        
            3'b111: cmp_res = !is_ltu;       
            default: cmp_res = 0;
        endcase
    end

    assign branch_taken = (x_branch && cmp_res) || x_jal || x_jalr || x_fence_i;
    assign branch_target = (x_jalr) ? (forward_a_val + x_imm) & ~1 : (x_fence_i) ? (x_pc + 4) : (x_pc + x_imm);

    // ========================================================================
    // DIVIDER HARDWARE & SHIFT LOGIC IMPLEMENTATION
    // ========================================================================
    
    // 1. Divider Input Logic (Abs & Sign Calc)
    wire div_a_neg = x_div_signed && forward_a_val[31];
    wire div_b_neg = x_div_signed && forward_b_val[31];
    
    wire [31:0] div_a_abs = div_a_neg ? (~forward_a_val + 1) : forward_a_val;
    wire [31:0] div_b_abs = div_b_neg ? (~forward_b_val + 1) : forward_b_val;
    
    wire div_res_neg_quo = x_div_signed && (forward_a_val[31] ^ forward_b_val[31]) && (|forward_b_val);
    wire div_res_neg_rem = x_div_signed && forward_a_val[31];

    wire [31:0] div_quo_raw, div_rem_raw;

    // 2. Divider Instance (Always Running)
    DividerUnsignedPipelined div_unit (
        .clk(clk), .rst(rst), .stall(1'b0),
        .i_dividend(div_a_abs), .i_divisor(div_b_abs),
        .o_quotient(div_quo_raw), .o_remainder(div_rem_raw)
    );

    // 3. Shift Register (Always Shifts)
    always @(posedge clk) begin
        if (rst) begin
            for(k=0; k<7; k=k+1) begin
                div_pipe_valid[k]   <= 0;
                div_pipe_rd[k]      <= 0;
                div_pipe_funct3[k]  <= 0;
                div_pipe_neg_quo[k] <= 0;
                div_pipe_neg_rem[k] <= 0;
                div_pipe_pc[k]      <= 0;
                div_pipe_inst[k]    <= 0;
            end
        end else begin
            // Shift 0->6
            for(k=1; k<7; k=k+1) begin
                div_pipe_valid[k]   <= div_pipe_valid[k-1];
                div_pipe_rd[k]      <= div_pipe_rd[k-1];
                div_pipe_funct3[k]  <= div_pipe_funct3[k-1];
                div_pipe_neg_quo[k] <= div_pipe_neg_quo[k-1];
                div_pipe_neg_rem[k] <= div_pipe_neg_rem[k-1];
                div_pipe_pc[k]      <= div_pipe_pc[k-1];
                div_pipe_inst[k]    <= div_pipe_inst[k-1];
            end
            
            // Feed Stage 0
            if (stall_div_structural) begin
                 // Insert Bubble if stalled (Instruction in EX didn't move)
                 div_pipe_valid[0]   <= 0;
                 div_pipe_rd[0]      <= 0;
                 div_pipe_funct3[0]  <= 0;
                 div_pipe_neg_quo[0] <= 0;
                 div_pipe_neg_rem[0] <= 0;
                 div_pipe_pc[0]      <= 0;
                 div_pipe_inst[0]    <= 32'h00000013;
            end else begin
                 div_pipe_valid[0]   <= x_is_div_op;
                 div_pipe_rd[0]      <= x_rd;
                 div_pipe_funct3[0]  <= x_funct3;
                 div_pipe_neg_quo[0] <= div_res_neg_quo;
                 div_pipe_neg_rem[0] <= div_res_neg_rem;
                 div_pipe_pc[0]      <= x_pc;
                 div_pipe_inst[0]    <= x_inst;
            end
        end
    end

    // 4. Result Sign Correction (Based on Stage 6)
    wire [31:0] final_quo = div_pipe_neg_quo[6] ? (~div_quo_raw + 1) : div_quo_raw;
    wire [31:0] final_rem = div_pipe_neg_rem[6] ? (~div_rem_raw + 1) : div_rem_raw;
    
    wire [31:0] final_div_result = (div_pipe_funct3[6][1]) ? final_rem : final_quo;

    // ========================================================================
    // MEMORY STAGE
    // ========================================================================

    // EX/MEM Register Logic
    always @(posedge clk) begin
        if (rst) begin
            m_pc <= 0; m_inst <= 32'h00000013; m_reg_write <= 0; m_mem_read <= 0; m_mem_write <= 0; m_halt <= 0;
            m_rs2_addr <= 0;
            m_alu_result <= 0;
            m_store_data <= 0;
            m_rd <= 0;
            m_funct3 <= 0;
        end else if (!stall_div_structural) begin
            // Normal copy from EX to MEM (Only update if not frozen by structural stall)
            m_pc <= x_pc; m_inst <= x_inst;
            
            // If it's a divide instruction, we NULLIFY it here.
            // It will reappear later in the WB stage via injection.
            if (x_is_div_op) begin
                 m_reg_write <= 0;
                 m_mem_read <= 0;
                 m_mem_write <= 0;
                 m_alu_result <= 0;
                 m_rd <= 0; 
                 m_funct3 <= 0;
                 m_inst <= 32'h00000013;
                 m_pc <= 0;
            end else begin
                 m_reg_write <= x_reg_write;
                 m_mem_read <= x_mem_read;
                 m_mem_write <= x_mem_write;

                 m_alu_result <= (x_jal || x_jalr) ? (x_pc + 4) : alu_out;
                 m_rd <= x_rd;
                 m_funct3 <= x_funct3;
                 m_inst <= x_inst;
                 m_pc <= x_pc;
            end
            
            m_store_data <= forward_b_val;
            m_rs2_addr <= x_rs2_addr;
            m_halt <= x_halt;
        end
    end

    reg [31:0] final_store_data;
    reg [31:0] aligned_store_data;
    always @(*) begin
        if (m_mem_write && w_reg_write && (w_rd != 0) && (w_rd == m_rs2_addr)) begin
            final_store_data = w_final_data;
        end else begin
            final_store_data = m_store_data;
        end
        
        case (m_funct3)
            3'b000: aligned_store_data = final_store_data << (8 * m_alu_result[1:0]); 
            3'b001: aligned_store_data = final_store_data << (8 * m_alu_result[1:0]); 
            default: aligned_store_data = final_store_data; 
        endcase

        addr_to_dmem = m_alu_result;
        store_data_to_dmem = aligned_store_data;

        if (!m_mem_write) begin
            store_we_to_dmem = 4'b0000;
        end else begin
            case (m_funct3)
                3'b000: store_we_to_dmem = 4'b0001 << m_alu_result[1:0]; 
                3'b001: store_we_to_dmem = 4'b0011 << m_alu_result[1:0]; 
                default: store_we_to_dmem = 4'b1111; 
            endcase
        end
    end

    // ========================================================================
    // WRITEBACK STAGE & INJECTION
    // ========================================================================

    // MEM/WB Register Logic
    always @(posedge clk) begin
        if (rst) begin
            w_pc <= 0; w_inst <= 32'h00000013; w_reg_write <= 0; w_halt <= 0;
            w_alu_result <= 0; w_mem_read <= 0; w_rd <= 0; w_mem_read_data <= 0;
            w_funct3 <= 0;
            w_addr_offset <= 0;
        end else begin
            // CHECK FOR INJECTION (Priority over MEM)
            // Note: Since we stall the pipeline when div_result_ready is true,
            // the data coming from MEM is "frozen" and will be picked up in the NEXT cycle.
            // In THIS cycle, we force the Divider Result into WB.
            if (div_result_ready) begin
                w_pc         <= div_pipe_pc[6];
                w_inst       <= div_pipe_inst[6]; // Don't trace as normal op
                w_reg_write  <= 1'b1;         // Force Write
                w_rd         <= div_pipe_rd[6]; // From Divider
                w_alu_result <= final_div_result; 
                w_mem_read   <= 0;
                w_halt       <= 0;
                w_mem_read_data <= 0;
                w_funct3  <= 0;
                w_addr_offset <= 0;
            end else begin
                // Normal Path
                w_pc <= m_pc; w_inst <= m_inst;
                w_alu_result <= m_alu_result;
                w_mem_read_data <= load_data_from_dmem;
                w_rd <= m_rd;
                w_reg_write <= m_reg_write;
                w_mem_read <= m_mem_read;
                w_halt <= m_halt;

                w_funct3 <= m_funct3;
                w_addr_offset <= m_alu_result[1:0];
            end
        end
    end

    wire w_is_load = w_mem_read;

    reg [31:0] w_formatted_load_data;

    wire [31:0] w_shifted_data = w_mem_read_data >> (8 * w_addr_offset); 

    always @(*) begin
        case (w_funct3)
            3'b000: w_formatted_load_data = {{24{w_shifted_data[7]}},  w_shifted_data[7:0]};  // LB (Sign Ext)
            3'b001: w_formatted_load_data = {{16{w_shifted_data[15]}}, w_shifted_data[15:0]}; // LH (Sign Ext)
            3'b010: w_formatted_load_data = w_mem_read_data;                                  // LW (Lấy nguyên gốc, không dịch vì LW luôn align 4)
            3'b100: w_formatted_load_data = {24'b0, w_shifted_data[7:0]};                     // LBU (Zero Ext)
            3'b101: w_formatted_load_data = {16'b0, w_shifted_data[15:0]};                    // LHU (Zero Ext)
            default: w_formatted_load_data = w_mem_read_data;
        endcase
    end

    assign w_final_data = (w_is_load) ? w_formatted_load_data : w_alu_result;

    always @(*) begin
        halt = w_halt;
        trace_writeback_pc = w_pc;
        trace_writeback_inst = w_inst;
    end
    

endmodule