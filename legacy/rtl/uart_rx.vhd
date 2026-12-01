
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity uart_rx is
    generic (
        CLK_FREQ  : integer := 100000000;
        BAUD_RATE : integer := 115200
    );
    port (
        clk           : in  std_logic;
        rst           : in  std_logic;
        rx_serial     : in  std_logic;
        rx_data       : out std_logic_vector(7 downto 0);
        rx_valid      : out std_logic;
        framing_error : out std_logic
    );
end uart_rx;

architecture rtl of uart_rx is

    constant SAMPLE_RATE : integer := BAUD_RATE * 16;

    type state_type is (IDLE, START_BIT, DATA_BITS, STOP_BIT);
    signal state : state_type := IDLE;

    -- Fractional divider for 16x oversampling
    signal phase_acc : integer range 0 to CLK_FREQ-1 := 0;
    signal sample_tick : std_logic := '0';

    -- Synchronize the asynchronous UART input
    signal rx_meta : std_logic := '1';
    signal rx_sync : std_logic := '1';

    signal sample_count : integer range 0 to 15 := 0;
    signal bit_index : integer range 0 to 7 := 0;

    signal shift_reg : std_logic_vector(7 downto 0)
        := (others => '0');

    signal data_reg : std_logic_vector(7 downto 0)
        := (others => '0');

    signal valid_reg : std_logic := '0';
    signal error_reg : std_logic := '0';

    attribute mark_debug : string;
    attribute mark_debug of sample_tick : signal is "true";
    attribute mark_debug of rx_sync : signal is "true";

begin

    rx_data <= data_reg;
    rx_valid <= valid_reg;
    framing_error <= error_reg;

    -- 1. Synchronize incoming serial signal
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rx_meta <= '1';
                rx_sync <= '1';
            else
                rx_meta <= rx_serial;
                rx_sync <= rx_meta;
            end if;
        end if;
    end process;

    -- 2. Generate a 16x sampling-enable pulse
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                phase_acc <= 0;
                sample_tick <= '0';
            elsif phase_acc >= CLK_FREQ - SAMPLE_RATE then
                phase_acc <= phase_acc + SAMPLE_RATE - CLK_FREQ;
                sample_tick <= '1';
            else
                phase_acc <= phase_acc + SAMPLE_RATE;
                sample_tick <= '0';
            end if;
        end if;
    end process;

    -- 3. UART receiver state machine
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= IDLE;
                sample_count <= 0;
                bit_index <= 0;
                shift_reg <= (others => '0');
                data_reg <= (others => '0');
                valid_reg <= '0';
                error_reg <= '0';
            else
                valid_reg <= '0';
                error_reg <= '0';

                case state is

                    when IDLE =>
                        sample_count <= 0;
                        bit_index <= 0;

                        if rx_sync = '0' then
                            state <= START_BIT;
                        end if;

                    when START_BIT =>
                        if sample_tick = '1' then
                            if sample_count = 7 then
                                sample_count <= 0;

                                if rx_sync = '0' then
                                    state <= DATA_BITS;
                                else
                                    state <= IDLE;
                                end if;
                            else
                                sample_count <= sample_count + 1;
                            end if;
                        end if;

                    when DATA_BITS =>
                        if sample_tick = '1' then
                            if sample_count = 15 then
                                sample_count <= 0;
                                shift_reg(bit_index) <= rx_sync;

                                if bit_index = 7 then
                                    state <= STOP_BIT;
                                else
                                    bit_index <= bit_index + 1;
                                end if;
                            else
                                sample_count <= sample_count + 1;
                            end if;
                        end if;

                    when STOP_BIT =>
                        if sample_tick = '1' then
                            if sample_count = 15 then
                                sample_count <= 0;

                                if rx_sync = '1' then
                                    data_reg <= shift_reg;
                                    valid_reg <= '1';
                                else
                                    error_reg <= '1';
                                end if;

                                state <= IDLE;
                            else
                                sample_count <= sample_count + 1;
                            end if;
                        end if;

                end case;
            end if;
        end if;
    end process;

end rtl;
