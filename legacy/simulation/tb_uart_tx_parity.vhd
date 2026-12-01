library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity tb_uart_tx_parity is
end tb_uart_tx_parity;

architecture sim of tb_uart_tx_parity is

    constant CLK_PERIOD : time := 10 ns;
    constant BIT_PERIOD : time := 8681 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal finished : boolean := false;
    signal frames_checked : natural := 0;

    type byte_array is array (0 to 2)
        of std_logic_vector(7 downto 0);

    type test_array is array (natural range <>)
        of std_logic_vector(7 downto 0);

    constant TEST_VALUES : test_array := (
        x"00", x"01", x"55", x"AA",
        x"FF", x"80", x"7F", x"A5"
    );

    signal tx_start : std_logic_vector(0 to 2)
        := (others => '0');

    signal tx_data : byte_array
        := (others => (others => '0'));

    signal tx_serial : std_logic_vector(0 to 2);
    signal tx_busy : std_logic_vector(0 to 2);

begin

    -- Instantiate all three UART modes

    GEN_MODE : for m in 0 to 2 generate

        DUT : entity work.uart_tx_parity
            generic map (
                CLK_FREQ    => 100000000,
                BAUD_RATE   => 115200,
                PARITY_MODE => m
            )
            port map (
                clk       => clk,
                rst       => rst,
                tx_start  => tx_start(m),
                tx_data   => tx_data(m),
                tx_serial => tx_serial(m),
                tx_busy   => tx_busy(m)
            );

    end generate;

    -- 100 MHz clock generator

    clock_generator : process
    begin

        while not finished loop

            clk <= '0';
            wait for CLK_PERIOD / 2;

            clk <= '1';
            wait for CLK_PERIOD / 2;

        end loop;

        wait;

    end process;

    -- Automated transmitter verification

    stimulus : process

        procedure check_transmission(
            signal start : out std_logic;
            signal payload : out std_logic_vector(7 downto 0);
            signal line : in std_logic;
            signal busy : in std_logic;
            constant value : in std_logic_vector(7 downto 0);
            constant mode : in integer
        ) is

            variable decoded : std_logic_vector(7 downto 0);
            variable expected_parity : std_logic;
            variable ones_count : natural;
            variable frame_bits : natural;
            variable start_time : time;

        begin

            assert busy = '0' and line = '1'
                report "FAIL: Transmitter not idle"
                severity failure;

            -- Start transmission

            wait until falling_edge(clk);

            payload <= value;
            start <= '1';

            wait until falling_edge(line) for BIT_PERIOD;

            assert line = '0'
                report "FAIL: Missing start bit"
                severity failure;

            start_time := now;

            start <= '0';

            -- Change external data to verify internal latching

            payload <= not value;

            -- Check middle of start bit

            wait for BIT_PERIOD / 2;

            assert line = '0' and busy = '1'
                report "FAIL: Invalid start bit or busy signal"
                severity failure;

            -- Independently decode eight data bits

            for i in 0 to 7 loop

                wait for BIT_PERIOD;
                decoded(i) := line;

            end loop;

            assert decoded = value
                report "FAIL: Transmitted data mismatch"
                severity failure;

            -- Independently calculate expected parity

            ones_count := 0;

            for i in value'range loop

                if value(i) = '1' then
                    ones_count := ones_count + 1;
                end if;

            end loop;

            if ones_count mod 2 = 0 then
                expected_parity := '0';
            else
                expected_parity := '1';
            end if;

            -- UART frame length

            frame_bits := 10;

            if mode /= 0 then

                frame_bits := 11;

                if mode = 2 then
                    expected_parity := not expected_parity;
                end if;

                wait for BIT_PERIOD;

                assert line = expected_parity
                    report "FAIL: Incorrect transmitted parity"
                    severity failure;

            end if;

            -- Verify stop bit

            wait for BIT_PERIOD;

            assert line = '1'
                report "FAIL: Invalid stop bit"
                severity failure;

            assert busy = '1'
                report "FAIL: Premature busy deassertion"
                severity failure;

            -- Verify complete frame duration

            wait until busy = '0' for 2 * BIT_PERIOD;

            assert busy = '0'
                report "FAIL: Transmitter did not return to idle"
                severity failure;

            assert abs (
                (now - start_time) -
                frame_bits * BIT_PERIOD
            ) <= 2 * CLK_PERIOD
                report "FAIL: Incorrect UART frame duration"
                severity failure;

            frames_checked <= frames_checked + 1;

            report "PASS: Mode " & integer'image(mode) &
                   " - data, parity and timing verified"
                severity note;

            wait for BIT_PERIOD;

        end procedure;

    begin

        rst <= '1';
        wait for 200 ns;

        rst <= '0';
        wait for 2 * BIT_PERIOD;

        -- TEST GROUP 1: No parity

        report "TESTING 8N1 MODE" severity note;

        for k in TEST_VALUES'range loop

            check_transmission(
                tx_start(0), tx_data(0),
                tx_serial(0), tx_busy(0),
                TEST_VALUES(k), 0
            );

        end loop;

        -- TEST GROUP 2: Even parity

        report "TESTING 8E1 MODE" severity note;

        for k in TEST_VALUES'range loop

            check_transmission(
                tx_start(1), tx_data(1),
                tx_serial(1), tx_busy(1),
                TEST_VALUES(k), 1
            );

        end loop;

        -- TEST GROUP 3: Odd parity

        report "TESTING 8O1 MODE" severity note;

        for k in TEST_VALUES'range loop

            check_transmission(
                tx_start(2), tx_data(2),
                tx_serial(2), tx_busy(2),
                TEST_VALUES(k), 2
            );

        end loop;

        assert frames_checked = 24
            report "FAIL: Incorrect total frame count"
            severity failure;

        report "ALL 24 TRANSMITTER TESTS PASSED"
            severity note;

        finished <= true;

        wait;

    end process;

end sim;