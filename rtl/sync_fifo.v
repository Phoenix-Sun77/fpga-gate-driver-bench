`timescale 1ns / 1ps

module sync_fifo #(
    parameter integer DATA_WIDTH = 8,
    parameter integer ADDR_WIDTH = 4,
    parameter RAM_STYLE = "auto"
)(
    input  wire                  clk,
    input  wire                  reset_n,
    input  wire                  wr_en,
    input  wire [DATA_WIDTH-1:0] wr_data,
    input  wire                  rd_en,

    output reg  [DATA_WIDTH-1:0] rd_data,
    output reg                   rd_valid,
    output wire                  full,
    output wire                  empty,
    output reg  [ADDR_WIDTH:0]   data_count,
    output reg                   overflow,
    output reg                   underflow
);

    // 地址位宽为 4 时，容量为 2^4 = 16 个数据。
    localparam integer DEPTH = 1 << ADDR_WIDTH;

    (* ram_style = RAM_STYLE *) reg [DATA_WIDTH-1:0] memory [0:DEPTH-1];
    reg [ADDR_WIDTH-1:0] wr_ptr;
    reg [ADDR_WIDTH-1:0] rd_ptr;

    wire do_write;
    wire do_read;

    assign full  = (data_count == DEPTH);
    assign empty = (data_count == 0);

    assign do_read = rd_en && !empty;

    // 满时若同拍成功读出，也允许写入一个新数据。
    assign do_write = wr_en && (!full || do_read);

    // 存储内容不需要复位：复位指针和计数后，旧数据不会被读取。
    // 将写端放入独立的同步过程，避免给存储阵列推导异步复位控制。
    // 复位期间禁止写入，保持原有行为。
    always @(posedge clk) begin
        if (reset_n && do_write)
            memory[wr_ptr] <= wr_data;
    end

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            wr_ptr     <= {ADDR_WIDTH{1'b0}};
            rd_ptr     <= {ADDR_WIDTH{1'b0}};
            rd_data    <= {DATA_WIDTH{1'b0}};
            data_count <= {(ADDR_WIDTH+1){1'b0}};
            rd_valid   <= 1'b0;
            overflow   <= 1'b0;
            underflow  <= 1'b0;
        end
        else begin
            rd_valid  <= do_read;
            overflow  <= wr_en && !do_write;
            underflow <= rd_en && !do_read;

            if (do_write) begin
                wr_ptr         <= wr_ptr + 1'b1;
            end

            if (do_read) begin
                rd_data <= memory[rd_ptr];
                rd_ptr  <= rd_ptr + 1'b1;
            end

            case ({do_write, do_read})
                2'b10: data_count <= data_count + 1'b1;
                2'b01: data_count <= data_count - 1'b1;
                default: data_count <= data_count;
            endcase
        end
    end

endmodule
