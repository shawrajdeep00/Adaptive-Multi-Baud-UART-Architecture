library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity uart_tx_parity is
    generic (
        CLK_FREQ    : positive := 100000000;
        BAUD_RATE   : positive := 115200;

        -- 0 = No parity
        -- 1 = Even parity
        -- 2 = Odd parity
        PARITY_MODE : integer range 0 to 2 := 1
    );
    port (
        clk       : in  std_logic;
        rst       : in  std_logic;
        tx_start  : in  std_logic;
        tx_data   : in  std_logic_vector(7 downto 0);
        tx_serial : out std_logic;
        tx_busy   : out std_logic
    );
end uart_tx_parity;

architecture rtl of uart_tx_parity is

    constant CLKS_PER_BIT : positive := CLK_FREQ / BAUD_RATE;

    type state_type is (
        IDLE,
        START_BIT,
        DATA_BITS,
        PARITY_BIT,
        STOP_BIT
    );

    signal state : state_type := IDLE;

    signal clk_count : integer range 0 to CLKS_PER_BIT-1 := 0;
    signal bit_index : integer range 0 to 7 := 0;

    signal data_reg : std_logic_vector(7 downto 0)
        := (others => '0');

    signal tx_reg     : std_logic := '1';
    signal parity_reg : std_logic := '0';

    -- XOR-based parity calculation
    function calculate_parity(
        data : std_logic_vector(7 downto 0)
    ) return std_logic is

        variable result : std_logic := '0';

    begin

        for i in data'range loop
            result := result xor data(i);
        end loop;

        return result;

    end function;

begin

    tx_serial <= tx_reg;
    tx_busy <= '0' when state = IDLE else '1';

    process(clk)
    begin

        if rising_edge(clk) then

            if rst = '1' then

                state <= IDLE;
                clk_count <= 0;
                bit_index <= 0;

                data_reg <= (others => '0');

                parity_reg <= '0';
                tx_reg <= '1';

            else

                case state is

                    when IDLE =>

                        tx_reg <= '1';
                        clk_count <= 0;
                        bit_index <= 0;

                        if tx_start = '1' then

                            data_reg <= tx_data;

                            -- Generate the required parity bit

                            if PARITY_MODE = 2 then

                                parity_reg <= not calculate_parity(tx_data);

                            else

                                parity_reg <= calculate_parity(tx_data);

                            end if;

                            tx_reg <= '0';

                            state <= START_BIT;

                        end if;

                    when START_BIT =>

                        if clk_count = CLKS_PER_BIT-1 then

                            clk_count <= 0;
                            bit_index <= 0;

                            tx_reg <= data_reg(0);
                            state <= DATA_BITS;

                        else

                            clk_count <= clk_count + 1;

                        end if;

                    when DATA_BITS =>

                        if clk_count = CLKS_PER_BIT-1 then

                            clk_count <= 0;

                            if bit_index = 7 then

                                if PARITY_MODE = 0 then

                                    tx_reg <= '1';
                                    state <= STOP_BIT;

                                else

                                    tx_reg <= parity_reg;
                                    state <= PARITY_BIT;

                                end if;

                            else

                                bit_index <= bit_index + 1;
                                tx_reg <= data_reg(bit_index + 1);

                            end if;

                        else

                            clk_count <= clk_count + 1;

                        end if;

                    when PARITY_BIT =>

                        if clk_count = CLKS_PER_BIT-1 then

                            clk_count <= 0;

                            tx_reg <= '1';
                            state <= STOP_BIT;

                        else

                            clk_count <= clk_count + 1;

                        end if;

                    when STOP_BIT =>

                        if clk_count = CLKS_PER_BIT-1 then

                            clk_count <= 0;
                            state <= IDLE;

                        else

                            clk_count <= clk_count + 1;

                        end if;

                end case;

            end if;

        end if;

    end process;

end rtl;