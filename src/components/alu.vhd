library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity alu is
    generic (N : positive := 32);
    port (
        A, B : in std_logic_vector(N-1 downto 0);
        S : in std_logic_vector(2 downto 0);
        Cin : in std_logic;
        F : out std_logic_vector(N-1 downto 0);
        zero_flag, negative_flag, Cout : out std_logic
    );
end entity;

architecture rtl of alu is
    signal addend : unsigned(N-1 downto 0);
    signal carry_in : unsigned(0 downto 0);
    signal sum : unsigned(N downto 0);
    signal result : std_logic_vector(N-1 downto 0);
begin
    addend <= unsigned(not B) when S = "001" else unsigned(B);
    carry_in(0) <= '1' when S = "001" else '0';
    sum <= resize(unsigned(A), sum'length) + resize(addend, sum'length) + carry_in;

    process (A, B, S, Cin, sum)
        variable shift_count : unsigned(N-1 downto 0);
        variable amount : natural range 0 to N;
    begin
        result <= B;
        Cout <= Cin;
        case S is
            when "000" | "001" =>
                result <= std_logic_vector(sum(N-1 downto 0));
                Cout <= sum(N);
            when "010" =>
                result <= A and B;
            when "011" =>
                result <= not A;
            when "101" | "110" =>
                -- Clamp before converting to an integer. The ISA count can exceed N.
                shift_count := unsigned(B);
                amount := N;
                if shift_count < N then
                    amount := to_integer(shift_count);
                end if;
                if S = "101" then
                    result <= std_logic_vector(shift_right(unsigned(A), amount));
                else
                    result <= std_logic_vector(shift_left(unsigned(A), amount));
                    if shift_count > N then
                        Cout <= '0';
                    elsif amount > 0 then
                        Cout <= A(N - amount);
                    end if;
                end if;
            when others => null;
        end case;
    end process;

    F <= result;
    negative_flag <= result(N-1);
    zero_flag <= '1' when result = (result'range => '0') else '0';
end architecture;
