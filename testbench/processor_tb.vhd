library ieee;
use ieee.std_logic_1164.all;
use std.env.all;

entity processor_tb is
    generic (
        DYNAMIC_PREDICTION : boolean := false;
        MEMORY_FILE : string := "testbench/programs/demo.mem";
        INPUT_VALUE : std_logic_vector(31 downto 0) := (others => '0');
        EXPECTED_OUTPUT : string := "00000005";
        TIMEOUT_CYCLES : positive := 2000
    );
end entity;

architecture test of processor_tb is
    signal clk : std_logic := '0';
    signal cpu_clk : std_logic;
    signal reset : std_logic := '1';
    signal interrupt : std_logic := '0';
    signal input_port : std_logic_vector(31 downto 0) := INPUT_VALUE;
    signal output_port : std_logic_vector(31 downto 0);
    signal running : std_logic;
begin
    clk <= not clk after 5 ns;
    cpu_clk <= clk and running;
    dut : entity work.processor
        generic map (DYNAMIC_PREDICTION => DYNAMIC_PREDICTION, REPORT_PERFORMANCE => true,
                     MEMORY_FILE => MEMORY_FILE)
        port map (input_port, reset, interrupt, cpu_clk, output_port, running);

    process
    begin
        wait until falling_edge(clk);
        reset <= '0';
        wait until running = '0' for TIMEOUT_CYCLES * 10 ns;
        if running /= '0' then
            report "Timeout waiting for HLT" severity failure;
        elsif EXPECTED_OUTPUT /= "SKIP" and EXPECTED_OUTPUT /= to_hstring(output_port) then
            report "Expected OUT=" & EXPECTED_OUTPUT & ", got " & to_hstring(output_port)
                severity failure;
        else
            report "PASS processor_tb OUT=" & to_hstring(output_port);
        end if;
        finish;
    end process;
end architecture;
