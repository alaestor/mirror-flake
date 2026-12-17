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
    if (expect_open("/home/user/.ssh/fixture", O_RDONLY, 1)) return 1;
    if (aa_change_profile("desktop-mpv") != 0) { perror("enter profile"); return 1; }
    if (expect_open("/dev/dri/", O_RDONLY | O_DIRECTORY, 1)) return 1;
    if (expect_open("/home/user/video", O_RDONLY, 1)) return 1;
    if (expect_open("/mnt/Vault/fixture", O_RDONLY, 1)) return 1;
    if (expect_open("/home/user/.cache/mpv/test", O_WRONLY | O_CREAT, 1)) return 1;
    if (expect_open("/home/user/Pictures/mpv/test", O_WRONLY | O_CREAT, 1)) return 1;
    if (expect_open("/home/user/.ssh/fixture", O_RDONLY, 0)) return 1;
    if (expect_open("/home/user/video", O_WRONLY, 0)) return 1;
    if (expect_open("/mnt/Vault/fixture", O_WRONLY, 0)) return 1;
    if (expect_open("/mnt/Services/fixture", O_RDONLY, 0)) return 1;
    if (expect_open("/tmp/mpv-unexpected-write", O_WRONLY | O_CREAT, 0)) return 1;
    return 0;
}
