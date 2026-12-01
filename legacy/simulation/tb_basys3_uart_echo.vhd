
-- Self-checking behavioral testbench for the existing Basys 3 UART echo design.
-- The design sources uart_rx.vhd, uart_tx.vhd and basys3_uart_echo_top.vhd
-- are unchanged. Do NOT add this file as a synthesizable design source.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity tb_basys3_uart_echo is
end tb_basys3_uart_echo;

architecture sim of tb_basys3_uart_echo is
    constant CLK_PERIOD : time := 10 ns;       -- 100 MHz
    constant BIT_PERIOD : time := 8681 ns;     -- approx. 115200 baud

    signal clk100mhz   : std_logic := '0';
    signal btnC        : std_logic := '1';
    signal uart_rx_pin : std_logic := '1';
    signal uart_tx_pin : std_logic;
    signal leds        : std_logic_vector(7 downto 0);
    signal error_led   : std_logic;

    signal expected_byte : std_logic_vector(7 downto 0) := (others => '0');
    signal echoes_checked : natural := 0;
    signal finished : boolean := false;

    type byte_array_t is array (natural range <>) of std_logic_vector(7 downto 0);

    constant TEST_VALUES : byte_array_t :=
        (x"55", x"AA", x"00", x"FF", x"A5", x"3C", x"81", x"7E");

    -- Drive one complete UART 8N1 frame, least-significant bit first.
    procedure send_uart_byte(
        signal serial_line : out std_logic;
        constant value    : in std_logic_vector(7 downto 0)
    ) is
    begin
        serial_line <= '0';                  -- start bit
        wait for BIT_PERIOD;

        for i in 0 to 7 loop
            serial_line <= value(i);        -- data bits, LSB first
            wait for BIT_PERIOD;
        end loop;

        serial_line <= '1';                  -- stop bit
        wait for BIT_PERIOD;
    end procedure;

begin

    -- Test the actual, unchanged top-level RTL.
    DUT : entity work.basys3_uart_echo_top
        port map (
            clk100mhz   => clk100mhz,
            btnC        => btnC,
            uart_rx_pin => uart_rx_pin,
            uart_tx_pin => uart_tx_pin,
            leds        => leds,
            error_led   => error_led
        );

    -- Free-running clock, stopped when the test is finished.
    clock_generator : process
    begin
        while not finished loop
            clk100mhz <= '0';
            wait for CLK_PERIOD / 2;

            clk100mhz <= '1';
            wait for CLK_PERIOD / 2;
        end loop;

        wait;
    end process;

    -- Independently decode every byte emitted by the FPGA transmitter.
    echo_monitor : process
        variable decoded : std_logic_vector(7 downto 0);
    begin
        loop
            wait until falling_edge(uart_tx_pin);  -- start bit
            wait for BIT_PERIOD + BIT_PERIOD / 2;  -- middle of data bit 0

            for i in 0 to 7 loop
                decoded(i) := uart_tx_pin;
                wait for BIT_PERIOD;
            end loop;

            assert uart_tx_pin = '1'
                report "FAIL: FPGA transmitted an invalid stop bit"
                severity failure;

            assert decoded = expected_byte
                report "FAIL: Echo byte did not match expected byte"
                severity failure;

            echoes_checked <= echoes_checked + 1;

            report "PASS: echo " & integer'image(echoes_checked + 1)
                severity note;

            wait for BIT_PERIOD / 2;  -- finish stop bit before next frame
        end loop;
    end process;

    stimulus : process
        variable target : natural;
    begin

        -- Reset all registers.
        btnC <= '1';
        uart_rx_pin <= '1';

        wait for 200 ns;
        wait until rising_edge(clk100mhz);

        btnC <= '0';
        wait for 2 * BIT_PERIOD;

        -- Test alternating bits, all-zero, all-one and mixed byte patterns.
        for k in TEST_VALUES'range loop

            expected_byte <= TEST_VALUES(k);
            target := k + 1;

            send_uart_byte(uart_rx_pin, TEST_VALUES(k));

            wait until echoes_checked = target for 200 us;

            assert echoes_checked = target
                report "FAIL: Timed out waiting for UART echo"
                severity failure;

            assert leds = TEST_VALUES(k)
                report "FAIL: Received-data LEDs do not match the sent byte"
                severity failure;

            assert error_led = '0'
                report "FAIL: Unexpected framing error during valid UART frame"
                severity failure;

            wait for 2 * BIT_PERIOD;
        end loop;

        report "PASS: all 8 valid UART echo frames" severity note;

        -- A continuous low (BREAK) has no valid high stop bit.
        uart_rx_pin <= '0';
        wait for 12 * BIT_PERIOD;

        uart_rx_pin <= '1';
        wait for 3 * BIT_PERIOD;

        assert error_led = '1'
            report "FAIL: BREAK did not latch a framing error"
            severity failure;

        assert echoes_checked = TEST_VALUES'length
            report "FAIL: FPGA echoed an invalid UART BREAK frame"
            severity failure;

        report "PASS: framing error detected during BREAK" severity note;

        -- Reset should clear the error and permit new valid communication.
        btnC <= '1';
        wait for 100 ns;

        btnC <= '0';
        wait for 2 * BIT_PERIOD;

        assert error_led = '0'
            report "FAIL: reset did not clear framing-error LED"
            severity failure;

        assert leds = x"00"
            report "FAIL: reset did not clear received-data LEDs"
            severity failure;

        report "PASS: reset clears error and received-data LEDs"
            severity note;

        -- Verify that UART communication recovers after reset.
        expected_byte <= x"3C";

        send_uart_byte(uart_rx_pin, x"3C");

        wait until echoes_checked = TEST_VALUES'length + 1 for 200 us;

        assert echoes_checked = TEST_VALUES'length + 1
            report "FAIL: no echo after reset recovery"
            severity failure;

        assert leds = x"3C" and error_led = '0'
            report "FAIL: incorrect received data or framing error after reset"
            severity failure;

        -- NEW IMPROVEMENT:
        -- Allow the transmitter to complete the final stop bit
        -- and return to IDLE before stopping the simulation clock.
        wait for 2 * BIT_PERIOD;

        report "ALL TESTS PASSED: 9 echoes, BREAK, reset, recovery"
            severity note;

        finished <= true;
        wait;

    end process;

end sim;
