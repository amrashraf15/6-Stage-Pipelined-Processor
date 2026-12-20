library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity memory_tb is end entity;

architecture test of memory_tb is
    signal clk : std_logic := '0';
    signal address : unsigned(11 downto 0) := (others => '0');
    signal read_enable : std_logic := '1';
    signal write_enable : std_logic := '0';
    signal fetch_data, write_data, read_data : std_logic_vector(31 downto 0);
begin
    clk <= not clk after 5 ns;
    dut : entity work.unified_memory
        generic map (MEMORY_FILE => "testbench/programs/core.mem")
        port map (clk, address, read_enable, write_enable, write_data, read_data, x"000", '1', fetch_data);

    process
    begin
        wait for 6 ns;
        assert read_data = x"00000100" report "Initialization/vector read failed" severity failure;
        address <= x"FFF";
        wait for 2 ns;
        assert read_data = x"00000100" report "RAM output changed before sampling edge" severity failure;
        wait for 8 ns;
        assert read_data = x"00000000" report "Location FFF initially incorrect" severity failure;
        read_enable <= '0';
        write_enable <= '1';
        write_data <= x"ABCD1234";
        wait for 10 ns;
        assert read_data = x"00000000" report "RAM output changed during write" severity failure;
        read_enable <= '1';
        write_enable <= '0';
        wait for 10 ns;
        assert read_data = x"ABCD1234" report "Write/read at location FFF failed" severity failure;
        assert fetch_data=x"00000100" report "Fetch port failed" severity failure;
        report "PASS memory_tb" severity note;
        finish;
    end process;
end architecture;
