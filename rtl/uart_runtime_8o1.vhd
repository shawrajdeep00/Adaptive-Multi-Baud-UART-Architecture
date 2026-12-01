
library ieee;
use ieee.std_logic_1164.all;

entity uart_runtime_8o1 is
    port (
        clk, rst, rx_serial : in std_logic;
        bit_clocks : in natural range 0 to 16383;
        rx_data : out std_logic_vector(7 downto 0);
        rx_valid, parity_error, framing_error : out std_logic;
        tx_data : in std_logic_vector(7 downto 0);
        tx_start : in std_logic;
        tx_serial, tx_busy : out std_logic
    );
end entity;

architecture rtl of uart_runtime_8o1 is
    signal receiving, transmitting : std_logic := '0';
    signal rx_count, tx_count : natural range 0 to 16383 := 0;
    signal rx_index, tx_index : natural range 0 to 10 := 0;
    signal votes : natural range 0 to 3 := 0;
    signal sampled : std_logic := '0';
    signal rx_word : std_logic_vector(7 downto 0) :=
        (others=>'0');
    signal tx_frame : std_logic_vector(10 downto 0) :=
        (others=>'1');
    signal bad_parity : std_logic := '0';

    function odd_bit(data : std_logic_vector(7 downto 0))
        return std_logic is
        variable v : std_logic := '1';
    begin
        for i in data'range loop
            v := v xor data(i);
        end loop;
        return v;
    end function;

begin
    tx_busy <= transmitting;
    tx_serial <= tx_frame(tx_index)
                 when transmitting = '1' else '1';

    process(clk)
        variable total : natural range 0 to 3;
        variable eighth, centre : natural;
    begin
        if rising_edge(clk) then
            rx_valid <= '0';
            parity_error <= '0';
            framing_error <= '0';

            if rst = '1' or bit_clocks < 16 then
                receiving <= '0';
                rx_count <= 0;
                rx_index <= 0;
                votes <= 0;
                sampled <= '0';
                bad_parity <= '0';
                rx_word <= (others=>'0');
                rx_data <= (others=>'0');
                transmitting <= '0';
                tx_count <= 0;
                tx_index <= 0;
                tx_frame <= (others=>'1');
            else
                centre := bit_clocks/2;
                eighth := bit_clocks/16;

                if receiving = '0' then
                    if rx_serial = '0' then
                        receiving <= '1';
                        rx_count <= 0;
                        rx_index <= 0;
                        votes <= 0;
                        bad_parity <= '0';
                    end if;
                else
                    if rx_count = centre-eighth-1 or
                       rx_count = centre-1 then
                        if rx_serial = '1' then
                            votes <= votes+1;
                        end if;
                    elsif rx_count = centre+eighth-1 then
                        total := votes;
                        if rx_serial = '1' then
                            total := total+1;
                        end if;
                        if total >= 2 then
                            sampled <= '1';
                        else
                            sampled <= '0';
                        end if;
                    end if;

                    if rx_index = 10 and
                       rx_count = centre+eighth then
                        if bad_parity = '1' then
                            parity_error <= '1';
                        end if;
                        if sampled /= '1' then
                            framing_error <= '1';
                        end if;
                        if sampled = '1' and bad_parity = '0' then
                            rx_data <= rx_word;
                            rx_valid <= '1';
                        end if;
                        receiving <= '0';
                        rx_count <= 0;
                        votes <= 0;

                    elsif rx_count = bit_clocks-1 then
                        rx_count <= 0;
                        votes <= 0;

                        case rx_index is
                            when 0 =>
                                if sampled = '1' then
                                    receiving <= '0';
                                else
                                    rx_index <= 1;
                                end if;

                            when 1 to 8 =>
                                rx_word(rx_index-1) <= sampled;
                                rx_index <= rx_index+1;

                            when 9 =>
                                if sampled /= odd_bit(rx_word) then
                                    bad_parity <= '1';
                                end if;
                                rx_index <= 10;

                            when 10 =>
                                receiving <= '0';
                        end case;
                    else
                        rx_count <= rx_count+1;
                    end if;
                end if;

                if transmitting = '0' then
                    if tx_start = '1' then
                        tx_frame <=
                            '1' & odd_bit(tx_data) & tx_data & '0';
                        transmitting <= '1';
                        tx_index <= 0;
                        tx_count <= 0;
                    end if;
                elsif tx_count = bit_clocks-1 then
                    tx_count <= 0;
                    if tx_index = 10 then
                        transmitting <= '0';
                    else
                        tx_index <= tx_index+1;
                    end if;
                else
                    tx_count <= tx_count+1;
                end if;
            end if;
        end if;
    end process;
end architecture;
