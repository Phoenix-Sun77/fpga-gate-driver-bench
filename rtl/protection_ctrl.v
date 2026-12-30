`timescale 1ns / 1ps

module protection_ctrl (
    input  wire clk,
    input  wire reset_n,

    input  wire start_req,   // 人工启动请求
    input  wire clear_req,   // 人工清除请求
    input  wire fault_raw,   // 过滤前的故障信号
    input  wire fault_valid, // 过滤后确认的故障信号
    input  wire signal_in,   // 待保护的 PWM 或脉冲信号

    output wire signal_out,
    output wire run_enable,
    output reg  fault_latched
);

    reg running;
    reg start_d;
    reg clear_d;

    wire start_rise;
    wire clear_rise;

    assign start_rise = start_req & ~start_d;
    assign clear_rise = clear_req & ~clear_d;

    // 确认故障或已锁存故障时，禁止输出
    assign run_enable =
        reset_n & running & ~fault_valid & ~fault_latched;

    assign signal_out = signal_in & run_enable;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            running       <= 1'b0;
            fault_latched <= 1'b0;
            start_d       <= 1'b0;
            clear_d       <= 1'b0;
        end
        else begin
            start_d <= start_req;
            clear_d <= clear_req;

            // 第一优先级：确认故障，关断并锁存
            if (fault_valid) begin
                running       <= 1'b0;
                fault_latched <= 1'b1;
            end

            // 第二优先级：人工清除，输出保持关闭
            else if (clear_rise) begin
                running <= 1'b0;

                // 原始故障已经消失，才允许清除锁存
                if (!fault_raw)
                    fault_latched <= 1'b0;
            end

            // 第三优先级：故障仍被锁存，保持关闭
            else if (fault_latched) begin
                running <= 1'b0;
            end

            // 第四优先级：收到新的启动请求
            else if (start_rise && !fault_raw) begin
                running <= 1'b1;
            end
        end
    end

endmodule