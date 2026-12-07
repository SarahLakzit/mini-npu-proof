`default_nettype none

// Reliable-link sender: packetize, transmit, wait for ACK, and retry.
module reliable_link_tx #(
    parameter int unsigned TIMEOUT_CYCLES = 16
) (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        app_valid,
    output logic        app_ready,
    input  logic [31:0] app_data,
    input  logic        app_last,

    output logic        frame_valid,
    input  logic        frame_ready,
    output logic [31:0] frame_data,
    output logic        frame_last,

    input  logic        ack_valid,
    input  logic [7:0]  ack_seq,

    output logic [31:0] stat_packets_accepted,
    output logic [31:0] stat_frame_attempts,
    output logic [31:0] stat_retransmissions
);
    typedef enum logic [1:0] {
        S_COLLECT,
        S_BUILD,
        S_SEND,
        S_WAIT_ACK
    } state_t;

    localparam logic [4:0] TIMEOUT_LAST = 5'(TIMEOUT_CYCLES - 1);

    state_t state;
    logic [31:0] payload [0:3];
    logic [2:0]  payload_count;
    logic        message_last_reg;
    logic [7:0]  sequence_reg;
    logic [31:0] header_reg;
    logic [15:0] crc_reg;
    logic [2:0]  beat_index;
    logic [4:0]  timeout_count;

    function automatic logic [15:0] crc16_update(
        input logic [15:0] crc_in,
        input logic [31:0] data
    );
        logic [15:0] crc;
        logic fb;
        begin
            crc = crc_in;
            for (int bit_index = 31; bit_index >= 0; bit_index--) begin
                // Standard CRC-16/CCITT direct form: the polynomial feedback
                // is keyed on crc[15] XOR data bit. (The Project 2 original
                // keyed the feedback on crc[15] alone and XORed the data bit
                // only into bit 0 — formal verification in Project 5 found
                // 3-bit corruption patterns that variant fails to detect.)
                fb = crc[15] ^ data[bit_index];
                crc = {crc[14:0], 1'b0};
                if (fb) begin
                    crc = crc ^ 16'h1021;
                end
            end
            crc16_update = crc;
        end
    endfunction

    function automatic logic [31:0] make_header(
        input logic [7:0] sequence_number,
        input logic [2:0] payload_length,
        input logic       message_last
    );
        make_header = {sequence_number, payload_length, message_last, 20'd0};
    endfunction

    function automatic logic [15:0] packet_crc(
        input logic [31:0] header,
        input logic [31:0] p0,
        input logic [31:0] p1,
        input logic [31:0] p2,
        input logic [31:0] p3
    );
        logic [15:0] crc;
        begin
            crc = 16'hffff;
            crc = crc16_update(crc, header);
            crc = crc16_update(crc, p0);
            crc = crc16_update(crc, p1);
            crc = crc16_update(crc, p2);
            crc = crc16_update(crc, p3);
            packet_crc = crc;
        end
    endfunction

    logic [31:0] payload_word [0:3];
    always_comb begin
        for (int index = 0; index < 4; index++) begin
            payload_word[index] = (index < payload_count) ? payload[index] : 32'd0;
        end
    end

    always_comb begin
        app_ready = (state == S_COLLECT);
        frame_valid = (state == S_SEND);
        frame_last = (beat_index == 3'd5);
        frame_data = 32'd0;
        unique case (beat_index)
            3'd0: frame_data = header_reg;
            3'd1: frame_data = payload_word[0];
            3'd2: frame_data = payload_word[1];
            3'd3: frame_data = payload_word[2];
            3'd4: frame_data = payload_word[3];
            3'd5: frame_data = {16'd0, crc_reg};
            default: frame_data = 32'd0;
        endcase
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= S_COLLECT;
            payload_count <= 3'd0;
            message_last_reg <= 1'b0;
            sequence_reg <= 8'd0;
            header_reg <= 32'd0;
            crc_reg <= 16'd0;
            beat_index <= 3'd0;
            timeout_count <= 5'd0;
            stat_packets_accepted <= 32'd0;
            stat_frame_attempts <= 32'd0;
            stat_retransmissions <= 32'd0;
            for (int index = 0; index < 4; index++) begin
                payload[index] <= 32'd0;
            end
        end else begin
            unique case (state)
                S_COLLECT: begin
                    if (app_valid && app_ready) begin
                        payload[payload_count[1:0]] <= app_data;
                        if ((payload_count == 3'd3) || app_last) begin
                            payload_count <= payload_count + 3'd1;
                            message_last_reg <= app_last;
                            state <= S_BUILD;
                        end else begin
                            payload_count <= payload_count + 3'd1;
                        end
                    end
                end

                S_BUILD: begin
                    header_reg <= make_header(sequence_reg, payload_count, message_last_reg);
                    crc_reg <= packet_crc(
                        make_header(sequence_reg, payload_count, message_last_reg),
                        payload_word[0], payload_word[1], payload_word[2], payload_word[3]
                    );
                    beat_index <= 3'd0;
                    timeout_count <= 5'd0;
                    stat_frame_attempts <= stat_frame_attempts + 32'd1;
                    state <= S_SEND;
                end

                S_SEND: begin
                    if (frame_valid && frame_ready) begin
                        if (frame_last) begin
                            beat_index <= 3'd0;
                            timeout_count <= 5'd0;
                            state <= S_WAIT_ACK;
                        end else begin
                            beat_index <= beat_index + 3'd1;
                        end
                    end
                end

                S_WAIT_ACK: begin
                    if (ack_valid && (ack_seq == sequence_reg)) begin
                        sequence_reg <= sequence_reg + 8'd1;
                        payload_count <= 3'd0;
                        message_last_reg <= 1'b0;
                        timeout_count <= 5'd0;
                        stat_packets_accepted <= stat_packets_accepted + 32'd1;
                        state <= S_COLLECT;
                    end else if (timeout_count == TIMEOUT_LAST) begin
                        timeout_count <= 5'd0;
                        beat_index <= 3'd0;
                        stat_retransmissions <= stat_retransmissions + 32'd1;
                        stat_frame_attempts <= stat_frame_attempts + 32'd1;
                        state <= S_SEND;
                    end else begin
                        timeout_count <= timeout_count + 5'd1;
                    end
                end

                default: begin
                    state <= S_COLLECT;
                end
            endcase
        end
    end
`ifdef FORMAL
    // ------------------------------------------------------------------
    // Formal properties (Project 5). Read with Yosys `read_verilog -formal`.
    // State encodings: S_COLLECT=0, S_BUILD=1, S_SEND=2, S_WAIT_ACK=3.
    // ------------------------------------------------------------------
    reg f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    initial assume (!rst_n);
    always @(posedge clk) if (!f_past_valid) assume (!rst_n);

    always @(posedge clk) if (f_past_valid && rst_n && $past(rst_n)) begin
        // T1: the sequence number advances only on a matching ACK while
        // waiting, and only by exactly one (no skips, no reuse).
        if (sequence_reg != $past(sequence_reg)) begin
            assert ($past(state == S_WAIT_ACK && ack_valid && ack_seq == sequence_reg));
            assert (sequence_reg == $past(sequence_reg) + 8'd1);
        end

        // T2: the timeout counter never exceeds its configured bound.
        assert (timeout_count <= TIMEOUT_LAST);

        // T3: a timeout without a matching ACK forces a retransmission.
        if ($past(state == S_WAIT_ACK && timeout_count == TIMEOUT_LAST &&
                  !(ack_valid && ack_seq == sequence_reg))) begin
            assert (state == S_SEND);
        end

        // T4: statistic counters never decrease after reset, except by
        // wrapping from the all-ones value (a documented 32-bit overflow).
        assert (stat_packets_accepted >= $past(stat_packets_accepted) ||
                $past(stat_packets_accepted) == 32'hffffffff);
        assert (stat_frame_attempts >= $past(stat_frame_attempts) ||
                $past(stat_frame_attempts) == 32'hffffffff);
        assert (stat_retransmissions >= $past(stat_retransmissions) ||
                $past(stat_retransmissions) == 32'hffffffff);
    end
`endif
endmodule

`default_nettype wire
