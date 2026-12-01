
-- UART back-to-back stress experiment for the Basys 3 UART echo design.
-- SIMULATION ONLY.
-- Does not modify uart_rx, uart_tx or basys3_uart_echo_top.
--
-- Tests two conditions:
-- 1. 16 back-to-back UART frames at approximately 115200 baud.
-- 2. 16 back-to-back UART frames with ~2.1% faster timing.
--
-- CORRECTION:
-- The echo monitor now waits immediately for the next start bit
-- after sampling the current stop bit.
-- This avoids missing back-to-back frames in the testbench.

library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity tb_uart_stress is
end tb_uart_stress;

architecture sim of tb_uart_stress is

    constant CLK_PERIOD : time := 10 ns;
    constant BIT_NORMAL : time := 8681 ns;
    constant BIT_FAST   : time := 8503 ns;

    signal clk100mhz   : std_logic := '0';
    signal btnC        : std_logic := '1';
    signal uart_rx_pin : std_logic := '1';
    signal uart_tx_pin : std_logic;

    signal leds        : std_logic_vector(7 downto 0);
    signal error_led   : std_logic;
    signal finished    : boolean := false;

    type byte_array_t is array (natural range <>)
        of std_logic_vector(7 downto 0);

    constant BURST : byte_array_t :=
        (
            x"55", x"A5", x"00", x"FF",
            x"3C", x"81", x"7E", x"12",
            x"34", x"C3", x"69", x"96",
            x"5A", x"E1", x"0F", x"B4"
        );

    constant MAX_ECHOES : natural := 64;

    signal received_bytes : byte_array_t(0 to MAX_ECHOES-1)
        := (others => x"00");

    signal echo_count    : natural := 0;
    signal bad_stop_seen : boolean := false;

    -- Send one UART frame: 1 start, 8 data, 1 stop.
    -- Data is transmitted least-significant bit first.
    procedure send_frame(
        signal line       : out std_logic;
        constant data     : in std_logic_vector(7 downto 0);
        constant bit_time : in time
    ) is
    begin

        -- Start bit
        line <= '0';
        wait for bit_time;

        -- Eight data bits
        for i in 0 to 7 loop
            line <= data(i);
            wait for bit_time;
        end loop;

        -- Stop bit
        line <= '1';
        wait for bit_time;

    end procedure;

begin

    ------------------------------------------------------------
    -- DESIGN UNDER TEST
    ------------------------------------------------------------

    DUT : entity work.basys3_uart_echo_top
        port map (
            clk100mhz   => clk100mhz,
            btnC        => btnC,
            uart_rx_pin => uart_rx_pin,
            uart_tx_pin => uart_tx_pin,
            leds        => leds,
            error_led   => error_led
        );

    ------------------------------------------------------------
    -- 100 MHz CLOCK GENERATOR
    ------------------------------------------------------------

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

    ------------------------------------------------------------
    -- UART ECHO MONITOR
    --
    -- Independently decodes bytes transmitted by the FPGA.
    --
    -- FIX:
    -- After checking the stop bit, immediately wait for the
    -- next falling edge instead of waiting another half bit.
    ------------------------------------------------------------

    echo_monitor : process

        variable decoded : std_logic_vector(7 downto 0);

    begin

        loop

            -- Detect the falling edge of the start bit
            wait until falling_edge(uart_tx_pin);

            -- Move to the middle of data bit 0
            wait for BIT_NORMAL + BIT_NORMAL / 2;

            -- Sample eight data bits
            for i in 0 to 7 loop

                decoded(i) := uart_tx_pin;
                wait for BIT_NORMAL;

            end loop;

            -- Check stop bit
            if uart_tx_pin /= '1' then

                bad_stop_seen <= true;

                report "MONITOR: invalid TX stop bit detected"
                    severity warning;

            end if;

            -- Store the decoded byte
            if echo_count < MAX_ECHOES then

                received_bytes(echo_count) <= decoded;

            end if;

            echo_count <= echo_count + 1;

            -- CORRECTION:
            -- No additional half-bit wait here.
            -- The monitor is immediately ready to detect
            -- the next UART start bit.

        end loop;

    end process;

    ------------------------------------------------------------
    -- STRESS TEST STIMULUS
    ------------------------------------------------------------

    stimulus : process

        variable before_count : natural;
        variable num_echoed   : natural;
        variable num_mismatch : natural;

    begin

        --------------------------------------------------------
        -- INITIAL RESET
        --------------------------------------------------------

        btnC <= '1';
        uart_rx_pin <= '1';

        wait for 200 ns;
        wait until rising_edge(clk100mhz);

        btnC <= '0';
        wait for 2 * BIT_NORMAL;

        --------------------------------------------------------
        -- TEST 1: NORMAL SPEED, BACK-TO-BACK FRAMES
        --------------------------------------------------------

        before_count := echo_count;

        report "BASELINE: sending 16 back-to-back frames at approximately 115200 baud"
            severity note;

        for k in BURST'range loop

            send_frame(
                uart_rx_pin,
                BURST(k),
                BIT_NORMAL
            );

        end loop;

        -- Allow sufficient time for final echo
        wait for 30 * BIT_NORMAL;

        num_echoed := echo_count - before_count;
        num_mismatch := 0;

        -- Compare captured echoes with expected sequence
        for k in BURST'range loop

            if k < num_echoed then

                if received_bytes(before_count + k) /= BURST(k) then

                    num_mismatch := num_mismatch + 1;

                end if;

            end if;

        end loop;

        report "BASELINE RESULT: 16 sent, " &
            integer'image(num_echoed) &
            " echoes captured, " &
            integer'image(num_mismatch) &
            " position mismatches"
            severity note;

        if num_echoed /= BURST'length or num_mismatch /= 0 then

            report "BASELINE OBSERVATION: loss or mismatch under continuous input"
                severity warning;

        else

            report "BASELINE PASS: all 16 echoes captured correctly"
                severity note;

        end if;

        --------------------------------------------------------
        -- RESET BETWEEN EXPERIMENTS
        --------------------------------------------------------

        btnC <= '1';
        wait for 200 ns;

        btnC <= '0';
        wait for 2 * BIT_NORMAL;

        --------------------------------------------------------
        -- TEST 2: FASTER BACK-TO-BACK FRAMES
        --------------------------------------------------------

        before_count := echo_count;

        report "FAST: sending 16 back-to-back frames with ~2.1% faster bit timing"
            severity note;

        for k in BURST'range loop

            send_frame(
                uart_rx_pin,
                BURST(k),
                BIT_FAST
            );

        end loop;

        -- Allow sufficient time for final echo
        wait for 30 * BIT_NORMAL;

        num_echoed := echo_count - before_count;
        num_mismatch := 0;

        -- Compare captured echoes with expected sequence
        for k in BURST'range loop

            if k < num_echoed then

                if received_bytes(before_count + k) /= BURST(k) then

                    num_mismatch := num_mismatch + 1;

                end if;

            end if;

        end loop;

        report "FAST RESULT: 16 sent, " &
            integer'image(num_echoed) &
            " echoes captured, " &
            integer'image(num_mismatch) &
            " position mismatches"
            severity note;

        if num_echoed /= BURST'length or num_mismatch /= 0 then

            report "FAST OBSERVATION: continuous traffic may need buffering"
                severity warning;

        else

            report "FAST PASS: all 16 echoes captured correctly"
                severity note;

        end if;

        --------------------------------------------------------
        -- FINAL SUMMARY
        --------------------------------------------------------

        if bad_stop_seen then

            report "OBSERVATION: transmitted stop-bit error detected"
                severity warning;

        end if;

        report "STRESS TEST COMPLETE: review BASELINE and FAST results above"
            severity note;

        finished <= true;

        wait;

    end process;

end sim;