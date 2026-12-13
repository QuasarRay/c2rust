/* This driver is linked against each object separately; unsigned wrap is intentional. */
#include <limits.h>
unsigned step_with_branch(unsigned, unsigned);
int main(void) {
    const unsigned cases[] = {0, 1, 142, UINT_MAX};
    for (unsigned i = 0; i < sizeof(cases) / sizeof(*cases); ++i) {
        const unsigned expected = cases[i] + 3u;
        if (step_with_branch(cases[i], 0) != (expected ^ 0x10u))
            return 1;
        if (step_with_branch(cases[i], 1) != (expected ^ 0x80u))
            return 2;
    }
    return 0;
}
