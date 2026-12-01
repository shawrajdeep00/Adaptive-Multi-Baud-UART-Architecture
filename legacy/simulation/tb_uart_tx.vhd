library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity tb_uart_tx is
end tb_uart_tx;

architecture simulation of tb_uart_tx is

    -- Basys 3 uses a 100 MHz clock
    constant CLK_PERIOD : time := 10 ns;

    -- Our transmitter uses 868 clocks per UART bit
    constant BIT_PERIOD : time := 868 * CLK_PERIOD;

    signal clk       : std_logic := '0';
    signal rst       : std_logic := '1';
    signal tx_start  : std_logic := '0';
    signal tx_data   : std_logic_vector(7 downto 0) := (others => '0');
    signal tx_serial : std_logic;
    signal tx_busy   : std_logic;

begin

    -- Generate the 100 MHz FPGA clock
    clk <= not clk after CLK_PERIOD / 2;

    -- Connect the design under test
    DUT : entity work.uart_tx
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

    stimulus : process
    begin

        -- Reset the transmitter
        wait for 100 ns;
        wait until falling_edge(clk);
        rst <= '0';

        -- Request transmission of 0x55
        wait until falling_edge(clk);
        tx_data  <= x"55";
        tx_start <= '1';

        -- Detect the real start-bit transition
        wait until falling_edge(tx_serial);
        tx_start <= '0';

        -- Verify start bit at its midpoint
        wait for BIT_PERIOD / 2;
        assert tx_serial = '0'
            report "ERROR: Start bit is incorrect"
            severity error;

        -- Verify all 8 data bits at their midpoints
        for i in 0 to 7 loop
            wait for BIT_PERIOD;
            assert tx_serial = tx_data(i)
                report "ERROR: Incorrect data bit "
                       & integer'image(i)
                severity error;
        end loop;

        -- Verify stop bit
        wait for BIT_PERIOD;
        assert tx_serial = '1'
            report "ERROR: Stop bit is incorrect"
            severity error;

        -- Verify transmitter returns to idle
        wait for BIT_PERIOD;
        assert tx_busy = '0'
            report "ERROR: Transmitter is still busy"
            severity error;

        report "UART TX TEST PASSED: 0x55 transmitted"
            severity note;

        wait;
    end process;

end simulation;
