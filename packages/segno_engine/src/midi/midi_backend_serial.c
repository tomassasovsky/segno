/*
 * midi_backend_serial.c - the console's DIN sockets, a serial port at 31250
 * baud, as a MIDI input and output (#1228 Part 7, plan D8).
 *
 * Unlike the per-OS backends this one is chosen by the id: midi.c sends every
 * `din:<path>` here (le_midi_is_din). It lists one input and one output, and
 * only once le_midi_set_serial_port has named the port and that port exists;
 * a desktop build never names one.
 *
 * Input: one reader thread, SCHED_FIFO 70 like the ALSA one, which stamps the
 * bytes with CLOCK_MONOTONIC from when read() returned them, parses the stream
 * (running status, SysEx skipped, real-time bytes anywhere) and hands each
 * message to le_midi_input. For Thru it also hands the bytes on as they came
 * (le_midi_sink_thru). A serial port has one stream of bytes, so a second
 * reader would take half of them: opening an input twice is refused.
 *
 * Output: write() in the caller, which is the engine's MIDI-out thread while
 * the output is attached. It never waits: bytes the port has no room for,
 * more than a second's worth, are dropped and reported.
 *
 * The tests run it on a pseudo-terminal, also on macOS, where the speed is
 * left alone.
 */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>
#if defined(__linux__)
#include <asm/termbits.h> /* termios2: 31250 is not a POSIX speed */
#include <linux/serial.h>
#include <sys/prctl.h>
#else
#include <termios.h>
#endif

#include "le_midi_backend.h"
#include "le_midi_internal.h"
#include "le_midi_port.h"
#include "segno_engine_api.h"

#define LE_DIN_BAUD 31250
#define LE_DIN_BYTE_NS 320000u /* start bit, eight, stop bit */
#define LE_DIN_RT_PRIORITY 70 /* under the audio callback's 80 */

/* The most bytes one read takes. With running status a message can be one
 * byte, so this many never fill the Dart ring (127) between two drains. */
#define LE_DIN_READ 96

static char g_din_path[LE_MIDI_DEVICE_CHARS - LE_MIDI_DIN_PREFIX_LEN];
static _Atomic int g_din_reading; /* an input is open */

int32_t le_midi_set_serial_port(const char* path) {
  if (path == NULL) path = "";
  if (strlen(path) >= sizeof(g_din_path)) return LE_ERR_INVALID;
  strcpy(g_din_path, path);
  return LE_OK;
}

static int32_t le_din_enumerate(le_midi_info* out, const char* name,
                                int32_t* count) {
  *count = 0;
  if (g_din_path[0] == '\0' || access(g_din_path, F_OK) != 0) return LE_OK;
  memset(out, 0, sizeof(*out));
  snprintf(out->id, sizeof(out->id), LE_MIDI_DIN_PREFIX "%s", g_din_path);
  snprintf(out->name, sizeof(out->name), "%s", name);
  *count = 1;
  return LE_OK;
}

/* Raw, 8 data bits, no parity, 31250 baud. Input and output each open the
 * port and set the same. */
static int le_din_configure(int fd) {
#if defined(__linux__)
  struct termios2 t;
  if (ioctl(fd, TCGETS2, &t) != 0) return 0;
  t.c_iflag = IGNBRK | IGNPAR; /* a cable pulled or a device switched on */
  t.c_oflag = 0;
  t.c_lflag = 0;
  t.c_cflag &= ~(tcflag_t)(CBAUD | (CBAUD << IBSHIFT) | CSIZE | PARENB |
                           CSTOPB | CRTSCTS | HUPCL);
  t.c_cflag |= BOTHER | CS8 | CLOCAL | CREAD;
  t.c_ispeed = LE_DIN_BAUD;
  t.c_ospeed = LE_DIN_BAUD;
  t.c_cc[VMIN] = 1;
  t.c_cc[VTIME] = 0;
  return ioctl(fd, TCSETS2, &t) == 0;
#else
  struct termios t;
  if (tcgetattr(fd, &t) != 0) return 0;
  cfmakeraw(&t);
  return tcsetattr(fd, TCSANOW, &t) == 0;
#endif
}

/* Drops what came in while nobody read: it would all count as played now. */
static void le_din_forget(int fd) {
#if defined(__linux__)
  (void)ioctl(fd, TCFLSH, TCIFLUSH);
#else
  (void)tcflush(fd, TCIFLUSH);
#endif
}

/* The port of `id`, or -1. */
static int le_din_open_port(const char* id, int flags) {
  if (id == NULL || !le_midi_is_din(id) || g_din_path[0] == '\0' ||
      strcmp(id + LE_MIDI_DIN_PREFIX_LEN, g_din_path) != 0) {
    return -1;
  }
  const int fd = open(g_din_path, flags | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) return -1;
  if (!le_din_configure(fd)) {
    close(fd);
    return -1;
  }
  return fd;
}

static uint32_t (*g_din_errors)(void);

void le_midi_set_serial_errors_for_test(uint32_t (*fn)(void)) {
  g_din_errors = fn;
}

/* How many times the port has lost or garbled a byte. */
static uint32_t le_din_errors(int fd) {
  if (g_din_errors != NULL) return g_din_errors();
#if defined(__linux__)
  struct serial_icounter_struct c;
  if (ioctl(fd, TIOCGICOUNT, &c) == 0) {
    return (uint32_t)c.frame + (uint32_t)c.overrun + (uint32_t)c.parity +
           (uint32_t)c.brk + (uint32_t)c.buf_overrun;
  }
#else
  (void)fd;
#endif
  return 0; /* a pseudo-terminal */
}

/* ---- input ---------------------------------------------------------------- */

typedef struct le_din_in {
  le_midi* owner;
  int fd;
  int stop_pipe[2]; /* the thread polls [0]; close() writes [1] */
  pthread_t thread;
  int thread_started;

  /* The stream (the reader thread). */
  uint8_t status; /* of the message being read, or the running status; 0 none */
  uint8_t d[2];
  int got;
  int sysex;
  uint64_t last_ns; /* when its last byte came */
  uint32_t errors;  /* the port's count */
  int hole;         /* reads that may still have a byte missing */
  uint32_t thru; /* the port's a_thru once a whole message has begun there */
} le_din_in;

/* Forgets the message being read: what comes next begins with a status. */
static void le_din_resync(le_din_in* st) {
  st->status = 0;
  st->got = 0;
  st->sysex = 0;
}

/* Takes one byte of the stream. */
static void le_din_byte(le_din_in* st, uint8_t b, uint64_t t_ns) {
  if (b >= 0xF8u) { /* real-time: anywhere, and it changes nothing... */
    if (b == 0xFFu) le_din_resync(st); /* but Reset */
    le_midi_input(st->owner, b, 0, 0, t_ns);
    return;
  }
  if (b >= 0x80u) {
    st->sysex = b == 0xF0u;
    st->got = 0;
    /* System messages end the running status; one with no data does nothing. */
    st->status = b < 0xF0u || le_midi_data_len(b) > 0 ? b : 0;
    return;
  }
  if (st->sysex || st->status == 0) return;
  st->d[st->got++] = b;
  const int need = le_midi_data_len(st->status);
  if (st->got < need) return;
  le_midi_input(st->owner, st->status, st->d[0], need > 1 ? st->d[1] : 0,
                t_ns);
  st->got = 0;
  if (st->status >= 0xF0u) st->status = 0;
}

/* Parses what one read returned and passes it on to Thru. Thru that begins in
 * mid-stream begins with a whole message, and with its status byte when that
 * one was running.
 *
 * The UART hands over up to 16 bytes at a time, 5 ms of a busy cable. So each
 * byte is dated back by the bytes that came after it, though never before one
 * of an earlier read. */
static void le_din_take(le_din_in* st, const uint8_t* in, int n,
                        uint64_t t_ns) {
  le_midi_sink* sink = le_midi_sink_of(st->owner);
  uint8_t out[LE_DIN_READ + 1];
  int m = 0;
  const uint32_t on = le_midi_sink_thru_on(sink);
  if (st->thru != on) st->thru = 0;
  for (int i = 0; i < n; ++i) {
    const uint8_t b = in[i];
    if (on && !st->thru && b < 0xF8u) {
      if (b >= 0x80u) {
        st->thru = b != 0xF7u ? on : 0;
      } else if (st->status != 0 && st->got == 0) {
        out[m++] = st->status;
        st->thru = on;
      }
    }
    if (on && (st->thru || b >= 0xF8u)) out[m++] = b;
    const uint64_t t = t_ns - (uint64_t)(n - 1 - i) * LE_DIN_BYTE_NS;
    if (t > st->last_ns) st->last_ns = t;
    le_din_byte(st, b, st->last_ns);
  }
  if (m > 0 && !le_midi_sink_thru(sink, on, out, (size_t)m)) st->thru = 0;
  le_midi_drain(st->owner);
}

/* After each read: whether a byte may be missing from it. The kernel leaves a
 * bad byte out without a word, and counts it before the bytes around it can be
 * read, so the read after this one counts too. */
static int le_din_has_hole(le_din_in* st) {
  const uint32_t errors = le_din_errors(st->fd);
  if (errors != st->errors) st->hole = 2;
  st->errors = errors;
  return st->hole > 0 && st->hole--;
}

static uint64_t le_din_now_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static void* le_din_thread(void* arg) {
  le_din_in* st = (le_din_in*)arg;
#if defined(__linux__)
  (void)prctl(PR_SET_NAME, "segno-midi-din", 0, 0, 0);
#endif
  struct pollfd p[2] = {{st->fd, POLLIN, 0}, {st->stop_pipe[0], POLLIN, 0}};
  for (;;) {
    if (poll(p, 2, -1) < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (p[1].revents != 0) return NULL;
    uint8_t in[LE_DIN_READ];
    const ssize_t n = read(st->fd, in, sizeof(in));
    const uint64_t t_ns = le_din_now_ns();
    if (n > 0) {
      const int hole = le_din_has_hole(st);
      if (hole) le_din_resync(st);
      le_din_take(st, in, (int)n, t_ns);
      if (hole) {
        /* It may have been a Note Off: the engine lets go of the notes. */
        le_din_resync(st);
        le_midi_input_gap(st->owner);
      }
    } else if (n == 0 || (errno != EAGAIN && errno != EINTR)) {
      break;
    }
  }
  le_midi_input_lost(st->owner);
  return NULL;
}

static int32_t le_din_in_close(le_midi* m) {
  le_din_in* st = (le_din_in*)le_midi_get_backend_state(m);
  if (st == NULL) return LE_OK;
  if (st->thread_started) {
    const char b = 1;
    while (write(st->stop_pipe[1], &b, 1) < 0 && errno == EINTR) {
    }
    pthread_join(st->thread, NULL);
  }
  if (st->stop_pipe[0] >= 0) close(st->stop_pipe[0]);
  if (st->stop_pipe[1] >= 0) close(st->stop_pipe[1]);
  if (st->fd >= 0) close(st->fd);
  free(st);
  le_midi_set_backend_state(m, NULL);
  atomic_store(&g_din_reading, 0);
  return LE_OK;
}

static int32_t le_din_in_open(le_midi* m, const char* id) {
  if (atomic_exchange(&g_din_reading, 1)) return LE_ERR_DEVICE;
  le_din_in* st = (le_din_in*)calloc(1, sizeof(*st));
  if (st == NULL) {
    atomic_store(&g_din_reading, 0);
    return LE_ERR_DEVICE;
  }
  st->owner = m;
  st->stop_pipe[0] = st->stop_pipe[1] = -1;
  le_midi_set_backend_state(m, st); /* close() clears up from here on */
  st->fd = le_din_open_port(id, O_RDONLY);
  if (st->fd < 0 || pipe(st->stop_pipe) != 0) {
    le_din_in_close(m);
    return LE_ERR_DEVICE;
  }
  le_din_forget(st->fd);
  st->errors = le_din_errors(st->fd);
  (void)fcntl(st->stop_pipe[0], F_SETFD, FD_CLOEXEC);
  (void)fcntl(st->stop_pipe[1], F_SETFD, FD_CLOEXEC);
  if (pthread_create(&st->thread, NULL, le_din_thread, st) != 0) {
    le_din_in_close(m);
    return LE_ERR_DEVICE;
  }
  st->thread_started = 1;
  struct sched_param sp;
  memset(&sp, 0, sizeof(sp));
  sp.sched_priority = LE_DIN_RT_PRIORITY;
  le_midi_set_priority_state(
      m, pthread_setschedparam(st->thread, SCHED_FIFO, &sp) == 0 ? 1 : -1);
  return LE_OK;
}

static int32_t le_din_in_enumerate(le_midi_info* out, int32_t max,
                                   int32_t* count) {
  (void)max;
  return le_din_enumerate(out, "MIDI In", count);
}

static const le_midi_backend kLeDinBackend = {
    le_din_in_enumerate,
    le_din_in_open,
    le_din_in_close,
};

const le_midi_backend* le_midi_serial_backend(void) { return &kLeDinBackend; }

/* ---- output --------------------------------------------------------------- */

typedef struct le_din_out {
  int fd;
} le_din_out;

static int32_t le_din_out_close(le_midi_out* m) {
  le_din_out* st = (le_din_out*)le_midi_out_get_backend_state(m);
  if (st == NULL) return LE_OK;
  close(st->fd); /* what is written still goes out */
  free(st);
  le_midi_out_set_backend_state(m, NULL);
  return LE_OK;
}

static int32_t le_din_out_open(le_midi_out* m, const char* id) {
  le_din_out* st = (le_din_out*)calloc(1, sizeof(*st));
  if (st == NULL) return LE_ERR_DEVICE;
  st->fd = le_din_open_port(id, O_WRONLY);
  if (st->fd < 0) {
    free(st);
    return LE_ERR_DEVICE;
  }
  le_midi_out_set_backend_state(m, st);
  return LE_OK;
}

static int32_t le_din_out_send(le_midi_out* m, const uint8_t* data,
                               int32_t len) {
  le_din_out* st = (le_din_out*)le_midi_out_get_backend_state(m);
  if (st == NULL) return LE_ERR_DEVICE;
  int32_t off = 0;
  while (off < len) {
    const ssize_t n = write(st->fd, data + off, (size_t)(len - off));
    if (n > 0) {
      off += (int32_t)n;
    } else if (n == 0 || errno != EINTR) {
      return LE_ERR_DEVICE;
    }
  }
  return LE_OK;
}

static int32_t le_din_out_enumerate(le_midi_info* out, int32_t max,
                                    int32_t* count) {
  (void)max;
  return le_din_enumerate(out, "MIDI Out", count);
}

static const le_midi_out_backend kLeDinOutBackend = {
    le_din_out_enumerate,
    le_din_out_open,
    le_din_out_close,
    le_din_out_send,
};

const le_midi_out_backend* le_midi_serial_out_backend(void) {
  return &kLeDinOutBackend;
}
