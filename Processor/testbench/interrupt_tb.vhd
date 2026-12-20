library ieee;
use ieee.std_logic_1164.all;
use std.env.all;

entity interrupt_tb is
    generic (DYNAMIC_PREDICTION : boolean := false);
end entity;

architecture test of interrupt_tb is
    subtype word_t is std_logic_vector(31 downto 0);
    signal clk : std_logic := '0';
    signal reset : std_logic := '1';
    signal interrupt : std_logic := '0';
    signal input_port : word_t := (others => '0');
    signal output_port : word_t;
    signal running : std_logic;
begin
    clk <= not clk after 5 ns;

    dut : entity work.processor
        generic map (DYNAMIC_PREDICTION => DYNAMIC_PREDICTION, REPORT_PERFORMANCE => true,
                     MEMORY_FILE => "testbench/programs/interrupt.mem")
        port map (input_port, reset, interrupt, clk, output_port, running);

    process
        procedure expect_output(expected : word_t) is
        begin
            wait on output_port for 3 us;
            assert output_port'event and output_port = expected
                report "Expected output " & to_hstring(expected) & ", got " & to_hstring(output_port)
                severity failure;
        end procedure;
    begin
        wait until falling_edge(clk);
        reset <= '0';
        expect_output(x"00001111");
        wait for 41 ns;
        interrupt <= '1';
        expect_output(x"00000120");
        expect_output(x"00002000");
        interrupt <= '0';
        expect_output(x"00000004");
        expect_output(x"0000600D");
        wait until running = '0' for 500 ns;
        assert running = '0' report "Execution did not halt after RTI" severity failure;
        report "PASS interrupt_tb" severity note;
        finish;
    end process;
end architecture;
