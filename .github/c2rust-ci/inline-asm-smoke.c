/* Compile with C2Rust; do not rewrite the generated Rust. */
unsigned long c2rust_objtool_asm(unsigned long start, unsigned long mask)
{
    unsigned long carry = 0;
    __asm__ __volatile__(
        "addq %2,%0\n\t"
        "adcq $0,%1"
        : "+r"(start), "+r"(carry)
        : "r"(mask)
        : "cc");
    return start ^ carry;
}
