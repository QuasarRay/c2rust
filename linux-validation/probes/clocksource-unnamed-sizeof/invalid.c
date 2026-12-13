#define INVALID_CHECK (sizeof(struct { _Static_assert(0, "deliberately invalid clock mask"); }))
unsigned invalid_translation_probe(void) {
    return INVALID_CHECK;
}
