`timescale 1ns / 1ps

// 运行时可配置版本：接受触发时保存参数，本次运行只使用保存值。
// 所有输入属于 clk 时钟域；width_cycles 必须至少为 1。
module fault_injector_cfg (
    input  wire clk,
    input  wire reset_n,
    input  wire enable,
    input  wire trigger,
    input  wire [31:0] delay_cycles,
    input  wire [31:0] width_cycles,

    output reg  fault_out,
    output wire busy,
    output reg  done,
    output reg  config_error
);

    localparam [1:0] IDLE   = 2'd0;
    localparam [1:0] WAITING = 2'd1;
    localparam [1:0] ACTIVE = 2'd2;

    reg [1:0]  state;
    reg [31:0] count;
    reg        trigger_d;
    reg [31:0] delay_saved;
    reg [31:0] width_saved;

    wire trigger_rise;

    assign trigger_rise = trigger & ~trigger_d;
    assign busy = (state != IDLE);

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state     <= IDLE;
            count     <= 32'd0;
            trigger_d <= 1'b0;
            fault_out <= 1'b0;
            done      <= 1'b0;
            config_error <= 1'b0;
            delay_saved <= 32'd0;
            width_saved <= 32'd1;
        end
        else begin
            trigger_d <= trigger;
            done      <= 1'b0;
            config_error <= 1'b0;

            // 关闭使能：中止本次注入
            if (!enable) begin
                state     <= IDLE;
                count     <= 32'd0;
                fault_out <= 1'b0;
            end
            else begin
                case (state)
                    IDLE: begin
                        count     <= 32'd0;
                        fault_out <= 1'b0;

                        if (trigger_rise && width_cycles == 0) begin
                            // 拒绝非法宽度，不产生脉冲、不发正常 done。
                            config_error <= 1'b1;
                        end else if (trigger_rise) begin
                            delay_saved <= delay_cycles;
                            width_saved <= width_cycles;
                            if (delay_cycles == 0) begin
                                state     <= ACTIVE;
                                fault_out <= 1'b1;
                            end
                            else begin
                                state <= WAITING;
                            end
                        end
                    end

                    WAITING: begin
                        if (count >= delay_saved - 1'b1) begin
                            count     <= 32'd0;
                            state     <= ACTIVE;
                            fault_out <= 1'b1;
                        end
                        else
                            count <= count + 1'b1;
                    end

                    ACTIVE: begin
                        if (count >= width_saved - 1'b1) begin
                            count     <= 32'd0;
                            state     <= IDLE;
                            fault_out <= 1'b0;
                            done      <= 1'b1;
                        end
                        else
                            count <= count + 1'b1;
                    end

                    default: begin
                        state     <= IDLE;
                        count     <= 32'd0;
                        fault_out <= 1'b0;
                    end
                endcase
            end
        end
    end

endmodule