/* A C constant macro carrying an unnamed empty GNU record with a valid assertion. */
#define VALID_CHECK (sizeof(struct { _Static_assert(1, "valid"); }))
#define TEST_MASK (VALID_CHECK + 0xffffffULL)

unsigned long long translation_probe_mask(void) {
    return TEST_MASK;
}

unsigned long long translation_probe_named(void) {
    struct named { unsigned x; };
    return sizeof(struct named);
}
