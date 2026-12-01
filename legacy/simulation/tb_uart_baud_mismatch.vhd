library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity tb_uart_parity is
end tb_uart_parity;

architecture sim of tb_uart_parity is

    constant CLK_PERIOD : time := 10 ns;
    constant BIT_PERIOD : time := 8681 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal finished : boolean := false;

    -- Three independent UART receivers:
    -- 0 = No parity
    -- 1 = Even parity
    -- 2 = Odd parity

    type byte_array is array (0 to 2)
        of std_logic_vector(7 downto 0);

    type count_array is array (0 to 2) of natural;

    signal serial_in : std_logic_vector(0 to 2)
        := (others => '1');

    signal rx_data : byte_array;
    signal rx_valid : std_logic_vector(0 to 2);
    signal frame_err : std_logic_vector(0 to 2);
    signal parity_err : std_logic_vector(0 to 2);

    signal valid_count : count_array := (others => 0);
    signal parity_count : count_array := (others => 0);
    signal frame_count : count_array := (others => 0);

    -- Generate a UART frame with configurable parity
    -- and deliberately controllable stop bit.

    procedure send_frame(
        signal line : out std_logic;
        constant data : in std_logic_vector(7 downto 0);
        constant mode : in integer;
        constant parity_bit : in std_logic;
        constant stop_bit : in std_logic
    ) is
    begin

        -- Start bit
        line <= '0';
        wait for BIT_PERIOD;

        -- Eight data bits, LSB first
        for i in 0 to 7 loop
            line <= data(i);
            wait for BIT_PERIOD;
        end loop;

        -- Optional parity bit
        if mode /= 0 then
            line <= parity_bit;
            wait for BIT_PERIOD;
        end if;

        -- Stop bit
        line <= stop_bit;
        wait for BIT_PERIOD;

        -- Return to idle
        line <= '1';

    end procedure;

begin

    -- Instantiate all three receiver configurations

    GEN_MODE : for m in 0 to 2 generate

        DUT : entity work.uart_rx_parity
            generic map (
                CLK_FREQ    => 100000000,
                BAUD_RATE   => 115200,
                PARITY_MODE => m
            )
            port map (
                clk           => clk,
                rst           => rst,
                rx_serial     => serial_in(m),
                rx_data       => rx_data(m),
                rx_valid      => rx_valid(m),
                framing_error => frame_err(m),
                parity_error  => parity_err(m)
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

    -- Count valid data and detected errors

    monitor : process(clk)
    begin
        if rising_edge(clk) then

            if rst = '1' then

                valid_count <= (others => 0);
                parity_count <= (others => 0);
                frame_count <= (others => 0);

            else

                for m in 0 to 2 loop

                    if rx_valid(m) = '1' then
                        valid_count(m) <= valid_count(m) + 1;
                    end if;

                    if parity_err(m) = '1' then
                        parity_count(m) <= parity_count(m) + 1;
                    end if;

                    if frame_err(m) = '1' then
                        frame_count(m) <= frame_count(m) + 1;
                    end if;

                end loop;

            end if;

        end if;
    end process;

    -- Automated verification

    stimulus : process

        variable v_before : natural;
        variable p_before : natural;
        variable f_before : natural;

        procedure check_frame(
            signal line : out std_logic;
            constant mode : in integer;
            constant data : in std_logic_vector(7 downto 0);
            constant parity_bit : in std_logic;
            constant stop_bit : in std_logic;
            constant expected_valid : in natural;
            constant expected_parity : in natural;
            constant expected_frame : in natural;
            constant test_name : in string
        ) is

            variable old_valid : natural;
            variable old_parity : natural;
            variable old_frame : natural;
            variable old_data : std_logic_vector(7 downto 0);

        begin

            old_valid := valid_count(mode);
            old_parity := parity_count(mode);
            old_frame := frame_count(mode);
            old_data := rx_data(mode);

            send_frame(
                line,
                data,
                mode,
                parity_bit,
                stop_bit
            );

            wait for 2 * BIT_PERIOD;

            assert valid_count(mode) =
                   old_valid + expected_valid
                report "FAIL: " & test_name &
                       " - incorrect valid count"
                severity failure;

            assert parity_count(mode) =
                   old_parity + expected_parity
                report "FAIL: " & test_name &
                       " - incorrect parity error count"
                severity failure;

            assert frame_count(mode) =
                   old_frame + expected_frame
                report "FAIL: " & test_name &
                       " - incorrect framing error count"
                severity failure;

            if expected_valid = 1 then

                assert rx_data(mode) = data
                    report "FAIL: " & test_name &
                           " - incorrect received data"
                    severity failure;

            else

                assert rx_data(mode) = old_data
                    report "FAIL: " & test_name &
                           " - invalid data was accepted"
                    severity failure;

            end if;

            report "PASS: " & test_name severity note;

        end procedure;

    begin

        -- Reset all receivers

        rst <= '1';
        wait for 200 ns;

        rst <= '0';
        wait for 2 * BIT_PERIOD;

        report "UART PARITY VERIFICATION STARTED"
            severity note;

        -- TEST 1: Correct even parity

        check_frame(
            serial_in(1), 1, x"55",
            '0', '1', 1, 0, 0,
            "TEST 1 - Correct even parity"
        );

        -- TEST 2: Single corrupted data bit
        -- Original 0x55 changed to 0x54
        -- Original parity remains unchanged

        check_frame(
            serial_in(1), 1, x"54",
            '0', '1', 0, 1, 0,
            "TEST 2 - Single-bit corruption detected"
        );

        -- TEST 3: Incorrect parity bit

        check_frame(
            serial_in(1), 1, x"55",
            '1', '1', 0, 1, 0,
            "TEST 3 - Parity-bit corruption detected"
        );

        -- TEST 4: Two corrupted data bits
        -- Original 0x55 changed to 0x56
        -- Even parity cannot detect this corruption

        check_frame(
            serial_in(1), 1, x"56",
            '0', '1', 1, 0, 0,
            "TEST 4 - Two-bit corruption escapes parity"
        );

        -- TEST 5: Recovery without resetting

        check_frame(
            serial_in(1), 1, x"A5",
            '0', '1', 1, 0, 0,
            "TEST 5 - Recovery after corrupted frames"
        );

        -- TEST 6: Correct odd parity

        check_frame(
            serial_in(2), 2, x"A5",
            '1', '1', 1, 0, 0,
            "TEST 6 - Correct odd parity"
        );

        -- TEST 7: Incorrect odd parity

        check_frame(
            serial_in(2), 2, x"A5",
            '0', '1', 0, 1, 0,
            "TEST 7 - Incorrect odd parity detected"
        );

        -- TEST 8: Backward compatibility with 8N1

        check_frame(
            serial_in(0), 0, x"FF",
            '0', '1', 1, 0, 0,
            "TEST 8 - Original 8N1 compatibility"
        );

        -- TEST 9: Invalid stop bit

        check_frame(
            serial_in(1), 1, x"55",
            '0', '0', 0, 0, 1,
            "TEST 9 - Framing error detected"
        );

        -- TEST 10: Check for unexpected events
        -- following an invalid stop bit.

        v_before := valid_count(1);
        p_before := parity_count(1);
        f_before := frame_count(1);

        wait for 12 * BIT_PERIOD;

        if valid_count(1) /= v_before or
           parity_count(1) /= p_before or
           frame_count(1) /= f_before then

            report "TEST 10 - Additional event after bad stop bit; receiver recovery needs improvement"
                severity warning;

        else

            report "PASS: TEST 10 - Stable recovery after bad stop bit"
                severity note;

        end if;

        -- TEST 11: Valid frame after framing error

        check_frame(
            serial_in(1), 1, x"3C",
            '0', '1', 1, 0, 0,
            "TEST 11 - Valid reception after framing error"
        );

        report "UART PARITY VERIFICATION COMPLETE"
            severity note;

        finished <= true;

        wait;

    end process;

end sim;