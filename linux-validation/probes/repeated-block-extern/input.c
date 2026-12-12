/* Lexical-binding reduction, no runtime code patching or linker script. */
#define TABLE_AT(i) do {                                      \
    extern const int compiler_probe_table[];                  \
    return compiler_probe_table + (i);                        \
} while (0)

const int *first_block_reference(void)
{
    TABLE_AT(0);
}

const int *second_block_reference(void)
{
    TABLE_AT(1);
}
