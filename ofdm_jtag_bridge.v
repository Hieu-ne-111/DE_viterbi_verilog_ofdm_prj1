`timescale 1ns/1ps
// Virtual JTAG bridge for OFDM RX. Generate IP entity vjtag, IR width=2.
// All external RAM/control ports are in clk (50 MHz) domain.
// RAM read contract: synchronous read, q updated on rising edge with rd_en.
// Reset both domains together before first use; no reset during transaction.
module ofdm_jtag_bridge #(
    parameter integer ADDR_WIDTH = 10,
    parameter integer SAMPLE_COUNT = 768,
    parameter integer INFO_BITS = 50,
    parameter integer OUT_ADDR_WIDTH = 6
)(
    input wire clk, reset_n,
    output reg in_wr_en,
    output reg [ADDR_WIDTH-1:0] in_wr_addr,
    output reg [31:0] in_wr_data,
    output reg out_rd_en,
    output reg [OUT_ADDR_WIDTH-1:0] out_rd_addr,
    input wire out_rd_bit,
    output reg start,
    input wire processing_done, processing_error,
    output reg busy, done, error
);
    // IR 00 BYPASS, 01 WRITE, 10 READ, 11 CONTROL.
    // All non-bypass DR transfers are 32 bits, LSB first.
    localparam [1:0] IR_WRITE=2'b01, IR_READ=2'b10, IR_CTRL=2'b11;
    wire tck, tdi, cdr, sdr, udr;
    wire [1:0] ir;
    wire tdo;
    reg [31:0] dr;
    reg bypass;
    vjtag u_vjtag (
        .tck(tck), .tdi(tdi), .tdo(tdo),
        .ir_in(ir), .ir_out(2'b00),
        .virtual_state_cdr(cdr),
        .virtual_state_sdr(sdr),
        .virtual_state_udr(udr)
    );
    assign tdo = (ir == 2'b00) ? bypass : dr[0];

    // One outstanding command. Multi-bit command and response are held
    // stable across CDC until the toggle handshake has completed.
    reg [31:0] cmd_data;
    reg [1:0] cmd_ir;
    reg req_toggle, ack_toggle;
    reg [31:0] response;
    (* async_reg = "true" *) reg ack_meta, ack_sync;
    (* async_reg = "true" *) reg busy_meta, busy_sync;
    (* async_reg = "true" *) reg done_meta, done_sync;
    (* async_reg = "true" *) reg error_meta, error_sync;
    wire pending = req_toggle != ack_sync;
    wire [31:0] status_word = {8'hA5,20'd0,error_sync,done_sync,busy_sync,pending};
    always @(posedge tck or negedge reset_n) begin
        if (!reset_n) begin
            ack_meta <= 0; ack_sync <= 0;
            busy_meta <= 0; busy_sync <= 0;
            done_meta <= 0; done_sync <= 0;
            error_meta <= 0; error_sync <= 0;
            dr <= 0; bypass <= 0;
            cmd_data <= 0; cmd_ir <= 0; req_toggle <= 0;
        end else begin
            ack_meta <= ack_toggle; ack_sync <= ack_meta;
            busy_meta <= busy; busy_sync <= busy_meta;
            done_meta <= done; done_sync <= done_meta;
            error_meta <= error; error_sync <= error_meta;
            if (cdr) begin
                bypass <= 0;
                if (ir == IR_CTRL) dr <= status_word;
                else if (ir == IR_READ) dr <= pending ? 32'd0 : response;
                else dr <= 0;
            end else if (sdr) begin
                if (ir == 2'b00) bypass <= tdi;
                else dr <= {tdi,dr[31:1]};
            end else if (udr && !pending) begin
                // READ bit31=1 issues indexed read; zero fetches response.
                // CONTROL zero polls status without issuing a command.
                if (ir == IR_WRITE || (ir == IR_READ && dr[31]) ||
                    (ir == IR_CTRL && dr != 32'd0)) begin
                    cmd_data <= dr;
                    cmd_ir <= ir;
                    req_toggle <= ~req_toggle;
                end
            end
        end
    end

    (* async_reg = "true" *) reg req_meta, req_sync;
    // KEY0 is an asynchronous reset.  Keep reset asserted for two clk
    // cycles after release so the clk-domain side of the CDC starts from a
    // known phase relative to the TCK-domain toggle handshake.
    (* async_reg = "true" *) reg clk_reset_meta, clk_reset_sync;
    wire clk_reset_n = clk_reset_sync;
    localparam [1:0] WAIT_CMD=0, READ_WAIT=1, READ_CAPTURE=2;
    reg [1:0] state;
    reg [ADDR_WIDTH:0] written;
    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            clk_reset_meta <= 1'b0;
            clk_reset_sync <= 1'b0;
            req_meta <= 0; req_sync <= 0; ack_toggle <= 0;
            state <= WAIT_CMD; written <= 0; response <= 0;
            in_wr_en <= 0; in_wr_addr <= 0; in_wr_data <= 0;
            out_rd_en <= 0; out_rd_addr <= 0;
            start <= 0; busy <= 0; done <= 0; error <= 0;
        end else begin
            clk_reset_meta <= 1'b1;
            clk_reset_sync <= clk_reset_meta;

            if (!clk_reset_n) begin
                req_meta <= 0; req_sync <= 0; ack_toggle <= 0;
                state <= WAIT_CMD; written <= 0; response <= 0;
                in_wr_en <= 0; in_wr_addr <= 0; in_wr_data <= 0;
                out_rd_en <= 0; out_rd_addr <= 0;
                start <= 0; busy <= 0; done <= 0; error <= 0;
            end else begin
                req_meta <= req_toggle; req_sync <= req_meta;
                in_wr_en <= 0; out_rd_en <= 0; start <= 0;
                if (busy && processing_error) begin
                    error <= 1; busy <= 0; done <= 0;
                end else if (busy && processing_done) begin
                    busy <= 0; done <= 1;
                end
                case (state)
                WAIT_CMD: if (req_sync != ack_toggle) begin
                    case (cmd_ir)
                        IR_WRITE: begin
                            if (!busy && !done && !error && written < SAMPLE_COUNT) begin
                                in_wr_addr <= written[ADDR_WIDTH-1:0];
                                in_wr_data <= cmd_data;
                                in_wr_en <= 1;
                                written <= written + 1'b1;
                            end else error <= 1;
                            ack_toggle <= req_sync;
                        end
                        IR_CTRL: begin
                            case (cmd_data)
                                32'd1: begin // CLEAR / prepare next frame
                                    if (!busy) begin
                                        written <= 0; done <= 0; error <= 0;
                                        response <= 0;
                                    end else error <= 1;
                                end
                                32'd2: begin // START
                                    if (!busy && !done && !error && written == SAMPLE_COUNT) begin
                                        start <= 1; busy <= 1; done <= 0;
                                    end else error <= 1;
                                end
                                default: error <= 1;
                            endcase
                            ack_toggle <= req_sync;
                        end
                        IR_READ: begin
                            if (done && !busy && !error && cmd_data[30:0] < INFO_BITS) begin
                                out_rd_addr <= cmd_data[OUT_ADDR_WIDTH-1:0];
                                out_rd_en <= 1;
                                state <= READ_WAIT;
                            end else begin
                                error <= 1; response <= 0;
                                ack_toggle <= req_sync;
                            end
                        end
                        default: ack_toggle <= req_sync;
                    endcase
                end
                READ_WAIT: state <= READ_CAPTURE;
                READ_CAPTURE: begin
                    response <= {31'd0,out_rd_bit};
                    ack_toggle <= req_sync;
                    state <= WAIT_CMD;
                end
                default: state <= WAIT_CMD;
                endcase
            end
        end
    end
endmodule
