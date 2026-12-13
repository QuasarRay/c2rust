unsigned long long translation_probe_mask(void);
unsigned long long translation_probe_named(void);

int main(void) {
    if (translation_probe_mask() != 0xffffffULL)
        return 1;
    return translation_probe_named() == sizeof(unsigned) ? 0 : 2;
}
