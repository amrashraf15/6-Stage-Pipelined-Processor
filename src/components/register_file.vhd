library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity register_file is
    generic( N: integer := 32; M: integer := 8 );
    port(
        clk, rst : in std_logic;
        readaddress1, readaddress2 : in std_logic_vector(2 downto 0);
        writeaddress1 : in std_logic_vector(2 downto 0);
        wenable1 : in std_logic;
        writeport1 : in std_logic_vector(N-1 downto 0);
        readport1, readport2, high1, high2 : out std_logic_vector(N-1 downto 0)
    );
end register_file;

architecture structure of register_file is

    type reg_array is array (0 to M-1) of std_logic_vector(N-1 downto 0);
    signal q_regs : reg_array;  -- the actual registers

begin

    -- instantiate D flip-flops for each register
    gen_regs: for i in 0 to M-1 generate
    begin
        process(clk, rst)
        begin
            if rst = '1' then
                q_regs(i) <= (others => '0');
            elsif rising_edge(clk) then
                if wenable1 = '1' and to_integer(unsigned(writeaddress1)) = i then
                    q_regs(i) <= writeport1;
                end if;
            end if;
        end process;
    end generate;

    -- Two banks of four registers per read channel.
    readport1 <= q_regs(to_integer(unsigned(readaddress1(1 downto 0))));
    readport2 <= q_regs(to_integer(unsigned(readaddress2(1 downto 0))));
    high1 <= q_regs(4+to_integer(unsigned(readaddress1(1 downto 0))));
    high2 <= q_regs(4+to_integer(unsigned(readaddress2(1 downto 0))));
end architecture;
