const int compiler_probe_table[] = {17, 93};

const int *first_block_reference(void);
const int *second_block_reference(void);

int main(void)
{
    const int *first = first_block_reference();
    const int *second = second_block_reference();
    return first != compiler_probe_table || second != compiler_probe_table + 1
        || *first != 17 || *second != 93;
}
