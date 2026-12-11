/* Small QEMU guest init. The actual tests are the untouched upstream script. */
#define _GNU_SOURCE
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#define UPSTREAM_TEST "/selftests/sysctl/sysctl.sh"

int main(void)
{
    if (setenv("PATH", "/bin:/sbin:/usr/bin", 1) != 0 ||
        setenv("LC_ALL", "C", 1) != 0 ||
        mount("proc", "/proc", "proc", 0, NULL) != 0 ||
        mount("sysfs", "/sys", "sysfs", 0, NULL) != 0 ||
        mount("devtmpfs", "/dev", "devtmpfs", 0, NULL) != 0) {
        perror("initializing the sysctl test guest");
        return 1;
    }
    if (access("/proc/sys/kernel/sysctl_writes_strict", F_OK) != 0)
        puts("SYSCTL_PRODUCTION_ENTRY_MISSING");
    if (access("/proc/sys/debug/test_sysctl/boot_int", F_OK) != 0)
        puts("SYSCTL_ORIGINAL_TEST_DRIVER_MISSING");

    puts("SYSCTL_KSELFTEST_BEGIN");
    fflush(stdout);
    pid_t pid = fork();
    if (pid == 0) {
        /* Let the original file's own shebang select its own interpreter. */
        execl(UPSTREAM_TEST, UPSTREAM_TEST, (char *)NULL);
        perror("executing original sysctl selftest");
        _exit(127);
    }
    int status = 0;
    pid_t result;
    do {
        result = pid < 0 ? pid : waitpid(pid, &status, 0);
    } while (result < 0 && pid >= 0 && errno == EINTR);

    printf("SYSCTL_KSELFTEST_EXIT=%d\n",
           result < 0 || !WIFEXITED(status) ? 127 : WEXITSTATUS(status));
    fflush(stdout);
    sync();
    return reboot(RB_AUTOBOOT);
}
