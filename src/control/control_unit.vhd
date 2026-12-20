library ieee;
use ieee.std_logic_1164.all;

package control_unit is
    subtype opcode_t is std_logic_vector(4 downto 0);
    subtype register_t is std_logic_vector(2 downto 0);

    constant OP_NOP  : opcode_t := "00000";
    constant OP_HLT  : opcode_t := "00001";
    constant OP_SETC : opcode_t := "00010";
    constant OP_CMP  : opcode_t := "00011";
    constant OP_INC  : opcode_t := "00100";
    constant OP_OUT  : opcode_t := "00101";
    constant OP_IN   : opcode_t := "00110";
    constant OP_NOT  : opcode_t := "00111";
    constant OP_SWAP : opcode_t := "01000";
    constant OP_ADD  : opcode_t := "01001";
    constant OP_SHR  : opcode_t := "01010";
    constant OP_MOV  : opcode_t := "01011";
    constant OP_IADD : opcode_t := "01100";
    constant OP_SHL  : opcode_t := "01101";
    constant OP_SUB  : opcode_t := "01110";
    constant OP_AND  : opcode_t := "01111";
    constant OP_PUSH : opcode_t := "10001";
    constant OP_POP  : opcode_t := "10010";
    constant OP_LDD  : opcode_t := "10100";
    constant OP_STD  : opcode_t := "10101";
    constant OP_LDM  : opcode_t := "10111";
    constant OP_JC   : opcode_t := "11000";
    constant OP_JMP  : opcode_t := "11001";
    constant OP_JZ   : opcode_t := "11010";
    constant OP_JN   : opcode_t := "11011";
    constant OP_INT  : opcode_t := "11100";
    constant OP_RTI  : opcode_t := "11101";
    constant OP_CALL : opcode_t := "11110";
    constant OP_RET  : opcode_t := "11111";

    type control_t is record
        use_a, use_b : boolean;
        write_first, write_second : boolean;
        read_memory, write_memory : boolean;
        update_flags, immediate_b : boolean;
        alu_select : std_logic_vector(2 downto 0);
    end record;

    function decode(opcode : opcode_t) return control_t;
    function conditional_branch(opcode : opcode_t) return boolean;
    function serial_instruction(opcode : opcode_t) return boolean;
end package;

package body control_unit is
    function decode(opcode : opcode_t) return control_t is
        variable controls : control_t := (alu_select => "100", others => false);
    begin
        case opcode is
            when OP_INC | OP_IADD | OP_ADD =>
                controls.alu_select := "000";
            when OP_CMP | OP_SUB =>
                controls.alu_select := "001";
            when OP_AND =>
                controls.alu_select := "010";
            when OP_NOT =>
                controls.alu_select := "011";
            when OP_SHR =>
                controls.alu_select := "101";
            when OP_SHL =>
                controls.alu_select := "110";
            when others => null;
        end case;
        controls.use_a := opcode = OP_INC or opcode = OP_IADD or opcode = OP_ADD
            or opcode = OP_CMP or opcode = OP_SUB or opcode = OP_AND
            or opcode = OP_NOT or opcode = OP_SHR or opcode = OP_SHL
            or opcode = OP_SWAP or opcode = OP_LDD or opcode = OP_STD;
        controls.use_b := opcode = OP_ADD or opcode = OP_CMP or opcode = OP_SUB
            or opcode = OP_AND or opcode = OP_SWAP or opcode = OP_MOV
            or opcode = OP_OUT or opcode = OP_PUSH or opcode = OP_STD;
        controls.write_first := opcode = OP_INC or opcode = OP_IADD or opcode = OP_ADD
            or opcode = OP_SUB or opcode = OP_AND or opcode = OP_NOT or opcode = OP_IN
            or opcode = OP_SHR or opcode = OP_SHL or opcode = OP_SWAP or opcode = OP_MOV
            or opcode = OP_LDM or opcode = OP_LDD or opcode = OP_POP;
        controls.write_second := opcode = OP_SWAP;
        controls.read_memory := opcode = OP_LDD or opcode = OP_POP or opcode = OP_RET
            or opcode = OP_RTI;
        controls.write_memory := opcode = OP_STD or opcode = OP_PUSH or opcode = OP_CALL
            or opcode = OP_INT;
        controls.update_flags := opcode = OP_INC or opcode = OP_IADD or opcode = OP_ADD
            or opcode = OP_CMP or opcode = OP_SUB or opcode = OP_AND
            or opcode = OP_NOT or opcode = OP_SHR or opcode = OP_SHL;
        controls.immediate_b := opcode = OP_INC or opcode = OP_IADD or opcode = OP_LDM
            or opcode = OP_SHR or opcode = OP_SHL;
        return controls;
    end function;

    function conditional_branch(opcode : opcode_t) return boolean is
    begin
        return opcode = OP_JZ or opcode = OP_JN or opcode = OP_JC;
    end function;

    function serial_instruction(opcode : opcode_t) return boolean is
    begin
        return opcode = OP_INT or opcode = OP_RET or opcode = OP_RTI or opcode = OP_HLT;
    end function;
end package body;
