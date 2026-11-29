// Clean-room PlayStation DualShock serial poller for Analogizer R.1, Config B.
// Standard poll: host 01 42 00 00 00 00 00 00 00 (LSB first).
// SCLK idles high; CMD is set on falling edges and DAT is sampled on rising edges.
`default_nettype none
module an_psx_dualshock #(
    parameter integer MASTER_CLK_FREQ = 74_250_000
) (
    input wire clk, enable, psx_dat, psx_ack,
    output logic psx_clk = 1'b1, psx_cmd = 1'b1,
    output logic psx_att1 = 1'b1, psx_att2 = 1'b1,
    output logic [15:0] buttons = 16'd0,
    output logic updated = 1'b0
);
    // 250 kHz full bit period: 2 us low + 2 us high.
    localparam integer HALF_PERIOD = MASTER_CLK_FREQ / 500_000;
    localparam integer START_DELAY = MASTER_CLK_FREQ / 100_000;
    localparam integer BYTE_GAP = MASTER_CLK_FREQ / 200_000;
    localparam integer ACK_TIMEOUT = MASTER_CLK_FREQ / 10_000;
    localparam integer POLL_PERIOD = MASTER_CLK_FREQ / 60;
    // Keep the counters only as wide as their actual maximum values. The
    // serial timer never exceeds START_DELAY-1; the poll timer counts to
    // POLL_PERIOD-1. Wide 32-bit decrementers needlessly consume FPGA logic.
    localparam integer TIMER_WIDTH = $clog2(ACK_TIMEOUT + 1);
    localparam integer POLL_TIMER_WIDTH = $clog2(POLL_PERIOD);
    localparam [2:0] ST_IDLE=0, ST_START=1, ST_LOW=2, ST_HIGH=3, ST_GAP=4, ST_ACK_LOW=5, ST_ACK_HIGH=6;
    logic [2:0] state=ST_IDLE;
    logic [TIMER_WIDTH-1:0] timer=0;
    logic [POLL_TIMER_WIDTH-1:0] poll_timer=0;
    logic [3:0] byte_index=0;
    logic [2:0] bit_index=0;
    logic [7:0] tx_byte=8'h01, rx_shift=0;
    logic rx_valid=0;
    wire [7:0] sampled_byte={psx_dat,rx_shift[6:0]};
    wire [7:0] next_command_byte;
    function automatic [7:0] command_byte(input [3:0] index);
        case(index)
            0: command_byte=8'h01;
            1: command_byte=8'h42;
            default: command_byte=8'h00;
        endcase
    endfunction
    assign next_command_byte=command_byte(byte_index);
    always_ff @(posedge clk) begin
        updated<=0;
        if(!enable) begin
            state<=ST_IDLE; timer<=0; poll_timer<=0; byte_index<=0; bit_index<=0;
            tx_byte<=8'h01; rx_shift<=0; rx_valid<=0;
            psx_clk<=1; psx_cmd<=1; psx_att1<=1; psx_att2<=1;
            buttons<=0;
        end else begin
            case(state)
                ST_IDLE: begin
                    psx_clk<=1; psx_cmd<=1; psx_att1<=1; psx_att2<=1;
                    if(poll_timer>=POLL_PERIOD-1) begin
                        poll_timer<=0; byte_index<=0; bit_index<=0; tx_byte<=8'h01; rx_shift<=0;
                        rx_valid<=0;
                        psx_att1<=0; timer<=START_DELAY-1; state<=ST_START;
                    end else poll_timer<=poll_timer+1'b1;
                end
                ST_START: if(timer==0) begin
                    psx_clk<=1; psx_cmd<=tx_byte[0]; timer<=HALF_PERIOD-1; state<=ST_LOW;
                end else timer<=timer-1'b1;
                ST_LOW: if(timer==0) begin
                    psx_clk<=0; psx_cmd<=tx_byte[bit_index]; timer<=HALF_PERIOD-1; state<=ST_HIGH;
                end else timer<=timer-1'b1;
                ST_HIGH: if(timer==0) begin
                    psx_clk<=1; rx_shift[bit_index]<=psx_dat;
                    if(bit_index==7) begin
                        case(byte_index)
                            1: begin
                                rx_valid <= sampled_byte==8'h41 || sampled_byte==8'h73 || sampled_byte==8'h79 || sampled_byte==8'h53;
                            end
                            3: if(rx_valid) begin
                                buttons[0]<=~sampled_byte[4]; buttons[1]<=~sampled_byte[6];
                                buttons[2]<=~sampled_byte[7]; buttons[3]<=~sampled_byte[5];
                                buttons[12]<=~sampled_byte[1]; buttons[13]<=~sampled_byte[2];
                                buttons[14]<=~sampled_byte[0]; buttons[15]<=~sampled_byte[3];
                            end
                            4: if(rx_valid) begin
                                buttons[4]<=~sampled_byte[6]; buttons[5]<=~sampled_byte[5];
                                buttons[6]<=~sampled_byte[7]; buttons[7]<=~sampled_byte[4];
                                buttons[8]<=~sampled_byte[2]; buttons[9]<=~sampled_byte[3];
                                buttons[10]<=~sampled_byte[0]; buttons[11]<=~sampled_byte[1];
                            end
                            default: ;
                        endcase
                        if(byte_index==4) begin
                            if(!rx_valid) buttons<=0;
                            psx_att1<=1; psx_cmd<=1; updated<=1; state<=ST_IDLE;
                        end else begin
                            byte_index<=byte_index+1'b1; timer<=ACK_TIMEOUT-1; state<=ST_ACK_LOW;
                        end
                    end else begin
                        bit_index<=bit_index+1'b1;
                        timer<=HALF_PERIOD-1; state<=ST_LOW;
                    end
                end else timer<=timer-1'b1;
                // ACK is active-low. Require assertion and release before
                // the next byte; a missing ACK aborts the poll cleanly.
                ST_ACK_LOW: begin
                    if(!psx_ack) begin
                        timer<=ACK_TIMEOUT-1;
                        state<=ST_ACK_HIGH;
                    end else if(timer==0) begin
                        psx_att1<=1; psx_cmd<=1; buttons<=0;
                        updated<=1; state<=ST_IDLE;
                    end else timer<=timer-1'b1;
                end
                ST_ACK_HIGH: begin
                    if(psx_ack) begin
                        timer<=BYTE_GAP-1;
                        state<=ST_GAP;
                    end else if(timer==0) begin
                        psx_att1<=1; psx_cmd<=1; buttons<=0;
                        updated<=1; state<=ST_IDLE;
                    end else timer<=timer-1'b1;
                end
                ST_GAP: if(timer==0) begin
                    tx_byte<=next_command_byte; bit_index<=0; rx_shift<=0;
                    timer<=HALF_PERIOD-1; state<=ST_LOW;
                end else timer<=timer-1'b1;
                default: state<=ST_IDLE;
            endcase
        end
    end
endmodule
