library ieee;
use ieee.std_logic_1164.all;
use std.env.all;

-- Byte-level unit test checks internal commit/duplicate events directly.
entity tb_uart_packet_engine is end entity;
architecture sim of tb_uart_packet_engine is
    subtype byte_t is std_logic_vector(7 downto 0);
    type bytes_t is array(natural range <>) of byte_t;
    constant CLK_PERIOD : time := 1 us;
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal rx_data, tx_data, accepted_data, seq : byte_t := (others => '0');
    signal rx_valid, rx_error, tx_busy, tx_start : std_logic := '0';
    signal accepted, duplicate, crc_error, format_error, timed_out, ack, nack : std_logic;
    signal commit_count, duplicate_count, crc_count, format_count, timeout_count : natural := 0;
    signal tx_count : natural := 0;
    signal tx_bytes : bytes_t(0 to 127) := (others => (others => '0'));

    procedure feed(signal data : out byte_t; signal valid : out std_logic;
                   packet : bytes_t) is
    begin
        for i in packet'range loop
            data <= packet(i); valid <= '1';
            wait for CLK_PERIOD;
            valid <= '0'; wait for 2*CLK_PERIOD;
        end loop;
    end procedure;

    procedure check_reply(signal count : in natural; signal data : in bytes_t;
                          base : natural; expected : bytes_t) is
    begin
        if count < base+expected'length then
            wait until count >= base+expected'length for 200 us;
        end if;
        assert count = base+expected'length report "Wrong TX byte count" severity failure;
        for i in expected'range loop
            assert data(base+i-expected'low) = expected(i) report "Wrong TX reply byte" severity failure;
        end loop;
        wait for 10*CLK_PERIOD;
    end procedure;
begin
    clk <= not clk after CLK_PERIOD/2;
    dut : entity work.uart_packet_engine
        generic map (CLK_FREQ => 1000000, INTERBYTE_TIMEOUT_MS => 1)
        port map (clk=>clk, rst=>rst, rx_data=>rx_data, rx_valid=>rx_valid, rx_error=>rx_error,
            tx_busy=>tx_busy, tx_start=>tx_start, tx_data=>tx_data, accepted_data=>accepted_data,
            packet_seq=>seq, packet_accepted=>accepted, packet_duplicate=>duplicate,
            packet_crc_error=>crc_error, packet_format_error=>format_error, packet_timeout=>timed_out,
            packet_ack=>ack, packet_nack=>nack);

    -- Abstract UART TX handshake, stalls for four clocks per byte.
    tx_model : process(clk)
        variable remaining : natural range 0 to 4 := 0;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                remaining := 0; tx_busy <= '0'; tx_count <= 0;
            elsif remaining > 0 then
                assert tx_start = '0' report "TX started while busy" severity failure;
                remaining := remaining - 1;
                if remaining = 0 then tx_busy <= '0'; end if;
            elsif tx_start = '1' then
                tx_bytes(tx_count) <= tx_data;
                tx_count <= tx_count + 1;
                remaining := 4; tx_busy <= '1';
            end if;
        end if;
    end process;

    event_monitor : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                commit_count <= 0; duplicate_count <= 0; crc_count <= 0;
                format_count <= 0; timeout_count <= 0;
            else
                if accepted = '1' then commit_count <= commit_count+1; end if;
                if duplicate = '1' then duplicate_count <= duplicate_count+1; end if;
                if crc_error = '1' then crc_count <= crc_count+1; end if;
                if format_error = '1' then format_count <= format_count+1; end if;
                if timed_out = '1' then timeout_count <= timeout_count+1; end if;
            end if;
        end if;
    end process;

    stimulus : process
    begin
        wait for 4*CLK_PERIOD; rst <= '0'; wait for 2*CLK_PERIOD;
        feed(rx_data,rx_valid,(x"A5",x"10",x"03",x"12",x"A5",x"34",x"37",x"D5"));
        check_reply(tx_count,tx_bytes,0,(x"A5",x"10",x"01",x"06",x"DC",x"08"));
        assert commit_count=1 and accepted_data=x"34" severity failure;
        feed(rx_data,rx_valid,(x"A5",x"11",x"01",x"56",x"B1",x"CC"));
        check_reply(tx_count,tx_bytes,6,(x"A5",x"11",x"01",x"15",x"C9",x"6A"));
        assert commit_count=1 and crc_count=1 and accepted_data=x"34" severity failure;
        feed(rx_data,rx_valid,(x"A5",x"11",x"01",x"56",x"B1",x"CD"));
        check_reply(tx_count,tx_bytes,12,(x"A5",x"11",x"01",x"06",x"EB",x"38"));
        assert commit_count=2 and accepted_data=x"56" severity failure;
        feed(rx_data,rx_valid,(x"A5",x"11",x"01",x"56",x"B1",x"CD"));
        check_reply(tx_count,tx_bytes,18,(x"A5",x"11",x"01",x"06",x"EB",x"38"));
        assert commit_count=2 and duplicate_count=1 report "Duplicate was committed twice" severity failure;
        report "PASS: duplicate ACK without second commit" severity note;
        feed(rx_data,rx_valid,(x"A5",x"11",x"01",x"99",x"99",x"6E"));
        check_reply(tx_count,tx_bytes,24,(x"A5",x"11",x"01",x"15",x"C9",x"6A"));
        assert commit_count=2 and format_count=1 and accepted_data=x"56" severity failure;
        feed(rx_data,rx_valid,(x"A5",x"12",x"00"));
        wait for 10*CLK_PERIOD;
        assert tx_count=30 and format_count=2 report "Invalid length not discarded" severity failure;
        feed(rx_data,rx_valid,(x"A5",x"12",x"01"));
        wait for 1100 us;
        assert tx_count=30 and timeout_count=1 report "Incomplete frame timeout failed" severity failure;
        feed(rx_data,rx_valid,(x"A5",x"12",x"01",x"78",x"2D",x"31"));
        check_reply(tx_count,tx_bytes,30,(x"A5",x"12",x"01",x"06",x"B2",x"68"));
        assert commit_count=3 and accepted_data=x"78" severity failure;
        report "PASS: ALL PACKET ENGINE UNIT TESTS (commit count=3, duplicate count=1)" severity note;
        stop; wait;
    end process;
    watchdog : process
    begin
        wait for 5 ms;
        assert false report "Unit test watchdog expired" severity failure;
        wait;
    end process;
end architecture;
