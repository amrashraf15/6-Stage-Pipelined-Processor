library ieee;
use ieee.std_logic_1164.all;
use std.env.all;

entity core_tb is
    generic (DYNAMIC_PREDICTION : boolean := false);
end entity;

architecture test of core_tb is
    subtype word_t is std_logic_vector(31 downto 0);
    signal clk : std_logic := '0';
    signal reset : std_logic := '1';
    signal interrupt : std_logic := '0';
    signal input_port : word_t := x"000000AB";
    signal output_port : word_t;
    signal cpu_clk : std_logic;
    signal running : std_logic;
begin
    clk <= not clk after 5 ns;
    cpu_clk <= clk and running;

    dut : entity work.processor
        generic map (DYNAMIC_PREDICTION => DYNAMIC_PREDICTION, REPORT_PERFORMANCE => true,
                     MEMORY_FILE => "testbench/programs/core.mem")
        port map (input_port, reset, interrupt, cpu_clk, output_port, running);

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
        expect_output(x"00000001");
        expect_output(x"80010000");
        expect_output(x"00020000");
        expect_output(x"0000FFFD");
        expect_output(x"00000005");
        expect_output(x"000000AC");
        expect_output(x"000000AB");
        expect_output(x"00010000");
        expect_output(x"00000002");
        expect_output(x"00001111");
        expect_output(x"00002222");
        expect_output(x"00000156");
        expect_output(x"0000600D");
        wait until running = '0' for 500 ns;
        assert running = '0' report "HLT did not stop execution" severity failure;
        wait for 100 ns;
        assert output_port = x"0000600D" and running = '0'
            report "State changed after HLT" severity failure;
        wait until falling_edge(clk);
        reset <= '1';
        wait until falling_edge(clk);
        assert output_port = x"00000000" and running = '1'
            report "Reset did not clear halt" severity failure;
        reset <= '0';
        expect_output(x"00000001");
        report "PASS core_tb" severity note;
        finish;
    end process;
end architecture;
