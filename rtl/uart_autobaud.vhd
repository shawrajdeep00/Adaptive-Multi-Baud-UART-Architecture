
library ieee;
use ieee.std_logic_1164.all;

-- Automatic UART baud-rate detection.
-- Training sequence: BREAK >= 5 ms, idle, 0x55 (8O1), idle.
-- Supports 9600, 19200, 38400, 57600, 115200, 230400 baud.

entity uart_autobaud is
    generic (
        CLK_FREQ : positive := 100000000
    );
    port (
        clk, rst, rx_serial : in std_logic;
        rx_synchronized : out std_logic;
        baud_locked : out std_logic;
        bit_clocks : out natural range 0 to 16383;
        baud_code : out natural range 0 to 6
    );
end entity;

architecture rtl of uart_autobaud is
    type int_array is array (1 to 6) of positive;
    constant rates : int_array :=
        (9600,19200,38400,57600,115200,230400);

    function periods return int_array is
        variable result : int_array;
    begin
        for i in rates'range loop
            result(i) := (CLK_FREQ + rates(i)/2) / rates(i);
        end loop;
        return result;
    end function;

    constant nominal_periods : int_array := periods;

    function limits(upper : boolean) return int_array is
        variable result : int_array;
    begin
        for i in rates'range loop
            if upper then
                result(i) := nominal_periods(i) +
                             (nominal_periods(i)*3)/100;
            else
                result(i) := nominal_periods(i) -
                             (nominal_periods(i)*3)/100;
            end if;
        end loop;
        return result;
    end function;

    constant min_periods : int_array := limits(false);
    constant max_periods : int_array := limits(true);
    constant BREAK_CLKS : positive := CLK_FREQ / 200;
    constant MAX_INTERVAL : positive := 16383;

    type state_t is (
        WAIT_BREAK, WAIT_RELEASE, WAIT_START,
        MEASURE, GUARD, LOCKED
    );

    signal state : state_t := WAIT_BREAK;
    signal rx_meta, rx_sync, rx_prev : std_logic := '1';

    attribute ASYNC_REG : string;
    attribute ASYNC_REG of rx_meta, rx_sync : signal is "TRUE";

    signal low_count : natural range 0 to BREAK_CLKS := 0;
    signal interval_count : natural range 0 to MAX_INTERVAL := 0;
    signal guard_count : natural range 0 to 49151 := 0;
    signal edges : natural range 0 to 9 := 0;
    signal candidate : natural range 0 to 6 := 0;
    signal period_reg : natural range 0 to MAX_INTERVAL := 0;

    function matches(n : natural; code : positive)
        return boolean is
    begin
        return n >= min_periods(code) and
               n <= max_periods(code);
    end function;

    function classify(n : natural) return natural is
    begin
        for i in rates'range loop
            if matches(n, i) then
                return i;
            end if;
        end loop;
        return 0;
    end function;

begin
    rx_synchronized <= rx_sync;
    baud_locked <= '1' when state = LOCKED else '0';
    bit_clocks <= period_reg;
    baud_code <= candidate when state = LOCKED else 0;

    process(clk)
        variable selected_rate : natural range 0 to 6;
        variable elapsed : natural range 1 to MAX_INTERVAL+1;
    begin
        if rising_edge(clk) then
            rx_meta <= rx_serial;
            rx_sync <= rx_meta;
            rx_prev <= rx_sync;

            if rst = '1' then
                state <= WAIT_BREAK;
                low_count <= 0;
                interval_count <= 0;
                guard_count <= 0;
                edges <= 0;
                candidate <= 0;
                period_reg <= 0;
            else
                if rx_sync = '0' then
                    if low_count < BREAK_CLKS then
                        low_count <= low_count+1;
                    end if;
                else
                    low_count <= 0;
                end if;

                if rx_sync = '0' and
                   low_count >= BREAK_CLKS-1 then
                    state <= WAIT_RELEASE;
                    candidate <= 0;
                    period_reg <= 0;
                    interval_count <= 0;
                    edges <= 0;
                else
                    case state is
                        when WAIT_BREAK =>
                            null;

                        when WAIT_RELEASE =>
                            if rx_sync = '1' then
                                state <= WAIT_START;
                            end if;

                        when WAIT_START =>
                            if rx_prev = '1' and rx_sync = '0' then
                                state <= MEASURE;
                                interval_count <= 0;
                                edges <= 0;
                            end if;

                        when MEASURE =>
                            if rx_sync /= rx_prev then
                                elapsed := interval_count+1;
                                interval_count <= 0;

                                if edges = 0 then
                                    selected_rate := classify(elapsed);

                                    if selected_rate = 0 then
                                        state <= WAIT_BREAK;
                                    else
                                        candidate <= selected_rate;
                                        period_reg <=
                                            nominal_periods(selected_rate);
                                        edges <= 1;
                                    end if;

                                elsif not matches(elapsed,candidate) then
                                    state <= WAIT_BREAK;

                                elsif edges = 8 then
                                    if rx_sync = '1' then
                                        state <= GUARD;
                                        guard_count <= 0;
                                    else
                                        state <= WAIT_BREAK;
                                    end if;

                                else
                                    edges <= edges+1;
                                end if;

                            elsif interval_count = MAX_INTERVAL then
                                state <= WAIT_BREAK;
                            else
                                interval_count <= interval_count+1;
                            end if;

                        when GUARD =>
                            if rx_sync = '0' then
                                state <= WAIT_BREAK;
                            elsif guard_count >= period_reg*3-1 then
                                state <= LOCKED;
                            else
                                guard_count <= guard_count+1;
                            end if;

                        when LOCKED =>
                            null;
                    end case;
                end if;
            end if;
        end if;
    end process;
end architecture;
