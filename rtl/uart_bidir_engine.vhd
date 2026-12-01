
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Bidirectional UART packet engine with negotiated rate switching.
-- Frame: A5 | TYPE | SEQ_H | SEQ_L | LEN | PAYLOAD | CRC_H | CRC_L
-- CRC-16/IBM-3740: polynomial 1021, initial FFFF
-- DATA=44, START=53, ACK=06, NACK=15
-- RATE_REQUEST=42, RATE_CONFIRM=56

entity uart_bidir_engine is
    generic (
        CLK_FREQ : positive := 100000000;
        RX_TIMEOUT_MS : positive := 20;
        ACK_TIMEOUT_MS : positive := 250;
        MAX_RETRIES : natural := 5
    );
    port (
        clk, rst : in std_logic;
        rx_data : in std_logic_vector(7 downto 0);
        rx_valid, rx_error : in std_logic;
        tx_busy : in std_logic;
        tx_start : out std_logic;
        tx_data : out std_logic_vector(7 downto 0);
        last_accepted_byte : out std_logic_vector(7 downto 0);
        pi_block_count, fpga_acked_count :
            out std_logic_vector(15 downto 0);
        fifo_level : out std_logic_vector(2 downto 0);
        crc_error_pulse, accepted_pulse, duplicate_pulse :
            out std_logic;
        retry_pulse, link_failed : out std_logic;

        -- Baud-switch control interface
        rate_ready : in std_logic;
        rate_cancel : in std_logic;
        rate_req_code : out natural range 0 to 6;
        rate_req_pulse, rate_confirm_pulse : out std_logic
    );
end entity;

architecture rtl of uart_bidir_engine is

    subtype byte_t is std_logic_vector(7 downto 0);
    subtype word_t is unsigned(15 downto 0);

    type payload_t is array(0 to 31) of byte_t;
    type fifo_word_t is array(0 to 3) of byte_t;
    type fifo_t is array(0 to 3) of fifo_word_t;
    type frame_t is array(0 to 38) of byte_t;

    type rx_state_t is (
        SOF_WAIT, GET_TYPE, GET_HI, GET_LO,
        GET_LEN, GET_PAYLOAD, GET_CRC_H, GET_CRC_L
    );

    constant DATA_T : byte_t := x"44";
    constant START_T : byte_t := x"53";
    constant ACK_T : byte_t := x"06";
    constant NACK_T : byte_t := x"15";
    constant RATE_REQ_T : byte_t := x"42";
    constant RATE_OK_T : byte_t := x"56";

    constant RX_LIMIT : positive :=
        (CLK_FREQ / 1000) * RX_TIMEOUT_MS;
    constant ACK_LIMIT : positive :=
        (CLK_FREQ / 1000) * ACK_TIMEOUT_MS;
    constant PRODUCER_PERIOD : positive := CLK_FREQ / 4000;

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

    signal rx_state : rx_state_t := SOF_WAIT;

    signal rx_type, rx_crc_hi : byte_t := (others => '0');
    signal rx_seq : word_t := (others => '0');
    signal rx_crc : word_t := x"FFFF";

    signal rx_len : natural range 0 to 32 := 0;
    signal rx_pos : natural range 0 to 31 := 0;

    signal rx_payload, last_pi_payload : payload_t :=
        (others => (others => '0'));

    signal rx_gap : natural range 0 to RX_LIMIT := 0;

    signal pi_expected, pi_committed : word_t :=
        (others => '0');

    signal last_pi_seq : word_t := (others => '0');
    signal last_pi_len : natural range 0 to 32 := 0;
    signal last_pi_type : byte_t := (others => '0');
    signal last_pi_valid : std_logic := '0';
    signal accepted_byte : byte_t := (others => '0');

    signal queue : fifo_t :=
        (others => (others => (others => '0')));

    signal q_rd, q_wr : natural range 0 to 3 := 0;
    signal q_count : natural range 0 to 4 := 0;

    signal produce_left, produced_idx : word_t :=
        (others => '0');

    signal producer_tick :
        natural range 0 to PRODUCER_PERIOD := 0;

    signal fpga_seq, fpga_acked : word_t :=
        (others => '0');

    signal outgoing, waiting_ack, resend : std_logic := '0';
    signal ack_timer : natural range 0 to ACK_LIMIT := 0;
    signal retries : natural range 0 to MAX_RETRIES := 0;
    signal failed : std_logic := '0';

    signal ctrl_pending : std_logic := '0';
    signal ctrl_kind : byte_t := ACK_T;
    signal ctrl_seq : word_t := (others => '0');

    signal tx_buf : frame_t :=
        (others => (others => '0'));

    signal tx_len : natural range 0 to 39 := 0;
    signal tx_pos : natural range 0 to 39 := 0;

    signal tx_active, tx_is_data, tx_building :
        std_logic := '0';

    signal tx_build_idx : natural range 1 to 36 := 1;
    signal tx_crc : word_t := x"FFFF";
    signal tx_start_r : std_logic := '0';
    signal tx_data_r : byte_t := (others => '0');

    signal crc_ev, accept_ev, duplicate_ev, retry_ev :
        std_logic := '0';

    signal rate_req_ev, rate_ok_ev : std_logic := '0';
    signal rate_target : natural range 0 to 6 := 0;
    signal switch_pending : std_logic := '0';

begin

    tx_start <= tx_start_r;
    tx_data <= tx_data_r;

    last_accepted_byte <= accepted_byte;
    pi_block_count <= std_logic_vector(pi_committed);
    fpga_acked_count <= std_logic_vector(fpga_acked);
    fifo_level <= std_logic_vector(to_unsigned(q_count,3));

    crc_error_pulse <= crc_ev;
    accepted_pulse <= accept_ev;
    duplicate_pulse <= duplicate_ev;
    retry_pulse <= retry_ev;
    link_failed <= failed;

    rate_req_code <= rate_target;
    rate_req_pulse <= rate_req_ev;
    rate_confirm_pulse <= rate_ok_ev;

    process(clk)
        variable v_count : natural range 0 to 4;
        variable v_rd, v_wr : natural range 0 to 3;
        variable v_crc : word_t;
        variable v_ok : boolean;
        variable v_same : boolean;
        variable v_len : natural;
        variable v_reply : byte_t;
        variable v_should_reply : boolean;
        variable v_payload : fifo_word_t;
    begin
        if rising_edge(clk) then

            tx_start_r <= '0';
            crc_ev <= '0';
            accept_ev <= '0';
            duplicate_ev <= '0';
            retry_ev <= '0';
            rate_req_ev <= '0';
            rate_ok_ev <= '0';

            v_count := q_count;
            v_rd := q_rd;
            v_wr := q_wr;

            if rst = '1' then

                rx_state <= SOF_WAIT;
                rx_type <= (others=>'0');
                rx_crc_hi <= (others=>'0');
                rx_seq <= (others=>'0');
                rx_crc <= x"FFFF";
                rx_len <= 0;
                rx_pos <= 0;
                rx_payload <= (others=>(others=>'0'));
                rx_gap <= 0;

                pi_expected <= (others=>'0');
                pi_committed <= (others=>'0');
                last_pi_seq <= (others=>'0');
                last_pi_len <= 0;
                last_pi_type <= (others=>'0');
                last_pi_valid <= '0';
                last_pi_payload <= (others=>(others=>'0'));
                accepted_byte <= (others=>'0');

                queue <= (others=>(others=>(others=>'0')));
                v_count := 0;
                v_rd := 0;
                v_wr := 0;

                produce_left <= (others=>'0');
                produced_idx <= (others=>'0');
                producer_tick <= 0;

                fpga_seq <= (others=>'0');
                fpga_acked <= (others=>'0');
                outgoing <= '0';
                waiting_ack <= '0';
                resend <= '0';
                ack_timer <= 0;
                retries <= 0;
                failed <= '0';
                rate_target <= 0;
                switch_pending <= '0';

                ctrl_pending <= '0';
                ctrl_kind <= ACK_T;
                ctrl_seq <= (others=>'0');

                tx_buf <= (others=>(others=>'0'));
                tx_len <= 0;
                tx_pos <= 0;
                tx_active <= '0';
                tx_is_data <= '0';
                tx_data_r <= (others=>'0');
                tx_building <= '0';
                tx_build_idx <= 1;
                tx_crc <= x"FFFF";

            else

                -- ACK timeout and retry controller

                if waiting_ack = '1' then
                    if ack_timer >= ACK_LIMIT-1 then
                        waiting_ack <= '0';
                        ack_timer <= 0;

                        if retries = MAX_RETRIES then
                            failed <= '1';
                        else
                            retries <= retries+1;
                            resend <= '1';
                            retry_ev <= '1';
                        end if;
                    else
                        ack_timer <= ack_timer+1;
                    end if;
                end if;

                -- Build outgoing CRC-protected frame

                if tx_building = '1' then

                    v_crc := crc_step(
                        tx_crc, tx_buf(tx_build_idx)
                    );

                    if tx_build_idx = tx_len-3 then
                        tx_buf(tx_len-2) <=
                            std_logic_vector(v_crc(15 downto 8));
                        tx_buf(tx_len-1) <=
                            std_logic_vector(v_crc(7 downto 0));
                        tx_building <= '0';
                        tx_active <= '1';
                    else
                        tx_crc <= v_crc;
                        tx_build_idx <= tx_build_idx+1;
                    end if;

                -- Transmit frame bytes sequentially

                elsif tx_active = '1' then

                    if tx_busy = '0' and tx_start_r = '0' then
                        if tx_pos < tx_len then
                            tx_data_r <= tx_buf(tx_pos);
                            tx_start_r <= '1';
                            tx_pos <= tx_pos+1;
                        else
                            tx_active <= '0';

                            if tx_is_data = '1' then
                                waiting_ack <= '1';
                                ack_timer <= 0;
                            end if;
                        end if;
                    end if;

                -- Start a new control or DATA frame

                elsif tx_busy = '0' and tx_start_r = '0' then

                    if ctrl_pending = '1' then

                        tx_buf(0) <= x"A5";
                        tx_buf(1) <= ctrl_kind;
                        tx_buf(2) <=
                            std_logic_vector(ctrl_seq(15 downto 8));
                        tx_buf(3) <=
                            std_logic_vector(ctrl_seq(7 downto 0));
                        tx_buf(4) <= x"00";

                        tx_len <= 7;
                        tx_pos <= 0;
                        tx_crc <= x"FFFF";
                        tx_build_idx <= 1;
                        tx_is_data <= '0';
                        tx_building <= '1';
                        ctrl_pending <= '0';

                    elsif failed = '0' and v_count > 0 and
                          (outgoing = '0' or resend = '1') then

                        v_payload := queue(v_rd);

                        tx_buf(0) <= x"A5";
                        tx_buf(1) <= DATA_T;
                        tx_buf(2) <=
                            std_logic_vector(fpga_seq(15 downto 8));
                        tx_buf(3) <=
                            std_logic_vector(fpga_seq(7 downto 0));
                        tx_buf(4) <= x"04";

                        for k in 0 to 3 loop
                            tx_buf(5+k) <= v_payload(k);
                        end loop;

                        tx_len <= 11;
                        tx_pos <= 0;
                        tx_crc <= x"FFFF";
                        tx_build_idx <= 1;
                        tx_is_data <= '1';
                        tx_building <= '1';

                        outgoing <= '1';
                        waiting_ack <= '0';
                        resend <= '0';

                        if outgoing = '0' then
                            retries <= 0;
                        end if;
                    end if;
                end if;

                -- Four-entry producer FIFO

                if producer_tick < PRODUCER_PERIOD-1 then
                    producer_tick <= producer_tick+1;
                else
                    producer_tick <= 0;

                    if produce_left /= 0 and
                       v_count < 4 and failed = '0' then

                        queue(v_wr)(0) <=
                            std_logic_vector(produced_idx(15 downto 8));

                        queue(v_wr)(1) <=
                            std_logic_vector(produced_idx(7 downto 0));

                        queue(v_wr)(2) <=
                            std_logic_vector(produced_idx(7 downto 0))
                            xor x"A5";

                        queue(v_wr)(3) <=
                            std_logic_vector(
                                produced_idx(7 downto 0) +
                                to_unsigned(16#3C#,8)
                            );

                        if v_wr = 3 then
                            v_wr := 0;
                        else
                            v_wr := v_wr+1;
                        end if;

                        v_count := v_count+1;
                        produced_idx <= produced_idx+1;
                        produce_left <= produce_left-1;
                    end if;
                end if;

                -- Receiver inter-byte timeout

                if rx_state /= SOF_WAIT and rx_valid = '0' then
                    if rx_gap >= RX_LIMIT-1 then
                        rx_state <= SOF_WAIT;
                        rx_gap <= 0;
                    else
                        rx_gap <= rx_gap+1;
                    end if;
                end if;

                if rx_error = '1' then

                    rx_state <= SOF_WAIT;
                    rx_gap <= 0;

                elsif rx_valid = '1' then

                    rx_gap <= 0;

                    case rx_state is

                        when SOF_WAIT =>
                            if rx_data = x"A5" then
                                rx_state <= GET_TYPE;
                                rx_crc <= x"FFFF";
                            end if;

                        when GET_TYPE =>
                            rx_type <= rx_data;
                            rx_crc <= crc_step(rx_crc,rx_data);
                            rx_state <= GET_HI;

                        when GET_HI =>
                            rx_seq(15 downto 8) <= unsigned(rx_data);
                            rx_crc <= crc_step(rx_crc,rx_data);
                            rx_state <= GET_LO;

                        when GET_LO =>
                            rx_seq(7 downto 0) <= unsigned(rx_data);
                            rx_crc <= crc_step(rx_crc,rx_data);
                            rx_state <= GET_LEN;

                        when GET_LEN =>

                            v_len := to_integer(unsigned(rx_data));

                            if v_len > 32 then
                                rx_state <= SOF_WAIT;
                                crc_ev <= '1';
                            else
                                rx_len <= v_len;
                                rx_pos <= 0;
                                rx_crc <= crc_step(rx_crc,rx_data);

                                if v_len = 0 then
                                    rx_state <= GET_CRC_H;
                                else
                                    rx_state <= GET_PAYLOAD;
                                end if;
                            end if;

                        when GET_PAYLOAD =>

                            rx_payload(rx_pos) <= rx_data;
                            rx_crc <= crc_step(rx_crc,rx_data);

                            if rx_pos = rx_len-1 then
                                rx_state <= GET_CRC_H;
                            else
                                rx_pos <= rx_pos+1;
                            end if;

                        when GET_CRC_H =>
                            rx_crc_hi <= rx_data;
                            rx_state <= GET_CRC_L;

                        when GET_CRC_L =>

                            rx_state <= SOF_WAIT;

                            v_ok := (
                                (unsigned(rx_crc_hi) &
                                 unsigned(rx_data)) = rx_crc
                            );

                            if not v_ok then

                                crc_ev <= '1';

                                if rx_type = DATA_T or
                                   rx_type = START_T or
                                   rx_type = RATE_REQ_T or
                                   rx_type = RATE_OK_T then
                                    ctrl_pending <= '1';
                                    ctrl_kind <= NACK_T;
                                    ctrl_seq <= rx_seq;
                                end if;

                            elsif rx_type = ACK_T or
                                  rx_type = NACK_T then

                                if rx_len = 0 and
                                   outgoing = '1' and
                                   waiting_ack = '1' and
                                   rx_seq = fpga_seq then

                                    waiting_ack <= '0';
                                    ack_timer <= 0;

                                    if rx_type = ACK_T then

                                        outgoing <= '0';
                                        resend <= '0';
                                        fpga_seq <= fpga_seq+1;
                                        fpga_acked <= fpga_acked+1;

                                        if v_count > 0 then
                                            if v_rd = 3 then
                                                v_rd := 0;
                                            else
                                                v_rd := v_rd+1;
                                            end if;

                                            v_count := v_count-1;
                                        end if;

                                    else

                                        if retries = MAX_RETRIES then
                                            failed <= '1';
                                        else
                                            retries <= retries+1;
                                            resend <= '1';
                                            retry_ev <= '1';
                                        end if;
                                    end if;
                                end if;

                            elsif rx_type = DATA_T or
                                  rx_type = START_T or
                                  rx_type = RATE_REQ_T or
                                  rx_type = RATE_OK_T then

                                v_reply := NACK_T;
                                v_should_reply := true;

                                if rx_seq = pi_expected then

                                    if (
                                        rx_type = START_T and
                                        rx_len = 2 and
                                        produce_left = 0 and
                                        v_count = 0 and
                                        outgoing = '0' and
                                        switch_pending = '0'
                                    ) or (
                                        rx_type = DATA_T and
                                        rx_len > 0 and
                                        switch_pending = '0'
                                    ) or (
                                        rx_type = RATE_REQ_T and
                                        rx_len = 1 and
                                        to_integer(unsigned(rx_payload(0))) >= 1 and
                                        to_integer(unsigned(rx_payload(0))) <= 6 and
                                        switch_pending = '0' and
                                        produce_left = 0 and
                                        v_count = 0 and
                                        outgoing = '0' and
                                        waiting_ack = '0' and
                                        tx_active = '0' and
                                        tx_building = '0' and
                                        ctrl_pending = '0'
                                    ) or (
                                        rx_type = RATE_OK_T and
                                        rx_len = 1 and
                                        switch_pending = '1' and
                                        rate_ready = '1' and
                                        to_integer(unsigned(rx_payload(0))) =
                                            rate_target
                                    ) then

                                        pi_expected <= pi_expected+1;
                                        last_pi_seq <= rx_seq;
                                        last_pi_valid <= '1';
                                        last_pi_type <= rx_type;
                                        last_pi_len <= rx_len;
                                        last_pi_payload <= rx_payload;

                                        if rx_type = START_T then

                                            produce_left <=
                                                unsigned(rx_payload(0)) &
                                                unsigned(rx_payload(1));

                                            produced_idx <= (others=>'0');
                                            fpga_seq <= (others=>'0');
                                            fpga_acked <= (others=>'0');

                                        elsif rx_type = RATE_REQ_T then
                                            rate_target <= to_integer(
                                                unsigned(rx_payload(0))
                                            );
                                            switch_pending <= '1';
                                            rate_req_ev <= '1';

                                        elsif rx_type = RATE_OK_T then
                                            switch_pending <= '0';
                                            rate_ok_ev <= '1';

                                        else
                                            accepted_byte <=
                                                rx_payload(rx_len-1);
                                            pi_committed <= pi_committed+1;
                                            accept_ev <= '1';
                                        end if;

                                        v_reply := ACK_T;
                                    end if;

                                elsif last_pi_valid = '1' and
                                      rx_seq = last_pi_seq and
                                      rx_type = last_pi_type and
                                      rx_len = last_pi_len then

                                    v_same := true;

                                    if rx_len > 0 then
                                        for k in 0 to 31 loop
                                            if k < rx_len then
                                                if rx_payload(k) /=
                                                   last_pi_payload(k) then
                                                    v_same := false;
                                                end if;
                                            end if;
                                        end loop;
                                    end if;

                                    if v_same then
                                        v_reply := ACK_T;
                                        duplicate_ev <= '1';
                                    end if;
                                end if;

                                if v_should_reply then
                                    ctrl_pending <= '1';
                                    ctrl_kind <= v_reply;
                                    ctrl_seq <= rx_seq;
                                end if;
                            end if;
                    end case;
                end if;

                if rate_cancel = '1' then
                    switch_pending <= '0';
                    rate_target <= 0;
                end if;

            end if;

            q_count <= v_count;
            q_rd <= v_rd;
            q_wr <= v_wr;

        end if;
    end process;
end architecture;
