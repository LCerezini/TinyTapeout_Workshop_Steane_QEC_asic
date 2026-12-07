/*
 * Copyright (c) 2026 Lucas Cerezini
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_lcerezini_steane_qec (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

    // Input pin assignments
    wire [2:0] syn_x    = ui_in[2:0];
    wire [2:0] syn_z    = ui_in[5:3];
    wire       strobe   = ui_in[6];
    wire       bist_en  = ui_in[7];

    // Configure all bidirectional IOs as outputs
    assign uio_oe = 8'hFF;

    // Registered outputs (1-cycle latency from posedge clk sample)
    reg [6:0] x_corr_reg;
    reg [6:0] z_corr_reg;
    reg       valid_reg;
    reg       multi_err_reg;
    reg [2:0] bist_cnt_reg;

    // Combinational decode signals
    reg [2:0] active_syn_x;
    reg [2:0] active_syn_z;
    reg       sample_active;
    reg [6:0] comb_x_corr;
    reg [6:0] comb_z_corr;
    reg       comb_multi_err;

    // Map 3-bit syndrome (1..7) to one-hot qubit correction (bits 6:0); 0 -> all zeros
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

    // Combinational syndrome decoding (explicit defaults prevent inferred latches)
    always @(*) begin
        active_syn_x   = 3'd0;
        active_syn_z   = 3'd0;
        sample_active  = 1'b0;
        comb_x_corr    = 7'b0000000;
        comb_z_corr    = 7'b0000000;
        comb_multi_err = 1'b0;

        if (bist_en) begin
            // Drive deterministic non-zero test syndromes during BIST
            active_syn_x  = (bist_cnt_reg == 3'd0) ? 3'd1 : bist_cnt_reg;
            active_syn_z  = (bist_cnt_reg == 3'd0) ? 3'd1 : (bist_cnt_reg ^ 3'd1);
            sample_active = 1'b1;
        end else if (strobe) begin
            active_syn_x  = syn_x;
            active_syn_z  = syn_z;
            sample_active = 1'b1;
        end

        comb_x_corr = syn_to_corr(active_syn_x);
        comb_z_corr = syn_to_corr(active_syn_z);

        // Flag distinct non-zero X and Z syndromes
        if ((active_syn_x != 3'd0) && (active_syn_z != 3'd0) && (active_syn_x != active_syn_z)) begin
            comb_multi_err = 1'b1;
        end
    end

    // Sequential output and BIST counter update (1-cycle latency)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x_corr_reg    <= 7'b0000000;
            z_corr_reg    <= 7'b0000000;
            valid_reg     <= 1'b0;
            multi_err_reg <= 1'b0;
            bist_cnt_reg  <= 3'd0;
        end else begin
            valid_reg <= sample_active;

            if (bist_en) begin
                bist_cnt_reg <= bist_cnt_reg + 3'd1;
            end else begin
                bist_cnt_reg <= 3'd0;
            end

            if (sample_active) begin
                x_corr_reg    <= comb_x_corr;
                z_corr_reg    <= comb_z_corr;
                multi_err_reg <= comb_multi_err;
            end
        end
    end

    // Dedicated and bidirectional output assignments
    assign uo_out  = {valid_reg, x_corr_reg};
    assign uio_out = {multi_err_reg, z_corr_reg};

    // Prevent unused input warnings
    wire _unused = &{ena, uio_in, 1'b0};

endmodule
