`timescale 1ns / 1ps

module time_interval_counter #(
    // 超时上限，必须大于等于 1。
    // 50 MHz 时钟下，50_000_000 拍对应 1 秒。
    parameter integer TIMEOUT_CYCLES = 50_000_000
)(
    input  wire        clk,
    input  wire        reset_n,

    // 开始和结束事件：由同一时钟域产生的一拍脉冲。
    input  wire        start_event,
    input  wire        stop_event,

    output reg         busy,
    output reg         done,
    output reg         valid,
    output reg         timed_out,
    output reg [31:0]  cycles
);

    // 从接受开始事件起，已经经过的时钟周期数。
    reg [31:0] elapsed_cycles;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            busy           <= 1'b0;
            done           <= 1'b0;
            valid          <= 1'b0;
            timed_out      <= 1'b0;
            cycles         <= 32'd0;
            elapsed_cycles <= 32'd0;
        end else begin
            // 默认撤销完成指示。
            done <= 1'b0;

            if (!busy) begin
                // 空闲时，接受一次新的开始事件。
                if (start_event) begin
                    valid          <= 1'b0;
                    timed_out      <= 1'b0;
                    cycles         <= 32'd0;
                    elapsed_cycles <= 32'd0;

                    // 开始和结束在同一拍被采到：间隔为 0 拍。
                    if (stop_event) begin
                        busy  <= 1'b0;
                        done  <= 1'b1;
                        valid <= 1'b1;
                    end else begin
                        busy <= 1'b1;
                    end
                end
            end else begin
                // 测量期间忽略新的开始事件。
                // 结束事件优先于超时判断。
                if (stop_event) begin
                    cycles    <= elapsed_cycles + 32'd1;
                    busy      <= 1'b0;
                    done      <= 1'b1;
                    valid     <= 1'b1;
                    timed_out <= 1'b0;
                end else if (
                    elapsed_cycles >= TIMEOUT_CYCLES - 1
                ) begin
                    // 到达上限仍未等到结束事件。
                    cycles    <= TIMEOUT_CYCLES;
                    busy      <= 1'b0;
                    done      <= 1'b1;
                    valid     <= 1'b0;
                    timed_out <= 1'b1;
                end else begin
                    elapsed_cycles <= elapsed_cycles + 32'd1;
                end
            end
        end
    end

endmodule