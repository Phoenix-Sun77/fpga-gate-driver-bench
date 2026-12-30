`timescale 1ns / 1ps

module uart_tx #(
    parameter integer CLK_FREQ_HZ = 50_000_000,
    parameter integer BAUD_RATE   = 115_200
)(
    input  wire       clk,
    input  wire       reset_n,
    input  wire       tx_start,
    input  wire [7:0] tx_data,

    output reg        tx,
    output reg        tx_busy,
    output reg        tx_done
);

    // 每个串口位占用的时钟数，采用四舍五入。
    localparam integer CLKS_PER_BIT =
        (CLK_FREQ_HZ + BAUD_RATE / 2) / BAUD_RATE;

    localparam [1:0] IDLE  = 2'd0;
    localparam [1:0] START = 2'd1;
    localparam [1:0] DATA  = 2'd2;
    localparam [1:0] STOP  = 2'd3;

    reg [1:0]  state;
    reg [31:0] baud_count;
    reg [2:0]  bit_index;
    reg [7:0]  data_buf;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state      <= IDLE;
            baud_count <= 32'd0;
            bit_index  <= 3'd0;
            data_buf   <= 8'd0;
            tx         <= 1'b1;
            tx_busy    <= 1'b0;
            tx_done    <= 1'b0;
        end
        else begin
            // 完成信号默认清零，只在发送结束时拉高一拍。
            tx_done <= 1'b0;

            case (state)
                IDLE: begin
                    tx         <= 1'b1;
                    tx_busy    <= 1'b0;
                    baud_count <= 32'd0;
                    bit_index  <= 3'd0;

                    if (tx_start) begin
                        data_buf <= tx_data;
                        tx       <= 1'b0;
                        tx_busy  <= 1'b1;
                        state    <= START;
                    end
                end

                START: begin
                    // 起始位：保持低电平一个位时间。
                    if (baud_count == CLKS_PER_BIT - 1) begin
                        baud_count <= 32'd0;
                        tx         <= data_buf[0];
                        state      <= DATA;
                    end
                    else
                        baud_count <= baud_count + 1'b1;
                end

                DATA: begin
                    // 数据位：从最低位 bit 0 开始发送。
                    if (baud_count == CLKS_PER_BIT - 1) begin
                        baud_count <= 32'd0;

                        if (bit_index == 3'd7) begin
                            tx    <= 1'b1;
                            state <= STOP;
                        end
                        else begin
                            bit_index <= bit_index + 1'b1;
                            tx        <= data_buf[bit_index + 1'b1];
                        end
                    end
                    else
                        baud_count <= baud_count + 1'b1;
                end

                STOP: begin
                    // 停止位：保持高电平一个位时间。
                    if (baud_count == CLKS_PER_BIT - 1) begin
                        baud_count <= 32'd0;
                        tx_busy    <= 1'b0;
                        tx_done    <= 1'b1;
                        state      <= IDLE;
                    end
                    else
                        baud_count <= baud_count + 1'b1;
                end

                default: begin
                    state      <= IDLE;
                    baud_count <= 32'd0;
                    bit_index  <= 3'd0;
                    data_buf   <= 8'd0;
                    tx         <= 1'b1;
                    tx_busy    <= 1'b0;
                end
            endcase
        end
    end

endmodule
