#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/apparmor.h>
#include <unistd.h>

int main(void) {
    int fd = open("/srv/qbittorrent-forbidden", O_RDONLY);
    if (fd < 0) { perror("unconfined control"); return 1; }
    close(fd);
    if (aa_change_profile("serve-qbittorrent") != 0) {
        perror("enter profile"); return 1;
    }
    fd = open("/srv/shared-workspace/foreign-owned", O_RDWR);
    if (fd < 0) { perror("open workspace file owned by another user"); return 1; }
    close(fd);
    fd = open("/srv/qbittorrent-forbidden", O_RDONLY);
    if (fd >= 0 || errno != EACCES) {
        fprintf(stderr, "expected AppArmor read denial, got fd=%d errno=%d\n", fd, errno);
        if (fd >= 0) close(fd);
        return 1;
    }
    fd = open("/srv/qbittorrent-forbidden", O_WRONLY);
    if (fd >= 0 || errno != EACCES) {
        fprintf(stderr, "expected AppArmor write denial, got fd=%d errno=%d\n", fd, errno);
        if (fd >= 0) close(fd);
        return 1;
    }
    return 0;
}
