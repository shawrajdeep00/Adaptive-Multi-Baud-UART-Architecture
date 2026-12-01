
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity basys3_uart_top is
    port (
        clk100mhz   : in  std_logic;
        btnC        : in  std_logic;
        uart_tx_pin : out std_logic;
        led0        : out std_logic
    );
end basys3_uart_top;

architecture rtl of basys3_uart_top is

    -- 100 million clock cycles = 1 second
    constant ONE_SECOND : integer := 100000000;

    signal second_counter : integer range 0 to ONE_SECOND-1 := 0;

    signal tx_start : std_logic := '0';
    signal tx_busy  : std_logic;
    signal led_reg  : std_logic := '0';

begin

    led0 <= led_reg;

    -- Generate a transmission request every second
    process(clk100mhz)
    begin
        if rising_edge(clk100mhz) then

            tx_start <= '0';

            if btnC = '1' then
                second_counter <= 0;
                led_reg <= '0';

            elsif second_counter = ONE_SECOND-1 then
                second_counter <= 0;

                if tx_busy = '0' then
                    tx_start <= '1';
                    led_reg <= not led_reg;
                end if;

            else
                second_counter <= second_counter + 1;
            end if;

        end if;
    end process;

    -- Instantiate our existing UART transmitter
    UART_TX_INST : entity work.uart_tx
        generic map (
            CLK_FREQ  => 100000000,
            BAUD_RATE => 115200
        )
        port map (
            clk       => clk100mhz,
            rst       => btnC,
            tx_start  => tx_start,
            tx_data   => x"55",
            tx_serial => uart_tx_pin,
            tx_busy   => tx_busy
        );

end rtl;
