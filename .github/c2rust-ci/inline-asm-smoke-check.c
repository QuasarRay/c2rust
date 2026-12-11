extern unsigned long c2rust_objtool_asm(unsigned long, unsigned long);
int main(void)
{
    return c2rust_objtool_asm(~0UL, 2) != 0 ||
           c2rust_objtool_asm(40, 2) != 42 ||
           c2rust_objtool_asm(~0UL, 1) != 1;
}
