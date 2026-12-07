`default_nettype none

// End-to-end formal harness for Project 5.
//
// TX -> [hostile channel] -> RX, with a clean ACK path back to TX.
//
// The channel may:
//   * drop an ENTIRE frame attempt (drop_frame, frozen for the attempt), or
//   * flip 1-3 bits of payload word 1 (beat index 2) of a frame attempt
//     (flip_mask built from three bit indices, so its Hamming weight is
//     1..3; CRC-16/CCITT has Hamming distance 4, so every such corruption
//     is guaranteed detectable).
//
// The shadow FIFO records every word the application pushed into the TX.
// The key end-to-end assertion: every word the RX delivers must equal the
// oldest undelivered shadow word — i.e. the delivered stream is an exact,
// in-order, duplicate-free prefix of the accepted stream.
module loopback_top (
    input  logic        clk,
    input  logic        rst_n,
    input  logic        app_valid,
    input  logic [31:0] app_data,
    input  logic        app_last
);
    // ------------------------------------------------------------------
    // Free (nondeterministic) environment choices
    // ------------------------------------------------------------------
    (* anyseq *) reg        drop_choice;   // may change only between frames
    (* anyseq *) reg        do_corrupt;    // corrupt payload word 1 this beat
    (* anyseq *) reg [4:0]  flip_i0, flip_i1, flip_i2;
    (* anyseq *) reg        rx_app_ready;  // arbitrary output backpressure

    // ------------------------------------------------------------------
    // TX instance
    // ------------------------------------------------------------------
    logic        tx_frame_valid;
    logic [31:0] tx_frame_data;
    logic        tx_frame_last;
    logic        tx_app_ready;
    logic [31:0] tx_stat_accepted, tx_stat_attempts, tx_stat_retx;

    // TIMEOUT_CYCLES is reduced to 4 for the bounded proof only: it keeps
    // the drop -> timeout -> retransmit -> deliver lifecycle inside the BMC
    // depth. The parameter is a pure wait count; the verified logic is
    // identical for any value. The shipped default remains 16.
    reliable_link_tx #(.TIMEOUT_CYCLES(4)) u_tx (
        .clk(clk), .rst_n(rst_n),
        .app_valid(app_valid), .app_ready(tx_app_ready),
        .app_data(app_data), .app_last(app_last),
        .frame_valid(tx_frame_valid), .frame_ready(rx_frame_ready),
        .frame_data(tx_frame_data), .frame_last(tx_frame_last),
        .ack_valid(rx_ack_valid), .ack_seq(rx_ack_seq),
        .stat_packets_accepted(tx_stat_accepted),
        .stat_frame_attempts(tx_stat_attempts),
        .stat_retransmissions(tx_stat_retx)
    );

    // ------------------------------------------------------------------
    // Channel model
    // ------------------------------------------------------------------
    // Mirror of the TX beat counter (TX advances on valid && ready).
    reg [2:0] tx_beat;
    always @(posedge clk) begin
        if (!rst_n) begin
            tx_beat <= 3'd0;
        end else if (tx_frame_valid && rx_frame_ready) begin
            tx_beat <= tx_frame_last ? 3'd0 : tx_beat + 3'd1;
        end
    end

    // Freeze the drop decision for a whole frame attempt. tx_frame_valid is
    // high for the entire S_SEND state, so updating only while it is low
    // guarantees the choice never changes mid-frame.
    // (An earlier version latched on an in_frame flag that was set one cycle
    // too late; abc bmc3 found a counterexample where drop_frame flipped
    // between beat 0 and beat 1, delivering a misaligned partial frame.
    // That was a harness bug, not an RTL bug — the fix is this freeze.)
    reg drop_frame;
    always @(posedge clk) begin
        if (!rst_n) begin
            drop_frame <= 1'b0;
        end else if (!tx_frame_valid) begin
            drop_frame <= drop_choice;
        end
    end

    // 1-3 bit flip mask (three bit positions, possibly overlapping).
    wire [31:0] flip_mask = (32'd1 << flip_i0) | (32'd1 << flip_i1) | (32'd1 << flip_i2);
    wire        corrupt_now = do_corrupt && (tx_beat == 3'd2);

    wire        rx_frame_valid = tx_frame_valid && !drop_frame;
    wire [31:0] rx_frame_data  = tx_frame_data ^ (corrupt_now ? flip_mask : 32'd0);
    wire        rx_frame_last  = tx_frame_last;

    // ------------------------------------------------------------------
    // Frame-integrity tracking for the abstracted CRC (compositional proof).
    // The channel is the only corruption source, so "frame arrived
    // bit-identical" == "no delivered beat of this frame was corrupted".
    // ------------------------------------------------------------------
    reg [2:0] rx_beat_cnt;
    reg       frame_corrupted;
    always @(posedge clk) begin
        if (!rst_n) begin
            rx_beat_cnt <= 3'd0;
            frame_corrupted <= 1'b0;
        end else if (rx_frame_valid && rx_frame_ready) begin
            rx_beat_cnt <= (rx_frame_last || (rx_beat_cnt == 3'd5)) ? 3'd0
                                                                    : rx_beat_cnt + 3'd1;
            if (rx_beat_cnt == 3'd0) begin
                frame_corrupted <= corrupt_now;
            end else begin
                frame_corrupted <= frame_corrupted || corrupt_now;
            end
        end
    end

    // ------------------------------------------------------------------
    // RX instance
    // ------------------------------------------------------------------
    logic        rx_frame_ready;
    logic        rx_ack_valid;
    logic [7:0]  rx_ack_seq;
    logic        rx_app_valid;
    logic [31:0] rx_app_data;
    logic        rx_app_last;
    logic [31:0] rx_stat_accepted, rx_stat_dups, rx_stat_crc,
                 rx_stat_hdr, rx_stat_delivered;

    reliable_link_rx u_rx (
        .clk(clk), .rst_n(rst_n),
`ifdef FORMAL_ABSTRACT_CRC
        .crc_ok_abstract_i(!frame_corrupted),
`endif
        .frame_valid(rx_frame_valid), .frame_ready(rx_frame_ready),
        .frame_data(rx_frame_data), .frame_last(rx_frame_last),
        .ack_valid(rx_ack_valid), .ack_seq(rx_ack_seq),
        .app_valid(rx_app_valid), .app_ready(rx_app_ready),
        .app_data(rx_app_data), .app_last(rx_app_last),
        .stat_packets_accepted(rx_stat_accepted),
        .stat_duplicates_suppressed(rx_stat_dups),
        .stat_crc_errors(rx_stat_crc),
        .stat_invalid_headers(rx_stat_hdr),
        .stat_delivered_words(rx_stat_delivered)
    );

    // ------------------------------------------------------------------
    // Shadow FIFO: every word accepted by the TX, in order.
    // ------------------------------------------------------------------
    // Depth 8 is sufficient: the TX accepts at most 4 words per packet and
    // cannot collect packet n+2 before the RX finishes delivering packet n,
    // so occupancy never exceeds 8 (asserted below).
    reg [31:0] shadow [0:7];
    reg [2:0]  wr_ptr, rd_ptr;
    reg [3:0]  fifo_count;

    wire tx_accept = app_valid && tx_app_ready;
    wire rx_deliver = rx_app_valid && rx_app_ready;

    always @(posedge clk) begin
        if (!rst_n) begin
            wr_ptr     <= 3'd0;
            rd_ptr     <= 3'd0;
            fifo_count <= 4'd0;
        end else begin
            if (tx_accept) begin
                shadow[wr_ptr] <= app_data;
                wr_ptr <= wr_ptr + 3'd1;
            end
            if (rx_deliver) begin
                rd_ptr <= rd_ptr + 3'd1;
            end
            fifo_count <= fifo_count + {3'd0, tx_accept} - {3'd0, rx_deliver};
        end
    end

    // ------------------------------------------------------------------
    // End-to-end assertions
    // ------------------------------------------------------------------
    reg f_past_valid = 1'b0;
    always @(posedge clk) f_past_valid <= 1'b1;

    initial assume (!rst_n);
    always @(posedge clk) if (!f_past_valid) assume (!rst_n);

    always @(posedge clk) if (f_past_valid && rst_n) begin
        // E1 (the main property): every delivered word matches the oldest
        // undelivered accepted word — no corruption, duplication, or
        // reordering ever reaches the application.
        if (rx_deliver) begin
            assert (fifo_count != 4'd0);
            assert (rx_app_data == shadow[rd_ptr]);
        end
        // E2: the shadow bookkeeping itself never overflows.
        if (tx_accept) begin
            assert (fifo_count != 4'd8);
        end
    end
endmodule

`default_nettype wire
