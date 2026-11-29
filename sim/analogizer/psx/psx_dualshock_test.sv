`timescale 1ns/1ps
`default_nettype none

module psx_dualshock_test;
    logic clk = 0;
    always #500 clk = ~clk; // 1 MHz test clock matches MASTER_CLK_FREQ

    logic enable = 1;
    logic psx_dat = 1;
    logic psx_ack = 1;
    wire psx_clk, psx_cmd, psx_att1, psx_att2, updated;
    wire [15:0] buttons;

    // Five response bytes from a digital-mode controller. Distinctive active-low button patterns exercise the bit ordering, not just
    // the fact that all 16 output bits can be set.
    logic [7:0] response [0:4];
    integer byte_index = 0;
    integer bit_index = 0;
    integer bytes_completed = 0;
    integer ack_sent_count = 0;
    integer errors = 0;
    integer ack_phase = 0;
    integer ack_delay = 0;
    integer ack_low_cycles = 0;
    integer tx_byte_index = 0;
    integer tx_bit_index = 0;
    logic [7:0] expected_tx [0:4];

    an_psx_dualshock #(.MASTER_CLK_FREQ(1_000_000)) dut (
        .clk, .enable, .psx_dat, .psx_ack,
        .psx_clk, .psx_cmd, .psx_att1, .psx_att2, .buttons, .updated
    );

    // Model the controller's active-low ACK pulse after each of the
    // first four transmitted bytes. The final byte has no ACK.
    // A clocked model avoids detached fork processes and uses the DUT's
    // 1 MHz timebase: 12 cycles = 12 us, 2 cycles = 2 us.
    always @(posedge clk) begin
        if (!psx_att1 && ack_phase == 0 &&
            bytes_completed > ack_sent_count && bytes_completed <= 4) begin
            ack_sent_count = bytes_completed;
            ack_delay = 12;
            ack_phase = 1;
        end else if (ack_phase == 1) begin
            if (ack_delay > 1) ack_delay = ack_delay - 1;
            else begin
                psx_ack = 0;
                ack_low_cycles = 2;
                ack_phase = 2;
            end
        end else if (ack_phase == 2) begin
            if (ack_low_cycles > 1) ack_low_cycles = ack_low_cycles - 1;
            else begin
                psx_ack = 1;
                ack_phase = 0;
            end
        end
    end

    // The controller presents each response bit while CLK is low; the
    // receiver samples it on the following rising edge. Data is LSB first.
    always @(negedge psx_att1) begin
        tx_byte_index = 0;
        tx_bit_index = 0;
        byte_index = 0;
        bit_index = 0;
        bytes_completed = 0;
        ack_sent_count = 0;
    end

    always @(negedge psx_clk) begin
        if (!psx_att1) begin
            psx_dat = response[byte_index][bit_index];
            if (bit_index == 7) begin
                bytes_completed = bytes_completed + 1;
                bit_index = 0;
                if (byte_index < 4) byte_index = byte_index + 1;
            end else bit_index = bit_index + 1;
        end
    end

    // Verify the host's transmitted command on every rising edge. This
    // catches CMD changing on the sampling edge instead of the preceding
    // falling edge, which a response-only test could otherwise miss.
    always @(posedge psx_clk) begin
        if (!psx_att1) begin
            #1;
            if (psx_cmd !== expected_tx[tx_byte_index][tx_bit_index]) begin
                $display("FAIL: TX byte %0d bit %0d expected %b got %b",
                         tx_byte_index, tx_bit_index,
                         expected_tx[tx_byte_index][tx_bit_index], psx_cmd);
                errors = errors + 1;
            end
            if (tx_bit_index == 7) begin
                tx_bit_index = 0;
                if (tx_byte_index < 4) tx_byte_index = tx_byte_index + 1;
            end else tx_bit_index = tx_bit_index + 1;
        end
    end

    initial begin
        expected_tx[0] = 8'h01;
        expected_tx[1] = 8'h42;
        expected_tx[2] = 8'h00;
        expected_tx[3] = 8'h00;
        expected_tx[4] = 8'h00;
        response[0] = 8'hFF;
        response[1] = 8'h41; // digital controller ID
        response[2] = 8'h5A;
        response[3] = 8'hA5;
        response[4] = 8'h5A;

        wait (updated);
        #1;
        if (buttons !== 16'h9563) begin
            $display("FAIL: expected mapped button bitmap 9563, got %h", buttons);
            errors = errors + 1;
        end
        if (psx_att1 !== 1'b1 || psx_att2 !== 1'b1) begin
            $display("FAIL: ATT lines were not released after poll");
            errors = errors + 1;
        end

        enable = 0;
        repeat (2) @(posedge clk);
        #1;
        if (buttons !== 16'h0000) begin
            $display("FAIL: buttons did not clear when disabled: %h", buttons);
            errors = errors + 1;
        end

        if (errors == 0) $display("psx_dualshock_test: PASS");
        else $display("psx_dualshock_test: FAIL (%0d errors)", errors);
        $finish;
    end

    initial begin
        #20_000_000;
        $display("FAIL: timed out waiting for a complete PSX poll");
        $finish;
    end
endmodule

`default_nettype wire
