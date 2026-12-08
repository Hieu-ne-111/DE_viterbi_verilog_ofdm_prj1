`timescale 1ns/1ps
// FPGA side after FFT was moved to Octave:
// Virtual JTAG -> soft-metric RAM -> vendor-independent Viterbi -> output RAM.
module OFDM_RX_TEST #(
    parameter integer INFO_BITS = 50,
    parameter integer SOFT_WORDS = 60,
    parameter integer ADDR_WIDTH = 6,
    parameter integer OUT_ADDR_WIDTH = 6
)(
    input wire clk,
    input wire reset_n
);
    wire in_wr_en;
    wire [ADDR_WIDTH-1:0] in_wr_addr;
    wire [31:0] in_wr_data;
    wire out_rd_en;
    wire [OUT_ADDR_WIDTH-1:0] out_rd_addr;
    wire out_rd_bit;
    wire start;
    wire processing_done;
    wire processing_error;
    wire bridge_busy, bridge_done, bridge_error;

    reg [31:0] soft_ram [0:SOFT_WORDS-1];
    reg soft_ram_q;
    reg [31:0] soft_word_q;
    reg output_ram [0:(1<<OUT_ADDR_WIDTH)-1];
    reg output_ram_q;
    reg [5:0] soft_addr;
    reg soft_valid;
    wire soft_ready;
    wire decoded_valid, decoded_bit;
    wire decoded_sop, decoded_eop;
    wire decoder_done, decoder_error;
    reg [5:0] decoded_count;

    // Input is written by JTAG. Reads are synchronous and feed one soft word
    // per clock to the custom decoder.
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            soft_word_q <= 0;
            soft_valid <= 0;
            soft_addr <= 0;
            decoded_count <= 0;
        end else begin
            if (in_wr_en)
                soft_ram[in_wr_addr] <= in_wr_data;
            if (out_rd_en)
                output_ram_q <= output_ram[out_rd_addr];

            if (start) begin
                soft_addr <= 0;
                soft_valid <= 0;
                decoded_count <= 0;
            end else if (bridge_busy && soft_ready) begin
                soft_word_q <= soft_ram[soft_addr];
                soft_valid <= 1;
                if (soft_addr == SOFT_WORDS-1)
                    soft_addr <= 0;
                else
                    soft_addr <= soft_addr + 1'b1;
            end else begin
                soft_valid <= 0;
            end

            if (decoded_valid) begin
                output_ram[decoded_count] <= decoded_bit;
                if (decoded_count < INFO_BITS-1)
                    decoded_count <= decoded_count + 1'b1;
            end
        end
    end

    assign out_rd_bit = output_ram_q;
    assign processing_done = decoded_valid && (decoded_count == INFO_BITS-1);
    assign processing_error = decoder_error;

    ofdm_jtag_bridge #(
        .ADDR_WIDTH(ADDR_WIDTH),
        .SAMPLE_COUNT(SOFT_WORDS),
        .INFO_BITS(INFO_BITS),
        .OUT_ADDR_WIDTH(OUT_ADDR_WIDTH)
    ) u_jtag_bridge (
        .clk(clk), .reset_n(reset_n),
        .in_wr_en(in_wr_en), .in_wr_addr(in_wr_addr), .in_wr_data(in_wr_data),
        .out_rd_en(out_rd_en), .out_rd_addr(out_rd_addr), .out_rd_bit(out_rd_bit),
        .start(start), .processing_done(processing_done),
        .processing_error(processing_error),
        .busy(bridge_busy), .done(bridge_done), .error(bridge_error)
    );

    viterbi_controller #(
        .INFO_BITS(INFO_BITS), .TAIL_BITS(6), .OFDM_DATA(5)
    ) u_viterbi_controller (
        .clk(clk), .reset_n(reset_n), .start(start),
        .soft_valid(soft_valid), .soft_ready(soft_ready),
        .soft_rr(soft_word_q[5:0]),
        .decoded_valid(decoded_valid), .decoded_bit(decoded_bit),
        .decoded_sop(decoded_sop), .decoded_eop(decoded_eop),
        .done(decoder_done), .error(decoder_error)
    );
endmodule
