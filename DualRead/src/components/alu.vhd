library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity alu is
    generic (
        N : positive := 32;
        BARREL_SHIFT : boolean := true
    );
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
    signal is_arith, is_shift, is_shr : std_logic;
    signal big_shift, shift_32 : std_logic;
    signal addend : unsigned(N-1 downto 0);
    signal sum : unsigned(N downto 0);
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
    is_arith  <= '1' when S(2) = '0' and S(1) = '0' else '0';
    is_shift  <= '1' when S = "101" or S = "110" else '0';
    is_shr    <= S(0);
    big_shift <= '1' when unsigned(B(15 downto 5)) /= 0 else '0';
    shift_32  <= '1' when unsigned(B(15 downto 0)) = 32 else '0';

    -- Single 16-ALM carry-chain adder (no pre-mux): ADD ("000") and SUB ("001").
    -- In iterative mode, SHL-by-1 also reuses ADD as A + A via processor_top.
    addend <= unsigned(not B) when S(0) = '1' else unsigned(B);
    sum <= ('0' & unsigned(A)) + ('0' & addend) + unsigned'(0 => S(0));

    -- Full combinational barrel shifter (default, verified by ta/alu_check.vhd).
    gen_barrel : if BARREL_SHIFT generate
        signal s1, s2, s3, s4 : word_t;
        signal c1, c2, c3, c4, shift_cout : std_logic;
        signal lo_sel, hi_sel, lmode : std_logic_vector(1 downto 0);
        signal non_shift : word_t;
    begin
        with S select lmode <=
            "00" when "000" | "001",
            "01" when "010",
            "10" when "011",
            "11" when others;

        logic_proc : process (A, B, sum, lmode)
        begin
            for i in 0 to N-1 loop
                case lmode is
                    when "00"   => non_shift(i) <= sum(i);
                    when "01"   => non_shift(i) <= A(i) and B(i);
                    when "10"   => non_shift(i) <= not A(i);
                    when others => non_shift(i) <= B(i);
                end case;
            end loop;
        end process;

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

        shift_cout <= A(N-1)   when big_shift = '1' and shift_32 = '1' and is_shr = '1' else
                      A(0)     when big_shift = '1' and shift_32 = '1' else
                      '0'      when big_shift = '1' else
                      s4(15)   when B(4) = '1' and is_shr = '1' else
                      s4(N-16) when B(4) = '1' else
                      c4;

        lo_sel <= "00" when is_shift = '0' else
                  "11" when big_shift = '1' or (B(4) = '1' and is_shr = '0') else
                  "10" when B(4) = '1' else
                  "01";
        hi_sel <= "00" when is_shift = '0' else
                  "11" when big_shift = '1' or (B(4) = '1' and is_shr = '1') else
                  "10" when B(4) = '1' else
                  "01";

        final_mux : process (non_shift, s4, lo_sel, hi_sel)
        begin
            for i in 0 to N/2 - 1 loop
                case lo_sel is
                    when "00"   => result(i) <= non_shift(i);
                    when "01"   => result(i) <= s4(i);
                    when "10"   => result(i) <= s4(i + N/2);
                    when others => result(i) <= '0';
                end case;
                case hi_sel is
                    when "00"   => result(i + N/2) <= non_shift(i + N/2);
                    when "01"   => result(i + N/2) <= s4(i + N/2);
                    when "10"   => result(i + N/2) <= s4(i);
                    when others => result(i + N/2) <= '0';
                end case;
            end loop;
        end process;

        Cout <= (sum(N) xor S(0)) when is_arith = '1' else
                shift_cout        when is_shift = '1' else
                Cin;
    end generate;

    -- Ultra-compact step ALU: adder (16 ALMs, no pre-mux) + logic/SHR-1 (16 ALMs) + mux (16 ALMs).
    -- SHL-by-1 is executed via S="000" with B=A (A+A); SHL-0 and SHL>=32 use S="110".
    gen_step : if not BARREL_SHIFT generate
        signal is_shr1, is_sh0 : std_logic;
        signal t_sel, f_sel : std_logic_vector(1 downto 0);
        signal t_out : word_t;
    begin
        is_shr1 <= '1' when S = "101" and big_shift = '0' and B(0) = '1' else '0';
        is_sh0  <= '1' when is_shift = '1' and big_shift = '0' and B(0) = '0' else '0';

        t_sel <= "00" when S = "010" else
                 "01" when S = "011" else
                 "11" when is_shr1 = '1' else
                 "10";

        t_proc : process (A, B, t_sel)
        begin
            for i in 0 to N-1 loop
                case t_sel is
                    when "00" => t_out(i) <= A(i) and B(i);
                    when "01" => t_out(i) <= not A(i);
                    when "10" => t_out(i) <= B(i);
                    when others =>
                        if i + 1 < N then t_out(i) <= A(i + 1); else t_out(i) <= '0'; end if;
                end case;
            end loop;
        end process;

        f_sel <= "00" when is_arith = '1' else
                 "11" when is_shift = '1' and big_shift = '1' else
                 "10" when is_sh0 = '1' else
                 "01";

        f_proc : process (sum, t_out, A, f_sel)
        begin
            for i in 0 to N-1 loop
                case f_sel is
                    when "00"   => result(i) <= sum(i);
                    when "01"   => result(i) <= t_out(i);
                    when "10"   => result(i) <= A(i);
                    when others => result(i) <= '0';
                end case;
            end loop;
        end process;

        Cout <= (sum(N) xor S(0)) when is_arith = '1' else
                A(0)              when is_shr1 = '1' else
                A(N-1)            when is_shift = '1' and big_shift = '1' and shift_32 = '1' and is_shr = '1' else
                A(0)              when is_shift = '1' and big_shift = '1' and shift_32 = '1' else
                '0'               when is_shift = '1' and big_shift = '1' else
                Cin;
    end generate;

    F <= result;
    negative_flag <= result(N-1);
    zero_flag <= '1' when result = (result'range => '0') else '0';
end architecture;
