library ieee;
use ieee.std_logic_1164.all;
use std.env.all;

entity irq_shift_tb is
    generic (
        DYNAMIC_PREDICTION : boolean := false;
        IRQ_AFTER_CYCLES : positive := 4
    );
end entity;

architecture test of irq_shift_tb is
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
                     MEMORY_FILE => "testbench/programs/irq_shift.mem")
        port map (input_port, reset, interrupt, clk, output_port, running);

    process
        procedure expect_output(expected : word_t) is
        begin
            wait on output_port for 2 us;
            assert output_port'event and output_port = expected
                report "Expected OUT=" & to_hstring(expected) & ", got " & to_hstring(output_port)
                severity failure;
        end procedure;
    begin
        wait until falling_edge(clk);
        reset <= '0';
        for cycle in 1 to IRQ_AFTER_CYCLES loop
            wait until falling_edge(clk);
        end loop;
        interrupt <= '1';
        expect_output(x"00000103"); -- Resume PC must follow the one-word shift.
        interrupt <= '0';
        expect_output(x"00000003");
        expect_output(x"0000600D"); -- JC proves RTI restored carry and the branch consumed it.
        wait until running = '0' for 500 ns;
        assert running = '0' report "Timeout waiting for HLT after RTI" severity failure;
        report "PASS irq_shift_tb";
        finish;
    end process;
end architecture;
