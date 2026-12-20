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
    subtype word_t is std_logic_vector(N-1 downto 0);
    signal addend : unsigned(N-1 downto 0);
    signal sum : unsigned(N downto 0);
    signal result : word_t;
    function reverse_bits(x : word_t) return word_t is
        variable r : word_t;
    begin
        for i in x'range loop r(i) := x(N-1-i); end loop;
        return r;
    end function;
begin
    addend <= unsigned(B) when S(0)='0' else unsigned(not B);
    sum <= ('0' & unsigned(A)) + ('0' & addend) + unsigned'(0 => S(0));

    process (A,B,S,Cin,sum)
        variable lane : unsigned(N downto 0);
        variable x : word_t;
    begin
        result <= B;
        Cout <= Cin;
        case S is
            when "000" | "001" =>
                result <= std_logic_vector(sum(N-1 downto 0));
                Cout <= sum(N) xor S(0);
            when "010" => result <= A and B;
            when "011" => result <= not A;
            when "101" | "110" =>
                -- One left barrel. Reversal turns a right shift into a left
                -- shift. The extra high bit returns carry even at count zero.
                if S(0)='1' then x := reverse_bits(A); else x := A; end if;
                lane := shift_left(unsigned(Cin & x), to_integer(unsigned(B(4 downto 0))));
                if unsigned(B(15 downto 5)) /= 0 then
                    lane := (others=>'0');
                    if unsigned(B(15 downto 0))=32 then lane(N):=x(0); end if;
                end if;
                if S(0)='1' then result <= reverse_bits(std_logic_vector(lane(N-1 downto 0)));
                else result <= std_logic_vector(lane(N-1 downto 0)); end if;
                Cout <= lane(N);
            when others => null;
        end case;
    end process;
    F <= result;
    negative_flag <= result(N-1);
    zero_flag <= '1' when result = (result'range => '0') else '0';
end architecture;
