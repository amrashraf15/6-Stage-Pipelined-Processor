library ieee;
use ieee.std_logic_1164.all;
use std.env.all;

entity ta_tb is
    generic (DYNAMIC_PREDICTION : boolean := false;
             MEMORY_FILE : string := "T01.mem";
             TEST_ID : string := "T01";
             IRQ_CYCLE : natural := 100;
             TIMEOUT_CYCLES : positive := 100000);
end entity;
architecture sim of ta_tb is
    signal clk, interrupt : std_logic := '0';
    signal reset : std_logic := '1';
    signal input_port : std_logic_vector(31 downto 0) := x"12345678";
    signal output_port : std_logic_vector(31 downto 0);
    signal running : std_logic;
begin
    clk <= not clk after 5 ns;
    dut : entity work.processor
        generic map (DYNAMIC_PREDICTION, MEMORY_FILE, true)
        port map (input_port, reset, interrupt, clk, output_port, running);
    process
        procedure run_program is
        begin
            wait for 30 ns;
            reset <= '0';
            if TEST_ID = "T06" then
                wait for IRQ_CYCLE * 10 ns;
                interrupt <= '1';
                wait for 10 ns;
                interrupt <= '0';
            end if;
            wait until running = '0' for TIMEOUT_CYCLES * 10 ns;
            assert running = '0' report "TIMEOUT" severity failure;
            wait until falling_edge(clk);
            wait for 100 ns;
        end procedure;
    begin
        run_program;
        if TEST_ID = "T07" then
            interrupt <= '1';
            wait for 10 ns;
            interrupt <= '0';
            wait for 90 ns;
            assert running = '0' and output_port = x"000000EE" report "IRQ broke HLT" severity failure;
            report "TA_RESET";
            reset <= '1';
            wait for 20 ns;
            assert running = '1' and output_port = x"00000000" report "Reset failed" severity failure;
            wait for 10 ns;
            reset <= '0';
            wait until running = '0' for TIMEOUT_CYCLES * 10 ns;
            assert running = '0' report "Restart failed" severity failure;
            wait for 100 ns;
        end if;
        report "TA_DONE";
        finish;
    end process;
end architecture;
