`timescale 1ns / 1ps

// 单个配置请求只更新一个寄存器。cfg_write 为同一 clk 域的一拍请求。
// 顶层必须把启动/短注入/长注入请求合并接到 control_req，阻止同拍改参数。
module test_config_regs #(
    parameter [31:0] DEFAULT_DELAY  = 32'd25_000_000,
    parameter [31:0] DEFAULT_SHORT  = 32'd5_000_000,
    parameter [31:0] DEFAULT_LONG   = 32'd100_000_000,
    parameter [31:0] DEFAULT_FILTER = 32'd10_000_000,
    parameter [31:0] MAX_DELAY      = 32'd50_000_000,
    parameter [31:0] MAX_WIDTH      = 32'd100_000_000,
    parameter [31:0] MAX_FILTER     = 32'd50_000_000
)(
    input wire clk,
    input wire reset_n,
    input wire cfg_write,
    input wire [7:0] cfg_addr,
    input wire [31:0] cfg_value,
    input wire run_enable,
    input wire inject_busy,
    input wire fault_raw,
    input wire fault_valid,
    input wire control_req, mode_locked,
    output reg use_external_fault,
    output reg [31:0] delay_cycles,
    output reg [31:0] short_cycles,
    output reg [31:0] long_cycles,
    output reg [31:0] filter_cycles,
    output reg cfg_done,
    output reg cfg_error,
    // 与 cfg_error 同拍：1=状态禁止，2=地址非法，3=数值越界。
    output reg [1:0] error_code
);
    wire update_allowed;
    wire valid_value;
    assign update_allowed = !(run_enable | inject_busy | fault_raw | fault_valid | control_req);
    assign valid_value = (cfg_addr == 0) ? (cfg_value <= MAX_DELAY) :
                        ((cfg_addr == 1) || (cfg_addr == 2)) ?
                            ((cfg_value >= 1) && (cfg_value <= MAX_WIDTH)) :
                        (cfg_addr == 3) ?
                            ((cfg_value >= 1) && (cfg_value <= MAX_FILTER)) :
                        ((cfg_addr == 4) && (cfg_value <= 1));

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            delay_cycles <= DEFAULT_DELAY;
            short_cycles <= DEFAULT_SHORT;
            long_cycles <= DEFAULT_LONG;
            filter_cycles <= DEFAULT_FILTER;
            use_external_fault <= 0;
            cfg_done <= 0;
            cfg_error <= 0;
            error_code <= 0;
        end else begin
            cfg_done <= 0;
            cfg_error <= 0;
            error_code <= 0;
            if (cfg_write) begin
                // 拒绝时四个寄存器全部保持原值，不留下部分更新。
                if (!update_allowed || (cfg_addr == 4 && mode_locked)) begin
                    cfg_error <= 1;
                    error_code <= 1;
                end else if (cfg_addr > 4) begin
                    cfg_error <= 1;
                    error_code <= 2;
                end else if (!valid_value) begin
                    cfg_error <= 1;
                    error_code <= 3;
                end else begin
                    case (cfg_addr)
                        0: delay_cycles <= cfg_value;
                        1: short_cycles <= cfg_value;
                        2: long_cycles <= cfg_value;
                        3: filter_cycles <= cfg_value;
                        4: use_external_fault <= cfg_value[0];
                        default: ;
                    endcase
                    cfg_done <= 1;
                end
            end
        end
    end
endmodule
