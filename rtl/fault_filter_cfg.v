`timescale 1ns / 1ps

// 同 clk 域输入。第一次采到高电平时保存阈值，本段连续高电平不再改用新值。
// 第 N 次连续采高时确认；采低清除。零阈值拒绝整段脉冲并报错一拍。
module fault_filter_cfg (
    input wire clk,
    input wire reset_n,
    input wire fault_in,
    input wire [31:0] filter_cycles,
    output reg fault_valid,
    output reg config_error
);
    reg active;
    reg [31:0] threshold_saved;
    reg [31:0] high_samples;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            active <= 0;
            threshold_saved <= 0;
            high_samples <= 0;
            fault_valid <= 0;
            config_error <= 0;
        end else begin
            config_error <= 0;
            if (!fault_in) begin
                active <= 0;
                high_samples <= 0;
                fault_valid <= 0;
            end else if (!active) begin
                active <= 1;
                threshold_saved <= filter_cycles;
                high_samples <= 1;
                fault_valid <= (filter_cycles == 1);
                config_error <= (filter_cycles == 0);
            end else if (threshold_saved == 0) begin
                fault_valid <= 0;
            end else if (!fault_valid) begin
                // 比较前一拍样本数，最大阈值也不会计数溢出。
                if (high_samples == threshold_saved - 1'b1)
                    fault_valid <= 1;
                else
                    high_samples <= high_samples + 1'b1;
            end
        end
    end
endmodule
