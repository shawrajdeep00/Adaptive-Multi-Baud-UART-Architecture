library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity basys3_uart_echo_top is

    generic (
        -- 0 = No parity (8N1)
        -- 1 = Even parity (8E1)
        -- 2 = Odd parity (8O1)
        PARITY_MODE : integer range 0 to 2 := 0;

        BAUD_RATE : positive := 115200;

        -- 0 = Original UART echo mode
        -- 1 = Reliable CRC packet mode
        PACKET_MODE : integer range 0 to 1 := 0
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

architecture rtl of basys3_uart_echo_top is

    --------------------------------------------------
    -- UART signals
    --------------------------------------------------

    signal rx_data     : std_logic_vector(7 downto 0);
    signal tx_data_buf : std_logic_vector(7 downto 0);

    signal rx_valid     : std_logic;
    signal frame_error  : std_logic;
    signal parity_error : std_logic;
    signal uart_error   : std_logic;

    signal tx_busy  : std_logic;
    signal tx_start : std_logic;

    --------------------------------------------------
    -- Error indicators
    --------------------------------------------------

    signal error_latched         : std_logic := '0';
    signal fifo_overflow_latched : std_logic := '0';

    --------------------------------------------------
    -- Reliable packet protocol signals
    --------------------------------------------------

    signal accepted_data : std_logic_vector(7 downto 0);
    signal packet_seq    : std_logic_vector(7 downto 0);

    signal packet_accepted     : std_logic;
    signal packet_duplicate    : std_logic;
    signal packet_crc_error    : std_logic;
    signal packet_format_error : std_logic;
    signal packet_timeout      : std_logic;
    signal packet_ack          : std_logic;
    signal packet_nack         : std_logic;

    --------------------------------------------------
    -- ILA debug attributes
    --------------------------------------------------

    attribute mark_debug : string;

    attribute mark_debug of rx_data : signal is "true";
    attribute mark_debug of rx_valid : signal is "true";
    attribute mark_debug of frame_error : signal is "true";
    attribute mark_debug of parity_error : signal is "true";

    attribute mark_debug of tx_busy : signal is "true";
    attribute mark_debug of tx_start : signal is "true";
    attribute mark_debug of tx_data_buf : signal is "true";

    attribute mark_debug of fifo_overflow_latched : signal
        is "true";

    attribute mark_debug of packet_seq : signal is "true";
    attribute mark_debug of packet_accepted : signal is "true";
    attribute mark_debug of packet_duplicate : signal is "true";
    attribute mark_debug of packet_crc_error : signal is "true";
    attribute mark_debug of packet_format_error : signal is "true";
    attribute mark_debug of packet_timeout : signal is "true";
    attribute mark_debug of packet_ack : signal is "true";
    attribute mark_debug of packet_nack : signal is "true";
    attribute mark_debug of accepted_data : signal is "true";

begin

    uart_error <= frame_error or parity_error;

    error_led <= error_latched;

    --------------------------------------------------
    -- PARITY-ENABLED UART RECEIVER
    --------------------------------------------------

    UART_RX_INST : entity work.uart_rx_parity

        generic map (
            CLK_FREQ    => 100000000,
            BAUD_RATE   => BAUD_RATE,
            PARITY_MODE => PARITY_MODE
        )

        port map (
            clk           => clk100mhz,
            rst           => btnC,
            rx_serial     => uart_rx_pin,
            rx_data       => rx_data,
            rx_valid      => rx_valid,
            framing_error => frame_error,
            parity_error  => parity_error
        );

    --------------------------------------------------
    -- PARITY-ENABLED UART TRANSMITTER
    --------------------------------------------------

    UART_TX_INST : entity work.uart_tx_parity

        generic map (
            CLK_FREQ    => 100000000,
            BAUD_RATE   => BAUD_RATE,
            PARITY_MODE => PARITY_MODE
        )

        port map (
            clk       => clk100mhz,
            rst       => btnC,
            tx_start  => tx_start,
            tx_data   => tx_data_buf,
            tx_serial => uart_tx_pin,
            tx_busy   => tx_busy
        );

    --------------------------------------------------
    -- MODE 0: ORIGINAL UART ECHO WITH FOUR-BYTE FIFO
    --------------------------------------------------

    ECHO_MODE : if PACKET_MODE = 0 generate

        constant FIFO_DEPTH : positive := 4;

        type fifo_array_t is array (0 to FIFO_DEPTH-1)
            of std_logic_vector(7 downto 0);

        signal fifo_mem : fifo_array_t :=
            (others => (others => '0'));

        signal wr_ptr : integer range 0 to FIFO_DEPTH-1 := 0;
        signal rd_ptr : integer range 0 to FIFO_DEPTH-1 := 0;

        signal fifo_count : integer range 0 to FIFO_DEPTH := 0;

    begin

        leds <= rx_data;

        -- Disable packet-specific outputs in echo mode

        accepted_data <= (others => '0');
        packet_seq    <= (others => '0');

        packet_accepted     <= '0';
        packet_duplicate    <= '0';
        packet_crc_error    <= '0';
        packet_format_error <= '0';
        packet_timeout      <= '0';
        packet_ack          <= '0';
        packet_nack         <= '0';

        --------------------------------------------------
        -- Original FIFO controller
        --------------------------------------------------

        process(clk100mhz)

            variable do_pop  : boolean;
            variable do_push : boolean;

        begin

            if rising_edge(clk100mhz) then

                tx_start <= '0';

                if btnC = '1' then

                    wr_ptr     <= 0;
                    rd_ptr     <= 0;
                    fifo_count <= 0;

                    fifo_mem <=
                        (others => (others => '0'));

                    tx_data_buf <= (others => '0');

                    fifo_overflow_latched <= '0';

                else

                    do_pop :=
                        fifo_count > 0 and
                        tx_busy = '0' and
                        tx_start = '0';

                    do_push :=
                        rx_valid = '1' and
                        (fifo_count < FIFO_DEPTH or do_pop);

                    --------------------------------------
                    -- POP: FIFO to UART transmitter
                    --------------------------------------

                    if do_pop then

                        tx_data_buf <= fifo_mem(rd_ptr);
                        tx_start    <= '1';

                        if rd_ptr = FIFO_DEPTH-1 then
                            rd_ptr <= 0;
                        else
                            rd_ptr <= rd_ptr + 1;
                        end if;

                    end if;

                    --------------------------------------
                    -- PUSH: UART receiver to FIFO
                    --------------------------------------

                    if do_push then

                        fifo_mem(wr_ptr) <= rx_data;

                        if wr_ptr = FIFO_DEPTH-1 then
                            wr_ptr <= 0;
                        else
                            wr_ptr <= wr_ptr + 1;
                        end if;

                    elsif rx_valid = '1' then

                        fifo_overflow_latched <= '1';

                    end if;

                    --------------------------------------
                    -- Update FIFO occupancy
                    --------------------------------------

                    if do_push and not do_pop then

                        fifo_count <= fifo_count + 1;

                    elsif do_pop and not do_push then

                        fifo_count <= fifo_count - 1;

                    end if;

                end if;

            end if;

        end process;

    end generate;

    --------------------------------------------------
    -- MODE 1: RELIABLE PACKET COMMUNICATION
    --
    -- Packet framing
    -- CRC-16 validation
    -- Sequence number verification
    -- Duplicate detection
    -- ACK/NACK generation
    -- Inter-byte timeout
    --------------------------------------------------

    RELIABLE_MODE : if PACKET_MODE = 1 generate

    begin

        -- Display last accepted payload byte
        leds <= accepted_data;

        -- Legacy echo FIFO is inactive in packet mode
        fifo_overflow_latched <= '0';

        PACKET_INST : entity work.uart_packet_engine

            generic map (
                CLK_FREQ => 100000000,
                INTERBYTE_TIMEOUT_MS => 20
            )

            port map (

                clk => clk100mhz,
                rst => btnC,

                rx_data  => rx_data,
                rx_valid => rx_valid,
                rx_error => uart_error,

                tx_busy  => tx_busy,
                tx_start => tx_start,
                tx_data  => tx_data_buf,

                accepted_data => accepted_data,
                packet_seq    => packet_seq,

                packet_accepted  => packet_accepted,
                packet_duplicate => packet_duplicate,

                packet_crc_error    => packet_crc_error,
                packet_format_error => packet_format_error,
                packet_timeout      => packet_timeout,

                packet_ack  => packet_ack,
                packet_nack => packet_nack

            );

    end generate;

    --------------------------------------------------
    -- ERROR LED CONTROLLER
    --
    -- LED8 remains illuminated following an error.
    -- Press BTNC to clear the error indicator.
    --------------------------------------------------

    process(clk100mhz)

    begin

        if rising_edge(clk100mhz) then

            if btnC = '1' then

                error_latched <= '0';

            elsif uart_error = '1' or
                  packet_crc_error = '1' or
                  packet_format_error = '1' or
                  packet_timeout = '1' then

                error_latched <= '1';

            end if;

        end if;

    end process;

end architecture;