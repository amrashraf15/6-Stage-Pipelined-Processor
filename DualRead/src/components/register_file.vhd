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
        readport1, readport2 : out std_logic_vector(N-1 downto 0)
    );
end register_file;

architecture structure of register_file is

    type reg_array is array (0 to M-1) of std_logic_vector(N-1 downto 0);
    signal q_regs : reg_array := (others => (others => '0'));
    signal lo_a, hi_a, lo_b, hi_b, r1, r2 : std_logic_vector(N-1 downto 0);
    signal wb_hit1, wb_hit2 : std_logic;

    -- Keep WB write-through outputs as clean boundaries while letting Quartus pack the
    -- explicit lo/hi halves with the 256 GPR flip-flops into 5-LUT ALMs.
    attribute keep : boolean;
    attribute keep of r1, r2 : signal is true;

begin

    -- Synchronous reset unifies reset domain with processor_top and eliminates
    -- the dedicated global async-clear network across all 256 GPR flip-flops.
    gen_regs: for i in 0 to M-1 generate
    begin
        process(clk)
        begin
            if rising_edge(clk) then
                if rst = '1' then
                    q_regs(i) <= (others => '0');
                elsif wenable1 = '1' and to_integer(unsigned(writeaddress1)) = i then
                    q_regs(i) <= writeport1;
                end if;
            end if;
        end process;
    end generate;

    -- Combinational dual read with same-cycle WB write-through bypass.
    with readaddress1(1 downto 0) select lo_a <=
        q_regs(0) when "00",
        q_regs(1) when "01",
        q_regs(2) when "10",
        q_regs(3) when others;
    with readaddress1(1 downto 0) select hi_a <=
        q_regs(4) when "00",
        q_regs(5) when "01",
        q_regs(6) when "10",
        q_regs(7) when others;
    with readaddress2(1 downto 0) select lo_b <=
        q_regs(0) when "00",
        q_regs(1) when "01",
        q_regs(2) when "10",
        q_regs(3) when others;
    with readaddress2(1 downto 0) select hi_b <=
        q_regs(4) when "00",
        q_regs(5) when "01",
        q_regs(6) when "10",
        q_regs(7) when others;

    wb_hit1 <= '1' when wenable1 = '1' and writeaddress1 = readaddress1 else '0';
    wb_hit2 <= '1' when wenable1 = '1' and writeaddress1 = readaddress2 else '0';

    r1 <= writeport1 when wb_hit1 = '1' else
          hi_a       when readaddress1(2) = '1' else
          lo_a;
    r2 <= writeport1 when wb_hit2 = '1' else
          hi_b       when readaddress2(2) = '1' else
          lo_b;
    readport1 <= r1;
    readport2 <= r2;

end architecture;
