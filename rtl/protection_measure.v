`timescale 1ns / 1ps

module protection_measure #(
    // 50 MHz 下对应 3 秒。
    parameter integer TIMEOUT_CYCLES = 150_000_000
)(
    input  wire clk,
    input  wire reset_n,

    // 三个输入均来自同一 clk 时钟域。
    input  wire fault_raw,
    input  wire fault_valid,
    input  wire run_enable,

    // 原始故障脉宽的测量结果。
    output wire        width_done,
    output wire        width_valid,
    output wire        width_timed_out,
    output wire [31:0] width_cycles,

    // 原始故障出现到有效故障确认的测量结果。
    output wire        confirm_done,
    output wire        confirm_valid,
    output wire        confirm_timed_out,
    output wire [31:0] confirm_cycles,

    // 原始故障出现到运行允许撤销的测量结果。
    output wire        stop_done,
    output wire        stop_valid,
    output wire        stop_timed_out,
    output wire [31:0] stop_cycles,

    // 特殊情况标志，保持到下一次原始故障或复位。
    output reg filtered,
    output reg not_running,
    output reg stop_cancelled
);

    reg raw_d;
    reg valid_d;
    reg run_d;

    wire raw_rise;
    wire raw_fall;
    wire valid_rise;
    wire run_fall;
    wire run_at_start;
    wire stop_event;

    wire confirm_busy;
    wire stop_busy;

    wire confirm_count_valid;
    wire stop_count_valid;

    wire [31:0] confirm_count;
    wire [31:0] stop_count;

    // 记录计数结束时，是否真正观察到了目标事件。
    reg confirm_hit;
    reg stop_hit;

    // 保存上一拍的输入值，用于识别边沿。
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            raw_d   <= 1'b0;
            valid_d <= 1'b0;
            run_d   <= 1'b0;
        end else begin
            raw_d   <= fault_raw;
            valid_d <= fault_valid;
            run_d   <= run_enable;
        end
    end

    assign raw_rise   =  fault_raw   & ~raw_d;
    assign raw_fall   = ~fault_raw   &  raw_d;
    assign valid_rise =  fault_valid & ~valid_d;
    assign run_fall   = ~run_enable  &  run_d;

    // 当前仍运行，或本拍刚从运行变为停止，
    // 都说明具备观察本次停止动作的条件。
    assign run_at_start = run_enable | run_fall;

    // 以下任一情况结束停止延迟的计数：
    // 1. 观察到运行允许下降沿；
    // 2. 原始故障已经结束；
    // 3. 故障出现时系统原本就没有运行。
    assign stop_event = run_fall | raw_fall |
                        (raw_rise & ~run_at_start);

    // 判断计数结束的原因。
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            confirm_hit    <= 1'b0;
            stop_hit       <= 1'b0;
            filtered       <= 1'b0;
            not_running    <= 1'b0;
            stop_cancelled <= 1'b0;
        end else if (raw_rise) begin
            // 新故障开始，清除上次原因标志。
            // 同时支持确认、停止与故障出现同拍的情况。
            confirm_hit    <= valid_rise;
            stop_hit       <= run_fall & fault_valid;

            filtered       <= 1'b0;
            not_running    <= ~run_at_start;
            stop_cancelled <= run_at_start & run_fall & ~fault_valid;
        end else begin

            if (confirm_busy) begin
                // 确认事件优先于故障结束。
                if (valid_rise)
                    confirm_hit <= 1'b1;
                else if (raw_fall)
                    filtered <= 1'b1;
            end

            if (stop_busy && stop_event) begin
                // 仅将有效故障期间观察到的停止列为有效结果。
                if (run_fall && fault_valid)
                    stop_hit <= 1'b1;
                else
                    stop_cancelled <= 1'b1;
            end
        end
    end

    // 第一项：测量原始故障高电平宽度。
    pulse_width_measure #(
        .TIMEOUT_CYCLES(TIMEOUT_CYCLES)
    ) u_width (
        .clk(clk),
        .reset_n(reset_n),
        .signal_in(fault_raw),

        .busy(),
        .done(width_done),
        .valid(width_valid),
        .timed_out(width_timed_out),
        .cycles(width_cycles)
    );

    // 第二项：测量故障确认延迟。
    // 如果原始故障先结束，就终止等待，
    // 但不能把这次终止报告成有效的故障确认。
    time_interval_counter #(
        .TIMEOUT_CYCLES(TIMEOUT_CYCLES)
    ) u_confirm (
        .clk(clk),
        .reset_n(reset_n),

        .start_event(raw_rise),
        .stop_event(valid_rise | raw_fall),

        .busy(confirm_busy),
        .done(confirm_done),
        .valid(confirm_count_valid),
        .timed_out(confirm_timed_out),
        .cycles(confirm_count)
    );

    // 第三项：测量保护停止延迟。
    time_interval_counter #(
        .TIMEOUT_CYCLES(TIMEOUT_CYCLES)
    ) u_stop (
        .clk(clk),
        .reset_n(reset_n),

        .start_event(raw_rise),
        .stop_event(stop_event),

        .busy(stop_busy),
        .done(stop_done),
        .valid(stop_count_valid),
        .timed_out(stop_timed_out),
        .cycles(stop_count)
    );

    // 计数正常结束且确实观察到目标事件，结果才有效。
    assign confirm_valid = confirm_count_valid & confirm_hit;

    assign confirm_cycles =
        confirm_valid ? confirm_count : 32'd0;

    assign stop_valid = stop_count_valid & stop_hit;

    assign stop_cycles =
        stop_valid ? stop_count : 32'd0;

endmodule