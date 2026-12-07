`default_nettype none

// Reliable-link receiver: check CRC, ACK, suppress duplicates, and deliver in order.
module reliable_link_rx (
    input  logic        clk,
    input  logic        rst_n,
`ifdef FORMAL_ABSTRACT_CRC
    // Compositional-proof hook (Project 5): when FORMAL_ABSTRACT_CRC is
    // defined, the CRC comparison is replaced by this input, driven by the
    // harness with "frame arrived bit-identical". Justified separately by
    // the fixed CRC-16/CCITT being the standard direct form (HD=4, all
    // 1-3 bit errors detected; see docs/crc16_finding.md and
    // verification/test_crc.py). The unbounded RX core proof
    // (formal/rx_core.sby) still uses the REAL CRC cone.
    input  logic        crc_ok_abstract_i,
`endif

    input  logic        frame_valid,
    output logic        frame_ready,
    input  logic [31:0] frame_data,
    input  logic        frame_last,

    output logic        ack_valid,
    output logic [7:0]  ack_seq,

    output logic        app_valid,
    input  logic        app_ready,
    output logic [31:0] app_data,
    output logic        app_last,

    output logic [31:0] stat_packets_accepted,
    output logic [31:0] stat_duplicates_suppressed,
    output logic [31:0] stat_crc_errors,
    output logic [31:0] stat_invalid_headers,
    output logic [31:0] stat_delivered_words
);
    typedef enum logic [1:0] {
        S_RECEIVE,
        S_CHECK,
        S_ACK,
        S_DELIVER
    } state_t;

    state_t state;
    logic [31:0] header_reg;
    logic [31:0] payload [0:3];
    logic [15:0] received_crc;
    logic [2:0]  beat_index;
    logic [2:0]  deliver_index;
    logic [7:0]  expected_sequence;
    logic        deliver_after_ack;

    logic [7:0] header_sequence;
    logic [2:0] header_length;
    logic       header_message_last;
    logic       header_valid;
    logic       crc_ok;
    logic       sequence_is_expected;
    logic       sequence_is_duplicate;

    function automatic logic [15:0] crc16_update(
        input logic [15:0] crc_in,
        input logic [31:0] data
    );
        logic [15:0] crc;
        logic fb;
        begin
            crc = crc_in;
            for (int bit_index = 31; bit_index >= 0; bit_index--) begin
                // Standard CRC-16/CCITT direct form (see note in
                // reliable_link_tx.sv — fixes the Project 2 variant that
                // missed 3-bit corruption patterns).
                fb = crc[15] ^ data[bit_index];
                crc = {crc[14:0], 1'b0};
                if (fb) begin
                    crc = crc ^ 16'h1021;
                end
            end
            crc16_update = crc;
        end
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

    assign header_sequence = header_reg[31:24];
    assign header_length = header_reg[23:21];
    assign header_message_last = header_reg[20];
    assign header_valid = (header_reg[19:0] == 20'd0) &&
                          (header_length >= 3'd1) &&
                          (header_length <= 3'd4);
`ifdef FORMAL_ABSTRACT_CRC
    assign crc_ok = header_valid && crc_ok_abstract_i;
`else
    assign crc_ok = header_valid &&
                    (packet_crc(header_reg, payload[0], payload[1], payload[2], payload[3]) == received_crc);
`endif
    assign sequence_is_expected = (header_sequence == expected_sequence);
    assign sequence_is_duplicate = (header_sequence == (expected_sequence - 8'd1));

    always_comb begin
        frame_ready = (state == S_RECEIVE);
        ack_valid = (state == S_ACK);
        ack_seq = header_sequence;
        app_valid = (state == S_DELIVER);
        app_data = payload[deliver_index[1:0]];
        app_last = (deliver_index == (header_length - 3'd1)) && header_message_last;
    end

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            state <= S_RECEIVE;
            header_reg <= 32'd0;
            received_crc <= 16'd0;
            beat_index <= 3'd0;
            deliver_index <= 3'd0;
            expected_sequence <= 8'd0;
            deliver_after_ack <= 1'b0;
            stat_packets_accepted <= 32'd0;
            stat_duplicates_suppressed <= 32'd0;
            stat_crc_errors <= 32'd0;
            stat_invalid_headers <= 32'd0;
            stat_delivered_words <= 32'd0;
            for (int index = 0; index < 4; index++) begin
                payload[index] <= 32'd0;
            end
        end else begin
            unique case (state)
                S_RECEIVE: begin
                    if (frame_valid && frame_ready) begin
                        unique case (beat_index)
                            3'd0: header_reg <= frame_data;
                            3'd1: payload[0] <= frame_data;
                            3'd2: payload[1] <= frame_data;
                            3'd3: payload[2] <= frame_data;
                            3'd4: payload[3] <= frame_data;
                            3'd5: received_crc <= frame_data[15:0];
                            default: begin end
                        endcase

                        if (frame_last || (beat_index == 3'd5)) begin
                            beat_index <= 3'd0;
                            state <= S_CHECK;
                        end else begin
                            beat_index <= beat_index + 3'd1;
                        end
                    end
                end

                S_CHECK: begin
                    deliver_index <= 3'd0;
                    deliver_after_ack <= 1'b0;
                    if (!crc_ok) begin
                        if (!header_valid) begin
                            stat_invalid_headers <= stat_invalid_headers + 32'd1;
                        end else begin
                            stat_crc_errors <= stat_crc_errors + 32'd1;
                        end
                        state <= S_RECEIVE;
                    end else if (sequence_is_expected) begin
                        expected_sequence <= expected_sequence + 8'd1;
                        deliver_after_ack <= 1'b1;
                        stat_packets_accepted <= stat_packets_accepted + 32'd1;
                        state <= S_ACK;
                    end else if (sequence_is_duplicate) begin
                        stat_duplicates_suppressed <= stat_duplicates_suppressed + 32'd1;
                        state <= S_ACK;
                    end else begin
                        state <= S_RECEIVE;
                    end
                end

                S_ACK: begin
                    if (deliver_after_ack) begin
                        state <= S_DELIVER;
                    end else begin
                        state <= S_RECEIVE;
                    end
                end

                S_DELIVER: begin
                    if (app_valid && app_ready) begin
                        stat_delivered_words <= stat_delivered_words + 32'd1;
                        if (deliver_index == (header_length - 3'd1)) begin
                            deliver_index <= 3'd0;
                            state <= S_RECEIVE;
                        end else begin
                            deliver_index <= deliver_index + 3'd1;
                        end
                    end
                end

                default: begin
                    state <= S_RECEIVE;
                end
            endcase
        end
    end
`ifdef FORMAL
    // ------------------------------------------------------------------
    // Formal properties (Project 5). Read with Yosys `read_verilog -formal`.
    // State encodings: S_RECEIVE=0, S_CHECK=1, S_ACK=2, S_DELIVER=3.
    // ------------------------------------------------------------------
    reg f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    initial assume (!rst_n);
    always @(posedge clk) if (!f_past_valid) assume (!rst_n);

    always @(posedge clk) if (f_past_valid && rst_n && $past(rst_n)) begin
        // R1: a frame that fails checking (bad header or bad CRC) is
        // dropped — the receiver returns to S_RECEIVE and never delivers.
        if ($past(state == S_CHECK && !crc_ok)) begin
            assert (state == S_RECEIVE);
        end

        // R2: a valid duplicate frame is ACKed but never delivered.
        if ($past(state == S_CHECK && crc_ok && sequence_is_duplicate)) begin
            assert (state == S_ACK && !deliver_after_ack);
        end

        // R3: after ACKing a duplicate, return to S_RECEIVE (not S_DELIVER).
        if ($past(state == S_ACK && !deliver_after_ack)) begin
            assert (state == S_RECEIVE);
        end

        // R4: after ACKing a fresh valid frame, deliver exactly its words.
        if ($past(state == S_ACK && deliver_after_ack)) begin
            assert (state == S_DELIVER);
        end

        // R5: deliver_after_ack rises only right after a fresh valid frame
        // passed the CRC and sequence check.
        if (deliver_after_ack && !$past(deliver_after_ack)) begin
            assert ($past(state == S_CHECK && crc_ok && sequence_is_expected));
        end

        // R6: S_DELIVER is only reachable with deliver_after_ack set.
        if (state == S_DELIVER) begin
            assert (deliver_after_ack);
        end

        // R7: the expected sequence number only advances by one, and only
        // when a fresh valid frame is accepted.
        if (expected_sequence != $past(expected_sequence)) begin
            assert (expected_sequence == $past(expected_sequence) + 8'd1);
            assert ($past(state == S_CHECK && crc_ok && sequence_is_expected));
        end

        // R8: statistic counters never decrease after reset, except by
        // wrapping from the all-ones value (a documented 32-bit overflow).
        assert (stat_packets_accepted >= $past(stat_packets_accepted) ||
                $past(stat_packets_accepted) == 32'hffffffff);
        assert (stat_duplicates_suppressed >= $past(stat_duplicates_suppressed) ||
                $past(stat_duplicates_suppressed) == 32'hffffffff);
        assert (stat_crc_errors >= $past(stat_crc_errors) ||
                $past(stat_crc_errors) == 32'hffffffff);
        assert (stat_invalid_headers >= $past(stat_invalid_headers) ||
                $past(stat_invalid_headers) == 32'hffffffff);
        assert (stat_delivered_words >= $past(stat_delivered_words) ||
                $past(stat_delivered_words) == 32'hffffffff);
    end
`endif
endmodule

`default_nettype wire
