library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
entity alu_check is end;
architecture test of alu_check is
    subtype word is std_logic_vector(31 downto 0);
    type words is array(natural range <>) of word;
    constant samples : words := (x"00000000", x"00000001", x"80000000", x"7FFFFFFF",
                                x"FFFFFFFF", x"55555555", x"AAAAAAAA");
    signal a,b,y : word := (others=>'0');
    signal s : std_logic_vector(2 downto 0) := "000";
    signal cin,z,n,c : std_logic := '0';
begin
    dut: entity work.alu port map (a,b,s,cin,y,z,n,c);
    process
        variable e : word;
        variable sum_ref : unsigned(32 downto 0);
        variable carry : std_logic;
        variable tests : integer := 0;
        procedure check is
        begin
            wait for 1 ns;
            assert y=e and n=e(31) and (z='1')=(unsigned(e)=0) and c=carry
                report "ALU mismatch at check " & integer'image(tests+1) severity failure;
            tests := tests+1;
        end procedure;
    begin
        for i in samples'range loop
            a <= samples(i);
            for j in samples'range loop
                s <= "001"; b <= samples(j);
                e := std_logic_vector(unsigned(samples(i))-unsigned(samples(j)));
                if unsigned(samples(i)) < unsigned(samples(j)) then carry:='1'; else carry:='0'; end if;
                check;
                s <= "000";
                sum_ref := resize(unsigned(samples(i)),33)+resize(unsigned(samples(j)),33);
                e := std_logic_vector(sum_ref(31 downto 0)); carry := sum_ref(32);
                check;
                cin <= '1'; carry := '1';
                s <= "010"; e := samples(i) and samples(j); check;
                s <= "011"; e := not samples(i); check;
                s <= "100"; e := samples(j); check;
            end loop;
            for direction in 0 to 1 loop
                if direction=0 then s<="101"; else s<="110"; end if;
                for initial in 0 to 1 loop
                    if initial=0 then carry:='0'; else carry:='1'; end if;
                    cin<=carry;
                    e:=samples(i);
                    for amount in 0 to 31 loop
                        b<=std_logic_vector(to_unsigned(amount,32));
                        check;
                        b<=std_logic_vector(to_unsigned(16#FFE0#+amount,32));
                        check;
                        if direction=0 then
                            carry:=e(0); e:='0' & e(31 downto 1);
                        else
                            carry:=e(31); e:=e(30 downto 0) & '0';
                        end if;
                    end loop;
                end loop;
            end loop;
        end loop;
        report "PASS ALU checks " & integer'image(tests);
        wait;
    end process;
end architecture;
