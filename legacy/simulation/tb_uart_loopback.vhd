
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity tb_uart_loopback is
end tb_uart_loopback;

architecture simulation of tb_uart_loopback is

    constant CLK_PERIOD : time := 10 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    -- Transmitter signals
    signal tx_start  : std_logic := '0';
    signal tx_data   : std_logic_vector(7 downto 0)
                     := (others => '0');
    signal tx_serial : std_logic;
    signal tx_busy   : std_logic;

    -- Receiver signals
    signal rx_serial     : std_logic;
    signal rx_data       : std_logic_vector(7 downto 0);
    signal rx_valid      : std_logic;
    signal framing_error : std_logic;

    -- Our test patterns
    type byte_array is array (0 to 4) of
        std_logic_vector(7 downto 0);

    constant TEST_BYTES : byte_array :=
        (x"55", x"AA", x"00", x"FF", x"A5");

begin

    -- Generate the 100 MHz clock
    clk <= not clk after CLK_PERIOD / 2;

    -- Connect TX serial output directly to RX input
    rx_serial <= tx_serial;

    -- UART TRANSMITTER
    TX : entity work.uart_tx
        generic map (
            CLK_FREQ  => 100000000,
            BAUD_RATE => 115200
        )
        port map (
            clk       => clk,
            rst       => rst,
            tx_start  => tx_start,
            tx_data   => tx_data,
            tx_serial => tx_serial,
            tx_busy   => tx_busy
        );

    -- UART RECEIVER
    RX : entity work.uart_rx
        generic map (
            CLK_FREQ  => 100000000,
            BAUD_RATE => 115200
        )
        port map (
            clk           => clk,
            rst           => rst,
            rx_serial     => rx_serial,
            rx_data       => rx_data,
            rx_valid      => rx_valid,
            framing_error => framing_error
        );

    -- Automated test process
    stimulus : process
    begin

        -- Apply reset
        wait for 100 ns;
        wait until falling_edge(clk);
        rst <= '0';

        wait for 1 us;

        -- Test five different bytes
        for i in 0 to 4 loop

            wait until falling_edge(clk);

            tx_data <= TEST_BYTES(i);
            tx_start <= '1';

            -- One-clock-cycle start pulse
            wait until falling_edge(clk);
            tx_start <= '0';

            -- Wait for a completed reception
            wait until rx_valid = '1' for 110 us;

            assert rx_valid = '1'
                report "FAIL: RX timeout on test "
                       & integer'image(i)
                severity failure;

            -- Compare received and transmitted bytes
            assert rx_data = TEST_BYTES(i)
                report "FAIL: Data mismatch on test "
                       & integer'image(i)
                severity failure;

            assert framing_error = '0'
                report "FAIL: Framing error"
                severity failure;

            report "PASS: Test byte "
                   & integer'image(i)
                severity note;

            -- Wait until transmitter is idle
            wait until tx_busy = '0' for 20 us;

            assert tx_busy = '0'
                report "FAIL: TX did not return to IDLE"
                severity failure;

            wait for 1 us;

        end loop;

        report "ALL UART LOOPBACK TESTS PASSED"
            severity note;

        wait;

    end process;

end simulation;
