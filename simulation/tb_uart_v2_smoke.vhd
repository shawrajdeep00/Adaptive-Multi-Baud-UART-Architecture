
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_uart_v2_smoke is
end entity;

architecture sim of tb_uart_v2_smoke is

    subtype byte_t is std_logic_vector(7 downto 0);
    subtype word_t is unsigned(15 downto 0);

    type arr_t is array(0 to 38) of byte_t;

    constant TBIT : time := 8681 ns;

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal pi_tx : std_logic := '1';
    signal fpga_tx : std_logic;
    signal leds : byte_t;
    signal error_led : std_logic;

    signal ack0, ack1, data0 : std_logic := '0';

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
        d : byte_t
    ) is
    begin
        line <= '0';
        wait for TBIT;

        for k in 0 to 7 loop
            line <= d(k);
            wait for TBIT;
        end loop;

        line <= odd_bit(d);
        wait for TBIT;

        line <= '1';
        wait for TBIT;
    end procedure;

    procedure send_packet(
        signal line : out std_logic;
        typ : byte_t;
        seq : natural;
        count : natural;
        payload : arr_t
    ) is
        variable c : word_t := x"FFFF";
        variable v : byte_t;
    begin

        send_byte(line,x"A5");

        send_byte(line,typ);
        c := crc_step(c,typ);

        v := std_logic_vector(to_unsigned(seq / 256,8));
        send_byte(line,v);
        c := crc_step(c,v);

        v := std_logic_vector(to_unsigned(seq mod 256,8));
        send_byte(line,v);
        c := crc_step(c,v);

        v := std_logic_vector(to_unsigned(count,8));
        send_byte(line,v);
        c := crc_step(c,v);

        if count > 0 then
            for k in 0 to count-1 loop
                send_byte(line,payload(k));
                c := crc_step(c,payload(k));
            end loop;
        end if;

        send_byte(
            line,std_logic_vector(c(15 downto 8))
        );

        send_byte(
            line,std_logic_vector(c(7 downto 0))
        );

    end procedure;

begin

    clk <= not clk after 5 ns;

    DUT : entity work.basys3_uart_v2_top
        port map (
            clk100mhz => clk,
            btnC => rst,
            uart_rx_pin => pi_tx,
            uart_tx_pin => fpga_tx,
            leds => leds,
            error_led => error_led
        );

    -- Monitor outgoing FPGA UART frames.

    monitor : process

        variable buf : arr_t :=
            (others=>(others=>'0'));

        variable count : natural := 0;
        variable needed : natural := 0;
        variable d : byte_t;
        variable crc : word_t;
        variable seq : natural;

    begin
        loop

            wait until fpga_tx = '0';

            wait for TBIT + TBIT/2;

            for k in 0 to 7 loop
                d(k) := fpga_tx;
                wait for TBIT;
            end loop;

            assert fpga_tx = odd_bit(d)
                report "FPGA TX parity error"
                severity failure;

            wait for TBIT;

            assert fpga_tx = '1'
                report "FPGA TX framing error"
                severity failure;

            if count = 0 and d /= x"A5" then
                null;
            else

                buf(count) := d;
                count := count+1;

                if count = 5 then
                    needed := 7 +
                        to_integer(unsigned(buf(4)));

                    assert needed <= 39
                        report "Invalid FPGA reply length"
                        severity failure;
                end if;

                if count >= 5 and count = needed then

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

                    -- FIXED: Explicit unsigned operands.

                    seq := to_integer(
                        unsigned(buf(2)) &
                        unsigned(buf(3))
                    );

                    if buf(1) = x"06" and
                       seq = 0 and
                       buf(4) = x"00" then
                        ack0 <= '1';
                    end if;

                    if buf(1) = x"06" and
                       seq = 1 and
                       buf(4) = x"00" then
                        ack1 <= '1';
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
                        report "First FPGA streaming block wrong"
                        severity failure;

                        data0 <= '1';
                    end if;

                    count := 0;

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

        -- Train automatic baud detector using
        -- BREAK followed by 0x55.

        pi_tx <= '0';
        wait for 6 ms;

        pi_tx <= '1';
        wait for 300 us;

        send_byte(pi_tx,x"55");
        wait for 250 us;

        -- START seq=0.
        -- FPGA should generate one four-byte DATA block.

        p(0) := x"00";
        p(1) := x"01";

        send_packet(pi_tx,x"53",0,2,p);

        wait for 3 ms;

        assert ack0 = '1'
            report "FPGA START ACK missing"
            severity failure;

        assert data0 = '1'
            report "FPGA independent DATA missing"
            severity failure;

        -- Host ACK for independent FPGA packet.

        send_packet(pi_tx,x"06",0,0,p);

        wait for 500 us;

        -- Raspberry Pi independently sends DATA seq=1.

        p(0) := x"00";
        p(1) := x"01";
        p(2) := x"5B";
        p(3) := x"18";

        send_packet(pi_tx,x"44",1,4,p);

        wait for 2 ms;

        assert ack1 = '1'
            report "Pi-to-FPGA DATA ACK missing"
            severity failure;

        assert leds = x"18"
            report "Pi-to-FPGA data not committed"
            severity failure;

        assert error_led = '0'
            report "Unexpected FPGA error LED"
            severity failure;

        report "PASS: AUTOBAUD + INDEPENDENT FPGA DATA + PI DATA + CRC-ACK SMOKE TEST";

        stop;
        wait;

    end process;

end architecture;
