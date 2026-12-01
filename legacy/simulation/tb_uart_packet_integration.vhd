library ieee;
use ieee.std_logic_1164.all;
use std.env.all;

-- End-to-end serial test: independent host waveform and response decoder.
-- All CRC bytes are fixed reference values computed independently of DUT.
entity tb_uart_packet_integration is end entity;

architecture sim of tb_uart_packet_integration is
    constant CLK_PERIOD : time := 10 ns;
    constant BIT_PERIOD : time := 8681 ns;
    subtype byte_t is std_logic_vector(7 downto 0);
    type bytes_t is array (natural range <>) of byte_t;
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal pi_tx, fpga_tx : std_logic := '1';
    signal leds : byte_t;
    signal error_led : std_logic;
    signal responses : bytes_t(0 to 127) := (others => (others => '0'));
    signal received_count : natural := 0;

    procedure send_byte(signal line_out : out std_logic; b : byte_t;
                        corrupt_parity : boolean := false) is
        variable p : std_logic := '1';
    begin
        line_out <= '0'; wait for BIT_PERIOD;
        for i in 0 to 7 loop
            line_out <= b(i); p := p xor b(i); wait for BIT_PERIOD;
        end loop;
        if corrupt_parity then p := not p; end if;
        line_out <= p; wait for BIT_PERIOD;
        line_out <= '1'; wait for BIT_PERIOD;
    end procedure;

    procedure send_packet(signal line_out : out std_logic; bytes : bytes_t) is
    begin
        for i in bytes'range loop send_byte(line_out, bytes(i)); end loop;
    end procedure;

    procedure expect_reply(signal count : in natural; signal buffer_in : in bytes_t;
                           first : natural; expected : bytes_t) is
    begin
        if count < first + expected'length then
            wait until count >= first + expected'length for 5 ms;
        end if;
        assert count = first + expected'length report "Reply missing or unexpected bytes" severity failure;
        for i in expected'range loop
            assert buffer_in(first + i - expected'low) = expected(i)
                report "Reply byte mismatch at index " & integer'image(i) severity failure;
        end loop;
        wait for 2 * BIT_PERIOD;
    end procedure;
begin
    clk <= not clk after CLK_PERIOD/2;
    dut : entity work.basys3_uart_echo_top
        generic map (PARITY_MODE => 2, BAUD_RATE => 115200, PACKET_MODE => 1)
        port map (clk100mhz => clk, btnC => rst, uart_rx_pin => pi_tx,
                  uart_tx_pin => fpga_tx, leds => leds, error_led => error_led);

    -- Observe FPGA TX independently, including odd parity and stop-bit checks.
    monitor_tx : process
        variable b : byte_t;
        variable p : std_logic;
    begin
        wait until falling_edge(fpga_tx);
        wait for BIT_PERIOD/2;
        assert fpga_tx = '0' report "TX start bit invalid" severity failure;
        p := '1';
        for i in 0 to 7 loop
            wait for BIT_PERIOD;
            b(i) := fpga_tx;
            p := p xor fpga_tx;
        end loop;
        wait for BIT_PERIOD;
        assert fpga_tx = p report "TX odd parity incorrect" severity failure;
        wait for BIT_PERIOD;
        assert fpga_tx = '1' report "TX stop bit invalid" severity failure;
        responses(received_count) <= b;
        received_count <= received_count + 1;
    end process;

    stimulus : process
        variable n : natural := 0;
    begin
        wait for 200 ns; rst <= '0'; wait for 2 * BIT_PERIOD;

        -- Embedded A5 in payload must not restart parser.
        send_packet(pi_tx, (x"A5",x"10",x"03",x"12",x"A5",x"34",x"37",x"D5"));
        expect_reply(received_count, responses, n, (x"A5",x"10",x"01",x"06",x"DC",x"08")); n := n+6;
        assert leds = x"34" and error_led = '0' report "Valid packet not committed" severity failure;
        report "PASS 1: valid packet, embedded SOF, CRC-protected ACK" severity note;

        -- Corrupt the CRC low byte while keeping all UART parity correct.
        send_packet(pi_tx, (x"A5",x"11",x"01",x"56",x"B1",x"CC"));
        expect_reply(received_count, responses, n, (x"A5",x"11",x"01",x"15",x"C9",x"6A")); n := n+6;
        assert leds = x"34" and error_led = '1' report "Bad CRC committed or error LED absent" severity failure;
        report "PASS 2: corrupted CRC rejected, NACK, previous data retained" severity note;

        send_packet(pi_tx, (x"A5",x"11",x"01",x"56",x"B1",x"CD"));
        expect_reply(received_count, responses, n, (x"A5",x"11",x"01",x"06",x"EB",x"38")); n := n+6;
        assert leds = x"56" report "Correct retransmission not committed" severity failure;
        report "PASS 3: corrected retransmission accepted without reset" severity note;

        send_packet(pi_tx, (x"A5",x"11",x"01",x"56",x"B1",x"CD"));
        expect_reply(received_count, responses, n, (x"A5",x"11",x"01",x"06",x"EB",x"38")); n := n+6;
        assert leds = x"56" report "Duplicate altered data" severity failure;
        report "PASS 4: repeated sequence and payload ACKed" severity note;

        send_packet(pi_tx, (x"A5",x"11",x"01",x"99",x"99",x"6E"));
        expect_reply(received_count, responses, n, (x"A5",x"11",x"01",x"15",x"C9",x"6A")); n := n+6;
        assert leds = x"56" report "Sequence conflict committed" severity failure;
        report "PASS 5: same sequence with different payload rejected" severity note;

        -- Truncated frame: no ACK/NACK because CRC never arrived.
        send_packet(pi_tx, (x"A5",x"12",x"01"));
        wait for 21 ms;
        assert received_count = n and leds = x"56" report "Partial packet committed or replied" severity failure;
        send_packet(pi_tx, (x"A5",x"12",x"01",x"78",x"2D",x"31"));
        expect_reply(received_count, responses, n, (x"A5",x"12",x"01",x"06",x"B2",x"68")); n := n+6;
        assert leds = x"78" report "Timeout recovery failed" severity failure;
        report "PASS 6: truncated packet timeout and retry" severity note;

        send_packet(pi_tx, (x"A5",x"13",x"01"));
        send_byte(pi_tx, x"9A", true);
        send_packet(pi_tx, (x"C7",x"6D"));
        wait for 2 ms;
        assert received_count = n and leds = x"78" report "Parity-corrupt packet committed or replied" severity failure;
        send_packet(pi_tx, (x"A5",x"13",x"01",x"9A",x"C7",x"6D"));
        expect_reply(received_count, responses, n, (x"A5",x"13",x"01",x"06",x"85",x"58")); n := n+6;
        assert leds = x"9A" report "UART-error recovery failed" severity failure;
        report "PASS 7: UART parity error and subsequent valid retry" severity note;

        send_packet(pi_tx, (x"A5",x"14",x"20",x"00",x"01",x"02",x"03",x"04",
            x"05",x"06",x"07",x"08",x"09",x"0A",x"0B",x"0C",x"0D",x"0E",x"0F",
            x"10",x"11",x"12",x"13",x"14",x"15",x"16",x"17",x"18",x"19",x"1A",
            x"1B",x"1C",x"1D",x"1E",x"1F",x"C1",x"78"));
        expect_reply(received_count, responses, n, (x"A5",x"14",x"01",x"06",x"00",x"C8"));
        assert leds = x"1F" report "Maximum payload not committed" severity failure;
        report "PASS 8: maximum 32-byte payload" severity note;
        report "PASS: ALL 8 UART PACKET INTEGRATION TESTS" severity note;
        stop;
        wait;
    end process;

    watchdog : process
    begin
        wait for 60 ms;
        assert false report "Testbench watchdog expired" severity failure;
        wait;
    end process;
end architecture;
