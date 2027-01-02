/* micread N: turn on MCA2 receive and copy N frames (7 x 32-bit) to stdout.
 * Run it only from mic_capture.py, which powers and sets up MCA2 first. */
#include <fcntl.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <time.h>
#include <unistd.h>

#define CH 7

static double now(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec * 1e-9;
}

int main(int argc, char **argv)
{
    long total = argc > 1 ? atol(argv[1]) * CH : 0, got = 0;
    if (total <= 0 || total > 48000L * CH * 120) return 2;
    const char *dev = getenv("MICREAD_MEM");        /* for testing only */
    int fd = open(dev ? dev : "/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) { perror("open"); return 1; }
    volatile uint32_t *mca = mmap(NULL, 0x4000, PROT_READ | PROT_WRITE,
                                  MAP_SHARED, fd, (off_t)0x20A0A8000ULL);
    if (mca == MAP_FAILED) { perror("mmap"); return 1; }
    uint32_t *buf = malloc(total * 4);
    if (!buf) return 1;
    for (long i = 0; i < total; i++) buf[i] = 0;     /* fault pages in now */
    struct sched_param sp = { .sched_priority = 50 };
    if (sched_setscheduler(0, SCHED_FIFO, &sp)) perror("no realtime priority");
    mlockall(MCL_CURRENT);
    prctl(PR_SET_TIMERSLACK, 1UL);                  /* wake on time */

    const struct timespec nap = { 0, 40000 };
    long full = 0;
    mca[0x2C / 4] = 0x10B;                           /* receive on */
    double last = now();
    while (got < total) {
        /* 0x40 bits 16-23: words waiting in the receive FIFO, 128 = full.
         * Never read more than that: an empty read shifts every channel. */
        long level = (mca[0x40 / 4] >> 16) & 0xFF;
        if (level < 16) {
            if (now() - last > 2.0) { mca[0x2C / 4] = 0; fprintf(stderr, "micread: no data\n"); return 1; }
            nanosleep(&nap, NULL);
            continue;
        }
        last = now();
        if (level >= 128) full++;                    /* samples may be lost */
        long n = level - 4;
        if (n > total - got) n = total - got;
        while (n-- > 0) buf[got++] = mca[0x3C / 4];
    }
    mca[0x2C / 4] = 0;
    fprintf(stderr, "micread: %ld frames, fifo full %ld times\n", total / CH, full);
    return fwrite(buf, 4, total, stdout) == (size_t)total ? 0 : 1;
}
