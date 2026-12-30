`timescale 1ns / 1ps

module key_debounce #(
    parameter integer DEBOUNCE_CYCLES = 1_000_000
)(
    input  wire clk,
    input  wire reset_n,
    input  wire key_n,

    output reg  key_press
);

    // 外部按键信号先经过两级同步
    (* ASYNC_REG = "TRUE" *) reg [1:0] key_sync;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            key_sync <= 2'b11;
        else
            key_sync <= {key_sync[0], key_n};
    end

    reg key_state;
    reg [31:0] count;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            key_state <= 1'b1;
            count     <= 32'd0;
            key_press <= 1'b0;
        end
        else begin
            // 默认不产生按键事件
            key_press <= 1'b0;

            if (key_sync[1] == key_state) begin
                count <= 32'd0;
            end
            else if (count >= DEBOUNCE_CYCLES - 1) begin
                count     <= 32'd0;
                key_state <= key_sync[1];

                // 确认按下，只输出一拍
                if (!key_sync[1])
                    key_press <= 1'b1;
            end
            else begin
                count <= count + 1'b1;
            end
        end
    end

endmodule