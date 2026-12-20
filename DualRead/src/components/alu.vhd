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
    signal is_arith, is_sub, is_shift, is_shr : std_logic;
    signal opa, opb : unsigned(N-1 downto 0);
    signal sum : unsigned(N downto 0);
    signal s1, s2, s3, s4, s5_or_b : word_t;
    signal c1, c2, c3, c4, c5 : std_logic;
    signal hi_gt32, big_shift, shift_32 : std_logic;
    signal lo_sel, hi_sel : std_logic_vector(1 downto 0);
    signal result : word_t;

    function shift_stage(x : word_t; en, shr : std_logic; k : positive) return word_t is
        variable y : word_t;
    begin
        for i in 0 to N-1 loop
            if en = '0' then
                y(i) := x(i);
            elsif shr = '1' then
                if i + k < N then y(i) := x(i + k); else y(i) := '0'; end if;
            else
                if i >= k then y(i) := x(i - k); else y(i) := '0'; end if;
            end if;
        end loop;
        return y;
    end function;
begin
    -- Pack ADD/SUB/AND/NOT into one 4-input-per-bit arithmetic core (A(i), B(i), S(1), S(0))
    -- so both pre-adder functions absorb into the Cyclone V arithmetic ALMs (0 extra LUTs).
    is_arith <= '1' when S(2) = '0' and S(1) = '0' else '0';
    is_sub   <= '1' when S(1) = '0' and S(0) = '1' else '0';
    is_shift <= '1' when S = "101" or S = "110" else '0';
    is_shr   <= S(0);

    core_inputs : process (A, B, S)
    begin
        for i in 0 to N-1 loop
            case S(1 downto 0) is
                when "00"   => opa(i) <= A(i);          opb(i) <= B(i);
                when "01"   => opa(i) <= A(i);          opb(i) <= not B(i);
                when "10"   => opa(i) <= A(i) and B(i); opb(i) <= '0';
                when others => opa(i) <= not A(i);      opb(i) <= '0';
            end case;
        end loop;
    end process;

    sum <= ('0' & opa) + ('0' & opb) + unsigned'(0 => is_sub);

    -- Direct single-cycle bidirectional 5-stage barrel shifter (2 bits/ALM packing).
    s1 <= shift_stage(A,  B(0), is_shr, 1);
    s2 <= shift_stage(s1, B(1), is_shr, 2);
    s3 <= shift_stage(s2, B(2), is_shr, 4);
    s4 <= shift_stage(s3, B(3), is_shr, 8);

    c1 <= A(0)    when B(0) = '1' and is_shr = '1' else
          A(N-1)  when B(0) = '1' else Cin;
    c2 <= s1(1)   when B(1) = '1' and is_shr = '1' else
          s1(N-2) when B(1) = '1' else c1;
    c3 <= s2(3)   when B(2) = '1' and is_shr = '1' else
          s2(N-4) when B(2) = '1' else c2;
    c4 <= s3(7)   when B(3) = '1' and is_shr = '1' else
          s3(N-8) when B(3) = '1' else c3;

    hi_gt32   <= '1' when unsigned(B(15 downto 6)) /= 0 else '0';
    big_shift <= hi_gt32 or B(5);
    shift_32  <= '1' when hi_gt32 = '0' and B(5) = '1' and unsigned(B(4 downto 0)) = 0 else '0';

    c5 <= A(N-1)   when big_shift = '1' and shift_32 = '1' and is_shr = '1' else
          A(0)     when big_shift = '1' and shift_32 = '1' else
          '0'      when big_shift = '1' else
          s4(15)   when B(4) = '1' and is_shr = '1' else
          s4(N-16) when B(4) = '1' else
          c4;

    -- Fold stage-5 (shift by 16), >=32 clamp, and PASS-B into one 5-LUT layer;
    -- final 2:1 mux selects S(2)='0' (ADD/SUB/AND/NOT) vs S(2)='1' (PASS-B/SHL/SHR).
    lo_sel <= "00" when is_shift = '0' else
              "11" when big_shift = '1' or (B(4) = '1' and is_shr = '0') else
              "10" when B(4) = '1' else
              "01";
    hi_sel <= "00" when is_shift = '0' else
              "11" when big_shift = '1' or (B(4) = '1' and is_shr = '1') else
              "10" when B(4) = '1' else
              "01";

    shift_or_b : process (B, s4, lo_sel, hi_sel)
    begin
        for i in 0 to N/2 - 1 loop
            case lo_sel is
                when "00"   => s5_or_b(i) <= B(i);
                when "01"   => s5_or_b(i) <= s4(i);
                when "10"   => s5_or_b(i) <= s4(i + N/2);
                when others => s5_or_b(i) <= '0';
            end case;
            case hi_sel is
                when "00"   => s5_or_b(i + N/2) <= B(i + N/2);
                when "01"   => s5_or_b(i + N/2) <= s4(i + N/2);
                when "10"   => s5_or_b(i + N/2) <= s4(i);
                when others => s5_or_b(i + N/2) <= '0';
            end case;
        end loop;
    end process;

    result <= std_logic_vector(sum(N-1 downto 0)) when S(2) = '0' else s5_or_b;

    Cout <= (sum(N) xor S(0)) when is_arith = '1' else
            c5                when is_shift = '1' else
            Cin;

    F <= result;
    negative_flag <= result(N-1);
    zero_flag <= '1' when result = (result'range => '0') else '0';
end architecture;
