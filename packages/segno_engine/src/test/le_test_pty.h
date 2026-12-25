/* A pseudo-terminal standing in for the console's serial port: the test holds
 * the far end of the cable. */
#ifndef SEGNO_LE_TEST_PTY_H
#define SEGNO_LE_TEST_PTY_H

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct test_pty {
  int far;   /* what is written here is received, what is sent is read here */
  int keep;  /* the port, held open so that the far end never sees a close */
  char path[128];
} test_pty;

static int test_pty_open(test_pty* p) {
  p->keep = -1;
  p->far = posix_openpt(O_RDWR | O_NOCTTY);
  if (p->far < 0 || grantpt(p->far) != 0 || unlockpt(p->far) != 0) return 0;
  const char* name = ptsname(p->far);
  if (name == NULL || strlen(name) >= sizeof(p->path)) return 0;
  strcpy(p->path, name);
  p->keep = open(p->path, O_RDWR | O_NOCTTY);
  return p->keep >= 0;
}

static void test_pty_close(test_pty* p) {
  if (p->keep >= 0) close(p->keep);
  if (p->far >= 0) close(p->far);
  p->keep = p->far = -1;
}

/* Reads up to `max` bytes, until `ms` pass with none. */
static int test_pty_read(test_pty* p, uint8_t* out, int max, int ms) {
  int n = 0;
  struct pollfd f = {p->far, POLLIN, 0};
  while (n < max && poll(&f, 1, ms) > 0) {
    const ssize_t k = read(p->far, out + n, (size_t)(max - n));
    if (k <= 0) break;
    n += (int)k;
  }
  return n;
}

#endif /* SEGNO_LE_TEST_PTY_H */
