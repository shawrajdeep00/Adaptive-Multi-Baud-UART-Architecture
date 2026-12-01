library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity tb_uart_parity_integration is
end tb_uart_parity_integration;

architecture sim of tb_uart_parity_integration is

    constant CLK_PERIOD : time := 10 ns;
    constant BIT_PERIOD : time := 8681 ns;

    signal clk100mhz : std_logic := '0';

    signal finished_modes : std_logic_vector(1 to 2)
        := (others => '0');

    type byte_array_t is array (natural range <>)
        of std_logic_vector(7 downto 0);

    constant TEST_VALUES : byte_array_t :=
        (
            x"00", x"FF", x"01", x"80",
            x"A5", x"7F", x"3C", x"96"
        );

    --------------------------------------------------
    -- Generate and transmit an 8E1 or 8O1 UART frame
    --------------------------------------------------

    procedure send_frame(
        signal serial_line    : out std_logic;
        constant data         : in std_logic_vector(7 downto 0);
        constant parity_mode  : in integer;
        constant corrupt      : in boolean
    ) is

        variable parity_bit : std_logic := '0';

    begin

        parity_bit := '0';

        for i in 0 to 7 loop
            parity_bit := parity_bit xor data(i);
        end loop;

        -- Odd parity
        if parity_mode = 2 then
            parity_bit := not parity_bit;
        end if;

        -- Deliberately introduce a parity error
        if corrupt then
            parity_bit := not parity_bit;
        end if;

        -- Start bit
        serial_line <= '0';
        wait for BIT_PERIOD;

        -- Data bits
        for i in 0 to 7 loop
            serial_line <= data(i);
            wait for BIT_PERIOD;
        end loop;

        -- Parity bit
        serial_line <= parity_bit;
        wait for BIT_PERIOD;

        -- Stop bit
        serial_line <= '1';
        wait for BIT_PERIOD;

    end procedure;

begin

    --------------------------------------------------
    -- Shared 100 MHz clock
    --------------------------------------------------

    clock_generator : process
    begin

        while finished_modes /= "11" loop

            clk100mhz <= '0';
            wait for CLK_PERIOD / 2;

            clk100mhz <= '1';
            wait for CLK_PERIOD / 2;

        end loop;

        wait;

    end process;

    --------------------------------------------------
    -- Instantiate both parity modes independently
    --------------------------------------------------

    GEN_MODE : for mode_id in 1 to 2 generate

        signal btnC        : std_logic := '1';
        signal uart_rx_pin : std_logic := '1';
        signal uart_tx_pin : std_logic;

        signal leds      : std_logic_vector(7 downto 0);
        signal error_led : std_logic;

        signal expected_byte : std_logic_vector(7 downto 0)
            := (others => '0');

        signal echo_count : natural := 0;

    begin

        DUT : entity work.basys3_uart_echo_top

            generic map (
                PARITY_MODE => mode_id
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
        -- Independent TX monitor
        --------------------------------------------------

        echo_monitor : process

            variable decoded : std_logic_vector(7 downto 0);
            variable ones    : integer;

        begin

            loop

                wait until falling_edge(uart_tx_pin);

                wait for BIT_PERIOD + BIT_PERIOD / 2;

                ones := 0;

                -- Decode data bits independently
                for i in 0 to 7 loop

                    decoded(i) := uart_tx_pin;

                    if uart_tx_pin = '1' then
                        ones := ones + 1;
                    end if;

                    wait for BIT_PERIOD;

                end loop;

                -- Sample transmitted parity bit
                assert uart_tx_pin = '0' or uart_tx_pin = '1'
                    report "FAIL: Invalid TX parity signal"
                    severity failure;

                if uart_tx_pin = '1' then
                    ones := ones + 1;
                end if;

                -- Even parity: total ones must be even.
                -- Odd parity: total ones must be odd.
                assert (ones mod 2) = (mode_id - 1)
                    report "FAIL: Incorrect transmitted parity"
                    severity failure;

                wait for BIT_PERIOD;

                -- Validate stop bit
                assert uart_tx_pin = '1'
                    report "FAIL: Invalid TX stop bit"
                    severity failure;

                -- Validate echoed byte
                assert decoded = expected_byte
                    report "FAIL: Incorrect echoed byte"
                    severity failure;

                echo_count <= echo_count + 1;

                report "MODE " & integer'image(mode_id) &
                       " PASS: echo " &
                       integer'image(echo_count + 1)
                    severity note;

            end loop;

        end process;

        --------------------------------------------------
        -- Integration test stimulus
        --------------------------------------------------

        stimulus : process
        begin

            -- Initial reset
            btnC <= '1';
            uart_rx_pin <= '1';

            wait for 200 ns;
            wait until rising_edge(clk100mhz);

            btnC <= '0';

            wait for 2 * BIT_PERIOD;

            assert error_led = '0'
                report "FAIL: Error LED active after reset"
                severity failure;

            for k in TEST_VALUES'range loop

                ------------------------------------------
                -- Inject incorrect parity after 6 echoes
                ------------------------------------------

                if k = 6 then

                    send_frame(
                        uart_rx_pin,
                        x"69",
                        mode_id,
                        true
                    );

                    wait for 25 * BIT_PERIOD;

                    assert error_led = '1'
                        report "FAIL: Parity error not detected"
                        severity failure;

                    assert echo_count = k
                        report "FAIL: Invalid parity frame echoed"
                        severity failure;

                    report "MODE " & integer'image(mode_id) &
                           " PASS: Invalid parity frame rejected"
                        severity note;

                    -- No reset here.
                    -- Verify automatic receiver recovery.

                end if;

                ------------------------------------------
                -- Reset after successful error recovery
                ------------------------------------------

                if k = 7 then

                    btnC <= '1';
                    wait for 200 ns;

                    btnC <= '0';

                    wait for 2 * BIT_PERIOD;

                    assert error_led = '0'
                        report "FAIL: Reset did not clear error"
                        severity failure;

                    assert leds = x"00"
                        report "FAIL: Reset did not clear LEDs"
                        severity failure;

                    report "MODE " & integer'image(mode_id) &
                           " PASS: Reset cleared error"
                        severity note;

                end if;

                ------------------------------------------
                -- Send a valid UART frame
                ------------------------------------------

                expected_byte <= TEST_VALUES(k);

                send_frame(
                    uart_rx_pin,
                    TEST_VALUES(k),
                    mode_id,
                    false
                );

                if echo_count /= k + 1 then

                    wait until echo_count = k + 1
                        for 250 us;

                end if;

                assert echo_count = k + 1
                    report "FAIL: UART echo timeout"
                    severity failure;

                assert leds = TEST_VALUES(k)
                    report "FAIL: Incorrect received-data LEDs"
                    severity failure;

                if k = 6 then

                    assert error_led = '1'
                        report "FAIL: Error was not latched"
                        severity failure;

                    report "MODE " & integer'image(mode_id) &
                           " PASS: Recovery without reset"
                        severity note;

                else

                    assert error_led = '0'
                        report "FAIL: Unexpected UART error"
                        severity failure;

                end if;

                wait for 2 * BIT_PERIOD;

            end loop;

            wait for 12 * BIT_PERIOD;

            assert echo_count = TEST_VALUES'length
                report "FAIL: Unexpected additional echo"
                severity failure;

            report "MODE " & integer'image(mode_id) &
                   " ALL INTEGRATION TESTS PASSED"
                severity note;

            finished_modes(mode_id) <= '1';

            wait;

        end process;

    end generate;

    --------------------------------------------------
    -- Final test summary
    --------------------------------------------------

    final_report : process
    begin

        wait until finished_modes = "11";

        report "ALL PARITY INTEGRATION TESTS PASSED: 8E1 and 8O1"
            severity note;

        wait;

    end process;

end sim;