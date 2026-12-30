`timescale 1ns/1ps
// All requests and configuration are synchronous to clk.
// run_enable must come from protection_ctrl, not directly from a serial command.
module stimulus_core #(
    parameter [31:0] MAX_CYCLES = 32'd100_000_000
)(
    input wire clk, reset_n,
    input wire run_enable, trigger_req,
    input wire cfg_write,
    input wire [7:0] cfg_addr,
    input wire [31:0] cfg_value,
    input wire inhibit_config,
    output reg cfg_done, cfg_error,
    output reg [1:0] error_code,
    output reg [1:0] mode,
    output reg [31:0] period_cycles, high_cycles,
    output reg [31:0] pulse1_cycles, gap_cycles, pulse2_cycles,
    output wire signal_out,
    output wire busy,
    output reg done, aborted, trigger_rejected
);
    localparam OFF=0, PWM=1, DOUBLE=2;
    localparam IDLE=0, P1=1, GAP=2, P2=3, PWM_ACTIVE=4;
    reg [2:0] state;
    reg [31:0] count;
    reg trigger_d;
    reg wave;
    wire rise = trigger_req & ~trigger_d;
    assign busy = (state != IDLE);
    // Immediate logical protection gating; physical delay still needs measurement.
    assign signal_out = wave & run_enable & reset_n;
    wire address_valid = (cfg_addr >= 8'h10 && cfg_addr <= 8'h15);
    wire value_valid =
        (cfg_addr == 8'h10) ? (cfg_value <= DOUBLE) :
        (cfg_addr == 8'h11) ? (cfg_value >= 1 && cfg_value <= MAX_CYCLES && cfg_value >= high_cycles) :
        (cfg_addr == 8'h12) ? (cfg_value <= period_cycles) :
        (cfg_value >= 1 && cfg_value <= MAX_CYCLES);

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            mode <= OFF;
            period_cycles <= 50_000; high_cycles <= 12_500;
            pulse1_cycles <= 500; gap_cycles <= 250; pulse2_cycles <= 250;
            cfg_done <= 0; cfg_error <= 0; error_code <= 0;
        end else begin
            cfg_done <= 0; cfg_error <= 0; error_code <= 0;
            if (cfg_write) begin
                if (run_enable || busy || trigger_req || inhibit_config) begin
                    cfg_error <= 1; error_code <= 1;
                end else if (!address_valid) begin
                    cfg_error <= 1; error_code <= 2;
                end else if (!value_valid) begin
                    cfg_error <= 1; error_code <= 3;
                end else begin
                    case (cfg_addr)
                        8'h10: mode <= cfg_value[1:0];
                        8'h11: period_cycles <= cfg_value;
                        8'h12: high_cycles <= cfg_value;
                        8'h13: pulse1_cycles <= cfg_value;
                        8'h14: gap_cycles <= cfg_value;
                        8'h15: pulse2_cycles <= cfg_value;
                    endcase
                    cfg_done <= 1;
                end
            end
        end
    end

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= IDLE; count <= 0; trigger_d <= 0; wave <= 0;
            done <= 0; aborted <= 0; trigger_rejected <= 0;
        end else begin
            // Track even while stopped: a held request cannot become a queued trigger.
            trigger_d <= trigger_req;
            done <= 0; aborted <= 0; trigger_rejected <= 0;
            if (rise && (!run_enable || mode != DOUBLE || busy)) trigger_rejected <= 1;
            if (!run_enable || mode == OFF) begin
                if (busy) aborted <= 1;
                state <= IDLE; count <= 0; wave <= 0;
            end else case (state)
                IDLE: begin
                    count <= 0; wave <= 0;
                    if (mode == PWM) begin
                        state <= PWM_ACTIVE;
                        wave <= (high_cycles != 0);
                    end else if (mode == DOUBLE && rise) begin
                        state <= P1; wave <= 1;
                    end
                end
                PWM_ACTIVE: begin
                    if (count == period_cycles-1) begin
                        count <= 0; wave <= (high_cycles != 0);
                    end else begin
                        count <= count+1'b1;
                        wave <= (count+1'b1 < high_cycles);
                    end
                end
                P1: begin
                    if (count == pulse1_cycles-1) begin
                        state <= GAP; count <= 0; wave <= 0;
                    end else count <= count+1'b1;
                end
                GAP: begin
                    if (count == gap_cycles-1) begin
                        state <= P2; count <= 0; wave <= 1;
                    end else count <= count+1'b1;
                end
                P2: begin
                    if (count == pulse2_cycles-1) begin
                        state <= IDLE; count <= 0; wave <= 0; done <= 1;
                    end else count <= count+1'b1;
                end
                default: begin state <= IDLE; count <= 0; wave <= 0; aborted <= 1; end
            endcase
        end
    end
endmodule
