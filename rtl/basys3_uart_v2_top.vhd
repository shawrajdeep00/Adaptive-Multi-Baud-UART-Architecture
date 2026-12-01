
library ieee;
use ieee.std_logic_1164.all;

-- UART V2 top-level extended with coordinated baud switching.
-- No FPGA pin or XDC changes.
-- Old-rate ACK is completed before UART timing changes.
-- Default FPGA guard: 150 ms.
-- Default confirmation timeout: 2000 ms.

entity basys3_uart_v2_top is
    generic (
        RATE_GUARD_MS : positive := 150;
        RATE_CONFIRM_TIMEOUT_MS : positive := 2000
    );
    port (
        clk100mhz   : in  std_logic;
        btnC        : in  std_logic;
        uart_rx_pin : in  std_logic;
        uart_tx_pin : out std_logic;
        leds        : out std_logic_vector(7 downto 0);
        error_led   : out std_logic
    );
end entity;

architecture rtl of basys3_uart_v2_top is

    constant CLOCK_HZ : positive := 100000000;

    constant GUARD_CYCLES : positive :=
        (CLOCK_HZ / 1000) * RATE_GUARD_MS;

    constant CONFIRM_CYCLES : positive :=
        (CLOCK_HZ / 1000) * RATE_CONFIRM_TIMEOUT_MS;

    type switch_state_t is (
        NORMAL,
        WAIT_GUARD,
        WAIT_CONFIRM
    );

    signal switch_state : switch_state_t := NORMAL;

    signal switch_timer :
        natural range 0 to CONFIRM_CYCLES := 0;

    signal rx_sync, baud_locked, session_reset :
        std_logic;

    signal bit_clocks :
        natural range 0 to 16383;

    signal baud_code :
        natural range 0 to 6;

    signal active_bit_clocks :
        natural range 0 to 16383;

    signal override_period :
        natural range 0 to 16383 := 0;

    signal previous_period :
        natural range 0 to 16383 := 0;

    signal target_period :
        natural range 0 to 16383 := 0;

    signal override_en : std_logic := '0';

    signal rate_req_code :
        natural range 0 to 6 := 0;

    signal rate_req_pulse, rate_confirm_pulse :
        std_logic;

    signal rate_ready, rate_cancel :
        std_logic := '0';

    signal active_baud_code :
        natural range 0 to 6 := 0;

    signal previous_code :
        natural range 0 to 6 := 0;

    signal target_code :
        natural range 0 to 6 := 0;

    signal override_code :
        natural range 0 to 6 := 0;

    signal rx_data, tx_data, last_data :
        std_logic_vector(7 downto 0);

    signal rx_valid, parity_error, frame_error, uart_error :
        std_logic;

    signal tx_start, tx_busy : std_logic;

    signal accepted, duplicate, crc_error,
           retry_event, failed : std_logic;

    signal pi_count, fpga_count :
        std_logic_vector(15 downto 0);

    signal fifo_level :
        std_logic_vector(2 downto 0);

    signal error_latched :
        std_logic := '0';

    attribute mark_debug : string;

    attribute mark_debug of
        baud_locked, bit_clocks, baud_code :
        signal is "true";

    attribute mark_debug of
        rx_data, rx_valid, tx_data, tx_start, tx_busy :
        signal is "true";

    attribute mark_debug of
        accepted, duplicate, crc_error, retry_event, failed :
        signal is "true";

    attribute mark_debug of
        pi_count, fpga_count, fifo_level :
        signal is "true";

    attribute mark_debug of
        active_baud_code, active_bit_clocks, rate_req_pulse,
        rate_confirm_pulse, rate_ready, rate_cancel :
        signal is "true";

    function clocks_for(code : natural) return natural is
    begin
        case code is
            when 1 =>
                return (CLOCK_HZ + 9600/2)/9600;

            when 2 =>
                return (CLOCK_HZ + 19200/2)/19200;

            when 3 =>
                return (CLOCK_HZ + 38400/2)/38400;

            when 4 =>
                return (CLOCK_HZ + 57600/2)/57600;

            when 5 =>
                return (CLOCK_HZ + 115200/2)/115200;

            when 6 =>
                return (CLOCK_HZ + 230400/2)/230400;

            when others =>
                return 0;
        end case;
    end function;

begin

    session_reset <= btnC or not baud_locked;

    uart_error <= parity_error or frame_error;

    active_bit_clocks <= override_period
        when override_en = '1' else bit_clocks;

    active_baud_code <= override_code
        when override_en = '1' else baud_code;

    rate_ready <= '1'
        when switch_state = WAIT_CONFIRM
        else '0';

    leds <= last_data;
    error_led <= error_latched;

    -- Initial automatic baud acquisition

    AUTO_BAUD : entity work.uart_autobaud
        port map (
            clk => clk100mhz,
            rst => btnC,
            rx_serial => uart_rx_pin,
            rx_synchronized => rx_sync,
            baud_locked => baud_locked,
            bit_clocks => bit_clocks,
            baud_code => baud_code
        );

    -- Existing UART transmitter / receiver

    UART_PHY : entity work.uart_runtime_8o1
        port map (
            clk => clk100mhz,
            rst => session_reset,
            rx_serial => rx_sync,
            bit_clocks => active_bit_clocks,
            rx_data => rx_data,
            rx_valid => rx_valid,
            parity_error => parity_error,
            framing_error => frame_error,
            tx_data => tx_data,
            tx_start => tx_start,
            tx_serial => uart_tx_pin,
            tx_busy => tx_busy
        );

    -- Bidirectional reliable packet engine

    PACKET_ENGINE : entity work.uart_bidir_engine
        port map (
            clk => clk100mhz,
            rst => session_reset,
            rx_data => rx_data,
            rx_valid => rx_valid,
            rx_error => uart_error,
            tx_busy => tx_busy,
            tx_start => tx_start,
            tx_data => tx_data,
            last_accepted_byte => last_data,
            pi_block_count => pi_count,
            fpga_acked_count => fpga_count,
            fifo_level => fifo_level,
            crc_error_pulse => crc_error,
            accepted_pulse => accepted,
            duplicate_pulse => duplicate,
            retry_pulse => retry_event,
            link_failed => failed,

            rate_ready => rate_ready,
            rate_cancel => rate_cancel,
            rate_req_code => rate_req_code,
            rate_req_pulse => rate_req_pulse,
            rate_confirm_pulse => rate_confirm_pulse
        );

    -- Controlled baud-rate switching FSM

    process(clk100mhz)
    begin
        if rising_edge(clk100mhz) then

            rate_cancel <= '0';

            if session_reset = '1' then
                switch_state <= NORMAL;
                switch_timer <= 0;
                override_en <= '0';
                override_period <= 0;
                previous_period <= 0;
                target_period <= 0;
                target_code <= 0;
                previous_code <= 0;
                override_code <= 0;

            else
                case switch_state is

                    when NORMAL =>
                        switch_timer <= 0;

                        if rate_req_pulse = '1' then
                            previous_period <= active_bit_clocks;
                            previous_code <= active_baud_code;
                            target_period <= clocks_for(rate_req_code);
                            target_code <= rate_req_code;
                            switch_state <= WAIT_GUARD;
                        end if;

                    when WAIT_GUARD =>
                        if switch_timer >= GUARD_CYCLES-1 then
                            override_en <= '1';
                            override_period <= target_period;
                            override_code <= target_code;

                            switch_timer <= 0;
                            switch_state <= WAIT_CONFIRM;
                        else
                            switch_timer <= switch_timer+1;
                        end if;

                    when WAIT_CONFIRM =>
                        if rate_confirm_pulse = '1' then
                            switch_timer <= 0;
                            switch_state <= NORMAL;

                        elsif switch_timer >= CONFIRM_CYCLES-1 then
                            -- Restore old rate.
                            -- Recovery may require new training.

                            override_en <= '1';
                            override_period <= previous_period;
                            override_code <= previous_code;

                            rate_cancel <= '1';
                            switch_timer <= 0;
                            switch_state <= NORMAL;

                        else
                            switch_timer <= switch_timer+1;
                        end if;
                end case;
            end if;
        end if;
    end process;

    -- Error indicator

    process(clk100mhz)
    begin
        if rising_edge(clk100mhz) then
            if session_reset = '1' then
                error_latched <= '0';

            elsif uart_error = '1' or
                  crc_error = '1' or
                  failed = '1' then

                error_latched <= '1';
            end if;
        end if;
    end process;

end architecture;
