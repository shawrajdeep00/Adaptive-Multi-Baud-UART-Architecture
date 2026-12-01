
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity basys3_uart_rx_top is
    port (
        clk100mhz   : in  std_logic;
        btnC        : in  std_logic;
        uart_rx_pin : in  std_logic;
        leds        : out std_logic_vector(7 downto 0);
        error_led   : out std_logic
    );
end basys3_uart_rx_top;

architecture rtl of basys3_uart_rx_top is

    signal received_byte : std_logic_vector(7 downto 0);
    signal byte_valid    : std_logic;
    signal frame_error   : std_logic;
    signal error_latched : std_logic := '0';

begin

    -- Display the last successfully received byte
    leds <= received_byte;
    error_led <= error_latched;

    -- Instantiate our VHDL UART receiver
    UART_RX_INST : entity work.uart_rx
        generic map (
            CLK_FREQ  => 100000000,
            BAUD_RATE => 115200
        )
        port map (
            clk           => clk100mhz,
            rst           => btnC,
            rx_serial     => uart_rx_pin,
            rx_data       => received_byte,
            rx_valid      => byte_valid,
            framing_error => frame_error
        );

    -- Remember whether a framing error occurred
    process(clk100mhz)
    begin
        if rising_edge(clk100mhz) then
            if btnC = '1' then
                error_latched <= '0';
            elsif frame_error = '1' then
                error_latched <= '1';
            end if;
        end if;
    end process;

end rtl;
