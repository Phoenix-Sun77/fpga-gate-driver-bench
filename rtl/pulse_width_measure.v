`timescale 1ns / 1ps

module pulse_width_measure #(
    // 50 MHz 下为 3 秒，可覆盖当前 2 秒的长故障。
    parameter integer TIMEOUT_CYCLES = 150_000_000
)(
    input  wire        clk,
    input  wire        reset_n,

    // 待测信号必须已属于 clk 时钟域。
    input  wire        signal_in,

    output wire        busy,
    output wire        done,
    output wire        valid,
    output wire        timed_out,
    output wire [31:0] cycles
);

    reg signal_d;

    wire rise_event;
    wire fall_event;

    // 保存上一次采样值，用来识别边沿。
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            signal_d <= 1'b0;
        else
            signal_d <= signal_in;
    end

    // 当前为 1、上一次为 0：识别为上升沿。
    assign rise_event = signal_in & ~signal_d;

    // 当前为 0、上一次为 1：识别为下降沿。
    assign fall_event = ~signal_in & signal_d;

    // 上升沿开始计时，下降沿结束计时。
    time_interval_counter #(
        .TIMEOUT_CYCLES(TIMEOUT_CYCLES)
    ) u_counter (
        .clk(clk),
        .reset_n(reset_n),

        .start_event(rise_event),
        .stop_event(fall_event),

        .busy(busy),
        .done(done),
        .valid(valid),
        .timed_out(timed_out),
        .cycles(cycles)
    );

endmodule