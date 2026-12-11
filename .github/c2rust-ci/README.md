# Linux tests against C2Rust output

This workflow runs on pushes to `linux-validation` and pull requests targeting
it, without a change to `master`. GitHub Actions uses PowerShell 7
(`pwsh`) as the workflow-wide shell on an Ubuntu 24.04 x86-64 runner.
PowerShell startup telemetry and update checks are disabled in the job environment.
The validator is a PowerShell script; the ELF and KTAP readers are Python
programs. Linux Kbuild uses its standard POSIX `/bin/sh` (dash), not Bash.

| Job | Unchanged original test | Production object replaced by C2Rust output |
| --- | --- | --- |
| printf | Original KUnit `printf` (28 cases) and `scanf` (22 cases), then unfiltered KUnit on the same images | `lib/vsprintf.o` |
| alloc-format | Original KUnit `printf` suite (28 cases); unchanged test object imports `kvasprintf` | `lib/kasprintf.o` |
| kernel-entry | Boot to the original KUnit `exec` case (1 result); verifies translated `start_kernel`, not Rust exec logic | `init/main.o` |
| kernel-init-task | Original `exec` boot sentinel (1 case); verifies initialized task bytes and the original stack-address relocation in both linked kernels, not Rust exec logic | `init/init_task.o` |
| sysctl | Original in-kernel KUnit `sysctl_test` suite (10 cases), then the original userspace `sysctl.sh` (12 case IDs, 63 repetitions) | `kernel/sysctl.o` |
| uuid | Original KUnit `uuid` suite (8 cases) | `lib/uuid.o` |
| uuid-fortified | Same original KUnit `uuid` suite (8 cases), with fortification | `lib/uuid.o` |
| string | Original KUnit `string` suite (28 cases, including all four original benchmarks enabled in this dedicated configuration) | `lib/string.o` |
| base64 | Original KUnit `base64` suite (4 cases including the original performance case) | `lib/base64.o` |
| base64-fortified | Same four original Base64 KUnit cases with compiled `CONFIG_FORTIFY_SOURCE=y`; verifies both linked encoder and decoder symbols | `lib/base64.o` |
| glob | Original KUnit `glob` suite (64 parameter instances in one test) | `lib/glob.o` |
| kfifo | Original KUnit `kfifo` suite (10 cases) | `lib/kfifo.o` |
| string-helpers | Original KUnit `string_helpers` suite (4 cases) | `lib/string_helpers.o` |
| seq-buf | Original KUnit `seq_buf` suite (13 cases) | `lib/seq_buf.o` |
| sort | Original KUnit `lib_sort` suite (one case sorts 1,000 then 999 elements) | `lib/sort.o` |
| gcd | Original KUnit `math-gcd` suite (11 parameter instances) | `lib/math/gcd.o` |
| int-pow | Original KUnit `math-int_pow` suite (9 parameter instances) | `lib/math/int_pow.o` |
| int-sqrt | Original KUnit `math-int_sqrt` suite (21 parameter instances) | `lib/math/int_sqrt.o` |
| rational | Original KUnit `rational` suite (8 parameter instances) | `lib/math/rational.o` |
| list-sort | Original KUnit `list_sort` suite (1 case) | `lib/list_sort.o` |
| int-log | Original KUnit `math-int_log` suite (17 parameter instances in two cases) | `lib/math/int_log.o` |
| cmdline | Original KUnit `cmdline` suite (9 cases) | `lib/cmdline.o` |
| polynomial | Original KUnit `math-polynomial` suite (16 parameter instances) | `lib/math/polynomial.o` |
| prime-numbers | Original KUnit `math-prime_numbers` suite (one case comparing candidates from 2 through 65,535) | `lib/math/prime_numbers.o` |
| linear-ranges | Original KUnit `linear-ranges-test` suite (4 cases) | `lib/linear_ranges.o` |
| ratelimit | Original KUnit `lib_ratelimit` suite (2 slow cases, including stress) | `lib/ratelimit.o` |
| hexdump-builtin | Original built-in `lib/test_hexdump.c` (1,184 checks); KUnit `exec` is only the reboot sentinel | `lib/hexdump.o` |
| hexdump-builtin-fortified | Same 1,184 unchanged checks with compiled `CONFIG_FORTIFY_SOURCE=y`; rejects absent original test imports or an unverified Rust object link | `lib/hexdump.o` |
| bitmap-builtin | Original built-in `lib/test_bitmap.c` (391,544 checks); KUnit `exec` is only the reboot sentinel | `lib/bitmap.o` |
| bitmap-str-builtin | Same original bitmap test on separate images, not additional unique checks | `lib/bitmap-str.o` |
| kstrtox-builtin | Original built-in `lib/test-kstrtox.c` (591 vectors in 24 groups); test completion is verified from the original initcall without assertion warnings | `lib/kstrtox.o` |
| xarray-builtin | Original built-in `lib/test_xarray.c` (6,782,383 assertions in this configuration; multi-index support is off) | `lib/xarray.o` |
| rbtree-builtin | Original built-in `lib/rbtree_test.c` basic and augmented checks, including original benchmark loops | `lib/rbtree.o` |
| xarray-multi-builtin | Original built-in XArray with HugeTLBFS selecting multi-index support (158,825,700 checks under the original suite counter) | `lib/xarray.o` |
| interval-tree-builtin | Original built-in `lib/interval_tree_test.c` default checks; optional span iterator is not enabled | `lib/interval_tree.o` |
| crc16 | Full original `crc` KUnit suite, including its enabled benchmarks; two cases directly use the replaced CRC16 API | `lib/crc/crc16.o` |
| crc32 | Same original `crc` suite on separate images; six cases directly use replaced CRC32, CRC32-BE or CRC32C APIs | `lib/crc/crc32-main.o` |
| crc32-scalar | The same original `crc` suite with QEMU CRC32 and carry-less multiply acceleration disabled; verifies the software fallback in the CRC32 object | `lib/crc/crc32-main.o` |
| memcat-p-builtin | Original built-in `lib/test_memcat_p.c` checks the resulting pointer array, including order and 254 non-null entries | `lib/memcat_p.o` |
| objagg-builtin | Original built-in `lib/test_objagg.c`: no-delta, delta and hints routines | `lib/objagg.o` |
| parman-builtin | Original built-in `lib/test_parman.c`: priority insert/remove and final array check | `lib/parman.o` |
| cpumask-wide | Original `cpumask` KUnit suite (6 cases), crossing one 64-bit mask word with 65 runtime CPU IDs | `lib/find_bit.o` |
| prandom | Original non-cryptographic `prandom` KUnit suite (2 cases) | `lib/random32.o` |
| checksum | Original x86-64 `checksum` KUnit suite (5 cases; 3 directly call the Rust `csum_partial`) | `arch/x86/lib/csum-partial_64.o` |
| workqueue | Original `exec` boot sentinel and configured unfiltered KUnit on a kernel with the linked Rust workqueue object; not proof every suite calls it | `kernel/workqueue.o` |
| workqueue-ww-mutex | Original built-in wound/wait mutex selftests with an `exec` boot sentinel; CI lane has not been validated on GitHub | `kernel/workqueue.o` |
| curve25519 | Original x86-64 `curve25519` KUnit suite (3 cases, including its enabled benchmark) | `lib/crypto/curve25519.o` |

Each job regenerates Rust from the real Kbuild database, compiles it
without editing it, and relinks it as the specified production object. CI
records SHA-256 manifests immediately after emission, after compilation,
and after tests, and rejects changed bytes or a changed set of files.
The original native kernel is a comparison. Start with a fresh Kbuild
output directory when moving from an older runner. Reuse is allowed after
this runner verifies the original bytes were restored and clears its swap
marker. Both phases explicitly relink; an interrupted swap fails closed.
The runner refreshes the Kconfig input and compares its active settings
with the configuration Kbuild actually used, before accepting either
image. The native and mixed generated configuration must remain identical. The validator requires the
actual mixed image, verifies its linked Rust instructions against the
generated object, checks that the original test object and configuration
are unchanged, and compares original test results. For the added Base64,
glob, FIFO, string-helper, seq_buf, sorting, math, and built-in profiles,
it also verifies the unchanged
test object's imports into the replaced functions. The FIFO profile rejects
the objtool unexpected-end-of-section warning that previously came from
hosted Rust panic calls. The printf and string-helper profiles use the original Kbuild diagnostics
without any qualifier exception.

The string-to-number, red-black tree and interval-tree profiles require
`CONFIG_BUG=y` and `CONFIG_GENERIC_BUG=y`, plus a nonempty `__bug_table`
in their unchanged original C test object, before running with
`panic_on_warn=1`. A kernel with warning assertions compiled out is not
eligible for a passing result.

The original userspace `tools/testing/selftests/sysctl/sysctl.sh` is copied
byte-for-byte into the guest and executed via its unchanged shebang. Only
the upstream script selects Bash; the authored workflow and runner do not
use Bash commands. The separate Bash-driven Cargo integration scripts are
not invoked by this workflow. The compiler gate runs the transpiler's Rust
library unit tests and the whole `c2rust` Cargo package suite. It
currently includes 67 shell-free integration tests. CI enables the
`modern-linux-varargs-tests` feature on the pinned modern Rust toolchain.
Rust calls the compilers, fixture executables, and symbol reader directly. The unfiltered printf job records
configured skips and requires exact KTAP parity. Some unchanged original
tests can vary even across boots of the same native image (for example
`stackinit.test_switch_1_none`). The gate does not hide that difference or
count skips as passed. Focused guest boots disable unused PS/2
input probes so their asynchronous console messages cannot split a KTAP
header. The unfiltered profile retains its original boot options. No
KUnit parser or test expectation is changed.
These are mixed-kernel checks on selected non-FORTIFY profiles, not
evidence of a whole-kernel translation, full upstream test coverage, or
successful fortified sysctl.

The `string-fortified` lane runs the unchanged original string KUnit suite, including its enabled benchmarks, on native and mixed images with `CONFIG_FORTIFY_SOURCE=y`. It asserts that the compiled original tests still reference fortification and the production string functions. It does not imply fortified coverage for any other subsystem.

The `uuid-fortified` lane keeps the original eight UUID KUnit cases unchanged and requires `CONFIG_FORTIFY_SOURCE=y` in the compiled configuration. It checks that the original test object imports all six checked production UUID/GUID functions and that the mixed image links them from the unchanged C2Rust output. It does not claim coverage of the separate upstream fortification tests.

## Publishing

See the package's root `PUBLISH.md`. The standalone publisher adds only
manifested new `.github` files. Vendored C2Rust is a separate prerequisite.

## Required inline-assembly and Objtool gate

Every job in the migration workflow builds Objtool from the unchanged
pinned Linux source. Before the configurable Linux suite, the job
translates an independent GNU inline-assembly smoke object to Rust,
requires emitted `asm!`, checks the ADC instruction in both objects,
and runs the same native C oracle against both. Objtool must accept both
objects with `--stackval --static-call --uaccess --werror`. The smoke
script and fixture are validation infrastructure, not changes to
upstream tests. Its logs and checksum are uploaded even when a job
later fails.

The shared suite runner also applies the original Kbuild Objtool with
`--werror` to each translated production object and extracted Rust
support object before relinking. This applies to every matrix profile,
including sysctl. There is no suite-specific skip. A failed gate does not
count as a passing kernel test. These checks cover measured input forms
and cannot by themselves establish support for all GNU assembly,
architectures or register/call conventions.
