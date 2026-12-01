
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

-- Coordinated 115200 -> 230400 baud-switch simulation.
-- Initial startup requires BREAK + 0x55.
-- Subsequent switching is performed in-session.
-- Simulated guard is shortened to 20 ms.

entity tb_uart_rate_switch is
end entity;

architecture sim of tb_uart_rate_switch is

    subtype byte_t is std_logic_vector(7 downto 0);
    subtype word_t is unsigned(15 downto 0);

    type arr_t is array(0 to 38) of byte_t;

    constant BIT_115200 : time := 8681 ns;
    constant BIT_230400 : time := 4340 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';

    signal pi_tx : std_logic := '1';
    signal fpga_tx : std_logic;

    signal leds : byte_t;
    signal error_led : std_logic;

    signal monitor_bit_time : time := BIT_115200;

    signal ack_seen :
        std_logic_vector(5 downto 0) := (others=>'0');

    signal fpga_data_count :
        natural range 0 to 2 := 0;

    function odd_bit(d : byte_t)
        return std_logic is
        variable p : std_logic := '1';
    begin
        for k in d'range loop
            p := p xor d(k);
        end loop;
        return p;
    end function;

    function crc_step(c : word_t; d : byte_t)
        return word_t is
        variable v : word_t :=
            c xor (resize(unsigned(d),16) sll 8);
    begin
        for k in 0 to 7 loop
            if v(15) = '1' then
                v := (v sll 1) xor x"1021";
            else
                v := v sll 1;
            end if;
        end loop;
        return v;
    end function;

    procedure send_byte(
        signal line : out std_logic;
        d : byte_t;
        bit_time : time
    ) is
    begin
        line <= '0';
        wait for bit_time;

        for k in 0 to 7 loop
            line <= d(k);
            wait for bit_time;
        end loop;

        line <= odd_bit(d);
        wait for bit_time;

        line <= '1';
        wait for bit_time;
    end procedure;

    procedure send_packet(
        signal line : out std_logic;
        typ : byte_t;
        seq : natural;
        count : natural;
        payload : arr_t;
        bit_time : time
    ) is
        variable c : word_t := x"FFFF";
        variable v : byte_t;
    begin

        send_byte(line,x"A5",bit_time);

        send_byte(line,typ,bit_time);
        c := crc_step(c,typ);

        v := std_logic_vector(to_unsigned(seq / 256,8));
        send_byte(line,v,bit_time);
        c := crc_step(c,v);

        v := std_logic_vector(to_unsigned(seq mod 256,8));
        send_byte(line,v,bit_time);
        c := crc_step(c,v);

        v := std_logic_vector(to_unsigned(count,8));
        send_byte(line,v,bit_time);
        c := crc_step(c,v);

        if count > 0 then
            for k in 0 to count-1 loop
                send_byte(line,payload(k),bit_time);
                c := crc_step(c,payload(k));
            end loop;
        end if;

        send_byte(
            line,std_logic_vector(c(15 downto 8)),bit_time
        );

        send_byte(
            line,std_logic_vector(c(7 downto 0)),bit_time
        );

    end procedure;

begin

    clk <= not clk after 5 ns;

    DUT : entity work.basys3_uart_v2_top
        generic map (
            RATE_GUARD_MS => 20,
            RATE_CONFIRM_TIMEOUT_MS => 500
        )
        port map (
            clk100mhz => clk,
            btnC => rst,
            uart_rx_pin => pi_tx,
            uart_tx_pin => fpga_tx,
            leds => leds,
            error_led => error_led
        );

    monitor : process

        variable buf : arr_t :=
            (others=>(others=>'0'));

        variable n : natural := 0;
        variable needed : natural := 0;

        variable d : byte_t;
        variable crc : word_t;
        variable seq : natural;
        variable bt : time;

        variable data_count : natural := 0;

    begin
        loop

            wait until fpga_tx = '0';

            bt := monitor_bit_time;

            wait for bt + bt/2;

            for k in 0 to 7 loop
                d(k) := fpga_tx;
                wait for bt;
            end loop;

            assert fpga_tx = odd_bit(d)
                report "FPGA TX parity error"
                severity failure;

            wait for bt;

            assert fpga_tx = '1'
                report "FPGA TX framing error"
                severity failure;

            if n = 0 and d /= x"A5" then
                null;
            else

                buf(n) := d;
                n := n+1;

                if n = 5 then
                    needed := 7 +
                        to_integer(unsigned(buf(4)));

                    assert needed <= 39
                        report "Invalid FPGA reply length"
                        severity failure;
                end if;

                if n >= 5 and n = needed then

                    crc := x"FFFF";

                    for i in 1 to needed-3 loop
                        crc := crc_step(crc,buf(i));
                    end loop;

                    assert (
                        buf(needed-2) =
                            std_logic_vector(crc(15 downto 8))
                        and
                        buf(needed-1) =
                            std_logic_vector(crc(7 downto 0))
                    )
                    report "FPGA outgoing CRC mismatch"
                    severity failure;

                    seq := to_integer(
                        unsigned(buf(2)) &
                        unsigned(buf(3))
                    );

                    if buf(1) = x"06" and
                       seq <= 5 and
                       buf(4) = x"00" then
                        ack_seen(seq) <= '1';
                    end if;

                    if buf(1) = x"44" and
                       seq = 0 and
                       buf(4) = x"04" then

                        assert (
                            buf(5) = x"00" and
                            buf(6) = x"00" and
                            buf(7) = x"A5" and
                            buf(8) = x"3C"
                        )
                        report "FPGA stream payload wrong"
                        severity failure;

                        data_count := data_count+1;

                        if data_count <= 2 then
                            fpga_data_count <= data_count;
                        end if;
                    end if;

                    n := 0;
                end if;
            end if;
        end loop;
    end process;

    stimulus : process

        variable p : arr_t :=
            (others=>(others=>'0'));

    begin

        wait for 200 ns;
        rst <= '0';

        -- Initial training at 115200 baud

        pi_tx <= '0';
        wait for 6 ms;

        pi_tx <= '1';
        wait for 300 us;

        send_byte(pi_tx,x"55",BIT_115200);
        wait for 250 us;

        -- First batch, at old baud rate

        p(0) := x"00";
        p(1) := x"01";

        send_packet(pi_tx,x"53",0,2,p,BIT_115200);
        wait for 3 ms;

        assert ack_seen(0) = '1' and
               fpga_data_count = 1
            report "Old-rate START/FPGA DATA failed"
            severity failure;

        send_packet(pi_tx,x"06",0,0,p,BIT_115200);
        wait for 500 us;

        p(0) := x"00";
        p(1) := x"01";
        p(2) := x"5B";
        p(3) := x"18";

        send_packet(pi_tx,x"44",1,4,p,BIT_115200);
        wait for 2 ms;

        assert ack_seen(1) = '1' and
               leds = x"18"
            report "Old-rate Pi DATA failed"
            severity failure;

        -- Request target baud code 6 = 230400

        p(0) := x"06";

        send_packet(pi_tx,x"42",2,1,p,BIT_115200);
        wait for 2 ms;

        assert ack_seen(2) = '1'
            report "Old-rate BAUD_CHANGE ACK missing"
            severity failure;

        -- FPGA switches after 20 ms.
        -- Host switches after 30 ms.

        wait for 30 ms;

        monitor_bit_time <= BIT_230400;
        wait for 20 us;

        -- Confirm at the new baud rate

        send_packet(pi_tx,x"56",3,1,p,BIT_230400);
        wait for 1.5 ms;

        assert ack_seen(3) = '1'
            report "New-rate BAUD_CONFIRM ACK missing"
            severity failure;

        -- Second batch at 230400 baud
        -- Sequence numbers continue

        p(0) := x"00";
        p(1) := x"01";

        send_packet(pi_tx,x"53",4,2,p,BIT_230400);
        wait for 2 ms;

        assert ack_seen(4) = '1' and
               fpga_data_count = 2
            report "New-rate START/FPGA DATA failed"
            severity failure;

        send_packet(pi_tx,x"06",0,0,p,BIT_230400);
        wait for 500 us;

        p(0) := x"00";
        p(1) := x"01";
        p(2) := x"5B";
        p(3) := x"3E";

        send_packet(pi_tx,x"44",5,4,p,BIT_230400);
        wait for 2 ms;

        assert ack_seen(5) = '1' and
               leds = x"3E"
            report "New-rate Pi DATA failed"
            severity failure;

        assert error_led = '0'
            report "Unexpected UART error indicator"
            severity failure;

        report "PASS: IN-SESSION BAUD SWITCH 115200 TO 230400 + DATA SEQUENCE CONTINUITY";

        stop;
        wait;

    end process;
end architecture;
