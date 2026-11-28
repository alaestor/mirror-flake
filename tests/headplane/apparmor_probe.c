#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/apparmor.h>
#include <unistd.h>

int main(void) {
    const char *forbidden = "/mnt/unrelated/private";
    int fd = open(forbidden, O_RDONLY);
    if (fd < 0) { perror("unconfined control"); return 1; }
    close(fd);
    if (aa_change_profile("serve-headplane") != 0) {
        perror("enter profile"); return 1;
    }
    fd = open("/etc/hosts", O_RDONLY);
    if (fd < 0) { perror("allowed host data"); return 1; }
    close(fd);
    fd = open(forbidden, O_RDONLY);
    if (fd >= 0 || errno != EACCES) {
        fprintf(stderr, "expected AppArmor read denial, got fd=%d errno=%d\n", fd, errno);
        if (fd >= 0) close(fd);
        return 1;
    }
    return 0;
}
