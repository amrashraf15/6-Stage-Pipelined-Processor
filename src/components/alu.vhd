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
    signal result : word_t;
    function reverse_bits(x : word_t) return word_t is
        variable r : word_t;
    begin
        for i in x'range loop r(i) := x(N-1-i); end loop;
        return r;
    end function;
begin
    process(A,B,S,Cin)
        variable x : word_t;
        variable lane : unsigned(N downto 0);
        variable lhs, rhs : unsigned(N-1 downto 0);
        variable total : unsigned(N downto 0);
        variable sub : std_logic;
        variable normal, shifted : word_t;
    begin
        -- A single five-level shifter uses the low five count bits.
        -- Reverse both ends for SHR and keep the shifted-out bit in lane(N).
        x:=A;
        if S(0)='1' then x:=reverse_bits(A); end if;
        lane:=unsigned(Cin & x);
        for k in 0 to 4 loop
            if B(k)='1' then lane:=shift_left(lane,2**k); end if;
        end loop;
        shifted:=std_logic_vector(lane(N-1 downto 0));
        if S(0)='1' then shifted:=reverse_bits(shifted); end if;
        sub:='0';
        if S="001" then sub:='1'; end if;
        -- Reuse one carry chain. Logical results add zero and PASS adds B to zero.
        lhs:=unsigned(A);
        rhs:=unsigned(B);
        if S="001" then rhs:=unsigned(not B);
        elsif S="010" then lhs:=unsigned(A and B); rhs:=(others=>'0');
        elsif S="011" then lhs:=unsigned(not A); rhs:=(others=>'0');
        elsif S(2)='1' then lhs:=(others=>'0');
        end if;
        total:=('0' & lhs)+('0' & rhs)+unsigned'(0=>sub);
        normal:=std_logic_vector(total(N-1 downto 0));
        result<=normal;
        Cout<=Cin;
        if S="101" or S="110" then
            result<=shifted;
            Cout<=lane(N);
        elsif S="000" or S="001" then
            Cout<=total(N) xor sub;
        end if;
    end process;
    F<=result;
    negative_flag<=result(N-1);
    zero_flag<='1' when result=(result'range=>'0') else '0';
end architecture;
