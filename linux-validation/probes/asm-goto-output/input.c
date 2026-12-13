/* Benign fixture: verify that a tied arithmetic output reaches both C successors. */
unsigned step_with_branch(unsigned value, unsigned take_branch) {
    asm goto("addl $3, %[result]\n\t"
             "testl %[branch], %[branch]\n\t"
             "jnz %l[other]"
             : [result] "+&r"(value)
             : [branch] "r"(take_branch)
             : "cc"
             : other);
    return value ^ 0x10u;
other:
    return value ^ 0x80u;
}
