`timescale 1ns/1ps
// Vendor-independent soft-decision Viterbi decoder.
// K=7, rate 1/2, generators 171/133 octal, 56 trellis steps.
module viterbi_controller #(
    parameter integer INFO_BITS = 50,
    parameter integer TAIL_BITS = 6,
    parameter integer OFDM_DATA = 5
)(
    input wire clk, reset_n, start,
    input wire soft_valid,
    output wire soft_ready,
    input wire [5:0] soft_rr,
    output reg decoded_valid, decoded_bit,
    output reg decoded_sop, decoded_eop,
    output reg done, error
);
    localparam integer TRELLIS_STEPS = INFO_BITS + TAIL_BITS;
    localparam integer TOTAL_WORDS = ((TRELLIS_STEPS+OFDM_DATA-1)/OFDM_DATA)*OFDM_DATA;
    localparam [1:0] LOAD=2'd0, TRACE=2'd1, OUTPUT=2'd2, FINISHED=2'd3;

    reg [1:0] state;
    reg [5:0] input_count;
    reg [5:0] trace_count;
    reg [5:0] output_count;
    reg [5:0] trace_state;
    reg signed [15:0] metric [0:63];
    reg signed [15:0] next_metric [0:63];
    reg [5:0] survivor_prev [0:TRELLIS_STEPS-1][0:63];
    reg survivor_bit [0:TRELLIS_STEPS-1][0:63];
    reg decoded_bits [0:TRELLIS_STEPS-1];
    reg [5:0] temp_prev [0:63];
    reg temp_bit [0:63];
    integer i, s, b, ns;
    integer candidate;

    assign soft_ready = reset_n && (state == LOAD);

    function encoder_bit0;
        input [5:0] st;
        input in_bit;
        begin
            encoder_bit0 = in_bit ^ st[2] ^ st[3] ^ st[4] ^ st[5];
        end
    endfunction

    function encoder_bit1;
        input [5:0] st;
        input in_bit;
        begin
            encoder_bit1 = in_bit ^ st[0] ^ st[2] ^ st[4] ^ st[5];
        end
    endfunction

    function integer branch_cost;
        input expected;
        input [2:0] received;
        integer confidence;
        integer positive;
        begin
            positive = received[2];
            if (positive) confidence = 7-received;
            else confidence = received;
            if (positive == expected) branch_cost = 3-confidence;
            else branch_cost = 3+confidence;
        end
    endfunction

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= LOAD;
            input_count <= 0;
            trace_count <= 0;
            output_count <= 0;
            trace_state <= 0;
            decoded_valid <= 0;
            decoded_bit <= 0;
            decoded_sop <= 0;
            decoded_eop <= 0;
            done <= 0;
            error <= 0;
            for (i=0; i<64; i=i+1) begin
                metric[i] <= (i == 0) ? 0 : 16'sh3fff;
            end
        end else begin
            decoded_valid <= 0;
            decoded_sop <= 0;
            decoded_eop <= 0;
            done <= 0;

            if (start) begin
                state <= LOAD;
                input_count <= 0;
                trace_count <= 0;
                output_count <= 0;
                trace_state <= 0;
                error <= 0;
                for (i=0; i<64; i=i+1)
                    metric[i] <= (i == 0) ? 0 : 16'sh3fff;
            end else begin
                case (state)
                    LOAD: begin
                        if (soft_valid && soft_ready) begin
                            if (input_count < TRELLIS_STEPS) begin
                                for (i=0; i<64; i=i+1) begin
                                    next_metric[i] = 16'sh3fff;
                                    temp_prev[i] = 0;
                                    temp_bit[i] = 0;
                                end
                                for (s=0; s<64; s=s+1) begin
                                    for (b=0; b<2; b=b+1) begin
                                        ns = ((s & 31) << 1) | b;
                                        candidate = metric[s] +
                                            branch_cost(encoder_bit0(s,b),soft_rr[5:3]) +
                                            branch_cost(encoder_bit1(s,b),soft_rr[2:0]);
                                        if (candidate < next_metric[ns]) begin
                                            next_metric[ns] = candidate;
                                            temp_prev[ns] = s;
                                            temp_bit[ns] = b;
                                        end
                                    end
                                end
                                for (i=0; i<64; i=i+1) begin
                                    metric[i] <= next_metric[i];
                                    survivor_prev[input_count][i] <= temp_prev[i];
                                    survivor_bit[input_count][i] <= temp_bit[i];
                                end
                            end

                            if (input_count == TOTAL_WORDS-1) begin
                                state <= TRACE;
                                trace_count <= TRELLIS_STEPS;
                                trace_state <= 0; // terminated encoder ends at state 0
                            end else begin
                                input_count <= input_count + 1'b1;
                            end
                        end
                    end

                    TRACE: begin
                        if (trace_count != 0) begin
                            decoded_bits[trace_count-1] <=
                                survivor_bit[trace_count-1][trace_state];
                            trace_state <= survivor_prev[trace_count-1][trace_state];
                            trace_count <= trace_count - 1'b1;
                        end else begin
                            state <= OUTPUT;
                            output_count <= 0;
                        end
                    end

                    OUTPUT: begin
                        decoded_valid <= 1;
                        decoded_bit <= decoded_bits[output_count];
                        decoded_sop <= (output_count == 0);
                        decoded_eop <= (output_count == INFO_BITS-1);
                        if (output_count == INFO_BITS-1) begin
                            done <= 1;
                            state <= FINISHED;
                        end else begin
                            output_count <= output_count + 1'b1;
                        end
                    end

                    FINISHED: begin end
                    default: state <= LOAD;
                endcase
            end
        end
    end
endmodule
