library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity uart_rx_parity is
    generic (
        CLK_FREQ    : positive := 100000000;
        BAUD_RATE   : positive := 115200;

        -- 0 = No parity
        -- 1 = Even parity
        -- 2 = Odd parity
        PARITY_MODE : integer range 0 to 2 := 1
    );
    port (
        clk           : in  std_logic;
        rst           : in  std_logic;
        rx_serial     : in  std_logic;
        rx_data       : out std_logic_vector(7 downto 0);
        rx_valid      : out std_logic;
        framing_error : out std_logic;
        parity_error  : out std_logic
    );
end uart_rx_parity;

architecture rtl of uart_rx_parity is

    constant SAMPLE_RATE : integer := BAUD_RATE * 16;

    type state_type is (
        IDLE,
        START_BIT,
        DATA_BITS,
        PARITY_BIT,
        STOP_BIT,
        WAIT_IDLE
    );

    signal state : state_type := IDLE;

    -- Fractional 16x oversampling divider
    signal phase_acc : integer range 0 to CLK_FREQ-1 := 0;
    signal sample_tick : std_logic := '0';

    -- Two-stage input synchronizer
    signal rx_meta : std_logic := '1';
    signal rx_sync : std_logic := '1';

    signal sample_count : integer range 0 to 15 := 0;
    signal bit_index : integer range 0 to 7 := 0;

    signal shift_reg : std_logic_vector(7 downto 0)
        := (others => '0');

    signal data_reg : std_logic_vector(7 downto 0)
        := (others => '0');

    signal parity_acc : std_logic := '0';
    signal parity_fault : std_logic := '0';

    signal valid_reg : std_logic := '0';
    signal frame_error_reg : std_logic := '0';
    signal parity_error_reg : std_logic := '0';

    attribute ASYNC_REG : string;
    attribute ASYNC_REG of rx_meta : signal is "TRUE";
    attribute ASYNC_REG of rx_sync : signal is "TRUE";
    attribute mark_debug : string;
    attribute mark_debug of sample_tick : signal is "true";
    attribute mark_debug of rx_sync : signal is "true";

begin

    assert SAMPLE_RATE < CLK_FREQ
        report "Invalid clock frequency or baud rate"
        severity failure;

    rx_data       <= data_reg;
    rx_valid      <= valid_reg;
    framing_error <= frame_error_reg;
    parity_error  <= parity_error_reg;

    -- 1. Synchronize asynchronous UART input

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

    -- 2. Generate 16x oversampling enable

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

    -- 3. UART receiver FSM with controlled recovery

    process(clk)
    begin
        if rising_edge(clk) then

            if rst = '1' then

                state <= IDLE;
                sample_count <= 0;
                bit_index <= 0;

                shift_reg <= (others => '0');
                data_reg <= (others => '0');

                parity_acc <= '0';
                parity_fault <= '0';

                valid_reg <= '0';
                frame_error_reg <= '0';
                parity_error_reg <= '0';

            else

                -- Single-clock output pulses

                valid_reg <= '0';
                frame_error_reg <= '0';
                parity_error_reg <= '0';

                case state is

                    when IDLE =>

                        sample_count <= 0;
                        bit_index <= 0;

                        parity_acc <= '0';
                        parity_fault <= '0';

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

                                -- Calculate running parity
                                parity_acc <= parity_acc xor rx_sync;

                                if bit_index = 7 then

                                    if PARITY_MODE = 0 then
                                        state <= STOP_BIT;
                                    else
                                        state <= PARITY_BIT;
                                    end if;

                                else

                                    bit_index <= bit_index + 1;

                                end if;

                            else

                                sample_count <= sample_count + 1;

                            end if;

                        end if;

                    when PARITY_BIT =>

                        if sample_tick = '1' then

                            if sample_count = 15 then

                                sample_count <= 0;

                                -- Even parity
                                if PARITY_MODE = 1 then

                                    if rx_sync /= parity_acc then
                                        parity_fault <= '1';
                                    end if;

                                -- Odd parity
                                elsif PARITY_MODE = 2 then

                                    if rx_sync /= (not parity_acc) then
                                        parity_fault <= '1';
                                    end if;

                                end if;

                                state <= STOP_BIT;

                            else

                                sample_count <= sample_count + 1;

                            end if;

                        end if;

                    when STOP_BIT =>

                        if sample_tick = '1' then

                            if sample_count = 15 then

                                sample_count <= 0;

                                -- Report parity error independently
                                if parity_fault = '1' then
                                    parity_error_reg <= '1';
                                end if;

                                if rx_sync = '1' then

                                    -- Accept only valid data
                                    if parity_fault = '0' then

                                        data_reg <= shift_reg;
                                        valid_reg <= '1';

                                    end if;

                                    state <= IDLE;

                                else

                                    -- Invalid stop bit
                                    frame_error_reg <= '1';

                                    -- Enter controlled recovery
                                    state <= WAIT_IDLE;

                                end if;

                            else

                                sample_count <= sample_count + 1;

                            end if;

                        end if;

                    when WAIT_IDLE =>

                        -- Prevent the remaining low signal
                        -- from being interpreted as a new start bit.

                        sample_count <= 0;
                        bit_index <= 0;

                        parity_acc <= '0';
                        parity_fault <= '0';

                        -- Resume reception only when the
                        -- UART line returns to its idle level.

                        if rx_sync = '1' then
                            state <= IDLE;
                        end if;

                end case;

            end if;

        end if;
    end process;

end rtl;