library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity tb_uart_multi_baud is
end tb_uart_multi_baud;

architecture sim of tb_uart_multi_baud is

    constant CLK_PERIOD : time := 10 ns;

    type baud_array_t is array (natural range <>)
        of positive;

    constant BAUD_RATES : baud_array_t :=
        (9600, 19200, 38400, 57600, 115200, 230400);

    type byte_array_t is array (natural range <>)
        of std_logic_vector(7 downto 0);

    constant TEST_VALUES : byte_array_t :=
        (
            x"00", x"FF", x"55", x"AA",
            x"01", x"80", x"3C", x"96"
        );

    signal clk100mhz : std_logic := '0';

    signal finished : std_logic_vector(0 to 5)
        := (others => '0');

begin

    --------------------------------------------------
    -- Shared 100 MHz clock
    --------------------------------------------------

    clock_generator : process
    begin

        while finished /= "111111" loop

            clk100mhz <= '0';
            wait for CLK_PERIOD / 2;

            clk100mhz <= '1';
            wait for CLK_PERIOD / 2;

        end loop;

        wait;

    end process;

    --------------------------------------------------
    -- Generate six independent UART instances
    --------------------------------------------------

    GEN_BAUD : for rate_id in 0 to 5 generate

        constant CURRENT_BAUD : positive :=
            BAUD_RATES(rate_id);

        constant BIT_PERIOD : time :=
            1 sec / CURRENT_BAUD;

        signal btnC : std_logic := '1';

        signal uart_rx_pin : std_logic := '1';
        signal uart_tx_pin : std_logic;

        signal leds : std_logic_vector(7 downto 0);

        signal error_led : std_logic;

        signal expected_byte : std_logic_vector(7 downto 0)
            := (others => '0');

        signal echo_count : natural := 0;

    begin

        --------------------------------------------------
        -- Device under test
        --------------------------------------------------

        DUT : entity work.basys3_uart_echo_top

            generic map (
                PARITY_MODE => 2,
                BAUD_RATE   => CURRENT_BAUD
            )

            port map (
                clk100mhz   => clk100mhz,
                btnC        => btnC,
                uart_rx_pin => uart_rx_pin,
                uart_tx_pin => uart_tx_pin,
                leds        => leds,
                error_led   => error_led
            );

        --------------------------------------------------
        -- Independent UART transmitter stimulus
        --------------------------------------------------

        stimulus : process

            variable parity_bit : std_logic;

        begin

            btnC <= '1';

            wait for 100 ns;

            btnC <= '0';

            wait for BIT_PERIOD;

            for i in TEST_VALUES'range loop

                expected_byte <= TEST_VALUES(i);

                parity_bit := '0';

                for j in 0 to 7 loop

                    parity_bit :=
                        parity_bit xor TEST_VALUES(i)(j);

                end loop;

                -- Odd parity
                parity_bit := not parity_bit;

                -- Start bit
                uart_rx_pin <= '0';
                wait for BIT_PERIOD;

                -- Eight data bits, LSB first
                for j in 0 to 7 loop

                    uart_rx_pin <= TEST_VALUES(i)(j);
                    wait for BIT_PERIOD;

                end loop;

                -- Parity bit
                uart_rx_pin <= parity_bit;
                wait for BIT_PERIOD;

                -- Stop bit
                uart_rx_pin <= '1';
                wait for BIT_PERIOD;

                -- Wait for echoed byte with timeout
                wait until echo_count = i + 1
                    for 20 * BIT_PERIOD;

                assert echo_count = i + 1
                    report "FAIL: Echo timeout at baud "
                    & integer'image(CURRENT_BAUD)
                    severity failure;

                assert leds = TEST_VALUES(i)
                    report "FAIL: LED data mismatch at baud "
                    & integer'image(CURRENT_BAUD)
                    severity failure;

                assert error_led = '0'
                    report "FAIL: Unexpected UART error at baud "
                    & integer'image(CURRENT_BAUD)
                    severity failure;

                wait for 2 * BIT_PERIOD;

            end loop;

            report "PASS: Baud rate "
                & integer'image(CURRENT_BAUD)
                & " -- 8/8 bytes echoed correctly"
                severity note;

            finished(rate_id) <= '1';

            wait;

        end process;

        --------------------------------------------------
        -- Independent UART receiver / echo monitor
        --------------------------------------------------

        echo_monitor : process

            variable decoded : std_logic_vector(7 downto 0);

            variable parity_bit : std_logic;

        begin

            for i in TEST_VALUES'range loop

                -- Detect the transmitted start bit
                wait until falling_edge(uart_tx_pin);

                wait for BIT_PERIOD / 2;

                assert uart_tx_pin = '0'
                    report "FAIL: Invalid start bit"
                    severity failure;

                wait for BIT_PERIOD;

                -- Decode eight serial data bits
                for j in 0 to 7 loop

                    decoded(j) := uart_tx_pin;

                    wait for BIT_PERIOD;

                end loop;

                -- Independently calculate odd parity
                parity_bit := '0';

                for j in 0 to 7 loop

                    parity_bit :=
                        parity_bit xor decoded(j);

                end loop;

                parity_bit := not parity_bit;

                assert uart_tx_pin = parity_bit
                    report "FAIL: TX parity mismatch at baud "
                    & integer'image(CURRENT_BAUD)
                    severity failure;

                wait for BIT_PERIOD;

                -- Validate stop bit
                assert uart_tx_pin = '1'
                    report "FAIL: Invalid stop bit at baud "
                    & integer'image(CURRENT_BAUD)
                    severity failure;

                -- Compare transmitted and received bytes
                assert decoded = expected_byte
                    report "FAIL: Data mismatch at baud "
                    & integer'image(CURRENT_BAUD)
                    severity failure;

                echo_count <= echo_count + 1;

            end loop;

            wait;

        end process;

    end generate;

    --------------------------------------------------
    -- Final test summary
    --------------------------------------------------

    test_summary : process
    begin

        wait until finished = "111111";

        report "========================================"
            severity note;

        report "PASS: ALL SIX BAUD RATES VERIFIED"
            severity note;

        report "PASS: 48/48 UART BYTES ECHOED CORRECTLY"
            severity note;

        report "========================================"
            severity note;

        wait;

    end process;

end sim;