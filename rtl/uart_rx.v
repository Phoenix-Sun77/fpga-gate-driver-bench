`timescale 1ns / 1ps

module uart_rx #(
    parameter integer CLK_FREQ_HZ = 50_000_000,
    parameter integer BAUD_RATE   = 115_200
)(
    input  wire       clk,
    input  wire       reset_n,
    input  wire       rx,

    output reg [7:0]  rx_data,
    output reg        rx_done,
    output reg        frame_error
);

    localparam integer CLKS_PER_BIT =
        (CLK_FREQ_HZ + BAUD_RATE / 2) / BAUD_RATE;

    localparam integer HALF_BIT_CLKS = CLKS_PER_BIT / 2;

    localparam [2:0] IDLE      = 3'd0;
    localparam [2:0] START     = 3'd1;
    localparam [2:0] DATA      = 3'd2;
    localparam [2:0] STOP      = 3'd3;
    localparam [2:0] WAIT_HIGH = 3'd4;

    // 外部串口输入先经过两级同步。
    (* ASYNC_REG = "TRUE" *) reg [1:0] rx_sync;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            rx_sync <= 2'b11;
        else
            rx_sync <= {rx_sync[0], rx};
    end

    reg [2:0]  state;
    reg [31:0] baud_count;
    reg [2:0]  bit_index;
    reg [7:0]  data_buf;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state       <= IDLE;
            baud_count  <= 32'd0;
            bit_index   <= 3'd0;
            data_buf    <= 8'd0;
            rx_data     <= 8'd0;
            rx_done     <= 1'b0;
            frame_error <= 1'b0;
        end
        else begin
            // 接收完成和错误提示都只保持一个时钟周期。
            rx_done     <= 1'b0;
            frame_error <= 1'b0;

            case (state)
                IDLE: begin
                    baud_count <= 32'd0;
                    bit_index  <= 3'd0;

                    if (!rx_sync[1])
                        state <= START;
                end

                START: begin
                    // 等待半个位时间，再确认起始位仍然为低。
                    if (baud_count == HALF_BIT_CLKS - 1) begin
                        baud_count <= 32'd0;

                        if (!rx_sync[1])
                            state <= DATA;
                        else
                            state <= IDLE;
                    end
                    else
                        baud_count <= baud_count + 1'b1;
                end

                DATA: begin
                    // 此后每隔一个位时间，在数据位中间采样。
                    if (baud_count == CLKS_PER_BIT - 1) begin
                        baud_count          <= 32'd0;
                        data_buf[bit_index] <= rx_sync[1];

                        if (bit_index == 3'd7)
                            state <= STOP;
                        else
                            bit_index <= bit_index + 1'b1;
                    end
                    else
                        baud_count <= baud_count + 1'b1;
                end

                STOP: begin
                    if (baud_count == CLKS_PER_BIT - 1) begin
                        baud_count <= 32'd0;

                        // 停止位必须为高，才提交接收到的字节。
                        if (rx_sync[1]) begin
                            rx_data <= data_buf;
                            rx_done <= 1'b1;
                            state   <= IDLE;
                        end
                        else begin
                            frame_error <= 1'b1;
                            state       <= WAIT_HIGH;
                        end
                    end
                    else
                        baud_count <= baud_count + 1'b1;
                end

                WAIT_HIGH: begin
                    // 错误后等待线路恢复高电平，再接收下一帧。
                    baud_count <= 32'd0;

                    if (rx_sync[1])
                        state <= IDLE;
                end

                default: begin
                    state      <= IDLE;
                    baud_count <= 32'd0;
                    bit_index  <= 3'd0;
                    data_buf   <= 8'd0;
                end
            endcase
        end
    end

endmodule