#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/apparmor.h>
#include <unistd.h>

static int expect_open(const char *path, int flags, int allowed) {
    int fd = open(path, flags, 0600);
    if (allowed && fd < 0) { perror(path); return 1; }
    if (!allowed && (fd >= 0 || errno != EACCES)) {
        fprintf(stderr, "expected denial for %s: fd=%d errno=%d\n", path, fd, errno);
        if (fd >= 0) close(fd);
        return 1;
    }
    if (fd >= 0) close(fd);
    return 0;
}

int main(void) {
    if (expect_open("/home/user/secret", O_RDONLY, 1)) return 1;
    if (aa_change_profile("desktop-jellium-desktop") != 0) { perror("enter profile"); return 1; }
    if (expect_open("/proc/", O_RDONLY | O_DIRECTORY, 1)) return 1;
    if (expect_open("/home/user/.config/jellium-desktop/probe", O_WRONLY | O_CREAT, 1)) return 1;
    if (expect_open("/home/user/.cache/jellium-desktop/probe", O_WRONLY | O_CREAT, 1)) return 1;
    if (expect_open("/home/user/secret", O_RDONLY, 0)) return 1;
    return 0;
}
