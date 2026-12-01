library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Stop-and-wait packet receiver and CRC-protected ACK/NACK generator.
-- Format: A5 | SEQ | LEN | PAYLOAD(1..32) | CRC_H | CRC_L.
-- CRC-16/CCITT-FALSE (IBM-3740): polynomial 1021, init FFFF,
-- no reflection, no final XOR. CRC covers SEQ, LEN and PAYLOAD.
-- Response uses same format with LEN=1 and payload 06 (ACK) or 15 (NACK).
entity uart_packet_engine is
    generic (
        CLK_FREQ : positive := 100000000;
        INTERBYTE_TIMEOUT_MS : positive := 20
    );
    port (
        clk, rst : in std_logic;
        rx_data : in std_logic_vector(7 downto 0);
        rx_valid, rx_error : in std_logic;
        tx_busy : in std_logic;
        tx_start : out std_logic;
        tx_data : out std_logic_vector(7 downto 0);
        accepted_data : out std_logic_vector(7 downto 0);
        packet_seq : out std_logic_vector(7 downto 0);
        packet_accepted, packet_duplicate : out std_logic;
        packet_crc_error, packet_format_error, packet_timeout : out std_logic;
        packet_ack, packet_nack : out std_logic
    );
end entity;

architecture rtl of uart_packet_engine is
    subtype byte_t is std_logic_vector(7 downto 0);
    subtype crc_t is unsigned(15 downto 0);
    type payload_t is array (0 to 31) of byte_t;
    type reply_t is array (0 to 5) of byte_t;
    type state_t is (WAIT_SOF, READ_SEQ, READ_LEN, READ_PAYLOAD, READ_CRC_H, READ_CRC_L);
    constant SOF : byte_t := x"A5";
    constant ACK : byte_t := x"06";
    constant NACK : byte_t := x"15";
    constant CRC_INIT : crc_t := x"FFFF";
    constant TIMEOUT_CLKS : positive := (CLK_FREQ / 1000) * INTERBYTE_TIMEOUT_MS;

    function update_crc(crc : crc_t; data : byte_t) return crc_t is
        variable work_crc : crc_t := crc xor (resize(unsigned(data), 16) sll 8);
    begin
        for i in 1 to 8 loop
            if work_crc(15) = '1' then
                work_crc := (work_crc sll 1) xor x"1021";
            else
                work_crc := work_crc sll 1;
            end if;
        end loop;
        return work_crc;
    end function;

    function make_reply(seq : byte_t; status : byte_t) return reply_t is
        variable c : crc_t;
        variable r : reply_t;
    begin
        c := update_crc(update_crc(update_crc(CRC_INIT, seq), x"01"), status);
        r := (SOF, seq, x"01", status, std_logic_vector(c(15 downto 8)),
              std_logic_vector(c(7 downto 0)));
        return r;
    end function;

    signal state : state_t := WAIT_SOF;
    signal seq_reg, crc_hi : byte_t := (others => '0');
    signal crc_reg : crc_t := CRC_INIT;
    signal length_reg : integer range 1 to 32 := 1;
    signal payload_index : integer range 0 to 31 := 0;
    signal payload_buf, last_payload : payload_t := (others => (others => '0'));
    signal last_seq : byte_t := (others => '0');
    signal last_len : integer range 1 to 32 := 1;
    signal last_valid, same_payload : std_logic := '0';
    signal gap_count : integer range 0 to TIMEOUT_CLKS-1 := 0;
    signal reply : reply_t := (others => (others => '0'));
    signal reply_active, reply_last_issued : std_logic := '0';
    signal reply_index : integer range 0 to 5 := 0;
    signal tx_start_reg : std_logic := '0';
    signal tx_data_reg, committed_byte : byte_t := (others => '0');
begin
    tx_start <= tx_start_reg;
    tx_data <= tx_data_reg;
    accepted_data <= committed_byte;
    packet_seq <= seq_reg;

    process(clk)
        variable status_byte : byte_t;
    begin
        if rising_edge(clk) then
            -- All event signals are single-clock pulses.
            tx_start_reg <= '0';
            packet_accepted <= '0';
            packet_duplicate <= '0';
            packet_crc_error <= '0';
            packet_format_error <= '0';
            packet_timeout <= '0';
            packet_ack <= '0';
            packet_nack <= '0';

            if rst = '1' then
                state <= WAIT_SOF;
                seq_reg <= (others => '0');
                crc_hi <= (others => '0');
                crc_reg <= CRC_INIT;
                length_reg <= 1;
                payload_index <= 0;
                payload_buf <= (others => (others => '0'));
                last_payload <= (others => (others => '0'));
                last_seq <= (others => '0');
                last_len <= 1;
                last_valid <= '0';
                same_payload <= '0';
                gap_count <= 0;
                reply <= (others => (others => '0'));
                reply_active <= '0';
                reply_last_issued <= '0';
                reply_index <= 0;
                tx_data_reg <= (others => '0');
                committed_byte <= (others => '0');

            elsif reply_active = '1' then
                -- Stop-and-wait: the host sends no new request until the reply
                -- completes. RX bytes during this interval are ignored.
                if tx_busy = '0' and tx_start_reg = '0' then
                    if reply_last_issued = '1' then
                        reply_active <= '0';
                        reply_last_issued <= '0';
                    else
                        tx_data_reg <= reply(reply_index);
                        tx_start_reg <= '1';
                        if reply_index = 5 then
                            reply_last_issued <= '1';
                        else
                            reply_index <= reply_index + 1;
                        end if;
                    end if;
                end if;

            elsif rx_error = '1' then
                -- A dropped UART byte makes the packet untrustworthy. Discard
                -- the partial packet; the host retransmits after its timeout.
                state <= WAIT_SOF;
                gap_count <= 0;

            elsif rx_valid = '1' then
                gap_count <= 0;
                case state is
                    when WAIT_SOF =>
                        if rx_data = SOF then
                            crc_reg <= CRC_INIT;
                            state <= READ_SEQ;
                        end if;

                    when READ_SEQ =>
                        seq_reg <= rx_data;
                        crc_reg <= update_crc(CRC_INIT, rx_data);
                        state <= READ_LEN;

                    when READ_LEN =>
                        if unsigned(rx_data) = 0 or unsigned(rx_data) > 32 then
                            packet_format_error <= '1';
                            state <= WAIT_SOF;
                        else
                            length_reg <= to_integer(unsigned(rx_data));
                            payload_index <= 0;
                            crc_reg <= update_crc(crc_reg, rx_data);
                            if last_valid = '1' and seq_reg = last_seq and
                               to_integer(unsigned(rx_data)) = last_len then
                                same_payload <= '1';
                            else
                                same_payload <= '0';
                            end if;
                            state <= READ_PAYLOAD;
                        end if;

                    when READ_PAYLOAD =>
                        payload_buf(payload_index) <= rx_data;
                        crc_reg <= update_crc(crc_reg, rx_data);
                        if rx_data /= last_payload(payload_index) then
                            same_payload <= '0';
                        end if;
                        if payload_index = length_reg - 1 then
                            state <= READ_CRC_H;
                        else
                            payload_index <= payload_index + 1;
                        end if;

                    when READ_CRC_H =>
                        crc_hi <= rx_data;
                        state <= READ_CRC_L;

                    when READ_CRC_L =>
                        status_byte := NACK;
                        if (unsigned(crc_hi) & unsigned(rx_data)) /= crc_reg then
                            packet_crc_error <= '1';
                        elsif last_valid = '1' and seq_reg = last_seq then
                            if same_payload = '1' then
                                -- Lost ACK: acknowledge again, but do not commit.
                                packet_duplicate <= '1';
                                status_byte := ACK;
                            else
                                -- Same sequence with different data is a conflict.
                                packet_format_error <= '1';
                            end if;
                        else
                            last_valid <= '1';
                            last_seq <= seq_reg;
                            last_len <= length_reg;
                            last_payload <= payload_buf;
                            committed_byte <= payload_buf(length_reg - 1);
                            packet_accepted <= '1';
                            status_byte := ACK;
                        end if;
                        if status_byte = ACK then
                            packet_ack <= '1';
                        else
                            packet_nack <= '1';
                        end if;
                        reply <= make_reply(seq_reg, status_byte);
                        reply_index <= 0;
                        reply_last_issued <= '0';
                        reply_active <= '1';
                        state <= WAIT_SOF;
                end case;

            elsif state /= WAIT_SOF then
                if gap_count = TIMEOUT_CLKS - 1 then
                    state <= WAIT_SOF;
                    gap_count <= 0;
                    packet_timeout <= '1';
                else
                    gap_count <= gap_count + 1;
                end if;
            else
                gap_count <= 0;
            end if;
        end if;
    end process;
end architecture;
