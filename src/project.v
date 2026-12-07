/*
 * Copyright (c) 2026 Lucas Cerezini
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_lcerezini_steane_1cycle (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

    // Input mapping: syn_x = X-error syndrome, syn_z = Z-error syndrome
    wire [2:0] syn_x       = ui_in[2:0];
    wire [2:0] syn_z       = ui_in[5:3];
    wire       strobe      = ui_in[6];
    wire       bist_en     = ui_in[7];
    wire       bist_inject = bist_en && strobe;

    assign uio_oe = 8'hFF;

    // Diagnostic commands (valid only when bist_en = 0 and strobe = 0)
    localparam [5:0] CMD_READ_FRAME = 6'b111_111;
    localparam [5:0] CMD_READ_MISR  = 6'b111_010;
    localparam [5:0] CMD_READ_STATS = 6'b111_011;
    localparam [5:0] CMD_CLEAR_ALL  = 6'b111_000;

    localparam [15:0] LFSR_SEED = 16'hACE1;

    // Output registers
    reg [6:0] out_x_reg;
    reg [6:0] out_z_reg;
    reg       valid_reg;
    reg       flag_reg;

    // Pauli frame and tracking registers
    reg [6:0] pf_x_reg;
    reg [6:0] pf_z_reg;
    reg [2:0] prev_syn_x_reg;
    reg [2:0] prev_syn_z_reg;
    reg       sticky_anom_reg;
    reg [7:0] corr_count_reg;

    // BIST registers
    reg [15:0] lfsr_reg;
    reg [15:0] misr_reg;
    reg        bist_fail_reg;

    // Combinational decode signals
    reg [2:0] active_syn_x;
    reg [2:0] active_syn_z;
    reg       decode_active;
    reg [6:0] comb_x_corr;
    reg [6:0] comb_z_corr;
    reg       comb_anomaly;

    wire [2:0] reenc_syn_x;
    wire [2:0] reenc_syn_z;
    wire       reenc_ok;

    // Map 3-bit syndrome (001..111) to one-hot qubit correction (0..6)
    function [6:0] syn_to_corr;
        input [2:0] syn;
        begin
            case (syn)
                3'd1:    syn_to_corr = 7'b0000001;
                3'd2:    syn_to_corr = 7'b0000010;
                3'd3:    syn_to_corr = 7'b0000100;
                3'd4:    syn_to_corr = 7'b0001000;
                3'd5:    syn_to_corr = 7'b0010000;
                3'd6:    syn_to_corr = 7'b0100000;
                3'd7:    syn_to_corr = 7'b1000000;
                default: syn_to_corr = 7'b0000000;
            endcase
        end
    endfunction

    // Shift-based reference decoder for BIST comparison
    function [6:0] syn_to_ref_corr;
        input [2:0] syn;
        begin
            if (syn == 3'd0)
                syn_to_ref_corr = 7'b0000000;
            else
                syn_to_ref_corr = 7'b0000001 << (syn - 3'd1);
        end
    endfunction

    // Recompute Steane [[7,1,3]] syndrome: s = H * corr^T (mod 2)
    function [2:0] calc_syndrome;
        input [6:0] corr;
        begin
            calc_syndrome[0] = corr[0] ^ corr[2] ^ corr[4] ^ corr[6];
            calc_syndrome[1] = corr[1] ^ corr[2] ^ corr[5] ^ corr[6];
            calc_syndrome[2] = corr[3] ^ corr[4] ^ corr[5] ^ corr[6];
        end
    endfunction

    // Combinational syndrome decode and anomaly checks
    always @(*) begin
        active_syn_x  = 3'd0;
        active_syn_z  = 3'd0;
        decode_active = 1'b0;
        comb_x_corr   = 7'b0000000;
        comb_z_corr   = 7'b0000000;
        comb_anomaly  = 1'b0;

        if (bist_en) begin
            active_syn_x  = lfsr_reg[2:0];
            active_syn_z  = lfsr_reg[5:3];
            decode_active = 1'b1;
        end else if (strobe) begin
            active_syn_x  = syn_x;
            active_syn_z  = syn_z;
            decode_active = 1'b1;
        end

        comb_x_corr = syn_to_corr(active_syn_x);
        comb_z_corr = syn_to_corr(active_syn_z);

        // Corrupt 1 bit during BIST fault injection (path selected by lfsr_reg[6])
        if (bist_inject) begin
            if (lfsr_reg[6])
                comb_x_corr = comb_x_corr ^ 7'b0000001;
            else
                comb_z_corr = comb_z_corr ^ 7'b0000001;
        end

        // Flag simultaneous distinct X/Z errors, repeated syndromes, or H-check mismatch
        if (!bist_en && decode_active) begin
            if ((active_syn_x != 3'd0) &&
                (active_syn_z != 3'd0) &&
                (active_syn_x != active_syn_z)) begin
                comb_anomaly = 1'b1;
            end

            if (((active_syn_x != 3'd0) && (active_syn_x == prev_syn_x_reg)) ||
                ((active_syn_z != 3'd0) && (active_syn_z == prev_syn_z_reg))) begin
                comb_anomaly = 1'b1;
            end

            if ((calc_syndrome(comb_x_corr) != active_syn_x) ||
                (calc_syndrome(comb_z_corr) != active_syn_z)) begin
                comb_anomaly = 1'b1;
            end
        end
    end

    // Self-check against re-encoder and reference decoder
    assign reenc_syn_x = calc_syndrome(comb_x_corr);
    assign reenc_syn_z = calc_syndrome(comb_z_corr);
    assign reenc_ok    = (reenc_syn_x == active_syn_x) &&
                         (reenc_syn_z == active_syn_z);

    wire [6:0] ref_x_corr = syn_to_ref_corr(active_syn_x);
    wire [6:0] ref_z_corr = syn_to_ref_corr(active_syn_z);

    wire bist_mismatch = (comb_x_corr != ref_x_corr) ||
                         (comb_z_corr != ref_z_corr) ||
                         !reenc_ok;

    // 16-bit Galois LFSR & MISR (x^16 + x^14 + x^13 + x^11 + 1)
    wire [15:0] lfsr_next = lfsr_reg[0]
                         ? ((lfsr_reg >> 1) ^ 16'hB400)
                         :  (lfsr_reg >> 1);

    wire [15:0] misr_in = {
        bist_mismatch,
        comb_z_corr,
        bist_inject,
        comb_x_corr
    };

    wire [15:0] misr_shifted = misr_reg[0]
                            ? ((misr_reg >> 1) ^ 16'hB400)
                            :  (misr_reg >> 1);
    wire [15:0] misr_next = misr_shifted ^ misr_in;

    // Sequential state update (1-cycle latency)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            out_x_reg       <= 7'b0000000;
            out_z_reg       <= 7'b0000000;
            valid_reg       <= 1'b0;
            flag_reg        <= 1'b0;

            pf_x_reg        <= 7'b0000000;
            pf_z_reg        <= 7'b0000000;
            prev_syn_x_reg  <= 3'd0;
            prev_syn_z_reg  <= 3'd0;
            sticky_anom_reg <= 1'b0;
            corr_count_reg  <= 8'd0;

            lfsr_reg        <= LFSR_SEED;
            misr_reg        <= 16'h0000;
            bist_fail_reg   <= 1'b0;
        end else begin
            valid_reg <= 1'b0;

            if (bist_en) begin
                lfsr_reg      <= lfsr_next;
                misr_reg      <= misr_next;
                out_x_reg     <= comb_x_corr;
                out_z_reg     <= comb_z_corr;
                valid_reg     <= 1'b1;
                bist_fail_reg <= bist_fail_reg | bist_mismatch;
                flag_reg      <= bist_fail_reg | bist_mismatch;
            end else if (strobe) begin
                out_x_reg <= comb_x_corr;
                out_z_reg <= comb_z_corr;
                valid_reg <= 1'b1;
                flag_reg  <= comb_anomaly;

                // Accumulate incremental Pauli frame modulo 2
                pf_x_reg <= pf_x_reg ^ comb_x_corr;
                pf_z_reg <= pf_z_reg ^ comb_z_corr;

                prev_syn_x_reg <= active_syn_x;
                prev_syn_z_reg <= active_syn_z;

                if (comb_anomaly)
                    sticky_anom_reg <= 1'b1;

                if ((active_syn_x != 3'd0) || (active_syn_z != 3'd0)) begin
                    if (corr_count_reg != 8'hFF)
                        corr_count_reg <= corr_count_reg + 8'd1;
                end
            end else begin
                case (ui_in[5:0])
                    CMD_READ_FRAME: begin
                        out_x_reg <= pf_x_reg;
                        out_z_reg <= pf_z_reg;
                        flag_reg  <= sticky_anom_reg;
                        valid_reg <= 1'b1;
                    end

                    CMD_READ_MISR: begin
                        out_x_reg <= misr_reg[6:0];
                        out_z_reg <= misr_reg[13:7];
                        flag_reg  <= bist_fail_reg;
                        valid_reg <= 1'b1;
                    end

                    CMD_READ_STATS: begin
                        out_x_reg <= corr_count_reg[6:0];
                        out_z_reg <= {5'b00000, misr_reg[15:14]};
                        flag_reg  <= corr_count_reg[7];
                        valid_reg <= 1'b1;
                    end

                    CMD_CLEAR_ALL: begin
                        out_x_reg       <= 7'b0000000;
                        out_z_reg       <= 7'b0000000;
                        flag_reg        <= 1'b0;

                        pf_x_reg        <= 7'b0000000;
                        pf_z_reg        <= 7'b0000000;
                        prev_syn_x_reg  <= 3'd0;
                        prev_syn_z_reg  <= 3'd0;
                        sticky_anom_reg <= 1'b0;
                        corr_count_reg  <= 8'd0;

                        lfsr_reg        <= LFSR_SEED;
                        misr_reg        <= 16'h0000;
                        bist_fail_reg   <= 1'b0;
                    end

                    default: begin
                        // Hold outputs when idle
                    end
                endcase
            end
        end
    end

    assign uo_out  = {valid_reg, out_x_reg};
    assign uio_out = {flag_reg, out_z_reg};

    wire _unused = &{ena, uio_in, 1'b0};

endmodule

`default_nettype wire
