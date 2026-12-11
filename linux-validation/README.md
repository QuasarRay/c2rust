# Linux validation on the C2Rust fork

The linux-validation branch hosts the migration and validation. The fork's
master branch and the Linux fork are unchanged. GitHub Actions checks out Linux
v7.3.8 at commit 5c986616994475d0e5f56f22dfddd2fadcd2c07b, restores the exact
compiler baseline from checkpoint 2852ffed3b6ff7b62ea3258b8da8cbc5b8caac6e,
then applies the numbered repair patches in order. The baseline is a compressed,
SHA-256-checked Git patch. Compiler changes remain reviewable in
[patches/](patches/). This is a reproducible staging port, not a rebase of
that older compiler snapshot onto the fork's current master.

The PowerShell workflow runs 48 configured x86-64 profiles. It requires
Objtool, checks that the generated Rust stayed unchanged, and checks that
translated objects are linked into the mixed kernel before testing.
The configured matrix does not cover every Linux suite or architecture.

At staging, 116 local x86 compiler regressions passed. The full perf core
compiled from untouched generated Rust. Strict Objtool still rejected two
division panic paths in that separate perf experiment; full perf validation
is not part of the 48-profile baseline and is not claimed complete.
